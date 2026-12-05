import SwiftUI

// MARK: - Presence styling

enum PresenceStyle {
    static func color(_ status: String) -> Color {
        switch status {
        case "online": Color(rgb: 0x23A55A)
        case "idle": Color(rgb: 0xF0B232)
        case "dnd": Color(rgb: 0xF23F43)
        case "streaming": Color(rgb: 0x9146FF)
        default: Color(rgb: 0x80848E)
        }
    }

    static func label(_ status: String) -> String {
        switch status {
        case "online": "Online"
        case "idle": "Idle"
        case "dnd": "Do Not Disturb"
        case "offline", "invisible": "Offline"
        default: "Unknown"
        }
    }

    static func platformName(_ platform: String) -> String {
        switch platform {
        case "desktop": "Desktop"
        case "mobile": "Mobile"
        case "web": "Web"
        case "embedded": "Console"
        case "vr": "VR"
        default: platform.capitalized
        }
    }

    static func platformIcon(_ platform: String) -> String {
        switch platform {
        case "desktop": "desktopcomputer"
        case "mobile": "iphone"
        case "embedded": "gamecontroller.fill"
        case "vr": "visionpro"
        default: "globe"
        }
    }

    static func osName(_ os: String?) -> String? {
        switch os {
        case "windows": "Windows"
        case "osx": "macOS"
        case "linux": "Linux"
        case "android": "Android"
        case "ios": "iOS"
        case "playstation": "PlayStation"
        case "xbox": "Xbox"
        default: nil
        }
    }

    static func sessionIcon(_ s: SessionInfo) -> String {
        switch s.clientInfo.os {
        case "windows": "pc"
        case "osx": s.clientInfo.client == "web" ? "globe" : "laptopcomputer"
        case "linux": "desktopcomputer"
        case "ios", "android": "iphone"
        case "playstation", "xbox": "gamecontroller.fill"
        default: platformIcon(s.clientInfo.client ?? "web")
        }
    }
}

/// The colored status pip drawn on avatars. Hidden when the status is unknown.
struct PresenceDot: View {
    let status: String
    var size: CGFloat = 10

    var body: some View {
        if status != "unknown" {
            Circle()
                .fill(PresenceStyle.color(status))
                .frame(width: size, height: size)
                .overlay(Circle().stroke(.black, lineWidth: size * 0.22))
                .accessibilityLabel(PresenceStyle.label(status))
        }
    }
}

struct UserAvatar: View {
    @Environment(DiscordStore.self) private var store
    let user: DiscordUser
    var size: CGFloat = 30
    var showsStatus = true

    var body: some View {
        Avatar(url: user.avatarURL(size: Int(size * 2)), size: size)
            .overlay(alignment: .bottomTrailing) {
                if showsStatus { PresenceDot(status: store.status(user.id), size: max(8, size * 0.32)) }
            }
    }
}

/// Vencord-style row of the platforms a user is connected on, tinted by each one's status.
struct PlatformIcons: View {
    let clientStatus: ClientStatus

    var body: some View {
        HStack(spacing: 3) {
            ForEach(ClientStatus.platforms, id: \.self) { p in
                if let s = clientStatus.status(for: p) {
                    Image(systemName: PresenceStyle.platformIcon(p))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(PresenceStyle.color(s))
                        .accessibilityLabel("\(PresenceStyle.platformName(p)), \(PresenceStyle.label(s))")
                }
            }
        }
    }
}

/// Custom status, else the current activity, else the status name.
struct PresenceSubtitle: View {
    @Environment(DiscordStore.self) private var store
    let userId: Snowflake

    var body: some View {
        let presence = store.presence(userId)
        if let custom = presence?.customStatus, custom.state?.isEmpty == false || custom.emoji != nil {
            HStack(spacing: 3) {
                if let e = custom.emoji {
                    if let url = e.imageURL { RemoteImage(url: url, maxPixel: 32).frame(width: 12, height: 12) }
                    else if let n = e.name { Text(n) }
                }
                if let s = custom.state { Text(s) }
            }
        } else if let activity = presence?.mainActivity {
            Text(activity.headline)
        } else {
            Text(PresenceStyle.label(store.status(userId)))
        }
    }
}

// MARK: - Users tab

struct UsersView: View {
    @Environment(DiscordStore.self) private var store
    @State private var search = ""

    private func matches(_ u: DiscordUser) -> Bool {
        search.isEmpty || store.name(for: u).localizedCaseInsensitiveContains(search) || u.username.localizedCaseInsensitiveContains(search)
    }

    var body: some View {
        let friends = store.friends.filter(matches)
        let online = friends.filter { store.status($0.id) != "offline" }
        let offline = friends.filter { store.status($0.id) == "offline" }
        let incoming = store.incomingRequests.filter(matches)
        let outgoing = store.outgoingRequests.filter(matches)
        List {
            if let me = store.me, search.isEmpty {
                NavigationLink(value: AppRoute.profile(ProfileRoute(userId: me.id))) {
                    UserRow(user: me, note: "You")
                }
            }
            if store.relationships.isEmpty {
                Group {
                    if store.status == .live {
                        Text("No friends yet").foregroundStyle(.secondary)
                    } else {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                }
                .listRowBackground(Color.clear)
            }
            if !incoming.isEmpty {
                Section("Requests — \(incoming.count)") {
                    ForEach(incoming) { u in link(u, note: "Wants to be friends") }
                }
            }
            if !online.isEmpty {
                Section("Online — \(online.count)") {
                    ForEach(online) { u in link(u) }
                }
            }
            if !offline.isEmpty {
                Section("Offline — \(offline.count)") {
                    ForEach(offline) { u in link(u) }
                }
            }
            if !outgoing.isEmpty {
                Section("Pending — \(outgoing.count)") {
                    ForEach(outgoing) { u in link(u, note: "Request sent") }
                }
            }
        }
        .searchable(text: $search, prompt: "Search friends")
        .navigationTitle("Users")
    }

    private func link(_ u: DiscordUser, note: String? = nil) -> some View {
        NavigationLink(value: AppRoute.profile(ProfileRoute(userId: u.id))) {
            UserRow(user: u, note: note)
        }
    }
}

struct UserRow: View {
    @Environment(DiscordStore.self) private var store
    let user: DiscordUser
    var note: String? = nil

    var body: some View {
        let status = store.status(user.id)
        HStack(spacing: 8) {
            UserAvatar(user: user, size: 30)
                .opacity(status == "offline" ? 0.55 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.name(for: user))
                    .foregroundStyle(status == "offline" ? .secondary : .primary)
                    .lineLimit(1)
                Group {
                    if let note { Text(note) } else { PresenceSubtitle(userId: user.id) }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let p = store.presence(user.id) { PlatformIcons(clientStatus: p.clientStatus) }
        }
        .padding(.vertical, 2)
    }
}
