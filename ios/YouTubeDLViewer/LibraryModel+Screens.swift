import SwiftUI
import YouTubeDLViewerCore

extension LibraryModel {
    /// Changes when a different library or server connection is open. Nil without one.
    var connectionID: ObjectIdentifier? { store.map { ObjectIdentifier($0) } }

    /// Shows a whole collection. A search would hide part of it.
    func openCollection(_ tag: String) {
        searchText = ""
        selectCollection(tag)
    }

    /// Looks for videos without touching the list, its search, or its filters. Without the server, this only looks at
    /// what the saved list shows.
    func findVideos(matching text: String = "", collection: String? = nil) async throws -> [VideoListRow] {
        guard let store else {
            guard collection == nil else {
                throw StoreError(message: "The index server isn't answering, and collections need it.")
            }
            return allVideos.filter { SearchQuery.savedRow($0, matches: text, scope: .all) }
        }
        return try await store.list(matching: text, scope: .all, collection: collection)
    }

    /// Nil when the comments have not been fetched yet.
    func savedComments(youtubeID: String) async throws -> [SavedComment]? {
        try await openStore().comments(for: youtubeID)
    }

    func libraryStats() async throws -> LibraryStats {
        try await openStore().stats()
    }

    /// Keeps up with which files have no picture. The video list does not carry that.
    fileprivate func watchSoundOnly() async {
        while !Task.isCancelled {
            var wait = 60
            // Only the sound-only list is wanted, so this asks for no frames.
            if let frames = try? await store?.frameSnapshotStatus(after: Date().timeIntervalSince1970) {
                guard !Task.isCancelled else { return }
                let found = Set(frames.soundOnly ?? [])
                if found != soundOnlyVideos { soundOnlyVideos = found }
                if frames.running { wait = 5 }
            }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    private func openStore() throws -> RemoteIndex {
        guard let store else { throw StoreError(message: "The index server isn't available.") }
        return store
    }
}

private struct SoundOnlyKey: Equatable {
    var connection: ObjectIdentifier?
    var epoch: Int
    var lastScan: Date?
}

extension View {
    /// Asks the server again after a reconnect, a library change, or a rescan, and now and then in between.
    func watchesSoundOnly(of model: LibraryModel) -> some View {
        task(id: SoundOnlyKey(connection: model.connectionID, epoch: model.thumbnailEpoch, lastScan: model.lastScan)) {
            await model.watchSoundOnly()
        }
    }
}
