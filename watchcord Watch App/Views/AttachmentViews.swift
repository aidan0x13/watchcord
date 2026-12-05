import AVFoundation
import AVKit
import SwiftUI

private let mediaMaxWidth: CGFloat = 150

struct AttachmentView: View {
    let attachment: Attachment
    let isVoice: Bool

    @State private var showSpoiler = false
    @State private var presented: Presented?

    enum Presented: Identifiable {
        case image(URL), video(URL), text(URL, String)
        var id: String {
            switch self {
            case .image(let u), .video(let u), .text(let u, _): u.absoluteString
            }
        }
    }

    var body: some View {
        content
            .sheet(item: $presented) { p in
                switch p {
                case .image(let url): ImageViewer(url: url)
                case .video(let url): VideoSheet(url: url)
                case .text(let url, let name): TextFileViewer(url: url, name: name)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch attachment.kind {
        case .image: imageView
        case .video: videoView
        case .audio: AudioAttachmentView(attachment: attachment, isVoice: isVoice)
        case .text:
            Button { if let u = URL(string: attachment.url) { presented = .text(u, attachment.filename) } } label: { FileCard(attachment: attachment) }
                .buttonStyle(.plain)
        case .other: FileCard(attachment: attachment)
        }
    }

    private var aspect: CGFloat? {
        guard let w = attachment.width, let h = attachment.height, w > 0, h > 0 else { return nil }
        return CGFloat(w) / CGFloat(h)
    }

    private var imageView: some View {
        Button {
            if attachment.isSpoiler && !showSpoiler { showSpoiler = true; return }
            if let u = attachment.previewURL(maxWidth: 800) { presented = .image(u) }
        } label: {
            RemoteImage(url: attachment.previewURL(maxWidth: 320), maxPixel: 320, placeholderAspect: aspect)
                .frame(maxWidth: mediaMaxWidth, maxHeight: 180)
                .blur(radius: attachment.isSpoiler && !showSpoiler ? 18 : 0)
                .overlay { if attachment.isSpoiler && !showSpoiler { spoilerBadge } }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var videoView: some View {
        Button {
            if attachment.isSpoiler && !showSpoiler { showSpoiler = true; return }
            if attachment.playableVideo, let u = URL(string: attachment.url) { presented = .video(u) }
        } label: {
            RemoteImage(url: attachment.previewURL(maxWidth: 320), maxPixel: 320, placeholderAspect: aspect ?? 16 / 9)
                .frame(maxWidth: mediaMaxWidth, maxHeight: 180)
                .blur(radius: attachment.isSpoiler && !showSpoiler ? 18 : 0)
                .overlay {
                    if attachment.isSpoiler && !showSpoiler { spoilerBadge }
                    else if attachment.playableVideo {
                        Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white).shadow(radius: 3)
                    } else {
                        Text(".\(attachment.ext) unsupported").font(.caption2).padding(4).background(.black.opacity(0.6), in: Capsule())
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var spoilerBadge: some View {
        Text("SPOILER").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.7), in: Capsule())
    }
}

struct FileCard: View {
    let attachment: Attachment

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.title3).foregroundStyle(.indigo)
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.filename).font(.caption2.bold()).lineLimit(2)
                Text(attachment.sizeLabel).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .frame(maxWidth: mediaMaxWidth, alignment: .leading)
        .background(Color.bubbleGray, in: RoundedRectangle(cornerRadius: 10))
    }

    private var icon: String {
        switch attachment.kind {
        case .text: "doc.text.fill"
        default:
            switch attachment.ext {
            case "pdf": "doc.richtext.fill"
            case "zip", "rar", "7z", "gz", "tar": "doc.zipper"
            default: "doc.fill"
            }
        }
    }
}

struct AudioAttachmentView: View {
    let attachment: Attachment
    let isVoice: Bool
    private var playback: AudioPlayback { AudioPlayback.shared }

    var body: some View {
        let current = playback.currentId == attachment.id
        let playing = current && playback.isPlaying
        let loading = playback.loadingId == attachment.id
        HStack(spacing: 6) {
            Button { playback.toggle(attachment) } label: {
                ZStack {
                    Circle().fill(Color.blurple)
                    if loading { ProgressView().scaleEffect(0.6) }
                    else { Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 12)) }
                }
                .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                if isVoice, let samples = waveform {
                    WaveformView(samples: samples, progress: current ? playback.progress : 0)
                        .frame(height: 18)
                } else {
                    Text(attachment.filename).font(.caption2).lineLimit(1)
                    ProgressView(value: current ? playback.progress : 0).tint(.blurple)
                }
                Text(playback.errorId == attachment.id ? "Can't play" : durationLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(playback.errorId == attachment.id ? .red : .secondary)
            }
        }
        .padding(6)
        .frame(width: mediaMaxWidth)
        .background(Color.bubbleGray, in: RoundedRectangle(cornerRadius: 14))
    }

    private var waveform: [Float]? {
        guard let w = attachment.waveform, let data = Data(base64Encoded: w), !data.isEmpty else { return nil }
        let bars = 28
        let bytes = [UInt8](data)
        return (0..<bars).map { i in
            let lo = i * bytes.count / bars, hi = max(lo + 1, (i + 1) * bytes.count / bars)
            let slice = bytes[lo..<min(hi, bytes.count)]
            return Float(slice.max() ?? 0) / 255
        }
    }

    private var durationLabel: String {
        guard let d = attachment.durationSecs else { return attachment.sizeLabel }
        return Duration.seconds(d).formatted(.time(pattern: .minuteSecond))
    }
}

struct WaveformView: View {
    let samples: [Float]
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width / CGFloat(samples.count)
            HStack(alignment: .center, spacing: 0) {
                ForEach(samples.indices, id: \.self) { i in
                    Capsule()
                        .fill(Double(i) / Double(samples.count) < progress ? Color.white : Color.white.opacity(0.4))
                        .frame(width: max(1, w - 1.5), height: max(2, CGFloat(samples[i]) * geo.size.height))
                        .frame(width: w)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

struct StickerView: View {
    let sticker: StickerItem

    var body: some View {
        if let url = sticker.url {
            RemoteImage(url: url, maxPixel: 200).frame(width: 90, height: 90)
        } else {
            Label(sticker.name, systemImage: "face.smiling").font(.caption2).padding(6)
                .background(Color.bubbleGray, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct EmbedView: View {
    @Environment(DiscordStore.self) private var store
    let embed: Embed
    @State private var presented: AttachmentView.Presented?
    @State private var revealed = false
    @State private var resolvedGif: URL?

    private var isMediaOnly: Bool { ["image", "gifv"].contains(embed.type ?? "") }

    var body: some View {
        Group {
            if isMediaOnly { mediaOnly } else { rich }
        }
        .sheet(item: $presented) { p in
            switch p {
            case .image(let u): ImageViewer(url: u)
            case .video(let u): VideoSheet(url: u, loop: embed.type == "gifv")
            case .text(let u, let n): TextFileViewer(url: u, name: n)
            }
        }
    }

    private func proxied(_ m: EmbedMedia?) -> URL? {
        guard let m, let s = m.proxyUrl ?? m.url else { return nil }
        return URL(string: s)
    }

    private func aspect(_ m: EmbedMedia?) -> CGFloat? {
        guard let w = m?.width, let h = m?.height, w > 0, h > 0 else { return nil }
        return CGFloat(w) / CGFloat(h)
    }

    /// gifv embeds only carry a still thumbnail and an MP4, so find an animated image to loop inline.
    private var animatedGif: URL? {
        guard embed.type == "gifv" else { return nil }
        if let resolvedGif { return resolvedGif }
        if let page = embed.url, let s = FavoriteGifs.tenorPreview(pageURL: page) { return URL(string: s) }
        if let v = embed.video?.url, let s = FavoriteGifs.animatedPreview(mediaURL: v) { return URL(string: s) }
        // Klipy's thumbnail is itself an animated WebP; the original keeps the animation.
        if let t = embed.thumbnail?.url, let u = URL(string: t), ["gif", "webp"].contains(u.pathExtension.lowercased()) { return u }
        return nil
    }

    @ViewBuilder private var mediaOnly: some View {
        let media = embed.thumbnail ?? embed.image
        Button {
            if embed.type == "gifv", let v = proxied(embed.video) { presented = .video(v) }
            else if let u = proxied(media) { presented = .image(u) }
        } label: {
            RemoteImage(url: animatedGif ?? proxied(media), maxPixel: 320, placeholderAspect: aspect(media))
                .frame(maxWidth: mediaMaxWidth, maxHeight: 180)
                .overlay(alignment: .bottomLeading) {
                    if embed.type == "gifv" {
                        Text("GIF").font(.system(size: 9, weight: .bold)).padding(3).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3)).padding(4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .task(id: embed.url) {
            guard embed.type == "gifv", animatedGif == nil, let page = embed.url,
                  let s = await store.gifPreview(forPage: page) else { return }
            resolvedGif = URL(string: s)
        }
    }

    private var rich: some View {
        HStack(spacing: 0) {
            Rectangle().fill(embed.color.map { Color(hex: $0) } ?? .gray).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                if let p = embed.provider?.name { Text(p).font(.system(size: 10)).foregroundStyle(.secondary) }
                if let a = embed.author?.name { Text(a).font(.system(size: 11, weight: .semibold)) }
                if let t = embed.title {
                    Text(inlineMarkdown(t)).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(embed.url != nil ? Color(red: 0, green: 0.66, blue: 0.99) : .primary)
                }
                if let d = embed.description, !d.isEmpty {
                    MarkdownText(content: d, revealed: revealed).font(.system(size: 12)).lineLimit(12)
                }
                ForEach(Array((embed.fields ?? []).prefix(8).enumerated()), id: \.offset) { _, f in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(inlineMarkdown(f.name)).font(.system(size: 11, weight: .semibold))
                        MarkdownText(content: f.value, revealed: revealed).font(.system(size: 11)).lineLimit(6)
                    }
                }
                if let media = embed.image ?? (embed.video != nil ? embed.thumbnail : nil) {
                    Button {
                        if let v = proxied(embed.video), isPlayable(embed.video) { presented = .video(v) }
                        else if let u = proxied(media) { presented = .image(u) }
                    } label: {
                        RemoteImage(url: proxied(media), maxPixel: 300, placeholderAspect: aspect(media))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay { if embed.video != nil && isPlayable(embed.video) { Image(systemName: "play.circle.fill").font(.title2) } }
                    }
                    .buttonStyle(.plain)
                } else if let thumb = embed.thumbnail {
                    RemoteImage(url: proxied(thumb), maxPixel: 120, placeholderAspect: aspect(thumb))
                        .frame(maxWidth: 60, maxHeight: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if let f = embed.footer?.text { Text(f).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
            }
            .padding(6)
        }
        .frame(maxWidth: mediaMaxWidth + 10, alignment: .leading)
        .background(Color.bubbleGray, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { if hasSpoilers { revealed.toggle() } }
    }

    private var hasSpoilers: Bool {
        ([embed.description] + (embed.fields ?? []).map(\.value)).contains { $0?.contains("||") == true }
    }

    private func inlineMarkdown(_ s: String) -> AttributedString {
        let ctx = MarkdownRenderer.Context(
            userName: { store.name(forUserId: $0) },
            channelName: { store.channel($0).map(store.title(for:)) },
            revealSpoilers: revealed,
            roleName: { store.roleName($0) }
        )
        return MarkdownRenderer.inline(s, ctx: ctx)
    }

    private func isPlayable(_ m: EmbedMedia?) -> Bool {
        guard let s = m?.proxyUrl ?? m?.url, let u = URL(string: s) else { return false }
        return ["mp4", "mov", "m4v"].contains(u.pathExtension.lowercased())
    }
}

extension Color {
    init(hex: Int) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - Full screen viewers

struct ImageViewer: View {
    let url: URL
    @State private var zoom: Double = 1
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero

    var body: some View {
        RemoteImage(url: url, maxPixel: 800, showsPlaceholderBackground: false)
            .scaleEffect(zoom)
            .offset(offset)
            // An explicit full-size frame centers the image (and its spinner) in the visible area.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { v in offset = CGSize(width: dragStart.width + v.translation.width, height: dragStart.height + v.translation.height) }
                    .onEnded { _ in dragStart = offset }
            )
            .onTapGesture(count: 2) { withAnimation { zoom = 1; offset = .zero; dragStart = .zero } }
            .focusable()
            .focusEffectDisabled()
            .digitalCrownRotation($zoom, from: 1, through: 5, by: 0.1, sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
    }
}

struct VideoSheet: View {
    let url: URL
    var loop = false
    @State private var player: AVPlayer?
    @State private var looper: NSObjectProtocol?

    var body: some View {
        Group {
            if let player { VideoPlayer(player: player) } else { ProgressView() }
        }
        .onAppear {
            AudioPlayback.shared.stop()
            let p = AVPlayer(url: url)
            if loop {
                looper = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: p.currentItem, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        p.seek(to: .zero)
                        p.play()
                    }
                }
            }
            player = p
            p.play()
        }
        .onDisappear {
            player?.pause()
            if let looper { NotificationCenter.default.removeObserver(looper) }
        }
    }
}

struct TextFileViewer: View {
    @Environment(DiscordStore.self) private var store
    let url: URL
    let name: String
    @State private var text: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.caption.bold())
                if let text {
                    Text(text).font(.system(size: 11, design: .monospaced))
                } else {
                    ProgressView()
                }
            }
        }
        .task {
            text = (try? await store.api?.fetchText(url)) ?? "Couldn't load file."
        }
    }
}
