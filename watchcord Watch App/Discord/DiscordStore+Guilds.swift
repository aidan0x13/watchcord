import Foundation

extension DiscordStore {
    func channel(_ id: Snowflake) -> DiscordChannel? {
        channels[id] ?? guildChannels[id]
    }

    // MARK: - Ingest

    /// Returns nil for unavailable guilds; channels are nil when the payload omitted them.
    private func buildGuild(_ g: GatewayGuild, members: [GuildMember]) -> (DiscordGuild, [DiscordChannel]?)? {
        guard !g.unavailable else { return nil }
        let old = guilds[g.id]
        let mine = members.first { $0.userId != nil && $0.userId == me?.id }
        let guild = DiscordGuild(
            id: g.id,
            name: g.name ?? old?.name ?? "Server",
            icon: g.icon ?? old?.icon,
            ownerId: g.ownerId ?? old?.ownerId,
            roles: g.roles ?? old?.roles ?? [],
            myRoles: mine?.roles ?? old?.myRoles ?? [],
            myNick: mine?.nick ?? old?.myNick,
            stickers: g.stickers ?? old?.stickers
        )
        let chans = g.channels?.compactMap { c -> DiscordChannel? in
            var c = c
            c.guildId = g.id
            return c.isGuildText || c.isCategory ? c : nil
        }
        return (guild, chans)
    }

    func applyReadyGuilds(_ r: ReadyPayload) {
        var nextGuilds: [Snowflake: DiscordGuild] = [:]
        var nextChannels: [Snowflake: DiscordChannel] = [:]
        var keepCached: Set<Snowflake> = []
        for (i, g) in r.guilds.enumerated() {
            let members = i < r.mergedMembers.count ? r.mergedMembers[i] : g.members
            let built = buildGuild(g, members: members)
            if let guild = built?.0 ?? guilds[g.id] { nextGuilds[g.id] = guild }
            if let chans = built?.1 { chans.forEach { nextChannels[$0.id] = $0 } } else { keepCached.insert(g.id) }
        }
        if !keepCached.isEmpty {
            for (id, c) in guildChannels where keepCached.contains(c.guildId ?? "") { nextChannels[id] = c }
        }
        guilds = nextGuilds
        guildChannels = nextChannels

        let known = Set(r.guildOrder)
        // Discord lists guilds missing from folder settings (newly joined) first.
        guildOrder = r.guilds.map(\.id).filter { !known.contains($0) } + r.guildOrder.filter { nextGuilds[$0] != nil }

        var mutes: [Snowflake: Set<Snowflake>] = [:]
        for s in r.guildSettings { mutes[s.guildId ?? "@me"] = s.mutedIds }
        settingsMutes = mutes
        discordMuted = mutes.values.reduce(into: []) { $0.formUnion($1) }
    }

    func applyGuild(_ g: GatewayGuild, members: [GuildMember]) {
        guard let (guild, chans) = buildGuild(g, members: members) else { return }
        guilds[g.id] = guild
        guard let chans else { return }
        var next = guildChannels.filter { $0.value.guildId != g.id }
        chans.forEach { next[$0.id] = $0 }
        guildChannels = next
    }

    func removeGuild(_ id: Snowflake) {
        guilds[id] = nil
        guildOrder.removeAll { $0 == id }
        guildChannels = guildChannels.filter { $0.value.guildId != id }
    }

    func upsertGuildChannel(_ ch: DiscordChannel) {
        guard ch.isGuildText || ch.isCategory else {
            if guildChannels[ch.id] != nil { guildChannels[ch.id] = nil }
            return
        }
        var ch = ch
        if ch.lastMessageId == nil { ch.lastMessageId = guildChannels[ch.id]?.lastMessageId }
        guildChannels[ch.id] = ch
    }

    func mentionsMe(_ msg: Message, guildId: Snowflake) -> Bool {
        guard let me else { return false }
        if msg.mentions?.contains(where: { $0.id == me.id }) == true || msg.mentionEveryone == true { return true }
        guard let roles = msg.mentionRoles, !roles.isEmpty, let mine = guilds[guildId]?.myRoles else { return false }
        return !Set(roles).isDisjoint(with: mine)
    }

    // MARK: - Derived

    var sortedGuilds: [DiscordGuild] {
        var seen = Set<Snowflake>()
        var out = guildOrder.compactMap { id -> DiscordGuild? in
            guard seen.insert(id).inserted else { return nil }
            return guilds[id]
        }
        out += guilds.values.filter { !seen.contains($0.id) }.sorted { $0.name < $1.name }
        return out
    }

    func permissions(_ ch: DiscordChannel) -> UInt64 {
        guard let gid = ch.guildId, let guild = guilds[gid] else { return Permission.all }
        return Permission.channel(ch, in: guild, userId: me?.id, base: Permission.base(guild, userId: me?.id))
    }

    func canSend(in channelId: Snowflake) -> Bool {
        guard let ch = guildChannels[channelId] else { return true }
        return permissions(ch) & Permission.sendMessages != 0
    }

    func isMuted(_ ch: DiscordChannel) -> Bool {
        [ch.id, ch.parentId].contains { id in id.map { mutedChannels.contains($0) || discordMuted.contains($0) } ?? false }
    }

    func isGuildMuted(_ id: Snowflake) -> Bool {
        mutedChannels.contains(id) || discordMuted.contains(id)
    }

    /// Visible text channels grouped under their categories, in Discord's order.
    func channelSections(_ guildId: Snowflake) -> [ChannelSection] {
        guard let guild = guilds[guildId] else { return [] }
        let base = Permission.base(guild, userId: me?.id)
        let all = guildChannels.values.filter { $0.guildId == guildId }
        let categories = Dictionary(all.filter(\.isCategory).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let visible = all.filter {
            $0.isGuildText && Permission.channel($0, in: guild, userId: me?.id, base: base) & Permission.viewChannel != 0
        }
        let grouped = Dictionary(grouping: visible) { ch in ch.parentId.flatMap { categories[$0] != nil ? $0 : nil } ?? "" }
        var out: [ChannelSection] = []
        if let root = grouped[""] { out.append(ChannelSection(category: nil, channels: root.sorted(by: Self.byPosition))) }
        for cat in categories.values.sorted(by: Self.byPosition) {
            if let kids = grouped[cat.id] { out.append(ChannelSection(category: cat, channels: kids.sorted(by: Self.byPosition))) }
        }
        return out
    }

    nonisolated private static func byPosition(_ a: DiscordChannel, _ b: DiscordChannel) -> Bool {
        let pa = a.position ?? 0, pb = b.position ?? 0
        return pa != pb ? pa < pb : SnowflakeUtil.less(a.id, b.id)
    }

    /// Unread and mention state per guild, computed in one pass over all guild channels.
    var guildBadges: [Snowflake: GuildBadge] {
        var bases: [Snowflake: UInt64] = [:]
        var out: [Snowflake: GuildBadge] = [:]
        for ch in guildChannels.values where ch.isGuildText {
            guard let gid = ch.guildId, let guild = guilds[gid] else { continue }
            let mentions = mentionCounts[ch.id] ?? 0
            let unread = isUnread(ch) && !isMuted(ch)
            guard mentions > 0 || unread else { continue }
            let base: UInt64
            if let b = bases[gid] { base = b } else { base = Permission.base(guild, userId: me?.id); bases[gid] = base }
            guard Permission.channel(ch, in: guild, userId: me?.id, base: base) & Permission.viewChannel != 0 else { continue }
            out[gid, default: GuildBadge()].mentions += mentions
            if unread { out[gid, default: GuildBadge()].unread = true }
        }
        return out
    }

    func authorName(_ msg: Message) -> String {
        if let nick = msg.member?.nick, !nick.isEmpty { return nick }
        return name(for: msg.author)
    }

    /// Color of the author's highest colored role, as 0xRRGGBB.
    func authorColor(_ msg: Message) -> Int? {
        guard let roleIds = msg.member?.roles, !roleIds.isEmpty,
              let gid = msg.guildId ?? guildChannels[msg.channelId]?.guildId, let guild = guilds[gid] else { return nil }
        let ids = Set(roleIds)
        return guild.roles.filter { ids.contains($0.id) && $0.color != 0 }.max { $0.position < $1.position }?.color
    }

    // MARK: - Stickers

    func loadStickerPacks() async {
        guard stickerPacks == nil, let api else { return }
        stickerPacks = try? await api.stickerPacks()
    }

    private static let gifPreviewsKey = "gifPreviewCache"

    func loadFavoriteGifs() async throws {
        guard let api else { throw APIError.unauthorized }
        let cache = UserDefaults.standard.dictionary(forKey: Self.gifPreviewsKey) as? [String: String] ?? [:]
        favoriteGifs = try await api.favoriteGifs().map { gif in
            var gif = gif
            if gif.previewURL == nil { gif.preview = cache[gif.url] }
            return gif
        }
    }

    /// Looks up a thumbnail for a favorite that has none.
    func resolveGifPreview(_ gif: GifResult) async {
        guard gif.previewURL == nil, let preview = await gifPreview(forPage: gif.url) else { return }
        if let i = favoriteGifs?.firstIndex(where: { $0.url == gif.url }) { favoriteGifs?[i].preview = preview }
    }

    /// Animated preview for a Klipy page URL via Discord's GIF search, cached across launches.
    func gifPreview(forPage page: String) async -> String? {
        var cache = UserDefaults.standard.dictionary(forKey: Self.gifPreviewsKey) as? [String: String] ?? [:]
        if let hit = cache[page] { return hit }
        guard let api, !resolvingGifPreviews.contains(page) else { return nil }
        resolvingGifPreviews.insert(page)
        guard let preview = try? await api.klipyPreview(pageURL: page) else {
            // Scrolled away mid-lookup; let it retry next time.
            if Task.isCancelled { resolvingGifPreviews.remove(page) }
            return nil
        }
        cache = UserDefaults.standard.dictionary(forKey: Self.gifPreviewsKey) as? [String: String] ?? [:]
        cache[page] = preview
        UserDefaults.standard.set(cache, forKey: Self.gifPreviewsKey)
        return preview
    }

    /// Stickers usable in a channel: this server's first, other servers' only with Nitro, then Discord's packs.
    func stickerSections(for channelId: Snowflake) -> [StickerSection] {
        let here = guildChannels[channelId]?.guildId
        var out: [StickerSection] = []
        func add(_ id: String, _ title: String, _ list: [StickerItem]?) {
            let usable = (list ?? []).filter(\.isUsable)
            if !usable.isEmpty { out.append(StickerSection(id: id, title: title, stickers: usable)) }
        }
        if let here, let g = guilds[here] { add(g.id, g.name, g.stickers) }
        if me?.hasNitro == true {
            for g in sortedGuilds where g.id != here { add(g.id, g.name, g.stickers) }
        }
        for pack in stickerPacks ?? [] { add(pack.id, pack.name, pack.stickers.items) }
        return out
    }

    func roleName(_ id: Snowflake) -> String? {
        for g in guilds.values { if let r = g.roles.first(where: { $0.id == id }) { return r.name } }
        return nil
    }
}
