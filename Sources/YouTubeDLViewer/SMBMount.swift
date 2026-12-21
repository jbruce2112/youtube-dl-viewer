import Darwin
import Foundation
import YouTubeDLViewerCore

/// The SMB share behind a mounted archive folder on this Mac.
enum SMBMount {
    /// Whether to write a playback address for this archive.
    /// A resolved share is stored. A local disk clears one. An unresolved network folder is left as it is.
    static func playbackUpdate(for archivePath: String) -> (update: Bool, url: String?) {
        if let url = archiveURL(for: archivePath) {
            return (true, url)
        }
        let folder = URL(fileURLWithPath: archivePath, isDirectory: true)
        let local = (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? true
        if local { return (true, nil) }
        return (false, nil)
    }

    /// `smb://server/share/folder` for an archive on an `smbfs` mount. Nil for a local disk.
    static func archiveURL(for archivePath: String) -> String? {
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&entries, MNT_NOWAIT)
        guard let entries, count > 0 else { return nil }
        let archive = LibraryPath.normalize(archivePath)
        var match: (point: String, source: String)?
        for index in 0..<Int(count) {
            let fs = entries[index]
            guard mountString(fs.f_fstypename) == "smbfs" else { continue }
            let point = LibraryPath.normalize(mountString(fs.f_mntonname))
            guard archive == point || archive.hasPrefix(point + "/") else { continue }
            if match == nil || point.count > (match?.point.count ?? 0) {
                match = (point, mountString(fs.f_mntfromname))
            }
        }
        guard let match else { return nil }
        return NetworkPlayback.archiveURL(
            mountSource: match.source,
            mountPoint: match.point,
            archivePath: archive
        )
    }

    private static func mountString<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { buffer in
            guard let base = buffer.baseAddress?.assumingMemoryBound(to: CChar.self) else { return "" }
            return String(cString: base)
        }
    }
}
