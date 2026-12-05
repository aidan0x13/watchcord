import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

nonisolated final class DecodedImage: @unchecked Sendable {
    let frames: [CGImage]
    let durations: [Double]
    let total: Double

    init(frames: [CGImage], durations: [Double]) {
        self.frames = frames
        self.durations = durations
        total = durations.reduce(0, +)
    }

    var isAnimated: Bool { frames.count > 1 }

    func frame(at time: TimeInterval) -> CGImage {
        guard isAnimated, total > 0 else { return frames[0] }
        var t = time.truncatingRemainder(dividingBy: total)
        for (i, d) in durations.enumerated() {
            if t < d { return frames[i] }
            t -= d
        }
        return frames[frames.count - 1]
    }
}

actor ImagePipeline {
    static let shared = ImagePipeline()

    // NSCache is internally thread-safe.
    private nonisolated(unsafe) let cache = NSCache<NSString, DecodedImage>()
    private var inflight: [String: Task<DecodedImage?, Never>] = [:]
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 150 << 20)
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: cfg)
    }()

    init() { cache.totalCostLimit = 24 << 20 }

    nonisolated func cached(_ url: URL, maxPixel: Int) -> DecodedImage? {
        cache.object(forKey: "\(url.absoluteString)#\(maxPixel)" as NSString)
    }

    func load(_ url: URL, maxPixel: Int) async -> DecodedImage? {
        let key = "\(url.absoluteString)#\(maxPixel)"
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let task = inflight[key] { return await task.value }
        let session = self.session
        let task = Task<DecodedImage?, Never>.detached(priority: .userInitiated) {
            guard let (data, _) = try? await session.data(from: url) else { return nil }
            return Self.decode(data, maxPixel: maxPixel)
        }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        if let result {
            let cost = result.frames.reduce(0) { $0 + $1.bytesPerRow * $1.height }
            cache.setObject(result, forKey: key as NSString, cost: cost)
        }
        return result
    }

    /// Frames to keep for an animation, so several on screen don't blow the watch's memory budget.
    nonisolated static func frameCap(frameBytes: Int) -> Int {
        max(1, min(60, (10 << 20) / max(1, frameBytes)))
    }

    nonisolated static func decode(_ data: Data, maxPixel: Int) -> DecodedImage? {
        if WebPDecoder.isWebP(data) { return WebPDecoder.decode(data, maxPixel: maxPixel) }
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let count = CGImageSourceGetCount(src)
        guard count > 0, let first = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let maxFrames = frameCap(frameBytes: first.bytesPerRow * first.height)
        let stride = max(1, Int((Double(count) / Double(maxFrames)).rounded(.up)))
        var frames: [CGImage] = [first]
        var durations: [Double] = [(0..<min(stride, count)).reduce(0) { $0 + frameDuration(src, $1) }]
        var i = stride
        while i < count {
            if let img = CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary) {
                frames.append(img)
                var d = 0.0
                for j in i..<min(i + stride, count) { d += frameDuration(src, j) }
                durations.append(d)
            }
            i += stride
        }
        guard !frames.isEmpty else { return nil }
        return DecodedImage(frames: frames, durations: durations)
    }

    private nonisolated static func frameDuration(_ src: CGImageSource, _ i: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] else { return 0.1 }
        let dicts: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        ]
        for (dictKey, unclamped, clamped) in dicts {
            if let dict = props[dictKey] as? [CFString: Any] {
                let v = (dict[unclamped] as? Double) ?? (dict[clamped] as? Double) ?? 0.1
                return v < 0.02 ? 0.1 : v
            }
        }
        return 0.1
    }
}

/// Async remote image with GIF/APNG/WebP animation.
struct RemoteImage: View {
    let url: URL?
    var maxPixel: Int = 320
    var contentMode: ContentMode = .fit
    var placeholderAspect: CGFloat? = nil
    /// Inline images keep a gray box so layout doesn't jump; full-screen viewers want a bare spinner.
    var showsPlaceholderBackground = true

    @State private var image: DecodedImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                if image.isAnimated {
                    TimelineView(.animation) { ctx in
                        frameView(image.frame(at: ctx.date.timeIntervalSinceReferenceDate))
                    }
                } else {
                    frameView(image.frames[0])
                }
            } else if showsPlaceholderBackground {
                Rectangle()
                    .fill(.gray.opacity(0.2))
                    .aspectRatio(placeholderAspect, contentMode: .fit)
                    .overlay { placeholderIcon }
            } else {
                placeholderIcon
            }
        }
        .task(id: url) {
            guard let url else { failed = true; return }
            if let hit = ImagePipeline.shared.cached(url, maxPixel: maxPixel) { image = hit; return }
            image = await ImagePipeline.shared.load(url, maxPixel: maxPixel)
            failed = image == nil
        }
    }

    @ViewBuilder private var placeholderIcon: some View {
        if failed { Image(systemName: "photo").foregroundStyle(.secondary) } else { ProgressView() }
    }

    private func frameView(_ cg: CGImage) -> some View {
        Image(decorative: cg, scale: 1)
            .resizable()
            .aspectRatio(contentMode: contentMode)
    }
}
