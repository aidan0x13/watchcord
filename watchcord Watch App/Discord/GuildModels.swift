import Foundation

nonisolated struct DiscordRole: Codable, Hashable, Sendable, Identifiable {
    var id: Snowflake
    var name: String
    var color: Int
    var position: Int
    var permissions: String

    enum CodingKeys: String, CodingKey { case id, name, color, position, permissions }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        color = (try? c.decode(Int.self, forKey: .color)) ?? 0
        position = (try? c.decode(Int.self, forKey: .position)) ?? 0
        permissions = (try? c.decode(String.self, forKey: .permissions)) ?? "0"
    }
}

nonisolated struct PermissionOverwrite: Codable, Hashable, Sendable {
    var id: Snowflake
    /// 0 = role, 1 = member.
    var type: Int
    var allow: String
    var deny: String

    enum CodingKeys: String, CodingKey { case id, type, allow, deny }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        if let t = try? c.decode(Int.self, forKey: .type) { type = t }
        else { type = (try? c.decode(String.self, forKey: .type)) == "member" ? 1 : 0 }
        allow = (try? c.decode(String.self, forKey: .allow)) ?? "0"
        deny = (try? c.decode(String.self, forKey: .deny)) ?? "0"
    }
}

/// Persisted guild summary, including the current user's membership.
nonisolated struct DiscordGuild: Codable, Hashable, Sendable, Identifiable {
    var id: Snowflake
    var name: String
    var icon: String?
    var ownerId: Snowflake?
    var roles: [DiscordRole]
    var myRoles: [Snowflake]
    var myNick: String?
    var stickers: [StickerItem]?

    var iconURL: URL? {
        guard let icon else { return nil }
        return URL(string: "https://cdn.discordapp.com/icons/\(id)/\(icon).png?size=64")
    }

    var acronym: String {
        String(name.split(separator: " ").prefix(3).compactMap(\.first))
    }
}

nonisolated struct GuildMember: Decodable, Sendable {
    var user: DiscordUser?
    var userId: Snowflake?
    var roles: [Snowflake]
    var nick: String?

    enum CodingKeys: String, CodingKey { case user, userId, roles, nick }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try? c.decode(DiscordUser.self, forKey: .user)
        userId = user?.id ?? (try? c.decode(String.self, forKey: .userId))
        roles = (try? c.decode([String].self, forKey: .roles)) ?? []
        nick = try? c.decode(String.self, forKey: .nick)
    }
}

/// Guild as sent over the gateway; `properties` is only nested with CLIENT_STATE_V2.
nonisolated struct GatewayGuild: Decodable, Sendable {
    var id: Snowflake
    var unavailable: Bool
    var name: String?
    var icon: String?
    var ownerId: Snowflake?
    var roles: [DiscordRole]?
    var channels: [DiscordChannel]?
    var members: [GuildMember]
    var stickers: [StickerItem]?

    enum CodingKeys: String, CodingKey { case id, unavailable, name, icon, ownerId, roles, channels, members, properties, stickers }
    private struct Properties: Decodable { var name: String?; var icon: String?; var ownerId: Snowflake? }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        unavailable = (try? c.decode(Bool.self, forKey: .unavailable)) ?? false
        let props = try? c.decode(Properties.self, forKey: .properties)
        name = props?.name ?? (try? c.decode(String.self, forKey: .name))
        icon = props?.icon ?? (try? c.decode(String.self, forKey: .icon))
        ownerId = props?.ownerId ?? (try? c.decode(String.self, forKey: .ownerId))
        roles = (try? c.decode(LossyArray<DiscordRole>.self, forKey: .roles))?.items
        channels = (try? c.decode(LossyArray<DiscordChannel>.self, forKey: .channels))?.items
        members = (try? c.decode(LossyArray<GuildMember>.self, forKey: .members))?.items ?? []
        stickers = (try? c.decode(LossyArray<StickerItem>.self, forKey: .stickers))?.items
    }
}

nonisolated struct GuildStickersPayload: Decodable, Sendable {
    var guildId: Snowflake
    var stickers: LossyArray<StickerItem>
}

struct StickerSection: Identifiable {
    let id: String
    let title: String
    let stickers: [StickerItem]
}

nonisolated struct MuteConfig: Decodable, Sendable { var endTime: String? }

nonisolated struct ChannelOverride: Decodable, Sendable {
    var channelId: Snowflake
    var muted: Bool?
    var muteConfig: MuteConfig?
}

/// Per-guild notification settings; `guildId` is nil for the DM pseudo-guild.
nonisolated struct UserGuildSettings: Decodable, Sendable {
    var guildId: Snowflake?
    var muted: Bool?
    var muteConfig: MuteConfig?
    var channelOverrides: LossyArray<ChannelOverride>?

    static func isActive(_ muted: Bool?, _ config: MuteConfig?) -> Bool {
        guard muted == true else { return false }
        guard let end = config?.endTime else { return true }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = f.date(from: end) ?? ISO8601DateFormatter().date(from: end)
        return date.map { $0 > .now } ?? true
    }

    /// Guild and channel ids muted by these settings.
    var mutedIds: Set<Snowflake> {
        var out = Set<Snowflake>()
        if let guildId, Self.isActive(muted, muteConfig) { out.insert(guildId) }
        for o in channelOverrides?.items ?? [] where Self.isActive(o.muted, o.muteConfig) { out.insert(o.channelId) }
        return out
    }
}

nonisolated struct GuildDeletePayload: Decodable, Sendable { var id: Snowflake; var unavailable: Bool? }
nonisolated struct RolePayload: Decodable, Sendable { var guildId: Snowflake; var role: DiscordRole }
nonisolated struct RoleDeletePayload: Decodable, Sendable { var guildId: Snowflake; var roleId: Snowflake }
nonisolated struct GuildMemberUpdatePayload: Decodable, Sendable {
    var guildId: Snowflake
    var user: DiscordUser
    var roles: [Snowflake]
    var nick: String?
}
nonisolated struct ChannelUnread: Decodable, Sendable {
    var id: Snowflake
    var lastMessageId: Snowflake?

    enum CodingKeys: String, CodingKey { case id, lastMessageId }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        lastMessageId = (try? c.decode(LenientID.self, forKey: .lastMessageId))?.value
    }
}
nonisolated struct ChannelUnreadPayload: Decodable, Sendable {
    var guildId: Snowflake
    var channelUnreadUpdates: LossyArray<ChannelUnread>
}

nonisolated enum Permission {
    static let administrator: UInt64 = 1 << 3
    static let viewChannel: UInt64 = 1 << 10
    static let sendMessages: UInt64 = 1 << 11
    static let readHistory: UInt64 = 1 << 16
    static let all: UInt64 = .max

    static func base(_ guild: DiscordGuild, userId: Snowflake?) -> UInt64 {
        // Missing role data (e.g. stale cache) shouldn't hide everything.
        if guild.roles.isEmpty || (userId != nil && guild.ownerId == userId) { return all }
        let mine = Set(guild.myRoles)
        var perms: UInt64 = 0
        for r in guild.roles where r.id == guild.id || mine.contains(r.id) { perms |= UInt64(r.permissions) ?? 0 }
        return perms & administrator != 0 ? all : perms
    }

    static func channel(_ ch: DiscordChannel, in guild: DiscordGuild, userId: Snowflake?, base: UInt64) -> UInt64 {
        guard base != all else { return all }
        var perms = base
        let overwrites = ch.permissionOverwrites ?? []
        func apply(_ o: PermissionOverwrite) { perms &= ~(UInt64(o.deny) ?? 0); perms |= UInt64(o.allow) ?? 0 }
        if let everyone = overwrites.first(where: { $0.id == guild.id }) { apply(everyone) }
        let mine = Set(guild.myRoles)
        var allow: UInt64 = 0, deny: UInt64 = 0
        for o in overwrites where o.type == 0 && mine.contains(o.id) {
            allow |= UInt64(o.allow) ?? 0
            deny |= UInt64(o.deny) ?? 0
        }
        perms &= ~deny
        perms |= allow
        if let userId, let member = overwrites.first(where: { $0.type == 1 && $0.id == userId }) { apply(member) }
        return perms
    }
}

/// Value-based routes; mixing these with view-destination links reorders the stack.
enum AppRoute: Hashable {
    case guild(Snowflake)
    case profile(ProfileRoute)
    case groupInfo(Snowflake)
}

struct ProfileRoute: Hashable {
    var userId: Snowflake
    /// Shows that server's nickname, roles and join date.
    var guildId: Snowflake? = nil
    /// The chat it was opened from, so "Message" doesn't push a second copy of it.
    var sourceChannel: Snowflake? = nil
}

struct ChannelSection: Identifiable {
    let category: DiscordChannel?
    let channels: [DiscordChannel]
    var id: Snowflake { category?.id ?? "root" }
}

struct GuildBadge {
    var unread = false
    var mentions = 0
}
