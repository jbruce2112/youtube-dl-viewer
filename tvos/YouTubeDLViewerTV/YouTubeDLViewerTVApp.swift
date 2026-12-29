import SwiftUI

@main
struct YouTubeDLViewerTVApp: App {
    @State private var model = LibraryModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}
