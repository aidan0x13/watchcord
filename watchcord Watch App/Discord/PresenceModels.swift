import Foundation

/// Decodes a number that may arrive as an int, double, or numeric string.
nonisolated struct LenientInt: Codable, Hashable, Sendable {
    var value: Int64?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int64.self) { value = i }
        else if let d = try? c.decode(Double.self) { value = Int64(d) }
        else if let s = try? c.decode(String.self) { value = Int64(s) }
        else { value = nil }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

/// Per-platform status; a missing platform has no active session.
nonisolated struct ClientStatus: Codable, Hashable, Sendable {
    var desktop: String?
    var mobile: String?
    var web: String?
    var embedded: String?
    var vr: String?

    static let platforms = ["desktop", "mobile", "web", "embedded", "vr"]

    func status(for platform: String) -> String? {
        switch platform {
        case "desktop": desktop
        case "mobile": mobile
        case "web": web
        case "embedded": embedded
        case "vr": vr
        default: nil
        }
    }

    var isEmpty: Bool { Self.platforms.allSatisfy { status(for: $0) == nil } }
}

nonisolated struct ActivityEmoji: Codable, Hashable, Sendable {
    var name: String?
    var id: Snowflake?
    var animated: Bool?

    var imageURL: URL? {
        guard let id else { return nil }
        return URL(string: "https://cdn.discordapp.com/emojis/\(id).\(animated == true ? "gif" : "png")?size=48")
    }
}

nonisolated struct ActivityTimestamps: Codable, Hashable, Sendable {
    var start: LenientInt?
    var end: LenientInt?

    var startDate: Date? { start?.value.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
    var endDate: Date? { end?.value.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
}

nonisolated struct ActivityAssets: Codable, Hashable, Sendable {
    var largeImage: String?
    var largeText: String?
    var smallImage: String?
    var smallText: String?
}

nonisolated struct Activity: Codable, Hashable, Sendable {
    var id: String?
    var name: String
    var type: Int
    var url: String?
    var state: String?
    var details: String?
    var applicationId: Snowflake?
    var emoji: ActivityEmoji?
    var timestamps: ActivityTimestamps?
    var assets: ActivityAssets?
    var platform: String?

    enum CodingKeys: String, CodingKey {
        case id, name, type, url, state, details, applicationId, emoji, timestamps, assets, platform
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try? c.decodeIfPresent(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        type = (try? c.decodeIfPresent(Int.self, forKey: .type)) ?? 0
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        state = try? c.decodeIfPresent(String.self, forKey: .state)
        details = try? c.decodeIfPresent(String.self, forKey: .details)
        applicationId = (try? c.decodeIfPresent(LenientID.self, forKey: .applicationId))??.value
        emoji = try? c.decodeIfPresent(ActivityEmoji.self, forKey: .emoji)
        timestamps = try? c.decodeIfPresent(ActivityTimestamps.self, forKey: .timestamps)
        assets = try? c.decodeIfPresent(ActivityAssets.self, forKey: .assets)
        platform = try? c.decodeIfPresent(String.self, forKey: .platform)
    }

    var isCustomStatus: Bool { type == 4 }

    /// The line Discord shows in member lists, e.g. "Playing Minecraft".
    var headline: String {
        switch type {
        case 0: "Playing \(name)"
        case 1: "Streaming \(details ?? name)"
        case 2: "Listening to \(name)"
        case 3: "Watching \(name)"
        case 4: state ?? ""
        case 5: "Competing in \(name)"
        default: name
        }
    }

    func imageURL(_ key: String?) -> URL? {
        guard let key, !key.isEmpty else { return nil }
        if key.hasPrefix("mp:") { return URL(string: "https://media.discordapp.net/\(key.dropFirst(3))") }
        if key.hasPrefix("spotify:") { return URL(string: "https://i.scdn.co/image/\(key.dropFirst(8))") }
        if key.hasPrefix("youtube:") { return URL(string: "https://i.ytimg.com/vi/\(key.dropFirst(8))/hqdefault.jpg") }
        if key.contains(":") { return nil }
        guard let applicationId else { return nil }
        return URL(string: "https://cdn.discordapp.com/app-assets/\(applicationId)/\(key).png?size=160")
    }
}

nonisolated struct Presence: Codable, Hashable, Sendable {
    var status: String
    var clientStatus: ClientStatus
    var activities: [Activity]

    var customStatus: Activity? { activities.first(where: \.isCustomStatus) }
    var mainActivity: Activity? { activities.first { !$0.isCustomStatus } }
}

/// PRESENCE_UPDATE and merged presences. The user object can be very partial.
nonisolated struct PresencePayload: Decodable, Sendable {
    struct PartialUser: Decodable, Sendable {
        var id: Snowflake
        var username: String?
        var globalName: String?
        var avatar: String?
    }

    var userId: Snowflake
    var user: PartialUser?
    var guildId: Snowflake?
    var presence: Presence

    enum CodingKeys: String, CodingKey { case user, userId, guildId, status, clientStatus, activities }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try? c.decodeIfPresent(PartialUser.self, forKey: .user)
        guard let id = user?.id ?? (try? c.decodeIfPresent(LenientID.self, forKey: .userId))??.value else {
            throw DecodingError.keyNotFound(CodingKeys.userId, .init(codingPath: c.codingPath, debugDescription: "no user id"))
        }
        userId = id
        guildId = try? c.decodeIfPresent(String.self, forKey: .guildId)
        presence = Presence(
            status: (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "offline",
            clientStatus: (try? c.decodeIfPresent(ClientStatus.self, forKey: .clientStatus)) ?? ClientStatus(),
            activities: (try? c.decodeIfPresent(LossyArray<Activity>.self, forKey: .activities))?.items ?? []
        )
    }
}

/// One of the current user's own gateway sessions.
nonisolated struct SessionInfo: Decodable, Hashable, Sendable, Identifiable {
    struct ClientInfo: Decodable, Hashable, Sendable {
        var client: String?
        var os: String?
    }

    var sessionId: String
    var clientInfo: ClientInfo
    var status: String
    var activities: [Activity]
    var active: Bool?

    var id: String { sessionId }

    enum CodingKeys: String, CodingKey { case sessionId, clientInfo, status, activities, active }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        clientInfo = (try? c.decodeIfPresent(ClientInfo.self, forKey: .clientInfo)) ?? ClientInfo()
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "unknown"
        activities = (try? c.decodeIfPresent(LossyArray<Activity>.self, forKey: .activities))?.items ?? []
        active = try? c.decodeIfPresent(Bool.self, forKey: .active)
    }
}

nonisolated struct RelationshipInfo: Codable, Hashable, Sendable {
    /// 1 friend, 2 blocked, 3 incoming request, 4 outgoing request, 5 implicit.
    var type: Int
    var nickname: String?
    var since: String?
}

nonisolated struct GuildMembersChunk: Decodable, Sendable {
    var guildId: Snowflake
    var presences: [PresencePayload]

    enum CodingKeys: String, CodingKey { case guildId, presences }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guildId = try c.decode(String.self, forKey: .guildId)
        presences = (try? c.decodeIfPresent(LossyArray<PresencePayload>.self, forKey: .presences))?.items ?? []
    }
}

// MARK: - Profiles

nonisolated struct UserProfile: Decodable, Sendable {
    struct ProfileUser: Decodable, Sendable {
        var id: Snowflake
        var username: String
        var globalName: String?
        var avatar: String?
        var discriminator: String?
        var bot: Bool?
        var bio: String?
        var banner: String?
        var accentColor: Int?

        var asUser: DiscordUser {
            DiscordUser(id: id, username: username, globalName: globalName, avatar: avatar, discriminator: discriminator, bot: bot)
        }
    }

    struct Metadata: Decodable, Sendable {
        var pronouns: String?
        var bio: String?
        var banner: String?
        var accentColor: Int?
        var themeColors: [Int]?
    }

    struct Badge: Decodable, Hashable, Sendable, Identifiable {
        var id: String
        var description: String
        var icon: String
        var iconURL: URL? { URL(string: "https://cdn.discordapp.com/badge-icons/\(icon).png") }
    }

    struct MutualGuild: Decodable, Hashable, Sendable { var id: Snowflake; var nick: String? }

    struct Connection: Decodable, Hashable, Sendable {
        var type: String
        var name: String
        var verified: Bool?
    }

    struct Member: Decodable, Sendable {
        var nick: String?
        var roles: [Snowflake]?
        var joinedAt: String?
        var premiumSince: String?
    }

    var user: ProfileUser
    var profile: Metadata?
    var guildProfile: Metadata?
    var badges: [Badge]
    var member: Member?
    var mutualGuilds: [MutualGuild]
    var mutualFriends: [DiscordUser]
    var mutualFriendsCount: Int?
    var connections: [Connection]
    var premiumSince: String?
    var premiumGuildSince: String?
    var legacyUsername: String?

    enum CodingKeys: String, CodingKey {
        case user, userProfile, guildMemberProfile, badges, guildBadges, guildMember, mutualGuilds, mutualFriends
        case mutualFriendsCount, connectedAccounts, premiumSince, premiumGuildSince, legacyUsername
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try c.decode(ProfileUser.self, forKey: .user)
        profile = try? c.decodeIfPresent(Metadata.self, forKey: .userProfile)
        guildProfile = try? c.decodeIfPresent(Metadata.self, forKey: .guildMemberProfile)
        let global = (try? c.decodeIfPresent(LossyArray<Badge>.self, forKey: .badges))?.items ?? []
        let guild = (try? c.decodeIfPresent(LossyArray<Badge>.self, forKey: .guildBadges))?.items ?? []
        badges = guild + global
        member = try? c.decodeIfPresent(Member.self, forKey: .guildMember)
        mutualGuilds = (try? c.decodeIfPresent(LossyArray<MutualGuild>.self, forKey: .mutualGuilds))?.items ?? []
        mutualFriends = (try? c.decodeIfPresent(LossyArray<DiscordUser>.self, forKey: .mutualFriends))?.items ?? []
        mutualFriendsCount = try? c.decodeIfPresent(Int.self, forKey: .mutualFriendsCount)
        connections = (try? c.decodeIfPresent(LossyArray<Connection>.self, forKey: .connectedAccounts))?.items ?? []
        premiumSince = try? c.decodeIfPresent(String.self, forKey: .premiumSince)
        premiumGuildSince = try? c.decodeIfPresent(String.self, forKey: .premiumGuildSince)
        legacyUsername = try? c.decodeIfPresent(String.self, forKey: .legacyUsername)
    }

    var pronouns: String? { [guildProfile?.pronouns, profile?.pronouns].compactMap { $0 }.first { !$0.isEmpty } }
    var bio: String? { [guildProfile?.bio, profile?.bio, user.bio].compactMap { $0 }.first { !$0.isEmpty } }
    var themeColors: [Int]? { profile?.themeColors.flatMap { $0.count == 2 ? $0 : nil } }
    var accentColor: Int? { profile?.accentColor ?? user.accentColor }

    var bannerURL: URL? {
        guard let hash = profile?.banner ?? user.banner else { return nil }
        let ext = hash.hasPrefix("a_") ? "gif" : "png"
        return URL(string: "https://cdn.discordapp.com/banners/\(user.id)/\(hash).\(ext)?size=480")
    }
}

nonisolated enum DiscordDate {
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
