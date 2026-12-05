import Foundation

/// Favorite GIFs from the FrecencyUserSettings proto (`/users/@me/settings-proto/2`).
nonisolated enum FavoriteGifs {
    struct Entry: Sendable {
        /// What gets sent; Discord turns it into an embed.
        var url: String
        var src: String
        var isVideo: Bool
        var width: Int
        var height: Int
        var order: UInt64
    }

    /// FrecencyUserSettings.favorite_gifs (2) → FavoriteGIFs.gifs (1): map<string url, FavoriteGIF>.
    static func parse(_ data: Data) -> [Entry] {
        var out: [Entry] = []
        var top = ProtoReader(data)
        while let (field, value) = top.next() {
            guard field == 2, case .bytes(let favs) = value else { continue }
            var favReader = ProtoReader(favs)
            while let (f, v) = favReader.next() {
                guard f == 1, case .bytes(let mapEntry) = v, let entry = parseEntry(mapEntry) else { continue }
                out.append(entry)
            }
        }
        return out.sorted { $0.order > $1.order }
    }

    private static func parseEntry(_ data: Data) -> Entry? {
        var key: String?
        var entry = Entry(url: "", src: "", isVideo: false, width: 0, height: 0, order: 0)
        var r = ProtoReader(data)
        while let (field, value) = r.next() {
            switch (field, value) {
            case (1, .bytes(let b)): key = String(decoding: b, as: UTF8.self)
            case (2, .bytes(let gif)):
                var g = ProtoReader(gif)
                while let (gf, gv) = g.next() {
                    switch (gf, gv) {
                    case (1, .varint(let v)): entry.isVideo = v == 2
                    case (2, .bytes(let b)): entry.src = String(decoding: b, as: UTF8.self)
                    case (3, .varint(let v)): entry.width = Int(clamping: v)
                    case (4, .varint(let v)): entry.height = Int(clamping: v)
                    case (5, .varint(let v)): entry.order = v
                    default: break
                    }
                }
            default: break
            }
        }
        guard let key, !key.isEmpty else { return nil }
        entry.url = key
        if entry.src.isEmpty { entry.src = key }
        return entry
    }

    static func isDiscordAttachment(_ s: String) -> Bool {
        guard let u = URL(string: s), let host = u.host?.lowercased() else { return false }
        return (host == "cdn.discordapp.com" || host == "media.discordapp.net")
            && (u.path.hasPrefix("/attachments/") || u.path.hasPrefix("/ephemeral-attachments/"))
    }

    /// A small, decodable thumbnail. Most favorites are stored as MP4s, which ImageIO can't read.
    static func previewURL(url: String, src: String, isVideo: Bool) -> String? {
        tenorPreview(pageURL: url) ?? previewURL(src: unwrapExternalProxy(src) ?? src, isVideo: isVideo)
    }

    /// tenor.com/view/<slug>-<id>: the media key is the base64url of the 64-bit id, and AAAAM is tinygif.
    static func tenorPreview(pageURL: String) -> String? {
        guard let u = URL(string: pageURL), u.host?.lowercased().hasSuffix("tenor.com") == true,
              u.pathComponents.contains("view"),
              let idPart = u.lastPathComponent.split(separator: "-").last, let id = UInt64(idPart) else { return nil }
        var be = id.bigEndian
        let key = withUnsafeBytes(of: &be) { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "https://media.tenor.com/\(key)AAAAM/tenor.gif"
    }

    /// images-ext-N.discordapp.net/external/<sig>/<scheme>/<host>/<path> → the original URL.
    static func unwrapExternalProxy(_ s: String) -> String? {
        guard let u = URL(string: s), let host = u.host?.lowercased(), host.hasPrefix("images-ext-"),
              host.hasSuffix("discordapp.net") else { return nil }
        let parts = u.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[0] == "external", ["http", "https"].contains(parts[2]) else { return nil }
        var original = "\(parts[2])://" + parts[3...].joined(separator: "/")
        if let q = u.query { original += "?" + q }
        return original.removingPercentEncoding ?? original
    }

    private static func previewURL(src: String, isVideo: Bool) -> String? {
        if let animated = animatedPreview(mediaURL: src) { return animated }
        guard var comps = URLComponents(string: src), let host = comps.host?.lowercased() else { return nil }

        if host == "cdn.discordapp.com" || host == "media.discordapp.net" {
            comps.host = "media.discordapp.net"
            var items = (comps.queryItems ?? []).filter { !["format", "width", "height"].contains($0.name) }
            if isVideo { items.append(URLQueryItem(name: "format", value: "jpeg")) }
            items.append(URLQueryItem(name: "width", value: "160"))
            comps.queryItems = items
            return comps.string
        }

        return isVideo ? nil : src
    }

    /// Small animated GIF for a Tenor or Giphy media URL (often an MP4).
    static func animatedPreview(mediaURL: String) -> String? {
        let mediaURL = unwrapExternalProxy(mediaURL) ?? mediaURL
        guard var comps = URLComponents(string: mediaURL), let host = comps.host?.lowercased() else { return nil }

        if host.hasSuffix("tenor.com") {
            // .../<id + 5-char format code>/<name>.<ext>; AAAAM is tinygif.
            var parts = comps.path.split(separator: "/").map(String.init)
            guard parts.count >= 2, parts[parts.count - 1].contains("."), parts[parts.count - 2].count > 5 else { return nil }
            parts[parts.count - 2] = parts[parts.count - 2].dropLast(5) + "AAAAM"
            parts[parts.count - 1] = (parts[parts.count - 1] as NSString).deletingPathExtension + ".gif"
            comps.path = "/" + parts.joined(separator: "/")
            comps.query = nil
            return comps.string
        }

        if host.hasSuffix("giphy.com"), comps.path.contains("/media/") {
            var parts = comps.path.split(separator: "/").map(String.init)
            guard parts.count >= 2 else { return nil }
            parts[parts.count - 1] = "200w.gif"
            comps.path = "/" + parts.joined(separator: "/")
            comps.query = nil
            return comps.string
        }

        return nil
    }
}

/// Just enough protobuf wire-format reading for settings blobs.
nonisolated struct ProtoReader {
    enum Value {
        case varint(UInt64)
        case bytes(Data)
        case fixed
    }

    private let bytes: [UInt8]
    private var i = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    mutating func next() -> (Int, Value)? {
        guard i < bytes.count, let tag = varint() else { return nil }
        let field = Int(tag >> 3)
        switch tag & 7 {
        case 0:
            guard let v = varint() else { return nil }
            return (field, .varint(v))
        case 1:
            guard i + 8 <= bytes.count else { return nil }
            i += 8
            return (field, .fixed)
        case 2:
            guard let len = varint(), len <= UInt64(bytes.count - i) else { return nil }
            let start = i
            i += Int(len)
            return (field, .bytes(Data(bytes[start..<i])))
        case 5:
            guard i + 4 <= bytes.count else { return nil }
            i += 4
            return (field, .fixed)
        default:
            return nil
        }
    }

    private mutating func varint() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while i < bytes.count, shift < 64 {
            let b = bytes[i]
            i += 1
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }
}
