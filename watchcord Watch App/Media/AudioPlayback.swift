import AVFoundation
import Foundation
import Observation

/// Single shared player for audio attachments and voice messages.
@Observable
final class AudioPlayback: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioPlayback()

    private(set) var currentId: Snowflake?
    private(set) var isPlaying = false
    private(set) var loadingId: Snowflake?
    private(set) var progress: Double = 0
    private(set) var errorId: Snowflake?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    private static var cacheDir: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func toggle(_ attachment: Attachment) {
        if currentId == attachment.id, let player {
            if player.isPlaying { player.pause(); isPlaying = false; ticker?.cancel() }
            else { player.play(); isPlaying = true; startTicker() }
            return
        }
        stop()
        loadingId = attachment.id
        errorId = nil
        Task {
            do {
                let file = try await Self.localFile(for: attachment)
                guard loadingId == attachment.id else { return }
                let p = try AVAudioPlayer(contentsOf: file)
                p.delegate = self
                p.prepareToPlay()
                player = p
                currentId = attachment.id
                loadingId = nil
                p.play()
                isPlaying = true
                startTicker()
            } catch {
                if loadingId == attachment.id { loadingId = nil; errorId = attachment.id }
            }
        }
    }

    func stop() {
        player?.stop()
        player = nil
        ticker?.cancel()
        isPlaying = false
        progress = 0
        currentId = nil
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let p = self.player, p.duration > 0 else { return }
                self.progress = p.currentTime / p.duration
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.progress = 0
            self.ticker?.cancel()
            self.currentId = nil
            self.player = nil
        }
    }

    private static func localFile(for a: Attachment) async throws -> URL {
        let isOgg = ["ogg", "opus", "oga"].contains(a.ext) || a.contentType?.contains("ogg") == true
        let dest = cacheDir.appendingPathComponent("\(a.id).\(isOgg ? "caf" : (a.ext.isEmpty ? "m4a" : a.ext))")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard let url = URL(string: a.url) else { throw URLError(.badURL) }
        let (data, _) = try await URLSession.shared.data(from: url)
        try await Task.detached(priority: .userInitiated) {
            if isOgg { try OggOpus.transcode(data, to: dest) } else { try data.write(to: dest) }
        }.value
        return dest
    }
}
