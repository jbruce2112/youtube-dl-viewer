import Foundation
import Security

/// Older versions played from a network share or a folder on this device. This removes what they saved for that,
/// including the share password.
enum ShareSettings {
    static func forget() {
        for key in ["smbArchiveRoot", "smbUser", "smbArchiveFor", "libraryPath", "libraryBookmark"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.youtubedl.viewer.ios.smb",
            kSecAttrAccount as String: "password",
        ]
        SecItemDelete(query as CFDictionary)
    }
}
