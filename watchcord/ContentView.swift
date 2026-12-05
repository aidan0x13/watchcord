//
//  ContentView.swift
//  watchcord
//
//  Created by Aidan Leuenberger on 10/16/26.
//

import SwiftUI

struct ContentView: View {
    @Environment(PhoneTokenSync.self) private var sync
    @State private var draft = ""
    @State private var reveal = false
    @State private var checking = false
    @State private var verifiedAs: String?
    @State private var verifyError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Group {
                            if reveal { TextField("Discord token", text: $draft) }
                            else { SecureField("Discord token", text: $draft) }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                        Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless)
                    }
                    Button {
                        if let s = UIPasteboard.general.string { draft = s }
                    } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                } header: {
                    Text("Token")
                } footer: {
                    Text("Your user token from the Discord web app (DevTools → Network → any request → Authorization header). Stored locally and sent only to your watch.")
                }

                Section {
                    Button {
                        Task { await verifyAndSync() }
                    } label: {
                        HStack {
                            Text("Verify & Send to Watch")
                            Spacer()
                            if checking { ProgressView() }
                        }
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || checking)

                    if let verifiedAs {
                        Label("Signed in as \(verifiedAs)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    }
                    if let verifyError {
                        Label(verifyError, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    }
                }

                Section("Watch") {
                    status("Paired", sync.isPaired)
                    status("App installed", sync.isWatchAppInstalled)
                    status("Reachable now", sync.isReachable)
                    if let date = sync.lastSynced {
                        LabeledContent("Last sent", value: date.formatted(date: .omitted, time: .standard))
                    }
                    if let err = sync.lastError {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                    Button("Resend Token") { sync.push() }
                        .disabled(sync.token.isEmpty)
                }

                if !sync.token.isEmpty {
                    Section {
                        Button("Remove Token", role: .destructive) {
                            sync.clear()
                            draft = ""
                            verifiedAs = nil
                        }
                    } footer: {
                        Text("Signs the watch out too.")
                    }
                }
            }
            .navigationTitle("watchcord")
            .onAppear { draft = sync.token }
        }
    }

    private func status(_ title: String, _ ok: Bool) -> some View {
        LabeledContent(title) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(ok ? .green : .secondary)
        }
    }

    private func verifyAndSync() async {
        checking = true
        verifyError = nil
        verifiedAs = nil
        defer { checking = false }
        let token = draft.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        var req = URLRequest(url: URL(string: "https://discord.com/api/v9/users/@me")!)
        req.setValue(token, forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                verifyError = code == 401 ? "Discord rejected that token" : "HTTP \(code)"
                return
            }
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            verifiedAs = (obj?["global_name"] as? String) ?? (obj?["username"] as? String) ?? "unknown"
            sync.save(token)
        } catch {
            verifyError = error.localizedDescription
        }
    }
}

#Preview {
    ContentView().environment(PhoneTokenSync())
}
