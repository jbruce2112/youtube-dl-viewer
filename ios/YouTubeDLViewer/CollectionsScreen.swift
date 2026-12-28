import SwiftUI
import YouTubeDLViewerCore

struct CollectionsScreen: View {
    @Bindable var model: LibraryModel

    var body: some View {
        List {
            Section("Library") {
                collectionRow(title: "All Videos", systemImage: "film", count: model.libraryCount, tag: nil)
                Button {
                    model.showFavorites()
                } label: {
                    HStack {
                        Label("Favorites", systemImage: model.favoritesOnly ? "heart.fill" : "heart")
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(Format.decimal(Int64(model.favoriteCount)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        if model.favoritesOnly {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .foregroundStyle(.primary)
                Button {
                    model.showRecent()
                } label: {
                    HStack {
                        Label("Recent", systemImage: model.recentOnly ? "clock.fill" : "clock")
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(Format.decimal(Int64(model.recentCount)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        if model.recentOnly {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .foregroundStyle(.primary)
            }
            Section("Collections") {
                if model.collections.isEmpty {
                    Text("Subjects shared by at least three videos show up here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.collections) { collection in
                        collectionRow(
                            title: collection.name,
                            systemImage: "tag",
                            count: collection.count,
                            tag: collection.tag
                        )
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Library")
        .safeAreaInset(edge: .bottom) {
            footer
        }
    }

    private func collectionRow(title: String, systemImage: String, count: Int, tag: String?) -> some View {
        Button {
            model.selectCollection(tag)
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Format.decimal(Int64(count)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if model.collectionTag == tag, !model.favoritesOnly, !model.recentOnly {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var footer: some View {
        if model.groupingRunning || model.groupingNote != nil || (model.indexReady && !model.serverKeyConfigured) {
            VStack(alignment: .leading, spacing: 8) {
                if model.groupingRunning {
                    ProgressView(value: Double(model.groupingCompleted), total: Double(max(model.groupingTotal, 1)))
                    Text("Grouping subjects · \(model.groupingCompleted) of \(model.groupingTotal)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let detail = model.groupingDetail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Pause") { model.pauseGroupingSubjects() }
                } else if let note = model.groupingNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if model.groupingPausedUntil != nil {
                        Button("Resume") { model.resumeGroupingSubjects() }
                            .disabled(!model.indexConnected || model.isScanning)
                    } else if model.serverKeyConfigured {
                        Button("Group Subjects") { model.groupSubjectsNow() }
                            .disabled(!model.indexConnected || model.isScanning)
                    }
                } else if model.indexReady && !model.serverKeyConfigured {
                    Text("Add an xAI API key on the index server to group videos by subject.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.bar)
        }
    }
}
