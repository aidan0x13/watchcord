import Foundation
import WatchConnectivity

/// Receives the Discord token from the iPhone companion app.
final class TokenSync: NSObject, WCSessionDelegate {
    nonisolated static let defaultsKey = "discordToken"

    var onToken: ((String?) -> Void)?

    var storedToken: String? {
        let t = UserDefaults.standard.string(forKey: Self.defaultsKey)
        return t?.isEmpty == false ? t : nil
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Asks the phone for its token; works if the iPhone app is reachable.
    func requestFromPhone() {
        let s = WCSession.default
        if s.activationState == .activated {
            apply(s.receivedApplicationContext)
        }
        guard s.isReachable else { return }
        s.sendMessage(["request": "token"], replyHandler: { [weak self] reply in
            let token = Self.token(from: reply)
            Task { @MainActor in self?.store(token) }
        }, errorHandler: nil)
    }

    func clear() {
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    private nonisolated static func token(from dict: [String: Any]) -> String?? {
        guard dict.keys.contains("token") else { return .none }
        let t = dict["token"] as? String
        return .some(t?.isEmpty == false ? t : nil)
    }

    private func apply(_ dict: [String: Any]) {
        store(Self.token(from: dict))
    }

    private func store(_ token: String??) {
        guard case .some(let t) = token, t != storedToken else { return }
        if let t { UserDefaults.standard.set(t, forKey: Self.defaultsKey) } else { clear() }
        onToken?(t)
    }

    private nonisolated func deliver(_ dict: [String: Any]) {
        let token = Self.token(from: dict)
        Task { @MainActor in self.store(token) }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        deliver(session.receivedApplicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        deliver(applicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        deliver(userInfo)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        deliver(message)
    }
}
