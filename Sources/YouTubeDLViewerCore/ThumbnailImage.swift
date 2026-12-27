#if canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

/// Decodes a thumbnail at the size it is shown. A 1280×720 file takes 3.7 MB decoded, and a grid card needs far less.
public enum ThumbnailImage {
    /// A decoded image just large enough to fill `width` by `height` pixels, keeping its shape.
    /// A smaller file is returned at its own size. Nil when the bytes are not an image.
    public static func filling(width: Int, height: Int, data: Data) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard width > 0, height > 0,
              let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var fullWidth = properties[kCGImagePropertyPixelWidth] as? Double,
              var fullHeight = properties[kCGImagePropertyPixelHeight] as? Double,
              fullWidth > 0, fullHeight > 0 else { return nil }
        // Orientations 5 to 8 are turned on their side.
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 {
            swap(&fullWidth, &fullHeight)
        }
        let scale = min(1, max(Double(width) / fullWidth, Double(height) / fullHeight))
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int((max(fullWidth, fullHeight) * scale).rounded(.up)),
        ] as [CFString: Any]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
#endif
