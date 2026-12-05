import SwiftUI

struct ChannelListView: View {
    @Environment(DiscordStore.self) private var store
    @Binding var tab: HomeTab
    @State private var search = ""

    private var channels: [DiscordChannel] {
        let all = store.sortedChannels
        guard !search.isEmpty else { return all }
        return all.filter { store.title(for: $0).localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if store.channels.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowBackground(Color.clear)
            }
            ForEach(channels) { ch in
                NavigationLink(value: ch.id) {
                    ChannelRow(channel: ch)
                }
                .swipeActions(edge: .trailing) {
                    let muted = store.mutedChannels.contains(ch.id)
                    Button {
                        if muted { store.mutedChannels.remove(ch.id) } else { store.mutedChannels.insert(ch.id) }
                    } label: {
                        Image(systemName: muted ? "bell" : "bell.slash")
                    }
                    .tint(muted ? .indigo : .gray)
                }
            }
        }
        .searchable(text: $search, prompt: "Search DMs")
        .navigationTitle("DMs")
        .refreshable { store.reconnect() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink { SettingsView() } label: {
                    StatusDot(status: store.status)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { withAnimation { tab = .servers } } label: { ServersButton() }
            }
        }
    }
}

struct StatusDot: View {
    let status: ConnectionStatus

    var color: Color {
        switch status {
        case .live: .green
        case .polling: .yellow
        case .connecting: .orange
        case .offline: .red
        }
    }

    var body: some View {
        BadgedIcon(systemName: "gearshape.fill", badge: color, corner: .bottomTrailing)
            .accessibilityLabel("Settings, \(status.label)")
    }
}

/// A toolbar glyph with a status dot cut into its corner. The dot stays inside the frame so the
/// glass button can't clip it, and the cutout keeps it from sitting on top of the glyph's lines.
struct BadgedIcon: View {
    let systemName: String
    let badge: Color?
    var corner: Alignment = .bottomTrailing

    private let size: CGFloat = 24
    private let dot: CGFloat = 7
    private let gap: CGFloat = 1.5

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .frame(width: size, height: size)
            .mask {
                Rectangle()
                    .overlay(alignment: corner) {
                        if badge != nil {
                            Circle().frame(width: dot + gap * 2, height: dot + gap * 2).blendMode(.destinationOut)
                        }
                    }
                    .compositingGroup()
            }
            .overlay(alignment: corner) {
                if let badge { Circle().fill(badge).frame(width: dot, height: dot).padding(gap) }
            }
            .compositingGroup()
    }
}

struct ChannelRow: View {
    @Environment(DiscordStore.self) private var store
    let channel: DiscordChannel

    var body: some View {
        let unread = store.isUnread(channel)
        let muted = store.mutedChannels.contains(channel.id)
        HStack(spacing: 8) {
            Avatar(url: store.avatarURL(for: channel), group: channel.isGroup, size: 30)
                .overlay(alignment: .topLeading) {
                    if unread && !muted {
                        Circle().fill(.white).frame(width: 8, height: 8).offset(x: -3, y: -1)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let other = store.dmRecipient(channel) { PresenceDot(status: store.status(other), size: 10) }
                }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(store.title(for: channel))
                        .font(.system(.body, weight: unread ? .bold : .regular))
                        .lineLimit(1)
                    if muted {
                        Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                subtitle
                    .font(.caption2)
                    .foregroundStyle(unread ? .primary : .secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var subtitle: some View {
        let typers = store.typingNames(channel.id)
        if !typers.isEmpty {
            Text("typing…").italic().foregroundStyle(.indigo)
        } else if let p = store.previews[channel.id] {
            let who: String = p.authorId == store.me?.id ? "You: " : (channel.isGroup ? "\(store.name(forUserId: p.authorId) ?? "?"): " : "")
            Text(who + p.text)
        } else if let last = channel.lastMessageId {
            Text(SnowflakeUtil.date(last), format: .relative(presentation: .named))
        } else if channel.isGroup {
            Text("\(channel.recipientIds.count + 1) members")
        }
    }
}

struct Avatar: View {
    let url: URL?
    var group: Bool = false
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let url {
                RemoteImage(url: url, maxPixel: Int(size * 2), contentMode: .fill)
            } else {
                ZStack {
                    Color.indigo
                    Image(systemName: group ? "person.2.fill" : "person.fill")
                        .font(.system(size: size * 0.45))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
