import Foundation
import SwiftUI

/// Converts Discord-flavored markdown into SwiftUI-friendly blocks.
enum MarkdownRenderer {
    enum Block: Hashable {
        case text(AttributedString)
        case code(String)
        case quote(AttributedString)
    }

    struct Context {
        var userName: (Snowflake) -> String?
        var channelName: (Snowflake) -> String?
        var revealSpoilers: Bool
        var roleName: (Snowflake) -> String? = { _ in nil }
    }

    // MARK: Regexes

    private nonisolated(unsafe) static let userMention = #/<@!?(\d+)>/#
    private nonisolated(unsafe) static let channelMention = #/<#(\d+)>/#
    private nonisolated(unsafe) static let roleMention = #/<@&(\d+)>/#
    private nonisolated(unsafe) static let customEmoji = #/<a?:(\w+):(\d+)>/#
    private nonisolated(unsafe) static let timestamp = #/<t:(-?\d+)(?::([tTdDfFR]))?>/#
    private nonisolated(unsafe) static let slashCommand = #/<\/([\w\- ]+):\d+>/#
    private nonisolated(unsafe) static let spoiler = #/\|\|(.+?)\|\|/#
    private nonisolated(unsafe) static let bareURL = #/(^|\s)(https?:\/\/[^\s<>]+)/#
    private nonisolated(unsafe) static let maskedLink = #/\[([^\]]+)\]\(<?(https?:\/\/[^\s)>]+)>?\)/#

    static func blocks(_ content: String, ctx: Context) -> [Block] {
        var out: [Block] = []
        let parts = content.components(separatedBy: "```")
        for (i, part) in parts.enumerated() {
            if i % 2 == 1 && i < parts.count - 1 {
                // Drop the language tag on the first line.
                var code = part
                if let nl = code.firstIndex(of: "\n"), !code[..<nl].contains(" "), code[..<nl].count < 15 {
                    code = String(code[code.index(after: nl)...])
                }
                out.append(.code(code.trimmingCharacters(in: .newlines)))
            } else {
                let text = (i % 2 == 1) ? "```" + part : part
                out.append(contentsOf: lineBlocks(text, ctx: ctx))
            }
        }
        return out
    }

    private static func lineBlocks(_ text: String, ctx: Context) -> [Block] {
        var out: [Block] = []
        var normal: [String] = []
        var quoted: [String] = []
        let lines = text.components(separatedBy: "\n")
        var quoteRest = false

        func flushNormal() {
            let joined = normal.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { out.append(.text(inline(joined, ctx: ctx))) }
            normal = []
        }
        func flushQuote() {
            if !quoted.isEmpty { out.append(.quote(inline(quoted.joined(separator: "\n"), ctx: ctx))) }
            quoted = []
        }

        for raw in lines {
            if quoteRest { quoted.append(raw); continue }
            if raw.hasPrefix(">>> ") || raw == ">>>" {
                flushNormal()
                quoteRest = true
                quoted.append(String(raw.dropFirst(raw == ">>>" ? 3 : 4)))
            } else if raw.hasPrefix("> ") || raw == ">" {
                flushNormal()
                quoted.append(String(raw.dropFirst(raw == ">" ? 1 : 2)))
            } else {
                flushQuote()
                normal.append(transformLine(raw))
            }
        }
        flushNormal()
        flushQuote()
        return out
    }

    private static func transformLine(_ line: String) -> String {
        for (prefix, n) in [("### ", 4), ("## ", 3), ("# ", 2)] where line.hasPrefix(prefix) {
            return "**\(line.dropFirst(n))**"
        }
        if line.hasPrefix("-# ") { return "*\(line.dropFirst(3))*" }
        let trimmed = line.drop(while: { $0 == " " })
        let indent = line.count - trimmed.count
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            return String(repeating: "  ", count: indent / 2) + "• " + trimmed.dropFirst(2)
        }
        return line
    }

    static func inline(_ text: String, ctx: Context) -> AttributedString {
        var s = substitute(text, ctx: ctx)
        var spoilers: [String] = []
        s = s.replacing(spoiler) { m in
            spoilers.append(String(m.1))
            return "\u{E000}\(spoilers.count - 1)\u{E001}"
        }
        s = s.replacing(bareURL) { m in "\(m.1)<\(m.2)>" }

        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        var attr = (try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s)

        // Restore spoilers as redacted runs.
        while let start = attr.range(of: "\u{E000}") {
            guard let end = attr[start.upperBound...].range(of: "\u{E001}") else { break }
            let idxString = String(attr[start.upperBound..<end.lowerBound].characters)
            let body = Int(idxString).flatMap { spoilers.indices.contains($0) ? spoilers[$0] : nil } ?? ""
            var replacement = (try? AttributedString(markdown: body, options: opts)) ?? AttributedString(body)
            if !ctx.revealSpoilers {
                replacement = AttributedString(String(repeating: "█", count: min(max(body.count, 3), 24)))
                replacement.foregroundColor = .gray
            } else {
                replacement.backgroundColor = .gray.opacity(0.35)
            }
            attr.replaceSubrange(start.lowerBound..<end.upperBound, with: replacement)
        }

        for run in attr.runs where run.link != nil {
            attr[run.range].foregroundColor = Color(red: 0.0, green: 0.66, blue: 0.99)
        }
        for run in attr.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                attr[run.range].backgroundColor = .gray.opacity(0.3)
            }
        }
        return attr
    }

    /// Resolves mentions, emojis, timestamps into markdown text.
    private static func substitute(_ text: String, ctx: Context) -> String {
        var s = text
        s = s.replacing(userMention) { m in "**@\(escape(ctx.userName(String(m.1)) ?? "unknown"))**" }
        s = s.replacing(roleMention) { m in "**@\(escape(ctx.roleName(String(m.1)) ?? "role"))**" }
        s = s.replacing(channelMention) { m in "**#\(escape(ctx.channelName(String(m.1)) ?? "channel"))**" }
        s = s.replacing(customEmoji) { m in ":\(m.1):" }
        s = s.replacing(slashCommand) { m in "**/\(m.1)**" }
        s = s.replacing(maskedLink) { m in "[\(m.1)](\(m.2))" }
        s = s.replacing(timestamp) { m in
            guard let secs = Double(m.1) else { return String(m.0) }
            return "`\(formatTimestamp(Date(timeIntervalSince1970: secs), style: m.2.map(String.init) ?? "f"))`"
        }
        return s
    }

    static func formatTimestamp(_ date: Date, style: String) -> String {
        switch style {
        case "t": date.formatted(date: .omitted, time: .shortened)
        case "T": date.formatted(date: .omitted, time: .standard)
        case "d": date.formatted(date: .numeric, time: .omitted)
        case "D": date.formatted(date: .long, time: .omitted)
        case "F": date.formatted(date: .complete, time: .shortened)
        case "R": date.formatted(.relative(presentation: .named))
        default: date.formatted(date: .long, time: .shortened)
        }
    }

    private static func escape(_ s: String) -> String {
        var out = ""
        for c in s {
            if "\\*_~`[]|<>".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    /// Single-line plain text for list previews.
    static func plain(_ content: String) -> String {
        var s = content
        s = s.replacing(customEmoji) { m in ":\(m.1):" }
        s = s.replacing(userMention) { _ in "@user" }
        s = s.replacing(spoiler) { _ in "▒▒▒" }
        s = s.replacingOccurrences(of: "```", with: "")
        for token in ["**", "__", "~~", "`"] { s = s.replacingOccurrences(of: token, with: "") }
        return s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Custom-emoji-only messages render as big images, like Discord's jumbo emoji.
    static func jumboEmojis(_ content: String) -> [PartialEmoji]? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let matches = trimmed.matches(of: customEmoji)
        guard !matches.isEmpty, matches.count <= 6 else { return nil }
        let leftover = trimmed.replacing(customEmoji, with: "").trimmingCharacters(in: .whitespaces)
        guard leftover.isEmpty else { return nil }
        return matches.map { m in
            PartialEmoji(id: String(m.2), name: String(m.1), animated: trimmed[m.range].hasPrefix("<a:"))
        }
    }
}
