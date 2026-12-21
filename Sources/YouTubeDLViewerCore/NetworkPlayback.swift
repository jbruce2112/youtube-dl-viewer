import Foundation

/// An `smb://` address for a file in the archive. libVLC reads that address
/// itself, the same way VLC does, instead of waiting for the Files app to
/// copy the video onto the phone.
public enum NetworkPlayback {
    /// `smb://server/share/archive` plus `Music/Live.mkv`.
    /// A username or password pasted into the root is dropped. Credentials are supplied separately.
    public static func url(archiveRoot: String, relativePath: String) -> URL? {
        let trimmed = archiveRoot.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "%20")
        guard var components = URLComponents(string: trimmed) else { return nil }
        guard components.scheme?.lowercased() == "smb" else { return nil }
        guard let host = components.host, !host.isEmpty else { return nil }
        components.scheme = "smb"
        components.user = nil
        components.password = nil
        components.host = host
        var path = components.percentEncodedPath
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let extra = relativePath.split(separator: "/", omittingEmptySubsequences: true).map { raw in
            encodeSegment(String(raw))
        }.joined(separator: "/")
        if !extra.isEmpty {
            if path.isEmpty { path = "/" }
            path += "/" + extra
        }
        if path.isEmpty { path = "/" }
        if !path.hasPrefix("/") { path = "/" + path }
        components.percentEncodedPath = path
        return components.url
    }

    /// The archive root with no user, password, or trailing slash.
    public static func canonicalRoot(_ raw: String) -> String? {
        guard let url = url(archiveRoot: raw, relativePath: "") else { return nil }
        var text = url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// libVLC reads these as media options. The password stays out of the URL.
    public static func credentialOptions(username: String, password: String) -> [String] {
        var options: [String] = []
        if let username = optionValue(username) {
            options.append(":smb-user=\(username)")
        }
        if let password = optionValue(password) {
            options.append(":smb-pwd=\(password)")
        }
        return options
    }

    /// One second. That is libVLC's usual network buffer, and about when VLC starts a share.
    public static let networkCachingOption = ":network-caching=1000"

    private static func optionValue(_ raw: String) -> String? {
        var text = ""
        for scalar in raw.unicodeScalars where scalar.value >= 0x20 && scalar.value != 0x7F {
            text.unicodeScalars.append(scalar)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// `//user@host/share` mounted at `/Volumes/media`, archive `/Volumes/media/videos/youtube-dl`
    /// becomes `smb://host/share/videos/youtube-dl`. A username or password in the mount is dropped.
    public static func archiveURL(mountSource: String, mountPoint: String, archivePath: String) -> String? {
        var source = mountSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source.hasPrefix("//") else { return nil }
        source.removeFirst(2)
        guard let slash = source.firstIndex(of: "/") else { return nil }
        let hostPart = source[..<slash]
        let share = source[source.index(after: slash)...]
        guard !share.isEmpty else { return nil }
        let host = hostPart.split(separator: "@", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        guard !host.isEmpty, !host.contains(":") else { return nil }
        let mount = LibraryPath.normalize(mountPoint)
        let archive = LibraryPath.normalize(archivePath)
        let relative: String
        if archive == mount {
            relative = ""
        } else if archive.hasPrefix(mount + "/") {
            relative = String(archive.dropFirst(mount.count + 1))
        } else {
            return nil
        }
        var path = "/" + share
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if !relative.isEmpty { path += "/" + relative }
        return canonicalRoot("smb://\(host)\(path)")
    }

    private static func encodeSegment(_ segment: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }
}

/// A network folder the phone can play, without a username or password.
public struct NetworkFolder: Equatable, Identifiable, Sendable {
    public var url: String
    public var server: String
    public var folder: String
    public var id: String { url }

    public init(url: String, server: String, folder: String) {
        self.url = url
        self.server = server
        self.folder = folder
    }

    public static func parse(_ raw: String) -> NetworkFolder? {
        guard let canonical = NetworkPlayback.canonicalRoot(raw) else { return nil }
        guard let components = URLComponents(string: canonical), let host = components.host, !host.isEmpty else { return nil }
        let decoded = components.percentEncodedPath.removingPercentEncoding ?? components.path
        let folder = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : decoded
        return NetworkFolder(url: canonical, server: displayServer(host), folder: folder)
    }

    /// The same folder on another server found on the local network.
    public func onServer(_ bonjourName: String) -> NetworkFolder? {
        let trimmed = bonjourName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: url) else { return nil }
        components.user = nil
        components.password = nil
        components.host = trimmed.contains(".") ? trimmed : "\(trimmed)._smb._tcp.local"
        guard let raw = components.url?.absoluteString else { return nil }
        return NetworkFolder.parse(raw)
    }

    /// The archive's server, a saved address, then any other servers found nearby.
    public static func choices(archive: NetworkFolder?, discoveredServers: [String], saved: NetworkFolder?) -> [NetworkFolder] {
        var list: [NetworkFolder] = []
        if let archive { list.append(archive) }
        if let saved, !list.contains(where: { $0.url == saved.url }) {
            list.append(saved)
        }
        let base = archive ?? saved
        for name in discoveredServers {
            guard let folder = base?.onServer(name) else { continue }
            let sameServer = list.contains {
                $0.server.compare(folder.server, options: [.caseInsensitive]) == .orderedSame
            }
            if sameServer || list.contains(where: { $0.url == folder.url }) { continue }
            list.append(folder)
        }
        return list
    }

    private static func displayServer(_ host: String) -> String {
        let lowered = host.lowercased()
        for suffix in ["._smb._tcp.local", ".local"] where lowered.hasSuffix(suffix) {
            return String(host.dropLast(suffix.count))
        }
        return host
    }
}
