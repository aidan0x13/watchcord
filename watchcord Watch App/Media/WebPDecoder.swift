import CoreGraphics
import Foundation
import libwebp

/// watchOS's ImageIO has no WebP codec, so static and animated WebP go through libwebp.
nonisolated enum WebPDecoder {
    static func isWebP(_ data: Data) -> Bool {
        data.count >= 12 && data.prefix(4).elementsEqual("RIFF".utf8) && data.dropFirst(8).prefix(4).elementsEqual("WEBP".utf8)
    }

    static func decode(_ data: Data, maxPixel: Int) -> DecodedImage? {
        data.withUnsafeBytes { raw -> DecodedImage? in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            var webpData = WebPData(bytes: base, size: raw.count)

            var opts = WebPAnimDecoderOptions()
            guard WebPAnimDecoderOptionsInit(&opts) != 0 else { return nil }
            opts.color_mode = MODE_rgbA
            opts.use_threads = 0
            guard let dec = WebPAnimDecoderNew(&webpData, &opts) else { return nil }
            defer { WebPAnimDecoderDelete(dec) }

            var info = WebPAnimInfo()
            guard WebPAnimDecoderGetInfo(dec, &info) != 0 else { return nil }
            let w = Int(info.canvas_width), h = Int(info.canvas_height)
            guard w > 0, h > 0 else { return nil }

            let scale = min(1, Double(maxPixel) / Double(max(w, h)))
            let outW = max(1, Int((Double(w) * scale).rounded())), outH = max(1, Int((Double(h) * scale).rounded()))
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let alpha = CGImageAlphaInfo.premultipliedLast.rawValue
            guard let out = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: alpha) else { return nil }
            out.interpolationQuality = .medium

            // Every frame must be decoded to composite the next, but only every `stride`th is kept.
            let maxFrames = ImagePipeline.frameCap(frameBytes: outW * outH * 4)
            let stride = max(1, Int((Double(info.frame_count) / Double(maxFrames)).rounded(.up)))
            var frames: [CGImage] = []
            var durations: [Double] = []
            var prevTs: Int32 = 0
            var index = 0
            while WebPAnimDecoderHasMoreFrames(dec) != 0 {
                var buf: UnsafeMutablePointer<UInt8>?
                var ts: Int32 = 0
                guard WebPAnimDecoderGetNext(dec, &buf, &ts) != 0, let buf else { break }
                let d = Double(max(0, ts - prevTs)) / 1000
                prevTs = ts
                defer { index += 1 }

                if index % stride != 0, !durations.isEmpty {
                    durations[durations.count - 1] += d
                    continue
                }
                guard let canvas = CGContext(data: buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                             space: space, bitmapInfo: alpha),
                      let full = canvas.makeImage() else { break }
                if scale < 1 {
                    out.clear(CGRect(x: 0, y: 0, width: outW, height: outH))
                    out.draw(full, in: CGRect(x: 0, y: 0, width: outW, height: outH))
                    guard let small = out.makeImage() else { break }
                    frames.append(small)
                } else {
                    frames.append(full)
                }
                durations.append(d)
            }
            guard !frames.isEmpty else { return nil }
            return DecodedImage(frames: frames, durations: durations.map { $0 < 0.02 ? 0.1 : $0 })
        }
    }
}
