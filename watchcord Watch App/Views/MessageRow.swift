import SwiftUI
import WatchKit

extension Color {
    static let blurple = Color(red: 0.345, green: 0.396, blue: 0.949)
    static let bubbleGray = Color(white: 0.2)

    nonisolated init(rgb: Int) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

extension EnvironmentValues {
    /// How far the conversation is dragged left to reveal send times, 0...TimeReveal.width.
    @Entry var timeReveal: CGFloat = 0
}

enum TimeReveal {
    static let width: CGFloat = 50

    /// Follows the finger, easing off as it reaches full width.
    static func offset(forDrag dx: CGFloat) -> CGFloat {
        guard dx > 0 else { return 0 }
        return width * (1 - exp(-dx / (width * 1.2)))
    }
}

struct MessageRow: View {
    @Environment(DiscordStore.self) private var store
    @Environment(\.timeReveal) private var timeReveal
    let message: Message
    let previous: Message?
    let isGroup: Bool
    let onLongPress: () -> Void

    @State private var revealed = false

    private var isMe: Bool { message.author.id == store.me?.id }

    private var startsGroup: Bool {
        guard let previous, !previous.isSystem else { return true }
        return previous.author.id != message.author.id
            || message.date.timeIntervalSince(previous.date) > 7 * 60
            || message.referencedMessage != nil
    }

    private var showTimeHeader: Bool {
        guard let previous else { return true }
        return message.date.timeIntervalSince(previous.date) > 30 * 60
            || !Calendar.current.isDate(message.date, inSameDayAs: previous.date)
    }

    var body: some View {
        VStack(spacing: 2) {
            if showTimeHeader { timeHeader }
            if message.isSystem {
                SystemMessageView(message: message)
            } else {
                bubbleStack
                    .offset(x: -timeReveal)
                    .overlay(alignment: .trailing) {
                        if timeReveal > 0 {
                            Text(sentTime)
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .offset(x: TimeReveal.width - timeReveal)
                                .opacity(Double(timeReveal / TimeReveal.width))
                        }
                    }
                    .padding(.top, startsGroup && !showTimeHeader ? 4 : 0)
            }
        }
    }

    private var sentTime: String {
        switch message.sendState {
        case .pending: "Sending"
        case .failed: "Failed"
        case .sent: message.date.formatted(date: .omitted, time: .shortened)
        }
    }

    private var timeHeader: some View {
        Text(timeHeaderText)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
    }

    private var timeHeaderText: String {
        let d = message.date
        if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday " + d.formatted(date: .omitted, time: .shortened) }
        return d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private var bubbleStack: some View {
        VStack(alignment: isMe ? .trailing : .leading, spacing: 3) {
            if let ref = message.referencedMessage {
                ReplyPreview(ref: ref, isMe: isMe)
            } else if message.type == 19 {
                Text("Original message deleted").font(.caption2).italic().foregroundStyle(.secondary)
            }
            if isGroup && !isMe && startsGroup {
                NavigationLink(value: AppRoute.profile(ProfileRoute(
                    userId: message.author.id,
                    guildId: message.guildId ?? store.guildChannels[message.channelId]?.guildId,
                    sourceChannel: message.channelId
                ))) {
                    HStack(spacing: 4) {
                        Avatar(url: message.author.avatarURL(size: 32), size: 14)
                        Text(store.authorName(message))
                            .font(.caption2.bold())
                            .foregroundStyle(store.authorColor(message).map(Color.init(rgb:)) ?? .white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens profile")
            }

            MessageBody(message: message, isMe: isMe, revealed: $revealed)

            if let reactions = message.reactions, !reactions.isEmpty {
                ReactionsBar(message: message, reactions: reactions)
            }
            sendStateView
        }
        .frame(maxWidth: .infinity, alignment: isMe ? .trailing : .leading)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.35) {
            WKInterfaceDevice.current().play(.click)
            onLongPress()
        }
        .opacity(message.sendState == .pending ? 0.6 : 1)
    }

    @ViewBuilder private var sendStateView: some View {
        switch message.sendState {
        case .failed:
            HStack(spacing: 6) {
                Button { store.retry(message) } label: {
                    Label("Retry", systemImage: "arrow.clockwise").font(.caption2)
                }
                Button(role: .destructive) { store.discard(message) } label: {
                    Image(systemName: "trash").font(.caption2)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
        case .pending where message.localAttachment != nil:
            HStack(spacing: 4) { ProgressView().frame(width: 12, height: 12); Text("Uploading").font(.caption2) }
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }
}

/// Text, media, embeds, stickers and forwarded content of a message.
struct MessageBody: View {
    @Environment(DiscordStore.self) private var store
    let message: Message
    let isMe: Bool
    @Binding var revealed: Bool

    private var hideContent: Bool {
        // Discord hides a bare link when it produced a media embed.
        let c = message.content.trimmingCharacters(in: .whitespaces)
        guard message.embeds.count == 1, let e = message.embeds.first, ["gifv", "image"].contains(e.type ?? ""),
              c.hasPrefix("http"), !c.contains(" ") else { return false }
        return true
    }

    var body: some View {
        VStack(alignment: isMe ? .trailing : .leading, spacing: 4) {
            if !message.content.isEmpty && !hideContent {
                if let jumbo = MarkdownRenderer.jumboEmojis(message.content) {
                    HStack(spacing: 2) {
                        ForEach(Array(jumbo.enumerated()), id: \.offset) { _, e in
                            RemoteImage(url: e.imageURL, maxPixel: 96).frame(width: 36, height: 36)
                        }
                    }
                } else {
                    TextBubble(content: message.content, isMe: isMe, edited: message.editedTimestamp != nil, revealed: $revealed)
                }
            }

            if let snap = message.messageSnapshots?.first?.message {
                ForwardedView(snapshot: snap, isMe: isMe)
            }

            ForEach(message.attachments) { a in
                AttachmentView(attachment: a, isVoice: message.isVoiceMessage)
            }
            if let data = message.localAttachment, message.sendState != .sent, let img = UIImage(data: data) {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: 130).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            ForEach(message.stickerItems ?? []) { s in
                StickerView(sticker: s)
            }
            ForEach(Array(message.embeds.enumerated()), id: \.offset) { _, e in
                EmbedView(embed: e)
            }
            if message.content.isEmpty && message.attachments.isEmpty && (message.stickerItems ?? []).isEmpty
                && message.embeds.isEmpty && message.messageSnapshots == nil && message.localAttachment == nil {
                Text("Unsupported message").font(.caption2).italic().foregroundStyle(.secondary)
            }
        }
    }
}

struct TextBubble: View {
    let content: String
    let isMe: Bool
    let edited: Bool
    @Binding var revealed: Bool

    var body: some View {
        MarkdownText(content: content, revealed: revealed, edited: edited)
            .font(.system(size: 15))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(isMe ? Color.blurple : Color.bubbleGray, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onTapGesture { if content.contains("||") { revealed.toggle() } }
    }
}

/// Discord markdown rendered as text, quotes and code blocks. Takes its base font from the environment.
struct MarkdownText: View {
    @Environment(DiscordStore.self) private var store
    let content: String
    var revealed = false
    var edited = false

    var body: some View {
        let ctx = MarkdownRenderer.Context(
            userName: { store.name(forUserId: $0) },
            channelName: { store.channel($0).map(store.title(for:)) },
            revealSpoilers: revealed,
            roleName: { store.roleName($0) }
        )
        let blocks = MarkdownRenderer.blocks(content, ctx: ctx)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                switch block {
                case .text(let attr):
                    Text(i == blocks.count - 1 && edited ? attr + AttributedString(" (edited)", attributes: .init().foregroundColor(.secondary)) : attr)
                case .quote(let attr):
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.5)).frame(width: 2)
                        Text(attr)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(code).font(.system(size: 11, design: .monospaced))
                    }
                    .padding(4)
                    .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }
}

struct ReplyPreview: View {
    @Environment(DiscordStore.self) private var store
    let ref: ReferencedMessage
    let isMe: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.turn.up.right").font(.system(size: 9))
            Text(ref.author.map(store.name(for:)) ?? "Unknown").font(.system(size: 11, weight: .semibold))
            Text(summary).font(.system(size: 11)).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    private var summary: String {
        if let c = ref.content, !c.isEmpty { return MarkdownRenderer.plain(c) }
        if ref.attachments?.isEmpty == false { return "📎 Attachment" }
        if ref.stickerItems?.isEmpty == false { return "Sticker" }
        return "…"
    }
}

struct ForwardedView: View {
    let snapshot: SnapshotMessage
    let isMe: Bool
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Forwarded", systemImage: "arrowshape.turn.up.right.fill")
                .font(.caption2.italic())
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 1).fill(.secondary).frame(width: 2)
                VStack(alignment: .leading, spacing: 4) {
                    if let c = snapshot.content, !c.isEmpty {
                        TextBubble(content: c, isMe: isMe, edited: false, revealed: $revealed)
                    }
                    ForEach(snapshot.attachments ?? []) { AttachmentView(attachment: $0, isVoice: false) }
                    ForEach(snapshot.stickerItems ?? []) { StickerView(sticker: $0) }
                    ForEach(Array((snapshot.embeds ?? []).enumerated()), id: \.offset) { EmbedView(embed: $0.element) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ReactionsBar: View {
    @Environment(DiscordStore.self) private var store
    let message: Message
    let reactions: [Reaction]

    var body: some View {
        FlowLayout(spacing: 3) {
            ForEach(reactions, id: \.emoji.key) { r in
                Button { store.toggleReaction(message, emoji: r.emoji) } label: {
                    HStack(spacing: 2) {
                        if let url = r.emoji.imageURL {
                            RemoteImage(url: url, maxPixel: 40).frame(width: 14, height: 14)
                        } else {
                            Text(r.emoji.name ?? "?").font(.system(size: 12))
                        }
                        Text("\(r.count)").font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(r.me ? Color.blurple.opacity(0.45) : Color.bubbleGray, in: Capsule())
                    .overlay(Capsule().stroke(r.me ? Color.blurple : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct SystemMessageView: View {
    @Environment(DiscordStore.self) private var store
    let message: Message

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(text).lineLimit(3)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 3)
    }

    private var author: String { store.name(for: message.author) }
    private var target: String { message.mentions?.first.map(store.name(for:)) ?? "someone" }

    private var icon: String {
        switch message.type {
        case 1: "person.badge.plus"
        case 2: "person.badge.minus"
        case 3: "phone.fill"
        case 4: "pencil"
        case 5: "photo"
        case 6: "pin.fill"
        default: "info.circle"
        }
    }

    private var text: String {
        switch message.type {
        case 1: "\(author) added \(target)"
        case 2: message.mentions?.first?.id == message.author.id || message.mentions == nil ? "\(author) left" : "\(author) removed \(target)"
        case 3:
            if let call = message.call, call.participants?.contains(store.me?.id ?? "") == false, call.endedTimestamp != nil {
                "Missed call from \(author)"
            } else {
                "\(author) started a call"
            }
        case 4: "\(author) renamed the group to \(message.content)"
        case 5: "\(author) changed the group icon"
        case 6: "\(author) pinned a message"
        case 7: "\(author) joined"
        default: message.content.isEmpty ? "System message" : MarkdownRenderer.plain(message.content)
        }
    }
}

/// Simple wrapping layout for reaction pills.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += size.width + spacing
            rowH = max(rowH, size.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: maxX, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}
