import Foundation
import zlib

/// Persistent inflate context for Discord's `compress=zlib-stream` transport.
nonisolated final class ZlibStream {
    enum Failure: Error { case initFailed, inflate(Int32) }

    private let stream: UnsafeMutablePointer<z_stream>
    private var buffer = Data()
    private static let suffix: [UInt8] = [0x00, 0x00, 0xFF, 0xFF]

    init() throws {
        stream = .allocate(capacity: 1)
        stream.initialize(to: z_stream())
        let status = inflateInit_(stream, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { stream.deallocate(); throw Failure.initFailed }
    }

    deinit {
        inflateEnd(stream)
        stream.deallocate()
    }

    /// Buffers a binary frame; returns the inflated payload once a full message (sync-flush suffix) is received.
    func push(_ chunk: Data) throws -> Data? {
        buffer.append(chunk)
        guard buffer.count >= 4, Array(buffer.suffix(4)) == Self.suffix else { return nil }
        defer { buffer.removeAll(keepingCapacity: true) }
        return try decompress(buffer)
    }

    private func decompress(_ input: Data) throws -> Data {
        var output = Data()
        let chunkSize = 64 * 1024
        var out = [UInt8](repeating: 0, count: chunkSize)
        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress!)
            stream.pointee.next_in = base
            stream.pointee.avail_in = uInt(input.count)
            repeat {
                let status: Int32 = out.withUnsafeMutableBufferPointer { buf in
                    stream.pointee.next_out = buf.baseAddress
                    stream.pointee.avail_out = uInt(chunkSize)
                    return inflate(stream, Z_SYNC_FLUSH)
                }
                guard status == Z_OK || status == Z_BUF_ERROR || status == Z_STREAM_END else { throw Failure.inflate(status) }
                let produced = chunkSize - Int(stream.pointee.avail_out)
                output.append(out, count: produced)
                if status == Z_BUF_ERROR || status == Z_STREAM_END { break }
            } while stream.pointee.avail_in > 0 || stream.pointee.avail_out == 0
        }
        return output
    }
}
