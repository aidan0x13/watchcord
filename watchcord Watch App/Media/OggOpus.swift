import AVFoundation
import Foundation

/// Decodes Ogg-contained Opus (Discord voice messages) to a CAF file AVAudioPlayer can play.
nonisolated enum OggOpus {
    enum Failure: Error { case notOpus, converter, decode(OSStatus) }

    static func transcode(_ data: Data, to output: URL) throws {
        let packets = parsePackets(data)
        guard packets.count > 2, packets[0].starts(with: Array("OpusHead".utf8)) else { throw Failure.notOpus }
        let head = packets[0]
        let channels = AVAudioChannelCount(max(1, Int(head[9])))
        let preSkip = Int(head[10]) | (Int(head[11]) << 8)
        let audio = Array(packets.dropFirst(2)).filter { !$0.isEmpty }
        let framesPerPacket = audio.first.map(samplesPerPacket) ?? 960

        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: framesPerPacket, mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
        guard let inFormat = AVAudioFormat(streamDescription: &asbd),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw Failure.converter }

        let file = try AVAudioFile(forWriting: output, settings: outFormat.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let maxPacket = audio.map(\.count).max() ?? 1500
        let state = FeedState()
        var toSkip = preSkip

        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 960 * 6 * 8) else { throw Failure.converter }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                guard state.index < audio.count else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                let pkt = audio[state.index]
                state.index += 1
                let buf = AVAudioCompressedBuffer(format: inFormat, packetCapacity: 1, maximumPacketSize: maxPacket)
                pkt.withUnsafeBytes { raw in
                    buf.data.copyMemory(from: raw.baseAddress!, byteCount: pkt.count)
                }
                buf.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(pkt.count))
                buf.packetCount = 1
                buf.byteLength = UInt32(pkt.count)
                inputStatus.pointee = .haveData
                return buf
            }
            if let error { throw error }
            if out.frameLength > 0 {
                if toSkip > 0 {
                    let drop = min(toSkip, Int(out.frameLength))
                    toSkip -= drop
                    if drop < Int(out.frameLength), let trimmed = trim(out, dropping: drop) { try file.write(from: trimmed) }
                } else {
                    try file.write(from: out)
                }
            }
            if status == .endOfStream || status == .error || (status == .inputRanDry && state.index >= audio.count) { break }
        }
    }

    /// Samples at 48kHz encoded by a packet, from its TOC byte (RFC 6716 §3.1).
    private static func samplesPerPacket(_ pkt: [UInt8]) -> UInt32 {
        let config = Int(pkt[0] >> 3)
        let frame: UInt32 = switch config {
        case 0...11: [480, 960, 1920, 2880][config % 4]
        case 12...15: [480, 960][config % 2]
        default: [120, 240, 480, 960][config % 4]
        }
        let count: UInt32 = switch pkt[0] & 3 {
        case 0: 1
        case 1, 2: 2
        default: pkt.count > 1 ? UInt32(pkt[1] & 0x3F) : 1
        }
        return frame * max(1, count)
    }

    private final class FeedState: @unchecked Sendable { var index = 0 }

    private static func trim(_ buf: AVAudioPCMBuffer, dropping n: Int) -> AVAudioPCMBuffer? {
        let remaining = Int(buf.frameLength) - n
        guard let out = AVAudioPCMBuffer(pcmFormat: buf.format, frameCapacity: AVAudioFrameCount(remaining)),
              let src = buf.floatChannelData, let dst = out.floatChannelData else { return nil }
        for ch in 0..<Int(buf.format.channelCount) {
            dst[ch].update(from: src[ch] + n, count: remaining)
        }
        out.frameLength = AVAudioFrameCount(remaining)
        return out
    }

    /// Reassembles logical packets from Ogg pages (single logical stream assumed).
    static func parsePackets(_ data: Data) -> [[UInt8]] {
        let bytes = [UInt8](data)
        var packets: [[UInt8]] = []
        var current: [UInt8] = []
        var pos = 0
        while pos + 27 <= bytes.count {
            guard bytes[pos] == 0x4F, bytes[pos + 1] == 0x67, bytes[pos + 2] == 0x67, bytes[pos + 3] == 0x53 else { break }
            let segCount = Int(bytes[pos + 26])
            let tableStart = pos + 27
            guard tableStart + segCount <= bytes.count else { break }
            var dataPos = tableStart + segCount
            for s in 0..<segCount {
                let len = Int(bytes[tableStart + s])
                guard dataPos + len <= bytes.count else { return packets }
                current.append(contentsOf: bytes[dataPos..<dataPos + len])
                dataPos += len
                if len < 255 {
                    packets.append(current)
                    current = []
                }
            }
            pos = dataPos
        }
        return packets
    }
}
