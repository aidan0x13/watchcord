import AVFoundation
import os

nonisolated private let log = Logger(subsystem: "com.aide.watchcord", category: "audio")

/// Awaits a completion-handler API, resolving `false` if it never calls back.
nonisolated private func callback(timeout: Double, _ body: (@escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
    await withCheckedContinuation { cont in
        let pending = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: cont)
        let finish: @Sendable (Bool) -> Void = { ok in
            pending.withLock { c -> CheckedContinuation<Bool, Never>? in defer { c = nil }; return c }?.resume(returning: ok)
        }
        body(finish)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
    }
}

/// Holds an active playAndRecord session playing near-silence so watchOS grants
/// low-level networking (TN3135) and keeps the app running in the background.
final class AudioKeepAlive {
    private(set) var isRunning = false
    var onStateChange: ((Bool) -> Void)?

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var observers: [NSObjectProtocol] = []
    private var configured = false
    private var startTask: Task<Void, Never>?
    private var renewTask: Task<Bool, Never>?
    private var renewLoop: Task<Void, Never>?
    private var deactivation: Task<Void, Never>?
    private var lastActivation: Date?
    private var epoch = 0

    /// watchOS revokes the TN3135 networking grant ~36s after each activate and only restores it on
    /// another activate (FB24377808). Re-activating early pushes the deadline back without touching sockets.
    private static let renewInterval: Double = 20

    /// Concurrent callers share one attempt; bounded so callers waiting on it can't hang.
    func start() async {
        guard !isRunning else { return }
        if let startTask { return await startTask.value }
        let t = Task { await self.activate() }
        startTask = t
        await t.value
        if startTask == t { startTask = nil }
    }

    /// Ensures a fresh activation, starting the session if needed. Returns whether one happened.
    @discardableResult
    func refresh() async -> Bool {
        if isRunning { return await renew() }
        await start()
        return isRunning
    }

    /// Re-activates the running session. Returns true only if an activation actually happened now.
    @discardableResult
    func renew() async -> Bool {
        guard isRunning else { return false }
        if let lastActivation, Date.now.timeIntervalSince(lastActivation) < 3 { return false }
        if let renewTask { return await renewTask.value }
        let epoch = self.epoch
        let t = Task { () -> Bool in
            await callback(timeout: 6) { done in
                AVAudioSession.sharedInstance().activate(options: []) { ok, error in
                    if let error { log.error("renew: \(error.localizedDescription)") }
                    done(ok)
                }
            }
        }
        renewTask = t
        let ok = await t.value
        renewTask = nil
        guard epoch == self.epoch else { return false }
        if ok {
            lastActivation = .now
        } else {
            log.error("renew failed, restarting session")
            restart()
        }
        return ok
    }

    private func startRenewing() {
        renewLoop?.cancel()
        renewLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.renewInterval))
                guard let self, !Task.isCancelled, self.isRunning else { return }
                await self.renew()
            }
        }
    }

    private func activate() async {
        // A reconnect right after stop() must not be undone by the old deactivation landing late.
        if let d = deactivation {
            await d.value
            if deactivation == d { deactivation = nil }
        }
        let epoch = self.epoch
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [])
        } catch {
            log.error("setCategory: \(error.localizedDescription)")
        }
        if AVAudioApplication.shared.recordPermission == .undetermined {
            _ = await callback(timeout: 15) { done in AVAudioApplication.requestRecordPermission { done($0) } }
        }

        let activated = await callback(timeout: 6) { done in
            session.activate(options: []) { ok, error in
                if let error { log.error("activate: \(error.localizedDescription)") }
                done(ok)
            }
        }
        guard epoch == self.epoch else { return }
        guard activated else { log.error("activation failed or timed out"); setRunning(false); return }
        lastActivation = .now
        startEngine()
        observe()
        if isRunning { startRenewing() }
    }

    func stop() {
        epoch += 1
        startTask = nil
        renewTask = nil
        renewLoop?.cancel()
        renewLoop = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        player.stop()
        engine.stop()
        deactivation = Task {
            _ = await callback(timeout: 6) { done in
                AVAudioSession.sharedInstance().deactivate(options: .notifyOthersOnDeactivation) { ok, error in
                    if let error { log.error("deactivate: \(error.localizedDescription)") }
                    done(ok)
                }
            }
        }
        setRunning(false)
    }

    private func setRunning(_ value: Bool) {
        guard value != isRunning else { return }
        isRunning = value
        onStateChange?(value)
    }

    private func startEngine() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        if !configured {
            engine.attach(player)
            do { try engine.connectNode(player, to: engine.mainMixerNode, format: format) }
            catch { log.error("connect: \(error.localizedDescription)"); return }
            configured = true
        }
        let frames: AVAudioFrameCount = 44_100
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        // Inaudible dither rather than pure zeros so the route never looks idle.
        if let ch = buffer.floatChannelData?[0] {
            for i in 0..<Int(frames) { ch[i] = Float.random(in: -1...1) * 1e-5 }
        }
        do {
            // May be re-entered after the session went inactive with the engine still up.
            player.stop()
            engine.prepare()
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            try player.playAudio()
            setRunning(true)
            log.info("keepalive running")
        } catch {
            log.error("engine start: \(error.localizedDescription)")
            setRunning(false)
        }
    }

    private func restart() {
        player.stop()
        engine.stop()
        setRunning(false)
        Task { await self.start() }
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setRunning(false) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.resumptionRecommendationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.player.stop()
                self.engine.stop()
                self.engine = AVAudioEngine()
                self.player = AVAudioPlayerNode()
                self.configured = false
                self.restart()
            }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        })
    }
}
