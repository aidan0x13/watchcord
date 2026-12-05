import SwiftUI

struct RootView: View {
    @Environment(DiscordStore.self) private var store

    var body: some View {
        if store.token == nil || store.authFailed {
            OnboardingView()
        } else {
            NavigationStack {
                ChannelListView()
                    .navigationDestination(for: Snowflake.self) { id in
                        ConversationView(channelId: id)
                    }
                    .navigationDestination(for: AppRoute.self) { route in
                        switch route {
                        case .servers: GuildListView()
                        case .guild(let id): GuildChannelsView(guildId: id)
                        }
                    }
            }
        }
    }
}

struct OnboardingView: View {
    @Environment(DiscordStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: store.authFailed ? "exclamationmark.triangle.fill" : "iphone.and.arrow.forward")
                    .font(.title)
                    .foregroundStyle(store.authFailed ? .orange : .indigo)
                Text(store.authFailed ? "Token rejected" : "Set up on iPhone")
                    .font(.headline)
                Text(store.authFailed
                     ? "Discord didn't accept the token. Paste a fresh one in the iPhone app."
                     : "Open watchcord on your iPhone and paste your Discord token. It syncs here automatically.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Fetch from iPhone") { store.tokenSync.requestFromPhone() }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                if store.authFailed {
                    Button("Sign Out", role: .destructive) { store.signOut() }
                }
            }
            .padding(.horizontal, 4)
        }
    }
}
