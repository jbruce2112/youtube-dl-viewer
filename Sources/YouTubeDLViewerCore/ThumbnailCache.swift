#if canImport(ImageIO)
import CoreGraphics
import Foundation

/// Names one decoded picture. A change to any part loads it again.
public struct ThumbnailKey: Hashable, Sendable {
    public var videoID: Int64
    public var path: String
    /// `LibraryModel.thumbnailEpoch`. A file can be replaced without its path changing.
    public var epoch: Int
    public var scale: CGFloat
    /// The widest the picture is shown, in points.
    public var width: CGFloat

    public init(
        videoID: Int64,
        path: String,
        epoch: Int,
        scale: CGFloat,
        width: CGFloat = ThumbnailCache.cardWidth
    ) {
        self.videoID = videoID
        self.path = path
        self.epoch = epoch
        self.scale = scale
        self.width = width
    }

    fileprivate var file: NSString { "\(videoID) \(epoch) \(path)" as NSString }
    fileprivate var picture: NSString { "\(width) \(scale) \(file)" as NSString }
}

/// Pictures from the server, so scrolling back does not download them again. The files are small, so most of a
/// library stays here as downloaded. Only the pictures seen lately stay decoded.
@MainActor
public final class ThumbnailCache {
    public static let shared = ThumbnailCache()
    /// The widest picture a grid card shows, in points.
    public nonisolated static let cardWidth: CGFloat = 300

    private let files = NSCache<NSString, NSData>()
    private let pictures = NSCache<NSString, CGImage>()

    private init() {
        // Core Animation keeps a copy of each picture it has drawn, so the real cost is about twice this.
        #if os(iOS)
        files.totalCostLimit = 64 * 1024 * 1024
        pictures.totalCostLimit = 48 * 1024 * 1024
        #else
        files.totalCostLimit = 128 * 1024 * 1024
        pictures.totalCostLimit = 96 * 1024 * 1024
        #endif
    }

    public func cached(_ key: ThumbnailKey) -> CGImage? {
        pictures.object(forKey: key.picture)
    }

    /// The cached picture, or the one `download` returns. Decoding stays off the main thread.
    public func image(_ key: ThumbnailKey, download: () async -> Data?) async -> CGImage? {
        if let hit = cached(key) { return hit }
        let data: Data
        if let saved = files.object(forKey: key.file) {
            data = saved as Data
        } else {
            guard let fresh = await download() else { return nil }
            files.setObject(fresh as NSData, forKey: key.file, cost: fresh.count)
            data = fresh
        }
        guard !Task.isCancelled else { return nil }
        let width = Int((key.width * key.scale).rounded(.up))
        let height = Int((key.width * key.scale * 9 / 16).rounded(.up))
        let image = await Task.detached(priority: .userInitiated) {
            ThumbnailImage.filling(width: width, height: height, data: data)
        }.value
        guard let image else { return nil }
        pictures.setObject(image, forKey: key.picture, cost: image.bytesPerRow * image.height)
        return image
    }

    public func removeAll() {
        files.removeAllObjects()
        pictures.removeAllObjects()
    }
}
#endif
