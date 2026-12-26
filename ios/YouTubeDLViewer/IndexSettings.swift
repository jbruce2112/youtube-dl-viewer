import Foundation

/// The index server address and token for this device. The token is not written into the database.
enum IndexSettings {
    static let urlKey = "indexServerURL"
    static let tokenKey = "indexServerToken"
    static let databaseKey = "indexServerDatabase"

    static func url() -> URL? {
        guard let raw = UserDefaults.standard.string(forKey: urlKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }

    static func token() -> String? {
        let raw = UserDefaults.standard.string(forKey: tokenKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? nil : raw
    }

    static func save(url: String, token: String) {
        UserDefaults.standard.set(url.trimmingCharacters(in: .whitespacesAndNewlines), forKey: urlKey)
        UserDefaults.standard.set(token.trimmingCharacters(in: .whitespacesAndNewlines), forKey: tokenKey)
    }

    static func snapshotKey(base: URL, database: String) -> String {
        "index://\(base.absoluteString) \(database)"
    }
}
