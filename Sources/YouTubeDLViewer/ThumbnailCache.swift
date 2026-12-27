import CoreGraphics
import Foundation
import YouTubeDLViewerCore

/// Names one decoded grid picture. A change to any part loads it again.
struct ThumbnailKey: Hashable {
    var videoID: Int64
    var path: String
    /// `LibraryModel.thumbnailEpoch`. A file can be replaced without its path changing.
    var epoch: Int
    var scale: CGFloat

    fileprivate var file: NSString { "\(videoID) \(epoch) \(path)" as NSString }
    fileprivate var picture: NSString { "\(scale) \(file)" as NSString }
}

/// Grid pictures, so scrolling back does not download them again. The files are small, so most of a library
/// stays here as downloaded. Only the cards seen lately stay decoded.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    /// The widest picture a grid card shows, in points.
    static let cardWidth: CGFloat = 300

    private let files = NSCache<NSString, NSData>()
    private let pictures = NSCache<NSString, CGImage>()

    init() {
        files.totalCostLimit = 128 * 1024 * 1024
        // Core Animation keeps a copy of each picture it has drawn, so the real cost is about twice this.
        pictures.totalCostLimit = 96 * 1024 * 1024
    }

    func cached(_ key: ThumbnailKey) -> CGImage? {
        pictures.object(forKey: key.picture)
    }

    /// The cached picture, or the one `download` returns. Decoding stays off the main thread.
    func image(_ key: ThumbnailKey, download: () async -> Data?) async -> CGImage? {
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
        let width = Int((Self.cardWidth * key.scale).rounded(.up))
        let height = Int((Self.cardWidth * key.scale * 9 / 16).rounded(.up))
        let image = await Task.detached(priority: .userInitiated) {
            ThumbnailImage.filling(width: width, height: height, data: data)
        }.value
        guard let image else { return nil }
        pictures.setObject(image, forKey: key.picture, cost: image.bytesPerRow * image.height)
        return image
    }

    func removeAll() {
        files.removeAllObjects()
        pictures.removeAllObjects()
    }
}
