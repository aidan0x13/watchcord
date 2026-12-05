import SwiftUI

struct ProfileView: View {
    @Environment(DiscordStore.self) private var store
    let route: ProfileRoute

    @State private var profile: UserProfile?
    @State private var note: String?
    @State private var loadFailed = false
    @State private var openedDM: Snowflake?
    @State private var busy = false
    @State private var actionError: String?

    private var userId: Snowflake { route.userId }
    private var isMe: Bool { userId == store.me?.id }
    private var user: DiscordUser? { store.users[userId] ?? profile?.user.asUser }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                header
                actions
                ForEach(Array((store.presence(userId)?.activities ?? []).filter { !$0.isCustomStatus }.enumerated()), id: \.offset) { _, a in
                    ActivityCard(activity: a)
                }
                DevicesCard(userId: userId)
                if let bio = profile?.bio {
                    ProfileCard("About Me") { MarkdownText(content: bio).font(.system(size: 13)) }
                }
                if let note, !note.isEmpty {
                    ProfileCard("Note") { Text(note).font(.system(size: 13)) }
                }
                rolesCard
                infoCard
                mutualServers
                mutualFriends
                connections
                if loadFailed && profile == nil {
                    Text("Couldn't load the full profile. Discord only shows profiles of friends and people in your servers.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 2)
        }
        .navigationTitle { Text(user.map(store.name(for:)) ?? "Profile").foregroundStyle(.white) }
        .toolbarForegroundStyle(.white, for: .navigationBar)
        .navigationDestination(item: $openedDM) { id in ConversationView(channelId: id) }
        .task(id: userId) { await load() }
    }

    private func load() async {
        if let cached = store.profileCache["\(userId)|\(route.guildId ?? "")"] { profile = cached }
        do {
            let p = try await store.profile(userId, guildId: route.guildId, refresh: true)
            profile = p
            if !isMe, store.presence(userId) == nil, let gid = route.guildId ?? p.mutualGuilds.first?.id {
                store.requestPresence(userId, guildId: gid)
            }
        } catch {
            if profile == nil { loadFailed = true }
        }
        if !isMe { note = try? await store.api?.note(userId) }
    }

    // MARK: Header

    // Discord's layout: avatar on the left overlapping the banner, status in a thought bubble beside it.
    private static let bannerHeight: CGFloat = 64
    private static let avatarSize: CGFloat = 58

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .topLeading) {
                banner
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.bannerHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                if let user {
                    Avatar(url: user.avatarURL(size: 160), size: Self.avatarSize)
                        .overlay(Circle().stroke(.black, lineWidth: 3))
                        .overlay(alignment: .bottomTrailing) {
                            PresenceDot(status: store.status(userId), size: 16).offset(x: -1, y: -1)
                        }
                        .offset(x: 6, y: Self.bannerHeight - Self.avatarSize / 2)
                }
                if let custom = store.presence(userId)?.customStatus, custom.state?.isEmpty == false || custom.emoji != nil {
                    ThoughtBubble(activity: custom)
                }
            }
            .frame(height: Self.bannerHeight + Self.avatarSize / 2 + 2, alignment: .top)
            // Room for a two-line status bubble rising above the banner.
            .padding(.top, 10)

            if let user {
                HStack(spacing: 4) {
                    Text(store.name(for: user))
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if user.bot == true { BotTag() }
                }
                Text(([("@" + user.username)] + [profile?.pronouns].compactMap { $0 }).joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let nick = profile?.member?.nick, route.guildId != nil, nick != store.name(for: user) {
                    Text("Server nickname: \(nick)").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let badges = profile?.badges, !badges.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(badges) { b in
                        RemoteImage(url: b.iconURL, maxPixel: 48)
                            .frame(width: 18, height: 18)
                            .accessibilityLabel(b.description)
                    }
                }
                .padding(4)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var banner: some View {
        if let url = profile?.bannerURL {
            RemoteImage(url: url, maxPixel: 400, contentMode: .fill)
        } else if let colors = profile?.themeColors {
            LinearGradient(colors: colors.map(Color.init(rgb:)), startPoint: .top, endPoint: .bottom)
        } else if let accent = profile?.accentColor {
            Color(rgb: accent)
        } else {
            Color.blurple.opacity(0.6)
        }
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        if !isMe {
            let relation = store.relationships[userId]?.type
            VStack(spacing: 4) {
                if let dm = store.existingDM(with: userId) {
                    if dm.id != route.sourceChannel {
                        NavigationLink(value: dm.id) { actionLabel("Message", "bubble.left.fill") }
                            .buttonStyle(.plain)
                    }
                } else {
                    Button { run { openedDM = try await store.openDM(with: userId) } } label: {
                        actionLabel("Message", "bubble.left.fill")
                    }
                    .buttonStyle(.plain)
                }
                switch relation {
                case 3:
                    HStack(spacing: 4) {
                        Button { run { try await store.acceptFriend(userId) } } label: { actionLabel("Accept", "checkmark", tint: .green) }
                        Button { run { try await store.removeRelationship(userId) } } label: { actionLabel("Ignore", "xmark", tint: .gray) }
                    }
                    .buttonStyle(.plain)
                case 4:
                    Button { run { try await store.removeRelationship(userId) } } label: {
                        actionLabel("Cancel Request", "person.badge.clock", tint: .gray)
                    }
                    .buttonStyle(.plain)
                case nil where user?.bot != true:
                    Button { run { try await store.acceptFriend(userId) } } label: {
                        actionLabel("Add Friend", "person.badge.plus", tint: .green)
                    }
                    .buttonStyle(.plain)
                default:
                    EmptyView()
                }
                if let actionError {
                    Text(actionError).font(.caption2).foregroundStyle(.red).multilineTextAlignment(.center)
                }
            }
            .disabled(busy)
        }
    }

    private func actionLabel(_ title: String, _ icon: String, tint: Color = .blurple) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(tint, in: Capsule())
            .contentShape(Capsule())
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        actionError = nil
        Task {
            do { try await work() } catch { actionError = error.localizedDescription }
            busy = false
        }
    }

    // MARK: Details

    @ViewBuilder private var rolesCard: some View {
        if let gid = route.guildId, let guild = store.guilds[gid], let ids = profile?.member?.roles {
            let set = Set(ids)
            let roles = guild.roles.filter { set.contains($0.id) && $0.id != gid }.sorted { $0.position > $1.position }
            if !roles.isEmpty {
                ProfileCard("Roles") {
                    FlowLayout(spacing: 4) {
                        ForEach(roles) { r in
                            HStack(spacing: 3) {
                                Circle().fill(r.color == 0 ? Color.gray : Color(rgb: r.color)).frame(width: 7, height: 7)
                                Text(r.name).font(.system(size: 11)).lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.08), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    private var infoCard: some View {
        ProfileCard("Member Since") {
            VStack(alignment: .leading, spacing: 4) {
                infoRow("Discord", SnowflakeUtil.date(userId))
                if let gid = route.guildId, let joined = DiscordDate.parse(profile?.member?.joinedAt) {
                    infoRow(store.guilds[gid]?.name ?? "Server", joined)
                }
                if let since = DiscordDate.parse(store.relationships[userId]?.since), store.isFriend(userId) {
                    infoRow("Friends", since)
                }
                if let nitro = DiscordDate.parse(profile?.premiumSince) { infoRow("Nitro", nitro) }
                if let boost = DiscordDate.parse(profile?.premiumGuildSince) { infoRow("Boosting", boost) }
            }
        }
    }

    private func infoRow(_ label: String, _ date: Date) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            Text(date, format: .dateTime.month(.abbreviated).day().year())
        }
        .font(.system(size: 12))
    }

    @ViewBuilder private var mutualServers: some View {
        let mutual = (profile?.mutualGuilds ?? []).compactMap { m in store.guilds[m.id].map { ($0, m.nick) } }
        if !mutual.isEmpty {
            ProfileCard("Mutual Servers — \(mutual.count)") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(mutual.prefix(12), id: \.0.id) { guild, nick in
                        NavigationLink(value: AppRoute.guild(guild.id)) {
                            HStack(spacing: 6) {
                                GuildIcon(guild: guild, size: 22)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(guild.name).font(.system(size: 13)).lineLimit(1)
                                    if let nick { Text(nick).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var mutualFriends: some View {
        if let friends = profile?.mutualFriends, !friends.isEmpty {
            ProfileCard("Mutual Friends — \(profile?.mutualFriendsCount ?? friends.count)") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(friends.prefix(12)) { f in
                        NavigationLink(value: AppRoute.profile(ProfileRoute(userId: f.id))) {
                            HStack(spacing: 6) {
                                UserAvatar(user: store.users[f.id] ?? f, size: 22)
                                Text(store.name(for: store.users[f.id] ?? f)).font(.system(size: 13)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var connections: some View {
        if let list = profile?.connections, !list.isEmpty {
            ProfileCard("Connections") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(list, id: \.self) { c in
                        HStack(spacing: 4) {
                            Text(Self.connectionName(c.type)).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Text(c.name).lineLimit(1)
                            if c.verified == true {
                                Image(systemName: "checkmark.seal.fill").foregroundStyle(Color.blurple).font(.system(size: 10))
                            }
                        }
                        .font(.system(size: 12))
                    }
                }
            }
        }
    }

    private static func connectionName(_ type: String) -> String {
        switch type {
        case "twitter": "X"
        case "github": "GitHub"
        case "youtube": "YouTube"
        case "tiktok": "TikTok"
        case "playstation": "PlayStation"
        case "battlenet": "Battle.net"
        case "epicgames": "Epic Games"
        case "riotgames": "Riot Games"
        case "leagueoflegends": "League"
        case "paypal": "PayPal"
        case "ebay": "eBay"
        default: type.capitalized
        }
    }
}

// MARK: - Pieces

struct ProfileCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.bubbleGray, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct BotTag: View {
    var body: some View {
        Text("APP")
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.blurple, in: RoundedRectangle(cornerRadius: 3))
    }
}

/// Custom status drawn as Discord's thought bubble: two shrinking circles trailing up from the avatar.
/// Lives in the header's top-leading ZStack, so offsets are relative to the banner's corner.
struct ThoughtBubble: View {
    let activity: Activity

    private static let fill = Color(white: 0.17)
    private static let stroke = Color.white.opacity(0.14)

    var body: some View {
        ZStack(alignment: .topLeading) {
            puff(5).offset(x: 57, y: 41)
            puff(9).offset(x: 62, y: 31)
            bubble
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 70)
                .padding(.trailing, 2)
                // Grows upward from just above the larger puff.
                .frame(height: 34, alignment: .bottomLeading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Status: \(activity.state ?? activity.emoji?.name ?? "")")
    }

    private func puff(_ size: CGFloat) -> some View {
        Circle().fill(Self.fill).overlay(Circle().stroke(Self.stroke, lineWidth: 1)).frame(width: size, height: size)
    }

    private var bubble: some View {
        HStack(spacing: 4) {
            if let e = activity.emoji {
                if let url = e.imageURL { RemoteImage(url: url, maxPixel: 40).frame(width: 15, height: 15) }
                else if let n = e.name { Text(n).font(.system(size: 13)) }
            }
            if let s = activity.state, !s.isEmpty {
                Text(s)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Self.fill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Self.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
    }
}

struct ActivityCard: View {
    let activity: Activity

    private var title: String {
        switch activity.type {
        case 0: "Playing"
        case 1: "Streaming"
        case 2: "Listening to \(activity.name)"
        case 3: "Watching"
        case 5: "Competing in"
        default: "Activity"
        }
    }

    private var fallbackIcon: String {
        switch activity.type {
        case 1: "dot.radiowaves.left.and.right"
        case 2: "music.note"
        case 3: "play.rectangle.fill"
        case 5: "trophy.fill"
        default: "gamecontroller.fill"
        }
    }

    var body: some View {
        ProfileCard(title) {
            HStack(alignment: .top, spacing: 8) {
                artwork
                VStack(alignment: .leading, spacing: 1) {
                    Text(activity.type == 2 ? (activity.details ?? activity.name) : activity.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                    if activity.type != 2, let d = activity.details { Text(d).font(.system(size: 11)).lineLimit(2) }
                    if let s = activity.state {
                        Text(activity.type == 2 ? "by \(s)" : s).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if activity.type == 2, let album = activity.assets?.largeText {
                        Text(album).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            timing
        }
    }

    @ViewBuilder private var artwork: some View {
        if let url = activity.imageURL(activity.assets?.largeImage) {
            RemoteImage(url: url, maxPixel: 120, contentMode: .fill)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if let small = activity.imageURL(activity.assets?.smallImage) {
                        RemoteImage(url: small, maxPixel: 40, contentMode: .fill)
                            .frame(width: 15, height: 15)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.bubbleGray, lineWidth: 2))
                            .offset(x: 4, y: 4)
                    }
                }
        } else {
            Image(systemName: fallbackIcon)
                .font(.system(size: 18))
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    @ViewBuilder private var timing: some View {
        if let start = activity.timestamps?.startDate, let end = activity.timestamps?.endDate, end > start {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(.white)
        } else if let start = activity.timestamps?.startDate {
            HStack(spacing: 3) {
                Text(start, style: .timer).monospacedDigit()
                Text("elapsed")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }
}

/// Every device a user is connected on and whether it's active, like Vencord's platform indicators.
struct DevicesCard: View {
    @Environment(DiscordStore.self) private var store
    let userId: Snowflake

    var body: some View {
        ProfileCard("Devices") {
            if userId == store.me?.id {
                mySessions
            } else {
                otherDevices
            }
        }
    }

    @ViewBuilder private var mySessions: some View {
        let list = store.sessions.filter { $0.sessionId != "all" }
        if list.isEmpty {
            Text("Waiting for session info…").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(list) { s in
                    let client = PresenceStyle.platformName(s.clientInfo.client ?? "web")
                    let os = PresenceStyle.osName(s.clientInfo.os)
                    let isThis = s.sessionId == store.currentSessionId
                    // Discord marks a session idle once that device goes unused.
                    let active = s.active ?? (s.status != "idle")
                    deviceRow(
                        icon: isThis ? "applewatch" : PresenceStyle.sessionIcon(s),
                        title: isThis ? "This Watch" : [client, os].compactMap { $0 }.joined(separator: " · "),
                        status: s.status,
                        detail: active ? "Active" : "Inactive"
                    )
                }
            }
        }
    }

    @ViewBuilder private var otherDevices: some View {
        let status = store.status(userId)
        if let client = store.presence(userId)?.clientStatus, !client.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(ClientStatus.platforms, id: \.self) { p in
                    if let s = client.status(for: p) {
                        deviceRow(icon: PresenceStyle.platformIcon(p), title: PresenceStyle.platformName(p), status: s,
                                  detail: s == "idle" ? "Inactive" : "Active")
                    } else if ["desktop", "mobile", "web"].contains(p) {
                        deviceRow(icon: PresenceStyle.platformIcon(p), title: PresenceStyle.platformName(p), status: "offline",
                                  detail: "Not connected")
                            .opacity(0.5)
                    }
                }
            }
        } else if status == "unknown" {
            Text("Discord only shares status with friends and people in your servers.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        } else {
            Text("Offline on every device").font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func deviceRow(icon: String, title: String, status: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(PresenceStyle.color(status))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(status == "offline" ? detail : "\(PresenceStyle.label(status)) · \(detail)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            PresenceDot(status: status, size: 8)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Group DM info

struct GroupInfoView: View {
    @Environment(DiscordStore.self) private var store
    let channelId: Snowflake

    var body: some View {
        let channel = store.channel(channelId)
        let members = ([store.me].compactMap { $0 } + (channel.map(store.recipients) ?? []))
        List {
            if let channel {
                VStack(spacing: 4) {
                    Avatar(url: store.avatarURL(for: channel), group: true, size: 52)
                    Text(store.title(for: channel))
                        .font(.headline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Text("\(members.count) members").font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)

                Toggle("Mute", isOn: Binding(
                    get: { store.mutedChannels.contains(channelId) },
                    set: { if $0 { store.mutedChannels.insert(channelId) } else { store.mutedChannels.remove(channelId) } }
                ))
            }
            Section("Members") {
                ForEach(members) { u in
                    NavigationLink(value: AppRoute.profile(ProfileRoute(userId: u.id, sourceChannel: channelId))) {
                        HStack(spacing: 0) {
                            UserRow(user: u, note: u.id == store.me?.id ? "You" : nil)
                            if u.id == channel?.ownerId {
                                Image(systemName: "crown.fill").font(.caption2).foregroundStyle(.yellow)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle { Text("Group").foregroundStyle(.white) }
    }
}
