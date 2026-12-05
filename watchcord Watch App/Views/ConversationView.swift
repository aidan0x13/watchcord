import ImageIO
import PhotosUI
import SwiftUI

struct ConversationView: View {
    @Environment(DiscordStore.self) private var store
    let channelId: Snowflake

    @State private var replyTo: Message?
    @State private var actionTarget: Message?
    @State private var photo: PhotosPickerItem?
    @State private var sendingPhoto = false
    @State private var showAttach = false

    private var channel: DiscordChannel? { store.channel(channelId) }
    private var list: [Message] { store.messages[channelId] ?? [] }
    private var title: String {
        guard let channel else { return "" }
        return channel.guildId != nil ? "#\(channel.name ?? "")" : store.title(for: channel)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                if store.messages[channelId] != nil && store.hasMore[channelId] != false {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .task { await store.loadOlder(channelId) }
                } else if store.messages[channelId] == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 20)
                } else {
                    beginning
                }

                ForEach(Array(list.enumerated()), id: \.element.id) { idx, msg in
                    let prev = idx > 0 ? list[idx - 1] : nil
                    MessageRow(
                        message: msg,
                        previous: prev,
                        isGroup: channel?.showsAuthors ?? false,
                        onLongPress: { actionTarget = msg }
                    )
                    .id(msg.id)
                }

                typingIndicator
                ComposerBar(
                    channelId: channelId,
                    replyTo: $replyTo,
                    busy: sendingPhoto,
                    onSend: send,
                    onAttach: { showAttach = true }
                )
                .id("composer")
            }
            .padding(.horizontal, 2)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .sheet(isPresented: $showAttach) {
            AttachSheet(
                channelId: channelId,
                photo: $photo,
                onGif: { gif in
                    store.send(gif.url, to: channelId, replyTo: replyTo)
                    replyTo = nil
                },
                onSticker: { sticker in
                    store.sendSticker(sticker, to: channelId, replyTo: replyTo)
                    replyTo = nil
                }
            )
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.open(channelId) }
        .onDisappear { store.close(channelId) }
        .sheet(item: $actionTarget) { msg in
            MessageActionsView(message: msg, onReply: { replyTo = msg })
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { await sendPhoto(item) }
        }
    }

    private var beginning: some View {
        VStack(spacing: 4) {
            if let channel, channel.guildId != nil {
                Image(systemName: "number")
                    .font(.title2)
                    .frame(width: 40, height: 40)
                    .background(Color.bubbleGray, in: Circle())
                Text("Welcome to \(title)").font(.headline).multilineTextAlignment(.center)
                if let topic = channel.topic, !topic.isEmpty {
                    Text(MarkdownRenderer.plain(topic)).font(.caption2).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).lineLimit(4)
                }
            } else if let channel {
                Avatar(url: store.avatarURL(for: channel), group: channel.isGroup, size: 40)
                Text(store.title(for: channel)).font(.headline).multilineTextAlignment(.center)
                Text("Start of conversation").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var typingIndicator: some View {
        let names = store.typingNames(channelId)
        if !names.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "ellipsis.bubble.fill").symbolEffect(.pulse)
                Text(names.count > 2 ? "Several people are typing" : names.joined(separator: ", ") + " typing")
                    .lineLimit(1)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
        }
    }

    private func send(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.send(text, to: channelId, replyTo: replyTo)
        replyTo = nil
    }

    private func sendPhoto(_ item: PhotosPickerItem) async {
        sendingPhoto = true
        defer { sendingPhoto = false; photo = nil }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        let jpeg = await Task.detached(priority: .userInitiated) { ImageEncoding.jpeg(from: data, maxPixel: 1600) }.value
        guard let jpeg else { return }
        store.send("", to: channelId, replyTo: replyTo, image: jpeg)
        replyTo = nil
    }
}

nonisolated enum ImageEncoding {
    static func jpeg(from data: Data, maxPixel: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
