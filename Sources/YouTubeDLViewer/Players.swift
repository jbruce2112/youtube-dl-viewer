import AppKit
import Foundation

struct PlayerOption: Identifiable, Hashable {
    var id: String
    var title: String
}

enum Players {
    static let preferredKey = "preferredPlayerID"
    private static let customBookmarkKey = "customPlayerBookmark"
    private static let customPathKey = "customPlayerPath"

    private static let known: [(bundleID: String, title: String)] = [
        ("org.videolan.vlc", "VLC"),
        ("com.colliderli.iina", "IINA"),
        ("com.apple.QuickTimePlayerX", "QuickTime Player"),
        ("io.mpv", "mpv"),
    ]

    static func ensureDefaultPreference() {
        guard UserDefaults.standard.string(forKey: preferredKey) == nil else { return }
        let id = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.videolan.vlc") == nil
            ? "system"
            : "org.videolan.vlc"
        UserDefaults.standard.set(id, forKey: preferredKey)
    }

    static func options() -> [PlayerOption] {
        var result = [PlayerOption(id: "system", title: "Default Application")]
        for app in known {
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) != nil else { continue }
            result.append(PlayerOption(id: app.bundleID, title: app.title))
        }
        if let custom = customAppURL() {
            let name = custom.deletingPathExtension().lastPathComponent
            result.append(PlayerOption(id: "custom", title: name))
        }
        let selected = UserDefaults.standard.string(forKey: preferredKey)
        if let selected, !result.contains(where: { $0.id == selected }) {
            result.append(PlayerOption(id: selected, title: "Unavailable Player"))
        }
        return result
    }

    static func applicationURL(for id: String) -> URL? {
        switch id {
        case "system":
            return nil
        case "custom":
            return customAppURL()
        default:
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        }
    }

    static func saveCustom(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: customPathKey)
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: customBookmarkKey)
        }
    }

    static func customAppURL() -> URL? {
        if let data = UserDefaults.standard.data(forKey: customBookmarkKey) {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                if stale, let refreshed = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                    UserDefaults.standard.set(refreshed, forKey: customBookmarkKey)
                }
                return url
            }
        }
        if let path = UserDefaults.standard.string(forKey: customPathKey),
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }
}
