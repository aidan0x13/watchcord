//
//  ContentView.swift
//  watchcord
//
//  Created by Aidan Leuenberger on 10/16/26.
//

import SwiftUI

// Sampled from the app icon's gradients.
extension Color {
    static let wcBlurple = Color(red: 0.345, green: 0.396, blue: 0.949)
    static let wcLavender = Color(red: 0.471, green: 0.518, blue: 1.0)
    static let wcNight = Color(red: 0.122, green: 0.133, blue: 0.251)
    static let wcInk = Color(red: 0.047, green: 0.051, blue: 0.106)
}

struct DiscordAccount: Decodable, Equatable {
    var id: String
    var username: String
    var globalName: String?
    var avatar: String?

    var displayName: String { globalName?.isEmpty == false ? globalName! : username }
    var avatarURL: URL? {
        guard let avatar else { return nil }
        return URL(string: "https://cdn.discordapp.com/avatars/\(id)/\(avatar).png?size=128")
    }
}

struct ContentView: View {
    @Environment(PhoneTokenSync.self) private var sync
    @State private var checking = false
    @State private var account: DiscordAccount?
    @State private var verifyError: String?
    @State private var showSteps = false
    @State private var confirmRemove = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    hero
                    if sync.token.isEmpty { setupCard } else { accountCard }
                    watchCard
                    if !sync.token.isEmpty { removeButton }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
                .animation(.smooth, value: account)
                .animation(.smooth, value: verifyError)
                .animation(.smooth, value: sync.token.isEmpty)
            }
            .background(AppBackground())
            .toolbarVisibility(.hidden, for: .navigationBar)
        }
        .tint(.wcLavender)
        .preferredColorScheme(.dark)
        .task {
            guard !sync.token.isEmpty else { return }
            checking = true
            account = try? await fetchAccount(sync.token)
            checking = false
        }
        .confirmationDialog("Remove your token?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Token", role: .destructive) {
                sync.clear()
                account = nil
                verifyError = nil
            }
        } message: {
            Text("This signs your watch out of Discord too.")
        }
    }

    // MARK: Sections

    private var hero: some View {
        HStack(spacing: 14) {
            Image("AppMark")
                .resizable()
                .frame(width: 60, height: 60)
                .shadow(color: .wcBlurple.opacity(0.7), radius: 16, y: 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("watchcord")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                Text("Discord, on your wrist.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 12)
        .padding(.horizontal, 4)
    }

    /// Shown until a token is saved: paste is the only input, so the token itself is never displayed.
    private var setupCard: some View {
        GlassCard(title: "Connect Discord", systemImage: "key.fill") {
            Text("Copy your Discord token, then paste it here. Your watch picks it up automatically.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.first
                    Task { @MainActor in await useToken(text) }
                }
                .buttonBorderShape(.capsule)
                .labelStyle(.titleAndIcon)
                .tint(.wcBlurple)
                .disabled(checking)
                if checking { ProgressView() }
                Spacer()
                Button(showSteps ? "Hide steps" : "How do I get it?") {
                    withAnimation(.smooth) { showSteps.toggle() }
                }
                .font(.footnote.weight(.semibold))
            }
            if showSteps {
                VStack(alignment: .leading, spacing: 8) {
                    step(1, "Open discord.com in a desktop browser and sign in.")
                    step(2, "Open DevTools and switch to the Network tab.")
                    step(3, "Click any request to discord.com/api and copy its Authorization header.")
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let verifyError { errorLabel(verifyError) }
        }
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                accountAvatar
                VStack(alignment: .leading, spacing: 1) {
                    if let account {
                        Text(account.displayName).font(.headline).lineLimit(1)
                        Text("@\(account.username)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    } else if checking {
                        Text("Checking token…").font(.headline)
                    } else {
                        Text("Token saved").font(.headline)
                        Text("Couldn't reach Discord to verify it").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if checking && account != nil {
                    ProgressView()
                } else {
                    // Pasting a different token switches accounts.
                    PasteButton(payloadType: String.self) { strings in
                        let text = strings.first
                        Task { @MainActor in await useToken(text) }
                    }
                    .buttonBorderShape(.capsule)
                    .labelStyle(.titleAndIcon)
                    .controlSize(.small)
                    .tint(.wcBlurple)
                    .disabled(checking)
                }
            }
            if let verifyError { errorLabel(verifyError) }
        }
        .padding(14)
        .glassEffect(.regular.tint(Color.wcBlurple.opacity(0.10)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .transition(.scale(scale: 0.96).combined(with: .opacity))
    }

    @ViewBuilder private var accountAvatar: some View {
        Group {
            if let url = account?.avatarURL {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.wcBlurple }
            } else {
                ZStack {
                    Color.wcBlurple.opacity(account == nil ? 0.35 : 1)
                    Image(systemName: account == nil ? "key.fill" : "person.fill").foregroundStyle(.white)
                }
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(Circle())
        .overlay(alignment: .bottomTrailing) {
            if account != nil {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.white, .green)
                    .offset(x: 3, y: 3)
                    .accessibilityLabel("Verified")
            }
        }
    }

    private func errorLabel(_ text: String) -> some View {
        Label(text, systemImage: "xmark.octagon.fill")
            .font(.footnote.weight(.medium))
            .foregroundStyle(.red)
            .transition(.opacity)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .frame(width: 20, height: 20)
                .background(Color.wcBlurple.opacity(0.35), in: Circle())
            Text(text).font(.footnote)
        }
    }

    private var watchCard: some View {
        GlassCard(title: "Apple Watch", systemImage: "applewatch") {
            VStack(spacing: 12) {
                statusRow("Paired", "applewatch.radiowaves.left.and.right", sync.isPaired)
                statusRow("App installed", "app.badge.checkmark.fill", sync.isWatchAppInstalled)
                statusRow("Reachable now", "dot.radiowaves.left.and.right", sync.isReachable)
            }
            if let date = sync.lastSynced {
                HStack {
                    Text("Last sent").foregroundStyle(.secondary)
                    Spacer()
                    Text(date, style: .relative) + Text(" ago")
                }
                .font(.footnote)
            }
            if let err = sync.lastError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            Button {
                sync.push()
            } label: {
                Label("Resend Token", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .disabled(sync.token.isEmpty)
        }
    }

    private func statusRow(_ title: String, _ icon: String, _ ok: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ok ? Color.wcLavender : .secondary)
                .frame(width: 30, height: 30)
                .background((ok ? Color.wcBlurple : .gray).opacity(0.22), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(title)
            Spacer()
            Text(ok ? "Yes" : "No")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ok ? .green : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background((ok ? Color.green : .gray).opacity(0.18), in: Capsule())
        }
        .accessibilityElement(children: .combine)
    }

    private var removeButton: some View {
        Button(role: .destructive) { confirmRemove = true } label: {
            Label("Remove Token", systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .tint(.red)
        .controlSize(.large)
    }

    // MARK: Token

    private func fetchAccount(_ token: String) async throws -> DiscordAccount {
        var req = URLRequest(url: URL(string: "https://discord.com/api/v9/users/@me")!)
        req.setValue(token, forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw NSError(domain: "watchcord", code: code, userInfo: [
                NSLocalizedDescriptionKey: code == 401 ? "Discord rejected that token" : "Discord returned HTTP \(code)",
            ])
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(DiscordAccount.self, from: data)
    }

    /// Verifies a pasted token and saves it; saving pushes it to the watch.
    private func useToken(_ raw: String?) async {
        let token = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        // User tokens are three dot-separated parts with no spaces.
        guard token.split(separator: ".").count >= 3, !token.contains(" ") else {
            verifyError = "That doesn't look like a Discord token"
            return
        }
        checking = true
        verifyError = nil
        defer { checking = false }
        do {
            account = try await fetchAccount(token)
            sync.save(token)
        } catch {
            verifyError = error.localizedDescription
        }
    }
}

// MARK: - Pieces

/// Deep purple from the icon's dark variant, lit by soft blurple glows.
struct AppBackground: View {
    var body: some View {
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.45], [0.6, 0.4], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                .wcBlurple.mix(with: .wcNight, by: 0.35), .wcBlurple.mix(with: .wcNight, by: 0.6), .wcLavender.mix(with: .wcNight, by: 0.55),
                .wcNight, .wcNight.mix(with: .wcInk, by: 0.4), .wcBlurple.mix(with: .wcInk, by: 0.7),
                .wcInk, .wcInk, .wcNight.mix(with: .wcInk, by: 0.5),
            ]
        )
        .ignoresSafeArea()
    }
}

struct GlassCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(.white)
                .labelStyle(TintedIconLabelStyle())
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(Color.wcBlurple.opacity(0.10)), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

private struct TintedIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(Color.wcLavender)
            configuration.title
        }
    }
}


#Preview {
    ContentView().environment(PhoneTokenSync())
}
