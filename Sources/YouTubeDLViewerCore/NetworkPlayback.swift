import Foundation

/// How the apps play a video that the index server streams.
public enum NetworkPlayback {
    /// The address libVLC opens for a ticket. libVLC cannot send the token, so the ticket stands in for it.
    public static func mediaURL(baseURL: URL, ticket: String) -> URL? {
        var root = baseURL.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        return URL(string: root + "/v1/media/" + ticket)
    }

    /// One second. That is libVLC's usual network buffer.
    public static let networkCachingOption = ":network-caching=1000"

    /// Demuxer for an HTTP stream of this archive file.
    ///
    /// libVLC's MP4 demuxer reports how far it has read as the playback time.
    /// On a fast connection that runs ahead of the picture, and for some files
    /// it reaches the end in a few seconds. The playhead then sits at the end
    /// while the video is still at the start. avformat reports the playback
    /// clock. Matroska and WebM keep the default demuxer.
    public static func httpDemuxOption(filePath: String) -> String? {
        switch (filePath as NSString).pathExtension.lowercased() {
        case "mp4", "m4v", "mov":
            ":demux=avformat"
        default:
            nil
        }
    }
}
