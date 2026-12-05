import Foundation
import os

nonisolated private let log = Logger(subsystem: "com.aide.watchcord", category: "gateway")

nonisolated enum GatewayFrame: Sendable {
    case hello(interval: Double)
    case heartbeatAck
    case heartbeatRequest
    case reconnect
    case invalidSession(resumable: Bool)
    case dispatch(seq: Int?, event: GatewayEvent?)
}

/// Inflates and decodes frames off the main actor; one instance per connection.
actor FrameDecoder {
    private let zlib: ZlibStream?

    init() { zlib = try? ZlibStream() }

    private nonisolated struct Envelope: Decodable { var op: Int; var s: Int?; var t: String? }
    private nonisolated struct Hello: Decodable { var heartbeatInterval: Double }
    private nonisolated struct Wrapped<T: Decodable>: Decodable { var d: T }

    func decode(_ message: URLSessionWebSocketTask.Message) throws -> GatewayFrame? {
        let data: Data
        switch message {
        case .data(let chunk):
            guard let zlib, let inflated = try zlib.push(chunk) else { return nil }
            data = inflated
        case .string(let s):
            data = Data(s.utf8)
        @unknown default:
            return nil
        }
        let env = try discordDecoder.decode(Envelope.self, from: data)
        switch env.op {
        case 0: return .dispatch(seq: env.s, event: env.t.flatMap { Self.event($0, data) })
        case 1: return .heartbeatRequest
        case 7: return .reconnect
        case 9: return .invalidSession(resumable: (try? discordDecoder.decode(Wrapped<Bool>.self, from: data).d) ?? false)
        case 10: return .hello(interval: try discordDecoder.decode(Wrapped<Hello>.self, from: data).d.heartbeatInterval)
        case 11: return .heartbeatAck
        default: return nil
        }
    }

    private static func d<T: Decodable>(_ type: T.Type, _ data: Data) -> T? {
        do { return try discordDecoder.decode(Wrapped<T>.self, from: data).d }
        catch { log.error("decode \(String(describing: T.self)): \(error)"); return nil }
    }

    private static func event(_ t: String, _ data: Data) -> GatewayEvent? {
        switch t {
        case "READY": return d(ReadyPayload.self, data).map(GatewayEvent.ready)
        case "RESUMED": return .resumed
        case "MESSAGE_CREATE": return d(Message.self, data).map(GatewayEvent.messageCreate)
        case "MESSAGE_UPDATE": return d(MessagePatch.self, data).map(GatewayEvent.messageUpdate)
        case "MESSAGE_DELETE": return d(MessageDeletePayload.self, data).map(GatewayEvent.messageDelete)
        case "MESSAGE_REACTION_ADD": return d(ReactionPayload.self, data).map(GatewayEvent.reactionAdd)
        case "MESSAGE_REACTION_REMOVE": return d(ReactionPayload.self, data).map(GatewayEvent.reactionRemove)
        case "MESSAGE_REACTION_REMOVE_ALL", "MESSAGE_REACTION_REMOVE_EMOJI":
            return d(ReactionClearPayload.self, data).map(GatewayEvent.reactionClear)
        case "TYPING_START": return d(TypingPayload.self, data).map(GatewayEvent.typing)
        case "CHANNEL_CREATE", "CHANNEL_UPDATE": return d(DiscordChannel.self, data).map(GatewayEvent.channelUpsert)
        case "CHANNEL_DELETE": return d(DiscordChannel.self, data).map(GatewayEvent.channelDelete)
        case "CHANNEL_RECIPIENT_ADD": return d(RecipientPayload.self, data).map(GatewayEvent.recipientAdd)
        case "CHANNEL_RECIPIENT_REMOVE": return d(RecipientPayload.self, data).map(GatewayEvent.recipientRemove)
        case "MESSAGE_ACK": return d(AckPayload.self, data).map(GatewayEvent.ack)
        case "USER_UPDATE": return d(DiscordUser.self, data).map(GatewayEvent.userUpdate)
        case "GUILD_CREATE": return d(GatewayGuild.self, data).map(GatewayEvent.guildCreate)
        case "GUILD_UPDATE": return d(GatewayGuild.self, data).map(GatewayEvent.guildUpdate)
        case "GUILD_DELETE": return d(GuildDeletePayload.self, data).map(GatewayEvent.guildDelete)
        case "GUILD_ROLE_CREATE", "GUILD_ROLE_UPDATE": return d(RolePayload.self, data).map(GatewayEvent.roleUpsert)
        case "GUILD_ROLE_DELETE": return d(RoleDeletePayload.self, data).map(GatewayEvent.roleDelete)
        case "GUILD_MEMBER_UPDATE": return d(GuildMemberUpdatePayload.self, data).map(GatewayEvent.memberUpdate)
        case "CHANNEL_UNREAD_UPDATE": return d(ChannelUnreadPayload.self, data).map(GatewayEvent.channelUnreads)
        case "USER_GUILD_SETTINGS_UPDATE": return d(UserGuildSettings.self, data).map(GatewayEvent.guildSettings)
        case "GUILD_STICKERS_UPDATE": return d(GuildStickersPayload.self, data).map(GatewayEvent.guildStickers)
        case "PRESENCE_UPDATE": return d(PresencePayload.self, data).map(GatewayEvent.presenceUpdate)
        case "SESSIONS_REPLACE": return d(LossyArray<SessionInfo>.self, data).map { .sessionsReplace($0.items) }
        case "RELATIONSHIP_ADD", "RELATIONSHIP_UPDATE": return d(Relationship.self, data).map(GatewayEvent.relationshipUpsert)
        case "RELATIONSHIP_REMOVE": return d(Relationship.self, data).map { .relationshipRemove($0.id) }
        case "GUILD_MEMBERS_CHUNK": return d(GuildMembersChunk.self, data).map(GatewayEvent.membersChunk)
        default: return nil
        }
    }
}

final class GatewayClient {
    enum State: Equatable { case idle, connecting, connected, failed(String) }

    var onEvent: ((GatewayEvent) -> Void)?
    var onStateChange: ((State) -> Void)?
    var onUnauthorized: (() -> Void)?
    /// The socket failed because the system withdrew network access (shows up as "offline").
    var onNetworkLost: (() -> Void)?

    private(set) var state: State = .idle { didSet { if state != oldValue { onStateChange?(state) } } }

    private let token: String
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var helloTimeout: Task<Void, Never>?
    private var readyTimeout: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var decoder: FrameDecoder?
    private var openedAt: Date?

    private var seq: Int?
    private var sessionId: String?
    private var resumeURL: String?
    private var awaitingAck = false
    private var generation = 0
    private var backoff: Double = 1
    private var stopped = true

    init(token: String) {
        self.token = token
    }

    private func urlSession() -> URLSession {
        if let session { return session }
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        let s = URLSession(configuration: cfg)
        session = s
        return s
    }

    func start() {
        stopped = false
        if task == nil && reconnectTask == nil { open() }
    }

    func stop() {
        stopped = true
        reconnectTask?.cancel()
        reconnectTask = nil
        teardown(code: .normalClosure)
        session?.invalidateAndCancel()
        session = nil
        sessionId = nil
        seq = nil
        state = .idle
    }

    /// Called on foreground / network / audio changes: never trust stale state after a suspension.
    func kick() {
        guard !stopped else { return }
        backoff = 1
        if state == .connected, task != nil {
            probe()
        } else if state == .connecting, task != nil, let openedAt, Date.now.timeIntervalSince(openedAt) < 4 {
            return
        } else {
            // A fresh URLSession too, in case the old one didn't survive suspension.
            teardown(code: URLSessionWebSocketTask.CloseCode(rawValue: 4000) ?? .goingAway)
            session?.invalidateAndCancel()
            session = nil
            reconnect(after: 0)
        }
    }

    /// Heartbeats now and reconnects if no ACK arrives shortly.
    private func probe() {
        let gen = generation
        sendHeartbeat()
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, gen == self.generation, self.awaitingAck else { return }
            log.error("liveness probe unanswered, reconnecting")
            self.reconnect(after: 0)
        }
    }

    private func open() {
        generation += 1
        let gen = generation
        reconnectTask = nil
        openedAt = .now
        state = .connecting
        let host = (sessionId != nil ? resumeURL : nil) ?? "wss://gateway.discord.gg"
        var comps = URLComponents(string: host)!
        comps.queryItems = [
            URLQueryItem(name: "v", value: "9"),
            URLQueryItem(name: "encoding", value: "json"),
            URLQueryItem(name: "compress", value: "zlib-stream"),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue(ClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://discord.com", forHTTPHeaderField: "Origin")
        let ws = urlSession().webSocketTask(with: req)
        ws.maximumMessageSize = 64 * 1024 * 1024
        task = ws
        decoder = FrameDecoder()
        ws.resume()

        helloTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self, !Task.isCancelled, gen == self.generation, self.state == .connecting else { return }
            log.error("no HELLO within 12s")
            self.handleClose(code: nil, reason: "timeout")
        }
        receiveTask = Task { [weak self] in await self?.receiveLoop(ws, gen: gen) }
    }

    private func receiveLoop(_ ws: URLSessionWebSocketTask, gen: Int) async {
        guard let decoder else { return }
        while !Task.isCancelled {
            do {
                let msg = try await ws.receive()
                guard gen == generation else { return }
                if let frame = try await decoder.decode(msg) { handle(frame) }
            } catch {
                guard gen == generation, !Task.isCancelled else { return }
                let code = ws.closeCode == .invalid ? nil : ws.closeCode.rawValue
                log.error("socket error \(error.localizedDescription) close=\(code ?? -1)")
                handleClose(code: code, reason: error.localizedDescription)
                if Self.isNetworkLoss(error) { onNetworkLost?() }
                return
            }
        }
    }

    nonisolated static func isNetworkLoss(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSURLErrorDomain {
            return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed].contains(e.code)
        }
        return e.domain == NSPOSIXErrorDomain && (e.code == Int(ENETDOWN) || e.code == Int(ENETUNREACH))
    }

    private func handle(_ frame: GatewayFrame) {
        switch frame {
        case .hello(let interval):
            helloTimeout?.cancel()
            startHeartbeat(interval: interval / 1000)
            // An undecodable READY would otherwise leave us "connecting" forever with healthy ACKs.
            let gen = generation
            readyTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled, gen == self.generation, self.state == .connecting else { return }
                log.error("no READY/RESUMED within 30s")
                self.handleClose(code: nil, reason: "timeout")
            }
            if let sessionId, let seq {
                send(["op": 6, "d": ["token": token, "session_id": sessionId, "seq": seq]])
            } else {
                identify()
            }
        case .heartbeatAck:
            awaitingAck = false
        case .heartbeatRequest:
            sendHeartbeat()
        case .reconnect:
            reconnect(after: 0)
        case .invalidSession(let resumable):
            if !resumable { sessionId = nil; seq = nil }
            reconnect(after: Double.random(in: 1...4))
        case .dispatch(let s, let event):
            if let s { seq = s }
            guard let event else { return }
            switch event {
            case .ready(let r):
                sessionId = r.sessionId
                resumeURL = r.resumeGatewayUrl
                markConnected()
            case .resumed:
                markConnected()
            default: break
            }
            onEvent?(event)
        }
    }

    private func markConnected() {
        readyTimeout?.cancel()
        backoff = 1
        state = .connected
    }

    private func identify() {
        let capabilities = (1 << 0) | (1 << 2) | (1 << 4) // lazy notes, versioned read states, dedupe users
        send([
            "op": 2,
            "d": [
                "token": token,
                "capabilities": capabilities,
                "properties": ClientIdentity.properties(),
                "presence": ["status": "unknown", "since": 0, "activities": [], "afk": true],
                "compress": false,
                "client_state": ["guild_versions": [:]],
            ] as [String: Any],
        ])
    }

    /// Large guilds only stream message events once subscribed (op 37). Returns whether it was sent.
    @discardableResult
    func subscribe(guildId: Snowflake) -> Bool {
        guard state == .connected else { return false }
        send(["op": 37, "d": ["subscriptions": [guildId: ["typing": true, "threads": false, "activities": false]]]])
        return true
    }

    /// Asks for specific members' presences (op 8); answered with GUILD_MEMBERS_CHUNK.
    @discardableResult
    func requestPresences(guildId: Snowflake, userIds: [Snowflake]) -> Bool {
        guard state == .connected, !userIds.isEmpty else { return false }
        send(["op": 8, "d": ["guild_id": [guildId], "user_ids": Array(userIds.prefix(100)), "presences": true]])
        return true
    }

    private func startHeartbeat(interval: Double) {
        heartbeatTask?.cancel()
        awaitingAck = false
        let gen = generation
        heartbeatTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(interval * Double.random(in: 0.1...0.9)))
            while !Task.isCancelled {
                guard let self, gen == self.generation else { return }
                if self.awaitingAck {
                    log.error("missed heartbeat ack, reconnecting")
                    self.reconnect(after: 0)
                    return
                }
                self.sendHeartbeat()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    private func sendHeartbeat() {
        awaitingAck = true
        send(["op": 1, "d": seq.map { $0 as Any } ?? NSNull()])
    }

    private func send(_ payload: [String: Any]) {
        guard let task, let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8) else { return }
        task.send(.string(str)) { error in
            if let error { log.error("send failed: \(error.localizedDescription)") }
        }
    }

    private func teardown(code: URLSessionWebSocketTask.CloseCode) {
        generation += 1
        helloTimeout?.cancel()
        readyTimeout?.cancel()
        probeTask?.cancel()
        heartbeatTask?.cancel()
        receiveTask?.cancel()
        task?.cancel(with: code, reason: nil)
        task = nil
        decoder = nil
    }

    private func handleClose(code: Int?, reason: String) {
        switch code {
        case 4004:
            stop()
            onUnauthorized?()
            return
        case 4010, 4011, 4012, 4013, 4014:
            stop()
            state = .failed("Closed \(code!)")
            return
        case 4007, 4009:
            sessionId = nil
            seq = nil
        default: break
        }
        state = .failed(reason)
        reconnect(after: backoff)
        backoff = min(backoff * 2, 30)
    }

    private func reconnect(after delay: Double) {
        // 4000 keeps the session resumable; 1000 would invalidate it.
        teardown(code: URLSessionWebSocketTask.CloseCode(rawValue: 4000) ?? .goingAway)
        reconnectTask?.cancel()
        reconnectTask = nil
        guard !stopped else { return }
        if state == .connected { state = .connecting }
        reconnectTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled, !self.stopped else { return }
            self.open()
        }
    }
}
