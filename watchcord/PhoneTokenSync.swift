import Foundation
import Observation
import WatchConnectivity

@Observable
final class PhoneTokenSync: NSObject, WCSessionDelegate {
    nonisolated static let defaultsKey = "discordToken"

    private(set) var token: String = UserDefaults.standard.string(forKey: PhoneTokenSync.defaultsKey) ?? ""
    private(set) var isPaired = false
    private(set) var isWatchAppInstalled = false
    private(set) var isReachable = false
    private(set) var lastSynced: Date?
    private(set) var lastError: String?

    func activate() {
        guard WCSession.isSupported() else { lastError = "WatchConnectivity unsupported"; return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func save(_ newToken: String) {
        token = newToken.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        UserDefaults.standard.set(token, forKey: Self.defaultsKey)
        push()
    }

    func clear() {
        save("")
    }

    /// Sends via every channel so the watch gets it whether or not it's awake.
    func push() {
        let s = WCSession.default
        guard s.activationState == .activated else { lastError = "Watch session not active yet"; return }
        let payload: [String: Any] = ["token": token, "sentAt": Date().timeIntervalSince1970]
        do {
            try s.updateApplicationContext(payload)
            s.transferUserInfo(payload)
            if s.isReachable {
                s.sendMessage(payload, replyHandler: nil) { [weak self] error in
                    Task { @MainActor in self?.lastError = error.localizedDescription }
                }
            }
            lastSynced = .now
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func refreshState(_ s: WCSession) {
        isPaired = s.isPaired
        isWatchAppInstalled = s.isWatchAppInstalled
        isReachable = s.isReachable
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let message = error?.localizedDescription
        Task { @MainActor in
            self.refreshState(session)
            if let message { self.lastError = message }
            if !self.token.isEmpty { self.push() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.refreshState(session) }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.refreshState(session) }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    /// The watch can ask for the token directly.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        replyHandler(["token": UserDefaults.standard.string(forKey: Self.defaultsKey) ?? ""])
    }
}
