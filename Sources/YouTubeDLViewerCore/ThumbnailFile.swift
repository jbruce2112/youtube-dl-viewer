import Foundation

/// A thumbnail the index server stored, or one already sitting beside a video.
public struct ThumbnailReady: Equatable, Sendable, Codable {
    public var id: Int64
    public var thumbnailPath: String

    public init(id: Int64, thumbnailPath: String) {
        self.id = id
        self.thumbnailPath = thumbnailPath
    }
}

/// Videos that still need a download, plus sidecars the server pointed at without downloading.
public struct ThumbnailFetchQueue: Equatable, Sendable, Codable {
    public var pending: [TagFetchTarget]
    public var ready: [ThumbnailReady]

    public init(pending: [TagFetchTarget], ready: [ThumbnailReady]) {
        self.pending = pending
        self.ready = ready
    }
}

/// JPEG, PNG, and WebP. The archive is often mounted read-only, so a download is stored by the server, not beside the video.
public enum ThumbnailFile {
    public static let maximumBytes = 4_000_000
    public static let extensions = ["jpg", "jpeg", "png", "webp"]

    /// File extension for image bytes, or nil when the bytes are not a JPEG, PNG, or WebP.
    public static func imageExtension(for data: Data) -> String? {
        guard data.count >= 4, data.count <= maximumBytes else { return nil }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if data.count >= 8, data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return "png"
        }
        if data.count >= 12,
           data.starts(with: Data("RIFF".utf8)),
           data.subdata(in: 8..<12) == Data("WEBP".utf8) {
            return "webp"
        }
        return nil
    }

    /// jpg, jpeg, png, then webp, beside the video. Nil when none of those files is there.
    public static func sidecar(beside videoPath: String) -> String? {
        let base = (videoPath as NSString).deletingPathExtension
        for ext in extensions {
            let candidate = base + "." + ext
            let url = URL(fileURLWithPath: candidate)
            let keys: Set<URLResourceKey> = [.isRegularFileKey]
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            return LibraryPath.normalize(candidate)
        }
        return nil
    }

    /// True when this path is a download stored away from the video. A sidecar in the video's folder is not kept once the scan no longer sees it.
    public static func keepsDownloadedPath(_ thumbnailPath: String, videoPath: String) -> Bool {
        let videoDir = LibraryPath.normalize((videoPath as NSString).deletingLastPathComponent)
        let thumbDir = LibraryPath.normalize((thumbnailPath as NSString).deletingLastPathComponent)
        return videoDir != thumbDir
    }

    /// The video a server-stored image belongs to: `12.jpg` for a download, `12-frame.jpg` for a frame. Nil for any other name.
    static func videoID(ofStoredFile name: String) -> Int64? {
        guard let id = Int64(name.prefix { $0.isASCII && $0.isNumber }) else { return nil }
        let names = extensions.map { "\(id).\($0)" } + [FrameSnapshot.fileName(videoID: id)]
        return names.contains(name) ? id : nil
    }

    /// The first real image in a yt-dlp output folder. A matching name with the wrong bytes is skipped.
    public static func preferredImageData(in directory: URL) -> Data? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return nil }
        let ranked = urls.compactMap { url -> (url: URL, rank: Int, size: Int)? in
            guard let rank = preference(url.pathExtension) else { return nil }
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            let size = values.fileSize ?? 0
            guard size > 0, size <= maximumBytes else { return nil }
            return (url, rank, size)
        }.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.size > rhs.size
        }
        for item in ranked {
            guard let data = try? Data(contentsOf: item.url, options: [.mappedIfSafe]),
                  imageExtension(for: data) != nil else { continue }
            return data
        }
        return nil
    }

    private static func preference(_ ext: String) -> Int? {
        switch ext.lowercased() {
        case "jpg": 0
        case "jpeg": 1
        case "png": 2
        case "webp": 3
        default: nil
        }
    }
}
