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
    /// Bumped to rebuild the composer if its text input gets wedged.
    @State private var composerEpoch = 0
    @Environment(\.scenePhase) private var scenePhase
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.35, bounce: 0.15)))
    private var timeDrag: CGFloat = 0

    private var channel: DiscordChannel? { store.channel(channelId) }
    private var list: [Message] { store.messages[channelId] ?? [] }
    private var title: String {
        guard let channel else { return "" }
        return channel.guildId != nil ? "#\(channel.name ?? "")" : store.title(for: channel)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 4) {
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
                }

                // Outside the lazy stack so new messages can't recycle it mid-input.
                typingIndicator
                ComposerBar(
                    channelId: channelId,
                    replyTo: $replyTo,
                    busy: sendingPhoto,
                    onSend: send,
                    onAttach: { showAttach = true }
                )
                .id(composerEpoch)
            }
            .padding(.horizontal, 2)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .environment(\.timeReveal, timeDrag)
        // Swipe and hold left to see when each message was sent, like Messages.
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .updating($timeDrag) { value, state, _ in
                    let dx = -value.translation.width
                    // Only claim mostly-horizontal drags so vertical scrolling stays untouched.
                    guard state > 0 || dx > abs(value.translation.height) * 1.3 else { return }
                    state = TimeReveal.offset(forDrag: dx)
                }
        )
        .sheet(isPresented: $showAttach, onDismiss: resetComposer) {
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
        .navigationTitle { Text(title).foregroundStyle(.white) }
        .toolbarForegroundStyle(.white, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let route = infoRoute, let channel {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: route) {
                        Avatar(url: store.avatarURL(for: channel), group: channel.isGroup, size: 34)
                            .overlay(alignment: .bottomTrailing) {
                                if let other = store.dmRecipient(channel) { PresenceDot(status: store.status(other), size: 10) }
                            }
                            .contentShape(Circle())
                    }
                    // An explicit style keeps the toolbar from wrapping the avatar in a glass circle.
                    .buttonStyle(.plain)
                    .accessibilityLabel(channel.isGroup ? "Group info" : "View profile")
                }
            }
        }
        .onAppear { store.open(channelId) }
        .onDisappear { store.close(channelId) }
        .sheet(item: $actionTarget, onDismiss: resetComposer) { msg in
            MessageActionsView(message: msg, onReply: { replyTo = msg })
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { resetComposer() }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { await sendPhoto(item) }
        }
    }

    /// DMs open the other person's profile; groups open the member list.
    private var infoRoute: AppRoute? {
        guard let channel, channel.isPrivate else { return nil }
        if channel.isGroup { return .groupInfo(channelId) }
        return store.dmRecipient(channel).map { .profile(ProfileRoute(userId: $0, sourceChannel: channelId)) }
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
                Group {
                    if let route = infoRoute {
                        NavigationLink(value: route) { dmHeader(channel) }.buttonStyle(.plain)
                    } else {
                        dmHeader(channel)
                    }
                }
                Text("Start of conversation").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private func dmHeader(_ channel: DiscordChannel) -> some View {
        VStack(spacing: 4) {
            Avatar(url: store.avatarURL(for: channel), group: channel.isGroup, size: 40)
            Text(store.title(for: channel)).font(.headline).foregroundStyle(.white).multilineTextAlignment(.center)
        }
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

    private func resetComposer() { composerEpoch += 1 }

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
