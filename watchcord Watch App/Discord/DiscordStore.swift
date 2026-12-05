import Foundation
import Network
import Observation
import UserNotifications
import WatchKit
import os

nonisolated private let log = Logger(subsystem: "com.aide.watchcord", category: "store")

enum ConnectionStatus: Equatable {
    case offline, connecting, live, polling
    var label: String {
        switch self {
        case .offline: "Offline"
        case .connecting: "Connecting"
        case .live: "Live"
        case .polling: "Polling"
        }
    }
}

@Observable
final class DiscordStore {
    // Auth
    private(set) var token: String?
    private(set) var authFailed = false
    var me: DiscordUser?

    // Data
    var users: [Snowflake: DiscordUser] = [:]
    var channels: [Snowflake: DiscordChannel] = [:]
    var messages: [Snowflake: [Message]] = [:]
    var hasMore: [Snowflake: Bool] = [:]
    var loading: Set<Snowflake> = []
    var readStates: [Snowflake: Snowflake] = [:]
    var previews: [Snowflake: MessagePreview] = [:]
    var nicknames: [Snowflake: String] = [:]
    var typing: [Snowflake: [Snowflake: Date]] = [:]

    // Servers. Guild channels live apart from DMs so busy servers don't invalidate the DM list.
    var guilds: [Snowflake: DiscordGuild] = [:]
    var guildOrder: [Snowflake] = []
    var guildChannels: [Snowflake: DiscordChannel] = [:]
    var mentionCounts: [Snowflake: Int] = [:]
    var settingsMutes: [Snowflake: Set<Snowflake>] = [:]
    var discordMuted: Set<Snowflake> = []
    private var subscribedGuilds: Set<Snowflake> = []
    /// Discord's built-in sticker packs, fetched on first use.
    var stickerPacks: [StickerPack]?
    /// Refreshed each time the GIF picker shows favorites.
    var favoriteGifs: [GifResult]?
    /// Favorites already looked up this session, found or not.
    @ObservationIgnored var resolvingGifPreviews: Set<String> = []

    // People. Presences only exist for users who aren't offline.
    var presences: [Snowflake: Presence] = [:]
    var relationships: [Snowflake: RelationshipInfo] = [:]
    /// The current user's own sessions, one per device.
    var sessions: [SessionInfo] = []
    private(set) var currentSessionId: String?
    @ObservationIgnored var profileCache: [String: UserProfile] = [:]
    @ObservationIgnored private var presenceRequested: Set<Snowflake> = []

    // Status
    private(set) var gatewayState: GatewayClient.State = .idle
    private(set) var audioActive = false
    private(set) var lastError: String?
    private(set) var isPolling = false
    var activeChannelId: Snowflake?
    private var isForeground = true

    // Settings
    var hapticsEnabled = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hapticsEnabled, forKey: "haptics") }
    }
    var sendReadReceipts = UserDefaults.standard.object(forKey: "readReceipts") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sendReadReceipts, forKey: "readReceipts") }
    }
    var stayLiveInBackground = UserDefaults.standard.object(forKey: "stayLive") as? Bool ?? true {
        didSet { UserDefaults.standard.set(stayLiveInBackground, forKey: "stayLive") }
    }
    var backgroundNotifications = UserDefaults.standard.object(forKey: "bgNotify") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(backgroundNotifications, forKey: "bgNotify")
            if backgroundNotifications { requestNotificationAuth() }
        }
    }
    var mutedChannels: Set<Snowflake> = Set(UserDefaults.standard.stringArray(forKey: "muted") ?? []) {
        didSet { UserDefaults.standard.set(Array(mutedChannels), forKey: "muted") }
    }

    let tokenSync = TokenSync()
    private(set) var api: DiscordAPI?
    private var gateway: GatewayClient?
    private let keepAlive = AudioKeepAlive()
    private var pollTask: Task<Void, Never>?
    private var ackTasks: [Snowflake: Task<Void, Never>] = [:]
    private var saveTask: Task<Void, Never>?
    private var lastConnectedAt: Date?
    private let pathMonitor = NWPathMonitor()
    private var pathSatisfied = true
    private var lastRecovery: Date?
    private var previewFetchInFlight: Set<Snowflake> = []

    var status: ConnectionStatus {
        if token == nil { return .offline }
        if gatewayState == .connected { return .live }
        if isPolling { return .polling }
        if gatewayState == .idle { return .offline }
        return .connecting
    }

    init() {
        keepAlive.onStateChange = { [weak self] running in
            self?.audioActive = running
            // Sockets attempted while audio was down will have failed; retry now rather than on backoff.
            if running { self?.gateway?.kick() }
        }
        tokenSync.onToken = { [weak self] token in self?.setToken(token) }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            MainActor.assumeIsolated { self?.pathChanged(satisfied: ok) }
        }
        pathMonitor.start(queue: .main)
    }

    // MARK: - Lifecycle

    func start() {
        tokenSync.activate()
        loadSnapshot()
        if let t = tokenSync.storedToken { setToken(t) }
    }

    func setToken(_ newToken: String?) {
        guard newToken != token else { return }
        disconnect()
        token = newToken
        authFailed = false
        if newToken == nil {
            wipe()
        } else {
            connect()
        }
    }

    func signOut() {
        tokenSync.clear()
        setToken(nil)
    }

    func scenePhaseChanged(active: Bool) {
        isForeground = active
        guard token != nil else { return }
        if active {
            if gateway != nil {
                recoverNetwork(force: true)
                // The socket takes a while to come back after a long sleep; don't show stale chats meanwhile.
                if gatewayState != .connected { Task { await refreshFromREST() } }
            } else {
                connect()
            }
            if let id = activeChannelId { Task { await refreshMessages(id) } }
        } else if !stayLiveInBackground {
            disconnect()
        }
    }

    func reconnect() {
        disconnect()
        connect()
    }

    private func connect() {
        guard let token, !authFailed else { return }
        api = DiscordAPI(token: token)
        let gw = GatewayClient(token: token)
        // Ignore callbacks from a client that has since been replaced.
        gw.onEvent = { [weak self, weak gw] event in
            guard let self, self.gateway === gw else { return }
            self.handle(event)
        }
        gw.onStateChange = { [weak self, weak gw] state in
            guard let self, self.gateway === gw else { return }
            self.gatewayState = state
            if state == .connected { self.lastConnectedAt = .now; self.lastError = nil }
            if case .failed(let reason) = state { self.lastError = reason }
        }
        gw.onUnauthorized = { [weak self] in self?.markUnauthorized() }
        gw.onNetworkLost = { [weak self, weak gw] in
            guard let self, self.gateway === gw else { return }
            self.recoverNetwork()
        }
        gateway = gw

        Task {
            await keepAlive.start()
            guard gateway === gw else { return }
            gw.start()
        }
        Task { await refreshFromREST() }
        startPollingSupervisor()
    }

    /// Re-activates the audio session, which is what restores watchOS's networking grant once it's been
    /// revoked (the "offline" errors), then forces the gateway to prove it's alive or reopen.
    /// Throttled so a genuine outage doesn't spin.
    private func recoverNetwork(force: Bool = false) {
        guard let gw = gateway else { return }
        if !force, let last = lastRecovery, Date.now.timeIntervalSince(last) < 15 { return }
        lastRecovery = .now
        Task {
            await keepAlive.refresh()
            guard gateway === gw else { return }
            gw.start()
            gw.kick()
        }
    }

    private func pathChanged(satisfied: Bool) {
        defer { pathSatisfied = satisfied }
        guard satisfied != pathSatisfied, gateway != nil else { return }
        log.info("network path \(satisfied ? "restored" : "lost")")
        // A revoked grant looks like a lost path, and only a re-activation brings it back.
        recoverNetwork(force: satisfied)
    }

    private func disconnect() {
        gateway?.stop()
        gateway = nil
        gatewayState = .idle
        keepAlive.stop()
        pollTask?.cancel()
        pollTask = nil
        isPolling = false
    }

    private func markUnauthorized() {
        authFailed = true
        lastError = "Token rejected — resend from iPhone"
        disconnect()
    }

    private func wipe() {
        me = nil
        users = [:]; channels = [:]; messages = [:]; readStates = [:]; previews = [:]; nicknames = [:]
        guilds = [:]; guildOrder = []; guildChannels = [:]; mentionCounts = [:]; settingsMutes = [:]; discordMuted = []
        favoriteGifs = nil
        presences = [:]; relationships = [:]; sessions = []; profileCache = [:]; presenceRequested = []
        try? FileManager.default.removeItem(at: Self.snapshotURL)
    }

    // MARK: - REST + polling fallback

    private func refreshFromREST() async {
        guard let api else { return }
        do {
            async let meReq = api.me()
            async let chReq = api.privateChannels()
            let (user, list) = try await (meReq, chReq)
            me = user
            users[user.id] = user
            mergeChannels(list, fromPoll: false)
            scheduleSave()
            fetchMissingPreviews()
        } catch APIError.unauthorized {
            markUnauthorized()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Falls back to REST polling whenever the gateway has been down for a few seconds.
    private func startPollingSupervisor() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                let gatewayDown = self.gatewayState != .connected
                self.isPolling = gatewayDown && self.token != nil && !self.authFailed
                guard self.isPolling, self.isForeground || self.stayLiveInBackground else { continue }
                // Polling means the socket is down; keep trying to restore it rather than waiting on backoff.
                self.recoverNetwork()
                tick += 1
                if let id = self.activeChannelId { await self.pollChannel(id) }
                if tick % 5 == 0 { await self.pollChannels() }
            }
        }
    }

    private func pollChannels() async {
        guard let api, let list = try? await api.privateChannels() else { return }
        mergeChannels(list, fromPoll: true)
    }

    private func mergeChannels(_ list: [DiscordChannel], fromPoll: Bool) {
        for var ch in list where ch.isPrivate {
            ch.recipients?.forEach { users[$0.id] = $0 }
            ch.recipients = nil
            let old = channels[ch.id]
            // A list fetched just before a gateway message mustn't roll the channel back.
            if let o = old?.lastMessageId, ch.lastMessageId.map({ SnowflakeUtil.less($0, o) }) ?? true { ch.lastMessageId = o }
            if readStates[ch.id] == nil, let last = ch.lastMessageId, old == nil { readStates[ch.id] = last }
            if let last = ch.lastMessageId {
                if let p = previews[ch.id], p.messageId.map({ SnowflakeUtil.less($0, last) }) ?? true { previews[ch.id] = nil }
                if fromPoll, last != old?.lastMessageId, old != nil, ch.id != activeChannelId, !mutedChannels.contains(ch.id) {
                    buzz(.notification)
                }
            }
            channels[ch.id] = ch
        }
        dropStaleMessageCaches()
        fetchMissingPreviews()
    }

    /// Chats that fell behind while disconnected reload on open instead of showing a gap.
    private func dropStaleMessageCaches() {
        for (id, list) in messages where id != activeChannelId {
            guard !list.contains(where: { $0.sendState != .sent }), let last = channel(id)?.lastMessageId else { continue }
            let newest = list.last(where: { $0.sendState == .sent })?.id ?? "0"
            guard SnowflakeUtil.less(newest, last) else { continue }
            messages[id] = nil
            hasMore[id] = nil
        }
    }

    private func pollChannel(_ id: Snowflake) async {
        guard let api, let latest = try? await api.messages(id, limit: 30) else { return }
        let fresh = latest.reversed() as [Message]
        var current = messages[id] ?? []
        let freshIds = Set(fresh.map(\.id))
        let oldest = fresh.first?.id ?? "0"
        // No overlap means more was missed than one page covers; start over from the latest page.
        if !fresh.isEmpty, !current.contains(where: { $0.sendState == .sent && freshIds.contains($0.id) }) {
            current.removeAll { $0.sendState == .sent }
            hasMore[id] = latest.count == 30
        }
        // Drop sent messages inside the fetched window that the server no longer has.
        current.removeAll { $0.sendState == .sent && !SnowflakeUtil.less($0.id, oldest) && !freshIds.contains($0.id) }
        for msg in fresh {
            if let i = current.firstIndex(where: { $0.id == msg.id }) {
                current[i] = msg
            } else {
                ingest(msg, into: &current)
            }
        }
        messages[id] = current
    }

    // MARK: - Gateway events

    private func handle(_ event: GatewayEvent) {
        switch event {
        case .ready(let r):
            me = r.user
            users[r.user.id] = r.user
            r.users.forEach { users[$0.id] = $0 }
            var rels: [Snowflake: RelationshipInfo] = [:]
            for rel in r.relationships {
                if let u = rel.user { users[u.id] = u }
                if let n = rel.nickname, !n.isEmpty { nicknames[rel.id] = n }
                if let info = rel.info { rels[rel.id] = info }
            }
            relationships = rels
            var pres: [Snowflake: Presence] = [:]
            for p in r.presences where p.userId != r.user.id { pres[p.userId] = p.presence.status == "offline" ? nil : p.presence }
            presences = pres
            sessions = r.sessions
            currentSessionId = r.sessionId
            presenceRequested = []
            var mentions: [Snowflake: Int] = [:]
            for rs in r.readStates where rs.readStateType == nil || rs.readStateType == 0 {
                if let last = rs.lastMessageId { readStates[rs.id] = last }
                if let n = rs.mentionCount, n > 0 { mentions[rs.id] = n }
            }
            mentionCounts = mentions
            // READY lists every open DM, so anything else was closed while we were away.
            let open = Set(r.privateChannels.map(\.id))
            channels = channels.filter { open.contains($0.key) || $0.key == activeChannelId }
            mergeChannels(r.privateChannels, fromPoll: false)
            applyReadyGuilds(r)
            dropStaleMessageCaches()
            scheduleSave()
            subscribedGuilds = []
            if let id = activeChannelId {
                subscribeIfGuild(id)
                Task { await refreshMessages(id) }
            }

        case .resumed:
            dropStaleMessageCaches()
            fetchMissingPreviews()
            subscribedGuilds = []
            if let id = activeChannelId {
                subscribeIfGuild(id)
                Task { await refreshMessages(id) }
            }

        case .messageCreate(let msg):
            if msg.guildId == nil {
                if channels[msg.channelId] == nil { Task { await pollChannels() } }
            } else if guildChannels[msg.channelId] == nil {
                return // threads and channels we can't list
            }
            var list = messages[msg.channelId] ?? []
            let loaded = messages[msg.channelId] != nil
            ingest(msg, into: &list)
            if loaded { messages[msg.channelId] = list }

        case .messageUpdate(let patch):
            guard var list = messages[patch.channelId], let i = list.firstIndex(where: { $0.id == patch.id }) else { return }
            if let c = patch.content { list[i].content = c }
            if let e = patch.editedTimestamp { list[i].editedTimestamp = e }
            if let a = patch.attachments { list[i].attachments = a }
            if let e = patch.embeds { list[i].embeds = e.items.filter(\.hasContent) }
            if let f = patch.flags { list[i].flags = f }
            messages[patch.channelId] = list

        case .messageDelete(let d):
            messages[d.channelId]?.removeAll { $0.id == d.id }

        case .reactionAdd(let r):
            applyReaction(channel: r.channelId, message: r.messageId, emoji: r.emoji, add: true, mine: r.userId == me?.id)

        case .reactionRemove(let r):
            applyReaction(channel: r.channelId, message: r.messageId, emoji: r.emoji, add: false, mine: r.userId == me?.id)

        case .reactionClear(let r):
            guard var list = messages[r.channelId], let i = list.firstIndex(where: { $0.id == r.messageId }) else { return }
            if let e = r.emoji { list[i].reactions?.removeAll { $0.emoji.key == e.key } } else { list[i].reactions = nil }
            messages[r.channelId] = list

        case .typing(let t):
            guard t.userId != me?.id else { return }
            // Server typing is noisy; only track it where it's visible.
            if t.guildId == nil { guard channels[t.channelId] != nil else { return } }
            else { guard t.channelId == activeChannelId else { return } }
            if let u = t.member?.user { upsertUser(u) }
            typing[t.channelId, default: [:]][t.userId] = .now
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, let at = self.typing[t.channelId]?[t.userId], Date.now.timeIntervalSince(at) >= 9.5 else { return }
                self.typing[t.channelId]?[t.userId] = nil
            }

        case .channelUpsert(var ch):
            if ch.guildId != nil { upsertGuildChannel(ch); scheduleSave(); return }
            guard ch.isPrivate else { return }
            ch.recipients?.forEach { users[$0.id] = $0 }
            ch.recipients = nil
            if ch.lastMessageId == nil { ch.lastMessageId = channels[ch.id]?.lastMessageId }
            channels[ch.id] = ch
            scheduleSave()

        case .channelDelete(let ch):
            channels[ch.id] = nil
            guildChannels[ch.id] = nil
            messages[ch.id] = nil

        case .recipientAdd(let r):
            users[r.user.id] = r.user
            if channels[r.channelId]?.recipientIds.contains(r.user.id) == false { channels[r.channelId]?.recipientIds.append(r.user.id) }

        case .recipientRemove(let r):
            channels[r.channelId]?.recipientIds.removeAll { $0 == r.user.id }

        case .ack(let a):
            if let m = a.messageId { readStates[a.channelId] = m }
            if let n = a.mentionCount { mentionCounts[a.channelId] = n > 0 ? n : nil }
            else if let m = a.messageId, let last = channel(a.channelId)?.lastMessageId, !SnowflakeUtil.less(m, last) {
                mentionCounts[a.channelId] = nil
            }

        case .userUpdate(let u):
            users[u.id] = u
            if u.id == me?.id { me = u }

        case .guildCreate(let g):
            applyGuild(g, members: g.members)
            if !guildOrder.contains(g.id) { guildOrder.insert(g.id, at: 0) }
            scheduleSave()

        case .guildUpdate(let g):
            guard var guild = guilds[g.id] else { return }
            if let n = g.name { guild.name = n }
            guild.icon = g.icon
            if let o = g.ownerId { guild.ownerId = o }
            if let roles = g.roles, !roles.isEmpty { guild.roles = roles }
            if let s = g.stickers { guild.stickers = s }
            guilds[g.id] = guild
            scheduleSave()

        case .guildDelete(let d):
            guard d.unavailable != true else { return }
            removeGuild(d.id)
            scheduleSave()

        case .roleUpsert(let r):
            guard var guild = guilds[r.guildId] else { return }
            guild.roles.removeAll { $0.id == r.role.id }
            guild.roles.append(r.role)
            guilds[r.guildId] = guild

        case .roleDelete(let r):
            guilds[r.guildId]?.roles.removeAll { $0.id == r.roleId }

        case .memberUpdate(let m):
            guard m.user.id == me?.id, var guild = guilds[m.guildId] else { return }
            guild.myRoles = m.roles
            guild.myNick = m.nick
            guilds[m.guildId] = guild

        case .channelUnreads(let u):
            for c in u.channelUnreadUpdates.items {
                guard let last = c.lastMessageId, let old = guildChannels[c.id], old.lastMessageId != last else { continue }
                guildChannels[c.id]?.lastMessageId = last
            }

        case .guildSettings(let s):
            settingsMutes[s.guildId ?? "@me"] = s.mutedIds
            discordMuted = settingsMutes.values.reduce(into: []) { $0.formUnion($1) }

        case .guildStickers(let s):
            guilds[s.guildId]?.stickers = s.stickers.items
            scheduleSave()

        case .presenceUpdate(let p):
            applyPresence(p)

        case .membersChunk(let chunk):
            chunk.presences.forEach(applyPresence)

        case .sessionsReplace(let list):
            sessions = list

        case .relationshipUpsert(let rel):
            if let u = rel.user { upsertUser(u) }
            if let info = rel.info { relationships[rel.id] = info }
            if let n = rel.nickname, !n.isEmpty { nicknames[rel.id] = n }
            scheduleSave()

        case .relationshipRemove(let id):
            relationships[id] = nil
            nicknames[id] = nil
            scheduleSave()
        }
    }

    private func applyPresence(_ p: PresencePayload) {
        guard p.userId != me?.id else { return }
        // Only a payload carrying a username is complete enough to trust for profile fields.
        if let u = p.user, let username = u.username {
            var user = users[u.id] ?? DiscordUser(id: u.id, username: username)
            user.username = username
            user.globalName = u.globalName
            user.avatar = u.avatar
            upsertUser(user)
        }
        let next = p.presence.status == "offline" ? nil : p.presence
        if presences[p.userId] != next { presences[p.userId] = next }
    }

    /// Non-friends' presences aren't pushed; ask a guild we share with them, once per session.
    func requestPresence(_ userId: Snowflake, guildId: Snowflake) {
        guard !presenceRequested.contains(userId), gateway?.requestPresences(guildId: guildId, userIds: [userId]) == true else { return }
        presenceRequested.insert(userId)
    }

    private func subscribeIfGuild(_ channelId: Snowflake) {
        guard let gid = guildChannels[channelId]?.guildId, !subscribedGuilds.contains(gid) else { return }
        if gateway?.subscribe(guildId: gid) == true { subscribedGuilds.insert(gid) }
    }

    /// Inserts a message in order, reconciling optimistic sends and updating unread/preview state.
    private func ingest(_ msg: Message, into list: inout [Message]) {
        upsertUser(msg.author)
        msg.mentions?.forEach(upsertUser)
        typing[msg.channelId]?[msg.author.id] = nil

        if let nonce = msg.nonce?.value, let i = list.firstIndex(where: { $0.sendState != .sent && $0.id == nonce }) {
            list[i] = msg
        } else if let i = list.firstIndex(where: { $0.id == msg.id }) {
            list[i] = msg
            return
        } else {
            // Keep id order, with unsent messages pinned to the bottom.
            let at = list.firstIndex { $0.sendState != .sent || SnowflakeUtil.less(msg.id, $0.id) } ?? list.endIndex
            list.insert(msg, at: at)
        }

        let channelId = msg.channelId
        let prevLast = channel(channelId)?.lastMessageId
        guard prevLast == nil || SnowflakeUtil.less(prevLast!, msg.id) else { return }
        // REST messages omit guild_id.
        let guildId = msg.guildId ?? guildChannels[channelId]?.guildId
        if guildId != nil {
            guildChannels[channelId]?.lastMessageId = msg.id
        } else {
            channels[channelId]?.lastMessageId = msg.id
            setPreview(msg)
        }

        if msg.author.id == me?.id {
            readStates[channelId] = msg.id
            mentionCounts[channelId] = nil
            return
        }
        let viewing = channelId == activeChannelId && isForeground
        let mentioned = guildId.map { mentionsMe(msg, guildId: $0) } ?? false
        if mentioned && !viewing { mentionCounts[channelId, default: 0] += 1 }
        if viewing {
            scheduleAck(channelId)
            buzz(.click)
        } else if shouldAlert(msg, guildId: guildId, mentioned: mentioned) {
            buzz(.notification)
            if !isForeground && backgroundNotifications { notify(msg) }
        }
    }

    /// DMs alert unless muted locally; servers only alert on mentions.
    private func shouldAlert(_ msg: Message, guildId: Snowflake?, mentioned: Bool) -> Bool {
        if mutedChannels.contains(msg.channelId) { return false }
        guard let guildId else { return true }
        return mentioned && !mutedChannels.contains(guildId)
    }

    private func upsertUser(_ u: DiscordUser) {
        if users[u.id] != u { users[u.id] = u }
    }

    // MARK: - Messages

    func open(_ channelId: Snowflake) {
        activeChannelId = channelId
        subscribeIfGuild(channelId)
        if messages[channelId] == nil {
            Task { await loadInitial(channelId) }
        } else {
            Task { await refreshMessages(channelId) }
        }
        scheduleAck(channelId)
    }

    func close(_ channelId: Snowflake) {
        if activeChannelId == channelId { activeChannelId = nil }
    }

    private func loadInitial(_ channelId: Snowflake) async {
        guard let api, !loading.contains(channelId) else { return }
        loading.insert(channelId)
        defer { loading.remove(channelId) }
        do {
            let list = try await api.messages(channelId, limit: 50)
            list.forEach { users[$0.author.id] = $0.author }
            messages[channelId] = list.reversed()
            hasMore[channelId] = list.count == 50
            if let latest = list.first { setPreview(latest) }
            scheduleAck(channelId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refreshMessages(_ channelId: Snowflake) async {
        if messages[channelId] == nil { await loadInitial(channelId) } else { await pollChannel(channelId) }
    }

    func loadOlder(_ channelId: Snowflake) async {
        guard let api, hasMore[channelId] != false, !loading.contains(channelId),
              let oldest = messages[channelId]?.first(where: { $0.sendState == .sent })?.id else { return }
        loading.insert(channelId)
        defer { loading.remove(channelId) }
        do {
            let older = try await api.messages(channelId, before: oldest, limit: 50)
            older.forEach { users[$0.author.id] = $0.author }
            messages[channelId] = older.reversed() + (messages[channelId] ?? [])
            hasMore[channelId] = older.count == 50
        } catch {
            lastError = error.localizedDescription
        }
    }

    func send(_ text: String, to channelId: Snowflake, replyTo: Message? = nil, image: Data? = nil) {
        guard let me else { return }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty || image != nil else { return }
        let nonce = SnowflakeUtil.make()
        let pending = Message.pending(nonce: nonce, channelId: channelId, author: me, content: content, replyTo: replyTo, image: image)
        messages[channelId, default: []].append(pending)
        Task { await deliver(pending) }
    }

    func sendSticker(_ sticker: StickerItem, to channelId: Snowflake, replyTo: Message? = nil) {
        guard let me else { return }
        let nonce = SnowflakeUtil.make()
        let pending = Message.pending(nonce: nonce, channelId: channelId, author: me, content: "", replyTo: replyTo, image: nil,
                                      stickers: [sticker])
        messages[channelId, default: []].append(pending)
        Task { await deliver(pending) }
    }

    func retry(_ msg: Message) {
        guard msg.sendState == .failed else { return }
        updateMessage(msg.channelId, msg.id) { $0.sendState = .pending }
        Task { await deliver(msg) }
    }

    func discard(_ msg: Message) {
        messages[msg.channelId]?.removeAll { $0.id == msg.id && $0.sendState != .sent }
    }

    private func deliver(_ msg: Message) async {
        guard let api, let nonce = msg.nonce?.value else { return }
        do {
            let sent: Message
            if let img = msg.localAttachment {
                sent = try await api.upload(msg.channelId, content: msg.content, nonce: nonce, replyTo: msg.messageReference?.messageId,
                                            file: img, filename: "image.jpg", mime: "image/jpeg")
            } else {
                sent = try await api.sendMessage(msg.channelId, content: msg.content, nonce: nonce, replyTo: msg.messageReference?.messageId,
                                                 stickerIds: msg.stickerItems?.map(\.id) ?? [])
            }
            var list = messages[msg.channelId] ?? []
            ingest(sent, into: &list)
            messages[msg.channelId] = list
            buzz(.success)
        } catch {
            log.error("send failed: \(error.localizedDescription)")
            updateMessage(msg.channelId, nonce) { $0.sendState = .failed }
            buzz(.failure)
        }
    }

    func edit(_ msg: Message, content: String) {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, !text.isEmpty, text != msg.content else { return }
        updateMessage(msg.channelId, msg.id) { $0.content = text; $0.editedTimestamp = ISO8601DateFormatter().string(from: .now) }
        Task {
            do { try await api.editMessage(msg.channelId, msg.id, content: text) }
            catch { lastError = error.localizedDescription; updateMessage(msg.channelId, msg.id) { $0.content = msg.content } }
        }
    }

    func delete(_ msg: Message) {
        guard let api else { return }
        messages[msg.channelId]?.removeAll { $0.id == msg.id }
        Task {
            do { try await api.deleteMessage(msg.channelId, msg.id) }
            catch {
                lastError = error.localizedDescription
                var list = messages[msg.channelId] ?? []
                ingest(msg, into: &list)
                messages[msg.channelId] = list
            }
        }
    }

    func toggleReaction(_ msg: Message, emoji: PartialEmoji) {
        guard let api else { return }
        let mine = msg.reactions?.first(where: { $0.emoji.key == emoji.key })?.me ?? false
        applyReaction(channel: msg.channelId, message: msg.id, emoji: emoji, add: !mine, mine: true)
        Task {
            do { try await api.react(msg.channelId, msg.id, emoji: emoji, add: !mine) }
            catch {
                lastError = error.localizedDescription
                applyReaction(channel: msg.channelId, message: msg.id, emoji: emoji, add: mine, mine: true)
            }
        }
    }

    private func applyReaction(channel: Snowflake, message: Snowflake, emoji: PartialEmoji, add: Bool, mine: Bool) {
        guard var list = messages[channel], let i = list.firstIndex(where: { $0.id == message }) else { return }
        var reactions = list[i].reactions ?? []
        if let r = reactions.firstIndex(where: { $0.emoji.key == emoji.key }) {
            // Our own gateway echo of an optimistic change is a no-op.
            if mine && reactions[r].me == add { return }
            reactions[r].count += add ? 1 : -1
            if mine { reactions[r].me = add }
            if reactions[r].count <= 0 { reactions.remove(at: r) }
        } else if add {
            reactions.append(Reaction(emoji: emoji, count: 1, me: mine))
        }
        list[i].reactions = reactions.isEmpty ? nil : reactions
        messages[channel] = list
    }

    private func updateMessage(_ channel: Snowflake, _ id: Snowflake, _ change: (inout Message) -> Void) {
        guard var list = messages[channel], let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        messages[channel] = list
    }

    private func scheduleAck(_ channelId: Snowflake) {
        guard let last = channel(channelId)?.lastMessageId ?? messages[channelId]?.last(where: { $0.sendState == .sent })?.id else { return }
        let alreadyRead = readStates[channelId].map { !SnowflakeUtil.less($0, last) } ?? false
        readStates[channelId] = last
        if mentionCounts[channelId] != nil { mentionCounts[channelId] = nil }
        guard sendReadReceipts, !alreadyRead, let api else { return }
        ackTasks[channelId]?.cancel()
        ackTasks[channelId] = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            try? await api.ack(channelId, last)
        }
    }

    // MARK: - Previews

    private func fetchMissingPreviews() {
        guard let api else { return }
        let targets = sortedChannels.prefix(12).filter { previews[$0.id] == nil && $0.lastMessageId != nil && !previewFetchInFlight.contains($0.id) }
        guard !targets.isEmpty else { return }
        targets.forEach { previewFetchInFlight.insert($0.id) }
        Task {
            for ch in targets {
                defer { previewFetchInFlight.remove(ch.id) }
                guard let msg = try? await api.messages(ch.id, limit: 1).first else { continue }
                users[msg.author.id] = msg.author
                setPreview(msg)
            }
            scheduleSave()
        }
    }

    /// A slow fetch never replaces a newer preview.
    private func setPreview(_ msg: Message) {
        if let cur = previews[msg.channelId]?.messageId, SnowflakeUtil.less(msg.id, cur) { return }
        previews[msg.channelId] = MessagePreview(authorId: msg.author.id, text: Self.previewText(msg), messageId: msg.id)
    }

    static func previewText(_ m: Message) -> String {
        if !m.content.isEmpty { return MarkdownRenderer.plain(m.content) }
        if m.isVoiceMessage { return "🎤 Voice message" }
        if let a = m.attachments.first {
            switch a.kind {
            case .image: return "📷 Photo"
            case .video: return "🎬 Video"
            case .audio: return "🎵 Audio"
            default: return "📎 \(a.filename)"
            }
        }
        if let s = m.stickerItems?.first { return "Sticker: \(s.name)" }
        if let e = m.embeds.first { return e.title ?? e.description ?? "Embed" }
        if m.messageSnapshots?.isEmpty == false { return "↪︎ Forwarded" }
        return ""
    }

    // MARK: - Derived

    var sortedChannels: [DiscordChannel] {
        channels.values
            .filter { $0.isPrivate && $0.isSpam != true }
            .sorted { SnowflakeUtil.less($1.lastMessageId ?? $1.id, $0.lastMessageId ?? $0.id) }
    }

    func isUnread(_ ch: DiscordChannel) -> Bool {
        guard let last = ch.lastMessageId else { return false }
        // Only trust "I sent the last message" when the preview is of that message.
        if let p = previews[ch.id], p.messageId == last, p.authorId == me?.id { return false }
        guard let read = readStates[ch.id] else { return false }
        return SnowflakeUtil.less(read, last)
    }

    func name(for user: DiscordUser) -> String {
        nicknames[user.id] ?? user.displayName
    }

    func name(forUserId id: Snowflake) -> String? {
        users[id].map(name(for:))
    }

    func recipients(_ ch: DiscordChannel) -> [DiscordUser] {
        ch.recipientIds.filter { $0 != me?.id }.compactMap { users[$0] }
    }

    func title(for ch: DiscordChannel) -> String {
        if let n = ch.name, !n.isEmpty { return n }
        let names = recipients(ch).map(name(for:))
        return names.isEmpty ? "Unnamed" : names.joined(separator: ", ")
    }

    func avatarURL(for ch: DiscordChannel) -> URL? {
        if ch.isGroup { return ch.iconURL }
        return recipients(ch).first?.avatarURL()
    }

    func typingNames(_ channelId: Snowflake) -> [String] {
        (typing[channelId] ?? [:]).keys.compactMap { name(forUserId: $0) }.sorted()
    }

    // MARK: - Feedback

    private func buzz(_ type: WKHapticType) {
        guard hapticsEnabled else { return }
        WKInterfaceDevice.current().play(type)
    }

    private func requestNotificationAuth() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(_ msg: Message) {
        let content = UNMutableNotificationContent()
        let ch = channel(msg.channelId)
        let author = authorName(msg)
        if let ch, let gid = ch.guildId {
            content.title = "\(author) · #\(ch.name ?? "") (\(guilds[gid]?.name ?? "Server"))"
        } else {
            content.title = ch?.isGroup == true ? "\(author) · \(ch.map(title(for:)) ?? "")" : author
        }
        content.body = Self.previewText(msg)
        content.threadIdentifier = msg.channelId
        content.sound = .default
        content.userInfo = ["channelId": msg.channelId]
        let req = UNNotificationRequest(identifier: msg.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Persistence

    private static var snapshotURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("snapshot.json")
    }

    private func loadSnapshot() {
        guard let data = try? Data(contentsOf: Self.snapshotURL),
              let snap = try? JSONDecoder().decode(StoreSnapshot.self, from: data) else { return }
        me = snap.me
        users = snap.users
        channels = snap.channels
        readStates = snap.readStates
        previews = snap.previews
        nicknames = snap.nicknames
        guilds = snap.guilds ?? [:]
        guildOrder = snap.guildOrder ?? []
        guildChannels = snap.guildChannels ?? [:]
        mentionCounts = snap.mentionCounts ?? [:]
        discordMuted = snap.discordMuted ?? []
        relationships = snap.relationships ?? [:]
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let snap = makeSnapshot()
            let url = Self.snapshotURL
            Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snap) { try? data.write(to: url, options: .atomic) }
            }
        }
    }

    /// Escape hatch for when the system won't let the app be force quit.
    func quit() -> Never {
        saveTask?.cancel()
        disconnect()
        if token != nil, let data = try? JSONEncoder().encode(makeSnapshot()) {
            try? data.write(to: Self.snapshotURL, options: .atomic)
        }
        exit(0)
    }

    private func makeSnapshot() -> StoreSnapshot {
        let visible = Set(sortedChannels.prefix(60).map(\.id))
        var keepUsers = Set(channels.values.filter { visible.contains($0.id) }.flatMap(\.recipientIds))
        if let me { keepUsers.insert(me.id) }
        previews.values.forEach { keepUsers.insert($0.authorId) }
        keepUsers.formUnion(relationships.keys)
        return StoreSnapshot(
            me: me,
            users: users.filter { keepUsers.contains($0.key) },
            channels: channels.filter { visible.contains($0.key) },
            readStates: readStates.filter { visible.contains($0.key) || guildChannels[$0.key] != nil },
            previews: previews.filter { visible.contains($0.key) },
            nicknames: nicknames,
            guilds: guilds,
            guildOrder: guildOrder,
            guildChannels: guildChannels,
            mentionCounts: mentionCounts,
            discordMuted: discordMuted,
            relationships: relationships
        )
    }
}
