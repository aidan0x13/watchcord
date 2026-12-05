import Foundation

extension DiscordStore {
    func isFriend(_ userId: Snowflake) -> Bool { relationships[userId]?.type == 1 }

    /// Your own presence comes from your sessions; everyone else's from presence events.
    func presence(_ userId: Snowflake) -> Presence? {
        guard userId == me?.id else { return presences[userId] }
        guard !sessions.isEmpty else { return nil }
        let overall = sessions.first { $0.sessionId == "all" } ?? sessions[0]
        var client = ClientStatus()
        for s in sessions where s.sessionId != "all" {
            let status = s.status
            switch s.clientInfo.client {
            case "desktop": client.desktop = client.desktop ?? status
            case "mobile": client.mobile = client.mobile ?? status
            case "vr": client.vr = client.vr ?? status
            default: client.web = client.web ?? status
            }
        }
        return Presence(status: overall.status, clientStatus: client, activities: overall.activities)
    }

    /// `offline` is only certain for friends and yourself; others are unknown until a presence arrives.
    func status(_ userId: Snowflake) -> String {
        if let p = presence(userId) { return p.status == "invisible" ? "offline" : p.status }
        return userId == me?.id || isFriend(userId) ? "offline" : "unknown"
    }

    var friends: [DiscordUser] { people(withRelationship: 1) }
    var incomingRequests: [DiscordUser] { people(withRelationship: 3) }
    var outgoingRequests: [DiscordUser] { people(withRelationship: 4) }

    private func people(withRelationship type: Int) -> [DiscordUser] {
        relationships.compactMap { id, rel in rel.type == type ? users[id] : nil }
            .sorted { name(for: $0).localizedCaseInsensitiveCompare(name(for: $1)) == .orderedAscending }
    }

    /// The other person in a 1:1 DM.
    func dmRecipient(_ channel: DiscordChannel) -> Snowflake? {
        guard channel.type == ChannelType.dm.rawValue else { return nil }
        return channel.recipientIds.first { $0 != me?.id }
    }

    func existingDM(with userId: Snowflake) -> DiscordChannel? {
        channels.values.first { $0.type == ChannelType.dm.rawValue && $0.recipientIds == [userId] }
    }

    /// Finds or creates the DM channel with a user.
    func openDM(with userId: Snowflake) async throws -> Snowflake {
        if let ch = existingDM(with: userId) { return ch.id }
        guard let api else { throw APIError.unauthorized }
        var ch = try await api.openDM(userId)
        ch.recipients?.forEach { users[$0.id] = $0 }
        ch.recipients = nil
        if channels[ch.id] == nil { channels[ch.id] = ch }
        return ch.id
    }

    func profile(_ userId: Snowflake, guildId: Snowflake?, refresh: Bool = false) async throws -> UserProfile {
        let key = "\(userId)|\(guildId ?? "")"
        if !refresh, let hit = profileCache[key] { return hit }
        guard let api else { throw APIError.unauthorized }
        let p = try await api.profile(userId, guildId: guildId)
        profileCache[key] = p
        // Profiles carry the freshest name and avatar.
        var user = users[userId] ?? p.user.asUser
        user.username = p.user.username
        user.globalName = p.user.globalName
        user.avatar = p.user.avatar
        if users[userId] != user { users[userId] = user }
        return p
    }

    func acceptFriend(_ userId: Snowflake) async throws {
        guard let api else { throw APIError.unauthorized }
        try await api.addFriend(userId)
    }

    func removeRelationship(_ userId: Snowflake) async throws {
        guard let api else { throw APIError.unauthorized }
        try await api.removeRelationship(userId)
    }
}
