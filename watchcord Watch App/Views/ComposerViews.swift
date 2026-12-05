import PhotosUI
import SwiftUI

/// Inline composer at the end of the conversation, laid out like Messages: glass "+" then a glass capsule field.
struct ComposerBar: View {
    @Environment(DiscordStore.self) private var store
    let channelId: Snowflake
    @Binding var replyTo: Message?
    let busy: Bool
    let onSend: (String) -> Void
    let onAttach: () -> Void

    private static let fieldHeight: CGFloat = 44
    private static let plusSize: CGFloat = 34

    /// Bottom-trailing corner follows the display's curve when scrolled to the end.
    private var fieldShape: ConcentricRectangle {
        let r = Self.fieldHeight / 2
        return ConcentricRectangle(
            topLeadingCorner: .fixed(r), topTrailingCorner: .fixed(r),
            bottomLeadingCorner: .fixed(r), bottomTrailingCorner: .concentric(minimum: .fixed(r))
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let replyTo { replyChip(replyTo) }
            if store.canSend(in: channelId) {
                inputRow
            } else {
                Label("You can't send messages here", systemImage: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
        .padding(.top, 6)
    }

    private var inputRow: some View {
        HStack(spacing: 6) {
            Button(action: onAttach) {
                Group {
                    if busy { ProgressView().controlSize(.small) } else { Image(systemName: "plus") }
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.plusSize, height: Self.plusSize)
                .glassEffect(.regular.interactive(), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel("Add photo, GIF or sticker")

            TextFieldLink(prompt: Text("Message")) {
                Text("Message")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: Self.fieldHeight, alignment: .leading)
                    .glassEffect(.regular.interactive(), in: fieldShape)
                    .contentShape(fieldShape)
            } onSubmit: { text in
                onSend(text)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Message")
        }
    }

    private func replyChip(_ msg: Message) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: 10))
            Text(store.authorName(msg)).font(.caption2.bold()).lineLimit(1)
            Spacer(minLength: 0)
            Button { replyTo = nil } label: {
                Image(systemName: "xmark.circle.fill").frame(width: 24, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 6)
    }
}

struct AttachSheet: View {
    @Environment(\.dismiss) private var dismiss
    let channelId: Snowflake
    @Binding var photo: PhotosPickerItem?
    let onGif: (GifResult) -> Void
    let onSticker: (StickerItem) -> Void

    var body: some View {
        NavigationStack {
            List {
                PhotosPicker(selection: $photo, matching: .images) {
                    AttachOption(title: "Photo", color: .blue) { Image(systemName: "photo.fill") }
                }
                NavigationLink {
                    GifPickerView { gif in onGif(gif); dismiss() }
                } label: {
                    AttachOption(title: "GIF", color: .pink) { Text("GIF").font(.system(size: 10, weight: .heavy)) }
                }
                NavigationLink {
                    StickerPickerView(channelId: channelId) { s in onSticker(s); dismiss() }
                } label: {
                    AttachOption(title: "Sticker", color: .orange) { Image(systemName: "face.smiling.inverse") }
                }
            }
            .navigationTitle("Add")
        }
        .onChange(of: photo) { _, item in
            if item != nil { dismiss() }
        }
    }
}

private struct AttachOption<Icon: View>: View {
    let title: String
    let color: Color
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 8) {
            icon
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: Circle())
            Text(title)
        }
    }
}

struct GifPickerView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case favorites, search, trending
        var id: Self { self }

        var title: String {
            switch self {
            case .favorites: "Favorites"
            case .search: "Search"
            case .trending: "Trending"
            }
        }

        var icon: String {
            switch self {
            case .favorites: "star.fill"
            case .search: "magnifyingglass"
            case .trending: "flame.fill"
            }
        }
    }

    @Environment(DiscordStore.self) private var store
    let onPick: (GifResult) -> Void

    @AppStorage("gifPickerMode") private var mode: Mode = .favorites
    @State private var query: String?
    @State private var results: [GifResult] = []
    @State private var loading = false
    @State private var failed = false

    private let columns = [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)]

    private var shown: [GifResult] { mode == .favorites ? store.favoriteGifs ?? [] : results }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                modePicker
                if mode == .search { searchField }
                status
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(shown) { gif in
                        Button { onPick(gif) } label: {
                            Color.bubbleGray
                                .frame(height: 66)
                                .overlay { RemoteImage(url: gif.previewURL, maxPixel: 160, contentMode: .fill) }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Send GIF")
                        .task { if mode == .favorites { await store.resolveGifPreview(gif) } }
                    }
                }
            }
        }
        .navigationTitle(mode == .search ? query ?? "Search" : mode.title)
        .task(id: "\(mode.rawValue)|\(query ?? "")") { await load() }
    }

    private var modePicker: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(Mode.allCases) { m in
                    let selected = mode == m
                    Button { mode = m } label: {
                        Image(systemName: m.icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(selected ? .white : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .glassEffect(selected ? .regular.tint(.blurple).interactive() : .regular.interactive(), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(m.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var searchField: some View {
        TextFieldLink(prompt: Text("Search GIFs")) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(query ?? "Search GIFs")
                    .foregroundStyle(query == nil ? .secondary : .primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .glassEffect(.regular.interactive(), in: Capsule())
            .contentShape(Capsule())
        } onSubmit: { text in
            let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
            query = q.isEmpty ? nil : q
        }
        .buttonStyle(.plain)
        .accessibilityLabel(query.map { "Search GIFs, \($0)" } ?? "Search GIFs")
    }

    @ViewBuilder private var status: some View {
        if loading && shown.isEmpty {
            ProgressView().padding(.top, 12)
        } else if failed && shown.isEmpty {
            message("Couldn't load GIFs")
        } else if !loading && shown.isEmpty {
            switch mode {
            case .favorites: message("No favorite GIFs yet. Star GIFs in Discord to see them here.")
            case .search: if query != nil { message("No GIFs found") }
            case .trending: message("No GIFs found")
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.top, 12)
    }

    private func load() async {
        failed = false
        if mode != .favorites { results = [] }
        if mode == .search && query == nil { loading = false; return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            switch mode {
            case .favorites:
                try await store.loadFavoriteGifs()
            case .search, .trending:
                guard let api = store.api else { throw APIError.unauthorized }
                results = try await api.gifs(query: mode == .search ? query : nil)
            }
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}

struct StickerPickerView: View {
    @Environment(DiscordStore.self) private var store
    let channelId: Snowflake
    let onPick: (StickerItem) -> Void

    @State private var loaded = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    var body: some View {
        let sections = store.stickerSections(for: channelId)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if sections.isEmpty {
                    Group {
                        if loaded { Text("No stickers available").font(.footnote).foregroundStyle(.secondary) } else { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
                }
                ForEach(sections) { section in
                    Text(section.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 4)
                        .padding(.top, 4)
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(section.stickers) { s in
                            Button { onPick(s) } label: {
                                RemoteImage(url: s.thumbURL, maxPixel: 120)
                                    .frame(width: 50, height: 50)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(s.name)
                        }
                    }
                }
            }
        }
        .navigationTitle("Stickers")
        .task {
            await store.loadStickerPacks()
            loaded = true
        }
    }
}
