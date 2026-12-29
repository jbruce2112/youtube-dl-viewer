import SwiftUI
import YouTubeDLViewerCore

/// A screen that opens from another one.
enum Route: Hashable {
    case video(Int64)
    case collection(tag: String, name: String)
}

struct TabsView: View {
    var model: LibraryModel

    var body: some View {
        TabView {
            Tab("Home", systemImage: "house") {
                Stack(model: model) { HomeScreen(model: model, open: $0) }
            }
            Tab("Library", systemImage: "film.stack") {
                Stack(model: model) { LibraryScreen(model: model, open: $0) }
            }
            Tab("Collections", systemImage: "rectangle.stack") {
                Stack(model: model) { CollectionsScreen(model: model, open: $0) }
            }
            Tab("Search", systemImage: "magnifyingglass", role: .search) {
                Stack(model: model) { SearchScreen(model: model, open: $0) }
            }
            Tab("Settings", systemImage: "gearshape") {
                NavigationStack { ServerScreen(model: model) }
            }
        }
    }
}

/// Each tab keeps its own place.
private struct Stack<Root: View>: View {
    var model: LibraryModel
    @ViewBuilder var root: (@escaping (Route) -> Void) -> Root
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            root(open)
                .navigationDestination(for: Route.self) { route in
                    Group {
                        switch route {
                        case .video(let id): VideoScreen(model: model, videoID: id, open: open)
                        case .collection(let tag, let name):
                            CollectionScreen(model: model, tag: tag, name: name, open: open)
                        }
                    }
                    // Back closes the app while a tab has the focus, instead of leaving this page.
                    .toolbar(.hidden, for: .tabBar)
                }
        }
    }

    private func open(_ route: Route) {
        path.append(route)
    }
}
