import Foundation
import Security
import YouTubeDLViewerCore

/// The share address for one archive, plus the password for this iPhone.
/// The password is in the keychain. It is not written to UserDefaults or the video index.
enum SMBCredentialStore {
    struct Settings: Equatable {
        var archiveRoot: String
        var username: String
        var indexRoot: String
    }

    private static let rootKey = "smbArchiveRoot"
    private static let userKey = "smbUser"
    private static let archiveForKey = "smbArchiveFor"
    private static let service = "local.youtubedl.viewer.ios.smb"
    private static let account = "password"

    static func load() -> Settings? {
        let defaults = UserDefaults.standard
        guard let root = defaults.string(forKey: rootKey), !root.isEmpty,
              let index = defaults.string(forKey: archiveForKey), !index.isEmpty else { return nil }
        return Settings(
            archiveRoot: root,
            username: defaults.string(forKey: userKey) ?? "",
            indexRoot: index
        )
    }

    static func applies(to indexRoot: String) -> Bool {
        guard let saved = load() else { return false }
        return LibraryPath.normalize(saved.indexRoot) == LibraryPath.normalize(indexRoot)
    }

    static func password() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// An empty or missing password leaves the keychain item as it is.
    static func save(archiveRoot: String, username: String, password: String?, indexRoot: String) throws {
        let trimmedPassword = password?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedPassword.isEmpty {
            try writePassword(trimmedPassword)
        }
        let defaults = UserDefaults.standard
        defaults.set(archiveRoot, forKey: rootKey)
        defaults.set(username.trimmingCharacters(in: .whitespacesAndNewlines), forKey: userKey)
        defaults.set(LibraryPath.normalize(indexRoot), forKey: archiveForKey)
    }

    static func clear() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: rootKey)
        defaults.removeObject(forKey: userKey)
        defaults.removeObject(forKey: archiveForKey)
        deletePassword()
    }

    private static func writePassword(_ password: String) throws {
        deletePassword()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SMBCredentialError()
        }
    }

    private static func deletePassword() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

struct SMBCredentialError: LocalizedError {
    var errorDescription: String? { "Couldn't save the playback password." }
}
