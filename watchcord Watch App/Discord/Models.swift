import Foundation

typealias Snowflake = String

nonisolated enum SnowflakeUtil {
    static let discordEpochMs: UInt64 = 1_420_070_400_000

    static func date(_ id: Snowflake) -> Date {
        guard let v = UInt64(id) else { return .distantPast }
        return Date(timeIntervalSince1970: Double((v >> 22) + discordEpochMs) / 1000)
    }

    static func make(_ date: Date = .now) -> Snowflake {
        let ms = UInt64(date.timeIntervalSince1970 * 1000) - discordEpochMs
        return String((ms << 22) | UInt64.random(in: 0..<(1 << 22)))
    }

    /// Numeric compare without parsing: longer id is newer.
    static func less(_ a: Snowflake, _ b: Snowflake) -> Bool {
        a.count != b.count ? a.count < b.count : a < b
    }
}

nonisolated let discordDecoder: JSONDecoder = {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return d
}()

nonisolated let discordEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.keyEncodingStrategy = .convertToSnakeCase
    return e
}()

/// Decodes a snowflake that may come back as a string, int, or null.
nonisolated struct LenientID: Codable, Hashable, Sendable {
    var value: String?
    init(_ value: String?) { self.value = value }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil }
        else if let s = try? c.decode(String.self) { value = s }
        else if let i = try? c.decode(UInt64.self) { value = i == 0 ? nil : String(i) }
        else { value = nil }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

/// Skips elements that fail to decode instead of failing the whole array.
nonisolated struct LossyArray<T: Decodable & Sendable>: Decodable, Sendable {
    var items: [T]
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            if let v = try? c.decode(T.self) { out.append(v) }
            else { _ = try? c.decode(Skip.self) }
        }
        items = out
    }
    private struct Skip: Decodable {}
}

// MARK: - Users & channels

nonisolated struct DiscordUser: Codable, Hashable, Sendable, Identifiable {
    var id: Snowflake
    var username: String
    var globalName: String?
    var avatar: String?
    var discriminator: String?
    var bot: Bool?
    var premiumType: Int?

    var hasNitro: Bool { (premiumType ?? 0) > 0 }

    var displayName: String { globalName?.isEmpty == false ? globalName! : username }

    func avatarURL(size: Int = 64) -> URL? {
        if let avatar {
            let ext = avatar.hasPrefix("a_") ? "gif" : "png"
            return URL(string: "https://cdn.discordapp.com/avatars/\(id)/\(avatar).\(ext)?size=\(size)")
        }
        let idx: UInt64
        if let d = discriminator, d != "0", let n = UInt64(d) { idx = n % 5 } else { idx = ((UInt64(id) ?? 0) >> 22) % 6 }
        return URL(string: "https://cdn.discordapp.com/embed/avatars/\(idx).png")
    }
}

nonisolated enum ChannelType: Int {
    case text = 0
    case dm = 1
    case groupDM = 3
    case category = 4
    case announcement = 5
}

nonisolated struct DiscordChannel: Codable, Hashable, Sendable, Identifiable {
    var id: Snowflake
    var type: Int
    var name: String?
    var icon: String?
    var lastMessageId: Snowflake?
    var recipientIds: [Snowflake]
    var recipients: [DiscordUser]?
    var ownerId: Snowflake?
    var isSpam: Bool?
    var isMessageRequest: Bool?
    var guildId: Snowflake?
    var parentId: Snowflake?
    var position: Int?
    var topic: String?
    var permissionOverwrites: [PermissionOverwrite]?

    var isPrivate: Bool { type == ChannelType.dm.rawValue || type == ChannelType.groupDM.rawValue }
    var isGroup: Bool { type == ChannelType.groupDM.rawValue }
    var isCategory: Bool { type == ChannelType.category.rawValue }
    var isGuildText: Bool { guildId != nil && (type == ChannelType.text.rawValue || type == ChannelType.announcement.rawValue) }
    /// Whether messages should be labelled with their author.
    var showsAuthors: Bool { type != ChannelType.dm.rawValue }

    var iconURL: URL? {
        guard let icon else { return nil }
        return URL(string: "https://cdn.discordapp.com/channel-icons/\(id)/\(icon).png?size=64")
    }

    enum CodingKeys: String, CodingKey {
        case id, type, name, icon, lastMessageId, recipientIds, recipients, ownerId, isSpam, isMessageRequest
        case guildId, parentId, position, topic, permissionOverwrites
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(Int.self, forKey: .type)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        lastMessageId = (try? c.decodeIfPresent(LenientID.self, forKey: .lastMessageId))??.value
        recipients = try? c.decodeIfPresent([DiscordUser].self, forKey: .recipients)
        recipientIds = (try? c.decodeIfPresent([String].self, forKey: .recipientIds)) ?? recipients?.map(\.id) ?? []
        ownerId = try? c.decodeIfPresent(String.self, forKey: .ownerId)
        isSpam = try? c.decodeIfPresent(Bool.self, forKey: .isSpam)
        isMessageRequest = try? c.decodeIfPresent(Bool.self, forKey: .isMessageRequest)
        guildId = try? c.decode(String.self, forKey: .guildId)
        parentId = (try? c.decode(LenientID.self, forKey: .parentId))?.value
        position = try? c.decode(Int.self, forKey: .position)
        topic = try? c.decode(String.self, forKey: .topic)
        permissionOverwrites = (try? c.decode(LossyArray<PermissionOverwrite>.self, forKey: .permissionOverwrites))?.items
    }
}

// MARK: - Messages

nonisolated struct Attachment: Codable, Hashable, Sendable, Identifiable {
    var id: Snowflake
    var filename: String
    var size: Int?
    var url: String
    var proxyUrl: String?
    var width: Int?
    var height: Int?
    var contentType: String?
    var durationSecs: Double?
    var waveform: String?
    var flags: Int?

    enum Kind { case image, video, audio, text, other }

    var ext: String { (filename as NSString).pathExtension.lowercased() }
    var isSpoiler: Bool { filename.hasPrefix("SPOILER_") || ((flags ?? 0) & 8) != 0 }

    var kind: Kind {
        let ct = contentType?.lowercased() ?? ""
        if ct.hasPrefix("image/") || ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp"].contains(ext) { return .image }
        if ct.hasPrefix("video/") || ["mp4", "mov", "m4v", "webm", "mkv"].contains(ext) { return .video }
        if ct.hasPrefix("audio/") || ["mp3", "ogg", "opus", "m4a", "wav", "aac", "flac", "caf"].contains(ext) { return .audio }
        if ct.hasPrefix("text/") || ["txt", "md", "json", "log", "swift", "py", "js", "ts", "c", "cpp", "rs", "go"].contains(ext) { return .text }
        return .other
    }

    var playableVideo: Bool { ["mp4", "mov", "m4v"].contains(ext) || contentType == "video/mp4" || contentType == "video/quicktime" }

    var sizeLabel: String {
        guard let size else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    /// Media-proxy URL resized for the watch.
    func previewURL(maxWidth: Int) -> URL? {
        guard var comps = URLComponents(string: proxyUrl ?? url) else { return nil }
        var items = comps.queryItems ?? []
        if let w = width, let h = height, w > maxWidth {
            items.append(URLQueryItem(name: "width", value: String(maxWidth)))
            items.append(URLQueryItem(name: "height", value: String(max(1, h * maxWidth / w))))
        }
        if kind == .video { items.append(URLQueryItem(name: "format", value: "jpeg")) }
        comps.queryItems = items
        return comps.url
    }
}

nonisolated struct EmbedMedia: Codable, Hashable, Sendable {
    var url: String?
    var proxyUrl: String?
    var width: Int?
    var height: Int?
}

nonisolated struct EmbedAuthor: Codable, Hashable, Sendable { var name: String?; var url: String? }
nonisolated struct EmbedProvider: Codable, Hashable, Sendable { var name: String? }
nonisolated struct EmbedFooter: Codable, Hashable, Sendable { var text: String? }
nonisolated struct EmbedField: Codable, Hashable, Sendable { var name: String; var value: String; var inline: Bool? }

nonisolated struct Embed: Codable, Hashable, Sendable {
    var type: String?
    var title: String?
    var description: String?
    var url: String?
    var color: Int?
    var author: EmbedAuthor?
    var provider: EmbedProvider?
    var footer: EmbedFooter?
    var image: EmbedMedia?
    var thumbnail: EmbedMedia?
    var video: EmbedMedia?
    var fields: [EmbedField]?

    var hasContent: Bool {
        title != nil || description != nil || image != nil || thumbnail != nil || video != nil
            || author?.name != nil || fields?.isEmpty == false
    }
}

nonisolated struct PartialEmoji: Codable, Hashable, Sendable {
    var id: Snowflake?
    var name: String?
    var animated: Bool?

    var key: String { id ?? name ?? "?" }
    /// Format expected by the reactions endpoint.
    var apiString: String { id != nil ? "\(name ?? "_"):\(id!)" : (name ?? "") }
    var imageURL: URL? {
        guard let id else { return nil }
        return URL(string: "https://cdn.discordapp.com/emojis/\(id).\(animated == true ? "gif" : "png")?size=48")
    }
}

nonisolated struct Reaction: Codable, Hashable, Sendable {
    var emoji: PartialEmoji
    var count: Int
    var me: Bool
}

nonisolated struct StickerItem: Codable, Hashable, Sendable, Identifiable {
    var id: Snowflake
    var name: String
    var formatType: Int
    var available: Bool?

    var url: URL? {
        switch formatType {
        case 1, 2: URL(string: "https://media.discordapp.net/stickers/\(id).png?size=160")
        case 4: URL(string: "https://media.discordapp.net/stickers/\(id).gif?size=160")
        default: nil
        }
    }

    /// Static thumbnail for pickers; animating a whole grid is too heavy for the watch.
    var thumbURL: URL? {
        switch formatType {
        case 1, 2: URL(string: "https://media.discordapp.net/stickers/\(id).png?size=96&passthrough=false")
        case 4: URL(string: "https://media.discordapp.net/stickers/\(id).gif?size=96&passthrough=false")
        default: nil
        }
    }

    /// Lottie (3) stickers can't be drawn here.
    var isUsable: Bool { formatType != 3 && available != false }
}

nonisolated struct StickerPack: Decodable, Sendable, Identifiable {
    var id: Snowflake
    var name: String
    var stickers: LossyArray<StickerItem>
}

nonisolated struct GifResult: Decodable, Hashable, Sendable, Identifiable {
    var id: String
    /// Provider page URL; Discord turns it into a gifv embed when sent.
    var url: String
    var src: String?
    var preview: String?
    var width: Int?
    var height: Int?

    var previewURL: URL? { URL(string: preview ?? src ?? "") }
}

nonisolated struct CallInfo: Codable, Hashable, Sendable {
    var participants: [Snowflake]?
    var endedTimestamp: String?
}

nonisolated struct MessageReference: Codable, Hashable, Sendable {
    var messageId: Snowflake?
    var channelId: Snowflake?
    var type: Int?
}

nonisolated struct ReferencedMessage: Codable, Hashable, Sendable {
    var id: Snowflake
    var author: DiscordUser?
    var content: String?
    var attachments: [Attachment]?
    var stickerItems: [StickerItem]?
}

nonisolated struct SnapshotMessage: Codable, Hashable, Sendable {
    var content: String?
    var attachments: [Attachment]?
    var embeds: [Embed]?
    var stickerItems: [StickerItem]?
}

nonisolated struct MessageSnapshot: Codable, Hashable, Sendable {
    var message: SnapshotMessage
}

nonisolated enum SendState: Hashable, Sendable { case sent, pending, failed }

nonisolated struct MemberInfo: Codable, Hashable, Sendable {
    var nick: String?
    var roles: [Snowflake]?
}

nonisolated struct Message: Codable, Hashable, Sendable, Identifiable {
    var id: Snowflake
    var channelId: Snowflake
    var guildId: Snowflake?
    var type: Int
    var author: DiscordUser
    var content: String
    var editedTimestamp: String?
    var attachments: [Attachment]
    var embeds: [Embed]
    var reactions: [Reaction]?
    var stickerItems: [StickerItem]?
    var mentions: [DiscordUser]?
    var flags: Int?
    var nonce: LenientID?
    var call: CallInfo?
    var messageReference: MessageReference?
    var referencedMessage: ReferencedMessage?
    var messageSnapshots: [MessageSnapshot]?
    var member: MemberInfo? = nil
    var mentionEveryone: Bool? = nil
    var mentionRoles: [Snowflake]? = nil

    var sendState: SendState = .sent
    var localAttachment: Data?

    enum CodingKeys: String, CodingKey {
        case id, channelId, guildId, type, author, content, editedTimestamp, attachments, embeds, reactions
        case stickerItems, mentions, flags, nonce, call, messageReference, referencedMessage, messageSnapshots
        case member, mentionEveryone, mentionRoles
    }

    var date: Date { SnowflakeUtil.date(id) }
    var isVoiceMessage: Bool { ((flags ?? 0) & (1 << 13)) != 0 }
    var isSystem: Bool { ![0, 19, 20, 23].contains(type) }
}

nonisolated extension Message {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        channelId = try c.decode(String.self, forKey: .channelId)
        guildId = try c.decodeIfPresent(String.self, forKey: .guildId)
        type = try c.decodeIfPresent(Int.self, forKey: .type) ?? 0
        author = try c.decode(DiscordUser.self, forKey: .author)
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        editedTimestamp = try c.decodeIfPresent(String.self, forKey: .editedTimestamp)
        attachments = (try? c.decodeIfPresent([Attachment].self, forKey: .attachments)) ?? []
        embeds = (try? c.decodeIfPresent(LossyArray<Embed>.self, forKey: .embeds))?.items.filter(\.hasContent) ?? []
        reactions = try? c.decodeIfPresent([Reaction].self, forKey: .reactions)
        stickerItems = try? c.decodeIfPresent([StickerItem].self, forKey: .stickerItems)
        mentions = try? c.decodeIfPresent([DiscordUser].self, forKey: .mentions)
        flags = try? c.decodeIfPresent(Int.self, forKey: .flags)
        nonce = try? c.decodeIfPresent(LenientID.self, forKey: .nonce)
        call = try? c.decodeIfPresent(CallInfo.self, forKey: .call)
        messageReference = try? c.decodeIfPresent(MessageReference.self, forKey: .messageReference)
        referencedMessage = try? c.decodeIfPresent(ReferencedMessage.self, forKey: .referencedMessage)
        messageSnapshots = try? c.decodeIfPresent([MessageSnapshot].self, forKey: .messageSnapshots)
        member = try? c.decode(MemberInfo.self, forKey: .member)
        mentionEveryone = try? c.decode(Bool.self, forKey: .mentionEveryone)
        mentionRoles = try? c.decode([String].self, forKey: .mentionRoles)
    }

    static func pending(nonce: Snowflake, channelId: Snowflake, author: DiscordUser, content: String, replyTo: Message?, image: Data?,
                        stickers: [StickerItem]? = nil) -> Message {
        Message(
            id: nonce, channelId: channelId, guildId: nil, type: replyTo == nil ? 0 : 19, author: author,
            content: content, editedTimestamp: nil, attachments: [], embeds: [], reactions: nil, stickerItems: stickers,
            mentions: nil, flags: nil, nonce: LenientID(nonce), call: nil,
            messageReference: replyTo.map { MessageReference(messageId: $0.id, channelId: channelId, type: 0) },
            referencedMessage: replyTo.map { ReferencedMessage(id: $0.id, author: $0.author, content: $0.content, attachments: $0.attachments, stickerItems: $0.stickerItems) },
            messageSnapshots: nil, sendState: .pending, localAttachment: image
        )
    }
}

/// MESSAGE_UPDATE payloads may be partial.
nonisolated struct MessagePatch: Decodable, Sendable {
    var id: Snowflake
    var channelId: Snowflake
    var guildId: Snowflake?
    var content: String?
    var editedTimestamp: String?
    var attachments: [Attachment]?
    var embeds: LossyArray<Embed>?
    var flags: Int?
}

// MARK: - Gateway payloads

nonisolated struct ReadStateEntry: Codable, Hashable, Sendable {
    var id: Snowflake
    var lastMessageId: Snowflake?
    var readStateType: Int?
    var mentionCount: Int?

    enum CodingKeys: String, CodingKey { case id, lastMessageId, readStateType, mentionCount }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        lastMessageId = (try? c.decodeIfPresent(LenientID.self, forKey: .lastMessageId))??.value
        readStateType = try? c.decodeIfPresent(Int.self, forKey: .readStateType)
        mentionCount = try? c.decode(Int.self, forKey: .mentionCount)
    }
}

nonisolated struct Relationship: Decodable, Sendable {
    var id: Snowflake
    var type: Int?
    var nickname: String?
    var since: String?
    var user: DiscordUser?

    var info: RelationshipInfo? { type.map { RelationshipInfo(type: $0, nickname: nickname, since: since) } }
}

nonisolated struct ReadyPayload: Decodable, Sendable {
    var user: DiscordUser
    var sessionId: String
    var resumeGatewayUrl: String?
    var privateChannels: [DiscordChannel]
    var users: [DiscordUser]
    var readStates: [ReadStateEntry]
    var relationships: [Relationship]
    var guilds: [GatewayGuild]
    /// Parallel to `guilds`; holds the current user's member object (DEDUPE_USER_OBJECTS).
    var mergedMembers: [[GuildMember]]
    var guildOrder: [Snowflake]
    var guildSettings: [UserGuildSettings]
    var presences: [PresencePayload]
    var sessions: [SessionInfo]

    enum CodingKeys: String, CodingKey {
        case user, sessionId, resumeGatewayUrl, privateChannels, users, readState, relationships
        case guilds, mergedMembers, userSettings, userGuildSettings, mergedPresences, presences, sessions
    }
    private struct MergedPresences: Decodable {
        var friends: LossyArray<PresencePayload>?
        var guilds: [LossyArray<PresencePayload>]?
    }
    private struct Versioned: Decodable { var entries: LossyArray<ReadStateEntry> }
    private struct VersionedSettings: Decodable { var entries: LossyArray<UserGuildSettings> }
    private struct Folder: Decodable { var guildIds: [Snowflake] }
    private struct Settings: Decodable { var guildFolders: LossyArray<Folder>?; var guildPositions: [Snowflake]? }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try c.decode(DiscordUser.self, forKey: .user)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        resumeGatewayUrl = try? c.decodeIfPresent(String.self, forKey: .resumeGatewayUrl)
        privateChannels = (try? c.decode(LossyArray<DiscordChannel>.self, forKey: .privateChannels))?.items ?? []
        users = (try? c.decode(LossyArray<DiscordUser>.self, forKey: .users))?.items ?? []
        if let v = try? c.decode(Versioned.self, forKey: .readState) { readStates = v.entries.items }
        else { readStates = (try? c.decode(LossyArray<ReadStateEntry>.self, forKey: .readState))?.items ?? [] }
        relationships = (try? c.decode(LossyArray<Relationship>.self, forKey: .relationships))?.items ?? []
        guilds = (try? c.decode(LossyArray<GatewayGuild>.self, forKey: .guilds))?.items ?? []
        mergedMembers = (try? c.decode([LossyArray<GuildMember>].self, forKey: .mergedMembers))?.map(\.items) ?? []
        let settings = try? c.decode(Settings.self, forKey: .userSettings)
        let folderOrder = settings?.guildFolders?.items.flatMap(\.guildIds) ?? []
        guildOrder = folderOrder.isEmpty ? (settings?.guildPositions ?? []) : folderOrder
        if let v = try? c.decode(VersionedSettings.self, forKey: .userGuildSettings) { guildSettings = v.entries.items }
        else { guildSettings = (try? c.decode(LossyArray<UserGuildSettings>.self, forKey: .userGuildSettings))?.items ?? [] }
        let merged = try? c.decode(MergedPresences.self, forKey: .mergedPresences)
        let legacy = (try? c.decode(LossyArray<PresencePayload>.self, forKey: .presences))?.items ?? []
        // Guild presences first so the friend (global) presence wins for the same user.
        presences = (merged?.guilds ?? []).flatMap(\.items) + (merged?.friends?.items ?? []) + legacy
        sessions = (try? c.decode(LossyArray<SessionInfo>.self, forKey: .sessions))?.items ?? []
    }
}

nonisolated struct MessageDeletePayload: Decodable, Sendable { var id: Snowflake; var channelId: Snowflake }
nonisolated struct ReactionPayload: Decodable, Sendable {
    var userId: Snowflake
    var channelId: Snowflake
    var messageId: Snowflake
    var emoji: PartialEmoji
}
nonisolated struct ReactionClearPayload: Decodable, Sendable {
    var channelId: Snowflake
    var messageId: Snowflake
    var emoji: PartialEmoji?
}
nonisolated struct TypingPayload: Decodable, Sendable {
    var channelId: Snowflake
    var userId: Snowflake
    var guildId: Snowflake?
    var member: GuildMember?
}
nonisolated struct RecipientPayload: Decodable, Sendable { var channelId: Snowflake; var user: DiscordUser }
nonisolated struct AckPayload: Decodable, Sendable { var channelId: Snowflake; var messageId: Snowflake?; var mentionCount: Int? }

nonisolated enum GatewayEvent: Sendable {
    case ready(ReadyPayload)
    case resumed
    case messageCreate(Message)
    case messageUpdate(MessagePatch)
    case messageDelete(MessageDeletePayload)
    case reactionAdd(ReactionPayload)
    case reactionRemove(ReactionPayload)
    case reactionClear(ReactionClearPayload)
    case typing(TypingPayload)
    case channelUpsert(DiscordChannel)
    case channelDelete(DiscordChannel)
    case recipientAdd(RecipientPayload)
    case recipientRemove(RecipientPayload)
    case ack(AckPayload)
    case userUpdate(DiscordUser)
    case guildCreate(GatewayGuild)
    case guildUpdate(GatewayGuild)
    case guildDelete(GuildDeletePayload)
    case roleUpsert(RolePayload)
    case roleDelete(RoleDeletePayload)
    case memberUpdate(GuildMemberUpdatePayload)
    case channelUnreads(ChannelUnreadPayload)
    case guildSettings(UserGuildSettings)
    case guildStickers(GuildStickersPayload)
    case presenceUpdate(PresencePayload)
    case sessionsReplace([SessionInfo])
    case relationshipUpsert(Relationship)
    case relationshipRemove(Snowflake)
    case membersChunk(GuildMembersChunk)
}

/// Cached on disk so the list shows instantly on launch.
nonisolated struct MessagePreview: Codable, Hashable, Sendable {
    var authorId: Snowflake
    var text: String
    /// Nil in snapshots from older builds.
    var messageId: Snowflake?
}

nonisolated struct StoreSnapshot: Codable, Sendable {
    var me: DiscordUser?
    var users: [Snowflake: DiscordUser]
    var channels: [Snowflake: DiscordChannel]
    var readStates: [Snowflake: Snowflake]
    var previews: [Snowflake: MessagePreview]
    var nicknames: [Snowflake: String]
    var guilds: [Snowflake: DiscordGuild]?
    var guildOrder: [Snowflake]?
    var guildChannels: [Snowflake: DiscordChannel]?
    var mentionCounts: [Snowflake: Int]?
    var discordMuted: Set<Snowflake>?
    var relationships: [Snowflake: RelationshipInfo]?
}
