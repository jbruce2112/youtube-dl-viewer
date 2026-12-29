import SwiftUI
import YouTubeDLViewerCore

/// Every video in a grid, with the same sorting and filters as the iPhone app.
struct LibraryScreen: View {
    @Bindable var model: LibraryModel
    var open: (Route) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                header
                if model.presentation == .videos {
                    VideoGrid(model: model, rows: model.rows, open: open)
                } else {
                    placeholder
                        .frame(maxWidth: .infinity)
                        .padding(.top, 160)
                }
            }
        }
        // Cards grow past their edges while they have the focus.
        .scrollClipDisabled()
        .onChange(of: model.watchFilter) { _, _ in model.watchFilterChanged() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.folderTitle)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                Text(model.statusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 24)
            Menu {
                Picker("Show", selection: $model.watchFilter) {
                    ForEach(WatchFilter.allCases, id: \.self) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
                Button {
                    model.toggleFavorites()
                } label: {
                    Label("Favorites Only", systemImage: model.favoritesOnly ? "checkmark" : "heart")
                }
                if model.watchFilter != .all || model.favoritesOnly || model.recentOnly {
                    Button("Show All", systemImage: "xmark") { model.clearFilters() }
                }
            } label: {
                Label(filterLabel, systemImage: "line.3.horizontal.decrease")
            }
            .accessibilityIdentifier("filter")
            Menu {
                ForEach(LibrarySort.allCases) { item in
                    Button {
                        if model.sort == item {
                            model.sortAscending.toggle()
                        } else {
                            model.sort = item
                            model.sortAscending = item != .date
                        }
                        model.sortChanged()
                    } label: {
                        if model.sort == item {
                            Label(item.label, systemImage: model.sortAscending ? "chevron.up" : "chevron.down")
                        } else {
                            Text(item.label)
                        }
                    }
                }
            } label: {
                Label(model.sort.label, systemImage: "arrow.up.arrow.down")
            }
            .accessibilityIdentifier("sort")
        }
        .focusSection()
    }

    private var filterLabel: String {
        if model.favoritesOnly {
            return model.watchFilter == .all ? "Favorites" : "Favorites, \(model.watchFilter.label.lowercased())"
        }
        return model.watchFilter.label
    }

    @ViewBuilder
    private var placeholder: some View {
        switch model.presentation {
        case .scanning:
            ContentUnavailableView("Scanning Archive", systemImage: "timer", description: Text(model.statusLine))
        case .filteredEmpty:
            ContentUnavailableView {
                Label("Nothing in This Filter", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Show All") { model.clearFilters() }
            }
        default:
            ContentUnavailableView(
                "No Videos Yet",
                systemImage: "film",
                description: Text("Videos show up here once the index server finds them.")
            )
        }
    }
}
