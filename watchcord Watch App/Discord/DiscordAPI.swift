import Foundation

nonisolated enum APIError: LocalizedError {
    case unauthorized
    case http(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized: "Token rejected (401)"
        case .http(let code, let body): "HTTP \(code): \(body.prefix(120))"
        case .badResponse: "Bad response"
        }
    }
}

nonisolated enum ClientIdentity {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    static func properties() -> [String: Any] {
        [
            "os": "Mac OS X",
            "browser": "Safari",
            "device": "",
            "system_locale": "en-US",
            "browser_user_agent": userAgent,
            "browser_version": "18.0",
            "os_version": "10.15.7",
            "referrer": "",
            "referring_domain": "",
            "release_channel": "stable",
        ]
    }

    static let superProperties: String = {
        let data = (try? JSONSerialization.data(withJSONObject: properties())) ?? Data()
        return data.base64EncodedString()
    }()
}

nonisolated struct DiscordAPI: Sendable {
    let token: String
    private let base = URL(string: "https://discord.com/api/v9")!

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    private func makeRequest(_ method: String, _ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        comps.percentEncodedPath = base.path + path
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(token, forHTTPHeaderField: "Authorization")
        req.setValue(ClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(ClientIdentity.superProperties, forHTTPHeaderField: "X-Super-Properties")
        req.setValue("en-US", forHTTPHeaderField: "X-Discord-Locale")
        return req
    }

    @discardableResult
    private func send(_ request: URLRequest) async throws -> Data {
        for attempt in 0..<3 {
            let (data, resp) = try await Self.session.data(for: request)
            guard let http = resp as? HTTPURLResponse else { throw APIError.badResponse }
            switch http.statusCode {
            case 200..<300: return data
            case 401: throw APIError.unauthorized
            case 429 where attempt < 2:
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let wait = (obj?["retry_after"] as? Double) ?? 1
                try await Task.sleep(for: .seconds(min(wait, 10) + 0.1))
            default:
                throw APIError.http(http.statusCode, String(decoding: data, as: UTF8.self))
            }
        }
        throw APIError.badResponse
    }

    private func json(_ method: String, _ path: String, body: [String: Any]?) -> URLRequest {
        var req = makeRequest(method, path)
        if let body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private static func encodePath(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    // MARK: Endpoints

    func me() async throws -> DiscordUser {
        try discordDecoder.decode(DiscordUser.self, from: await send(makeRequest("GET", "/users/@me")))
    }

    func privateChannels() async throws -> [DiscordChannel] {
        try discordDecoder.decode(LossyArray<DiscordChannel>.self, from: await send(makeRequest("GET", "/users/@me/channels"))).items
    }

    /// Returned newest first, as the API does.
    func messages(_ channelId: Snowflake, before: Snowflake? = nil, limit: Int = 50) async throws -> [Message] {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let before { q.append(URLQueryItem(name: "before", value: before)) }
        let data = try await send(makeRequest("GET", "/channels/\(channelId)/messages", query: q))
        return try discordDecoder.decode(LossyArray<Message>.self, from: data).items
    }

    func sendMessage(_ channelId: Snowflake, content: String, nonce: String, replyTo: Snowflake?, stickerIds: [Snowflake] = []) async throws -> Message {
        var body: [String: Any] = ["content": content, "nonce": nonce, "tts": false, "flags": 0]
        if let replyTo { body["message_reference"] = ["message_id": replyTo, "channel_id": channelId] }
        if !stickerIds.isEmpty { body["sticker_ids"] = stickerIds }
        return try discordDecoder.decode(Message.self, from: await send(json("POST", "/channels/\(channelId)/messages", body: body)))
    }

    func upload(_ channelId: Snowflake, content: String, nonce: String, replyTo: Snowflake?, file: Data, filename: String, mime: String) async throws -> Message {
        let boundary = "----watchcord\(UUID().uuidString)"
        var payload: [String: Any] = [
            "content": content, "nonce": nonce,
            "attachments": [["id": "0", "filename": filename]],
        ]
        if let replyTo { payload["message_reference"] = ["message_id": replyTo, "channel_id": channelId] }
        let payloadData = try JSONSerialization.data(withJSONObject: payload)

        var body = Data()
        func line(_ s: String) { body.append(Data((s + "\r\n").utf8)) }
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"payload_json\"")
        line("Content-Type: application/json")
        line("")
        body.append(payloadData); line("")
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"files[0]\"; filename=\"\(filename)\"")
        line("Content-Type: \(mime)")
        line("")
        body.append(file); line("")
        line("--\(boundary)--")

        var req = makeRequest("POST", "/channels/\(channelId)/messages")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        req.timeoutInterval = 120
        return try discordDecoder.decode(Message.self, from: await send(req))
    }

    func editMessage(_ channelId: Snowflake, _ messageId: Snowflake, content: String) async throws {
        try await send(json("PATCH", "/channels/\(channelId)/messages/\(messageId)", body: ["content": content]))
    }

    func deleteMessage(_ channelId: Snowflake, _ messageId: Snowflake) async throws {
        try await send(makeRequest("DELETE", "/channels/\(channelId)/messages/\(messageId)"))
    }

    func react(_ channelId: Snowflake, _ messageId: Snowflake, emoji: PartialEmoji, add: Bool) async throws {
        let e = Self.encodePath(emoji.apiString)
        try await send(makeRequest(add ? "PUT" : "DELETE", "/channels/\(channelId)/messages/\(messageId)/reactions/\(e)/@me"))
    }

    func ack(_ channelId: Snowflake, _ messageId: Snowflake) async throws {
        try await send(json("POST", "/channels/\(channelId)/messages/\(messageId)/ack", body: ["token": NSNull()]))
    }

    /// Trending GIFs when `query` is nil.
    func gifs(query: String?) async throws -> [GifResult] {
        var q = [
            URLQueryItem(name: "media_format", value: "tinygif"),
            URLQueryItem(name: "locale", value: "en-US"),
            URLQueryItem(name: "limit", value: "40"),
        ]
        if let query { q.append(URLQueryItem(name: "q", value: query)) }
        let data = try await send(makeRequest("GET", query == nil ? "/gifs/trending-gifs" : "/gifs/search", query: q))
        return try discordDecoder.decode(LossyArray<GifResult>.self, from: data).items
    }

    /// Newest first.
    func favoriteGifs() async throws -> [GifResult] {
        struct Proto: Decodable { var settings: String }
        let data = try await send(makeRequest("GET", "/users/@me/settings-proto/2"))
        let b64 = try discordDecoder.decode(Proto.self, from: data).settings
        guard let raw = Data(base64Encoded: b64) else { throw APIError.badResponse }
        var entries = FavoriteGifs.parse(raw)

        // Stored attachment links carry expired signatures.
        let stale = Array(Set(entries.map(\.src).filter(FavoriteGifs.isDiscordAttachment)))
        if !stale.isEmpty, let fresh = try? await refreshAttachmentURLs(stale) {
            for i in entries.indices { if let f = fresh[entries[i].src] { entries[i].src = f } }
        }

        return entries.map {
            // Video srcs aren't decodable, so don't let previewURL fall back to them.
            GifResult(id: $0.url, url: $0.url, src: $0.isVideo ? nil : $0.src,
                      preview: FavoriteGifs.previewURL(url: $0.url, src: $0.src, isVideo: $0.isVideo),
                      width: $0.width, height: $0.height)
        }
    }

    /// Klipy favorites saved as MP4s have no derivable thumbnail, so find the GIF through Discord's search by its slug.
    func klipyPreview(pageURL: String) async throws -> String? {
        func norm(_ s: String) -> String { s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        guard let u = URL(string: pageURL), u.host?.lowercased().hasSuffix("klipy.com") == true else { return nil }
        var words = u.lastPathComponent.split(separator: "-").map(String.init)
        while words.count > 1, let last = words.last, last.allSatisfy(\.isNumber) { words.removeLast() }
        guard !words.isEmpty else { return nil }
        let target = norm(pageURL)
        return try await gifs(query: words.joined(separator: " "))
            .first { norm($0.url) == target }?
            .previewURL?.absoluteString
    }

    /// Maps original → refreshed.
    func refreshAttachmentURLs(_ urls: [String]) async throws -> [String: String] {
        struct Resp: Decodable {
            struct Item: Decodable { var original: String; var refreshed: String }
            var refreshedUrls: [Item]
        }
        var out: [String: String] = [:]
        for start in stride(from: 0, to: urls.count, by: 50) {
            let chunk = Array(urls[start..<min(start + 50, urls.count)])
            let data = try await send(json("POST", "/attachments/refresh-urls", body: ["attachment_urls": chunk]))
            for item in try discordDecoder.decode(Resp.self, from: data).refreshedUrls { out[item.original] = item.refreshed }
        }
        return out
    }

    // MARK: Users

    func profile(_ userId: Snowflake, guildId: Snowflake?) async throws -> UserProfile {
        var q = [
            URLQueryItem(name: "with_mutual_guilds", value: "true"),
            URLQueryItem(name: "with_mutual_friends", value: "true"),
            URLQueryItem(name: "with_mutual_friends_count", value: "true"),
        ]
        if let guildId { q.append(URLQueryItem(name: "guild_id", value: guildId)) }
        return try discordDecoder.decode(UserProfile.self, from: await send(makeRequest("GET", "/users/\(userId)/profile", query: q)))
    }

    /// Nil when there's no note (the API answers 404).
    func note(_ userId: Snowflake) async throws -> String? {
        struct Note: Decodable { var note: String }
        do {
            return try discordDecoder.decode(Note.self, from: await send(makeRequest("GET", "/users/@me/notes/\(userId)"))).note
        } catch APIError.http(404, _) {
            return nil
        }
    }

    func openDM(_ userId: Snowflake) async throws -> DiscordChannel {
        try discordDecoder.decode(DiscordChannel.self, from: await send(json("POST", "/users/@me/channels", body: ["recipients": [userId]])))
    }

    /// Accepts an incoming request, or sends one.
    func addFriend(_ userId: Snowflake) async throws {
        try await send(json("PUT", "/users/@me/relationships/\(userId)", body: [:]))
    }

    /// Ignores or cancels a request, or unfriends.
    func removeRelationship(_ userId: Snowflake) async throws {
        try await send(makeRequest("DELETE", "/users/@me/relationships/\(userId)"))
    }

    func stickerPacks() async throws -> [StickerPack] {
        struct Packs: Decodable { var stickerPacks: LossyArray<StickerPack> }
        let data = try await send(makeRequest("GET", "/sticker-packs", query: [URLQueryItem(name: "locale", value: "en-US")]))
        return try discordDecoder.decode(Packs.self, from: data).stickerPacks.items
    }

    func fetchText(_ url: URL, limit: Int = 20_000) async throws -> String {
        var req = URLRequest(url: url)
        req.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
        let (data, _) = try await Self.session.data(for: req)
        return String(decoding: data.prefix(limit), as: UTF8.self)
    }
}
