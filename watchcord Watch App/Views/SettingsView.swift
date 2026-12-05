import SwiftUI

struct SettingsView: View {
    @Environment(DiscordStore.self) private var store
    @State private var confirmSignOut = false
    @State private var confirmQuit = false

    var body: some View {
        @Bindable var store = store
        List {
            if let me = store.me {
                Section {
                    HStack(spacing: 8) {
                        Avatar(url: me.avatarURL(size: 64), size: 32)
                        VStack(alignment: .leading) {
                            Text(me.displayName).font(.headline).lineLimit(1)
                            Text("@\(me.username)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Connection") {
                row("Status", store.status.label, color: store.status == .live ? .green : store.status == .polling ? .yellow : .orange)
                row("Audio unlock", store.audioActive ? "Active" : "Off", color: store.audioActive ? .green : .secondary)
                if let err = store.lastError {
                    Text(err).font(.caption2).foregroundStyle(.red)
                }
                Button("Reconnect") { store.reconnect() }
            }

            Section {
                Toggle("Stay live in background", isOn: $store.stayLiveInBackground)
                Toggle("Notifications", isOn: $store.backgroundNotifications)
                Toggle("Haptics", isOn: $store.hapticsEnabled)
                Toggle("Read receipts", isOn: $store.sendReadReceipts)
            } footer: {
                Text("Notifications fire for new messages while the app is backgrounded but still live. Leave off if your phone already mirrors Discord alerts.")
            }

            Section {
                Button("Quit App") { confirmQuit = true }
            } footer: {
                Text("Fully closes Watchcord, including the background connection. Use it if something gets stuck.")
            }

            Section {
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Sign out of Discord on this watch?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { store.signOut() }
        }
        .confirmationDialog("Quit Watchcord?", isPresented: $confirmQuit) {
            Button("Quit", role: .destructive) { store.quit() }
        }
    }

    private func row(_ title: String, _ value: String, color: Color) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(color)
        }
    }
}
