import SwiftUI

@main
struct YouTubeDLViewerApp: App {
    @State private var model = LibraryModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}
