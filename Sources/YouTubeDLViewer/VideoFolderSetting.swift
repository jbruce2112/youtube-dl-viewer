import Foundation
import YouTubeDLViewerCore

/// Where this Mac sees each server library's videos, such as a folder on a network share.
enum VideoFolderSetting {
    private static let key = "videoFolders"

    static func folder(for library: String) -> String? {
        UserDefaults.standard.dictionary(forKey: key)?[library] as? String
    }

    static func save(_ folder: String, for library: String) {
        var folders = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        folders[library] = folder
        UserDefaults.standard.set(folders, forKey: key)
    }
}

/// Videos that Finder could not show, and why. The person can choose the folder and try again.
struct VideoFolderRequest {
    var paths: [String]
    var library: String
    var search: VideoFolder.Search

    var message: String {
        switch search {
        case .folderMissing(let folder):
            "\(folder) isn't available on this Mac. If it's on a network share, connect to the share in Finder and try again. If the videos are somewhere else now, choose their folder."
        case .notInFolder(let folder):
            "The video isn't in \(folder). Choose the library's main folder, the same one the index server reads."
        case .found, .unknown:
            "The index server keeps the videos, and this app doesn't know where this Mac can see them. Choose the library's main folder. If it's on a network share, connect to the share in Finder first."
        }
    }
}
