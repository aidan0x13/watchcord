import SwiftUI

struct GuildListView: View {
    @Environment(DiscordStore.self) private var store
    @State private var search = ""

    private var guilds: [DiscordGuild] {
        let all = store.sortedGuilds
        guard !search.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let badges = store.guildBadges
        List {
            if store.guilds.isEmpty {
                if store.status == .live {
                    Text("No servers").foregroundStyle(.secondary).listRowBackground(Color.clear)
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                }
            }
            ForEach(guilds) { guild in
                NavigationLink(value: AppRoute.guild(guild.id)) {
                    GuildRow(guild: guild, badge: badges[guild.id] ?? GuildBadge())
                }
                .swipeActions(edge: .trailing) {
                    MuteButton(id: guild.id)
                }
            }
        }
        .searchable(text: $search, prompt: "Search servers")
        .navigationTitle("Servers")
        .refreshable { store.reconnect() }
    }
}

struct GuildRow: View {
    @Environment(DiscordStore.self) private var store
    let guild: DiscordGuild
    let badge: GuildBadge

    var body: some View {
        let muted = store.isGuildMuted(guild.id)
        let unread = badge.unread && !muted
        HStack(spacing: 8) {
            GuildIcon(guild: guild, size: 30)
                .overlay(alignment: .topLeading) {
                    if unread { Circle().fill(.white).frame(width: 8, height: 8).offset(x: -3, y: -1) }
                }
            Text(guild.name)
                .font(.system(.body, weight: unread ? .bold : .regular))
                .foregroundStyle(muted && badge.mentions == 0 ? .secondary : .primary)
                .lineLimit(2)
            Spacer(minLength: 0)
            if muted {
                Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary)
            }
            MentionBadge(count: badge.mentions)
        }
        .padding(.vertical, 2)
    }
}

struct GuildChannelsView: View {
    @Environment(DiscordStore.self) private var store
    let guildId: Snowflake

    var body: some View {
        let sections = store.channelSections(guildId)
        List {
            if sections.isEmpty {
                Text("No channels you can view").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.channels) { ch in
                        NavigationLink(value: ch.id) { GuildChannelRow(channel: ch) }
                            .swipeActions(edge: .trailing) { MuteButton(id: ch.id) }
                    }
                } header: {
                    if let name = section.category?.name { Text(name.uppercased()).lineLimit(1) }
                }
            }
        }
        .navigationTitle(store.guilds[guildId]?.name ?? "Server")
    }
}

struct GuildChannelRow: View {
    @Environment(DiscordStore.self) private var store
    let channel: DiscordChannel

    var body: some View {
        let muted = store.isMuted(channel)
        let unread = store.isUnread(channel) && !muted
        let mentions = store.mentionCounts[channel.id] ?? 0
        HStack(spacing: 5) {
            Image(systemName: channel.type == ChannelType.announcement.rawValue ? "megaphone.fill" : "number")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(channel.name ?? "channel")
                .font(.system(.body, weight: unread ? .semibold : .regular))
                .foregroundStyle(unread || mentions > 0 ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if muted {
                Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary)
            }
            MentionBadge(count: mentions)
        }
    }
}

struct GuildIcon: View {
    let guild: DiscordGuild
    var size: CGFloat = 30

    var body: some View {
        Group {
            if let url = guild.iconURL {
                RemoteImage(url: url, maxPixel: Int(size * 2), contentMode: .fill)
            } else {
                ZStack {
                    Color.blurple
                    Text(guild.acronym)
                        .font(.system(size: size * 0.36, weight: .semibold))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .foregroundStyle(.white)
                        .padding(2)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
    }
}

struct MentionBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: 11, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(.red, in: Capsule())
                .accessibilityLabel("\(count) mentions")
        }
    }
}

/// Swipe action toggling the app-local mute for a channel or server.
struct MuteButton: View {
    @Environment(DiscordStore.self) private var store
    let id: Snowflake

    var body: some View {
        let muted = store.mutedChannels.contains(id)
        Button {
            if muted { store.mutedChannels.remove(id) } else { store.mutedChannels.insert(id) }
        } label: {
            Image(systemName: muted ? "bell" : "bell.slash")
        }
        .tint(muted ? .indigo : .gray)
    }
}

/// Toolbar entry into the server list, badged with total mentions.
struct ServersButton: View {
    @Environment(DiscordStore.self) private var store

    var body: some View {
        let mentions = store.guildBadges.values.reduce(0) { $0 + $1.mentions }
        Image(systemName: "square.grid.2x2.fill")
            .overlay(alignment: .topTrailing) {
                if mentions > 0 {
                    Circle().fill(.red).frame(width: 7, height: 7)
                        .overlay(Circle().stroke(.black, lineWidth: 1.5))
                        .offset(x: 2, y: -2)
                }
            }
            .accessibilityLabel(mentions > 0 ? "Servers, \(mentions) mentions" : "Servers")
    }
}
