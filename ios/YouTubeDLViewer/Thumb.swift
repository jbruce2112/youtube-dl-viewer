import ImageIO
import os
import SwiftUI
import UIKit

/// Playback and a grid of folder thumbnails share one network link. The gate stays off the main actor so a decode can wait without hopping back.
private final class ThumbnailGate: @unchecked Sendable {
    static let shared = ThumbnailGate()
    private let readingPaused = OSAllocatedUnfairLock(initialState: false)
    private let slots = DispatchSemaphore(value: 2)

    func setReadingPaused(_ paused: Bool) {
        readingPaused.withLock { $0 = paused }
    }

    func isPaused() -> Bool {
        readingPaused.withLock { $0 }
    }

    func wait() { slots.wait() }
    func signal() { slots.signal() }
}

@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()
    private let cache = NSCache<NSString, UIImage>()

    init() {
        cache.countLimit = 400
    }

    static func setReadingPaused(_ paused: Bool) {
        ThumbnailGate.shared.setReadingPaused(paused)
    }

    func image(at url: URL?, maxPixel: CGFloat) async -> UIImage? {
        guard let url else { return nil }
        let key = "\(url.path)#\(Int(maxPixel))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let cg = await Task.detached(priority: .utility) {
            Self.decode(url, maxPixel: maxPixel)
        }.value
        guard let cg else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key)
        return image
    }

    nonisolated private static func decode(_ url: URL, maxPixel: CGFloat) -> CGImage? {
        let gate = ThumbnailGate.shared
        if gate.isPaused() { return nil }
        gate.wait()
        defer { gate.signal() }
        if gate.isPaused() { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}

struct VideoThumbnail: View {
    var url: URL?
    var maxPixel: CGFloat
    @State private var image: UIImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            Color(white: 0.14)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "film")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .task(id: url?.path) {
            image = await ThumbnailLoader.shared.image(at: url, maxPixel: maxPixel * displayScale)
        }
    }
}
