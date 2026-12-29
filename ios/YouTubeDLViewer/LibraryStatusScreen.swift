import Charts
import SwiftUI
import YouTubeDLViewerCore

/// Figures for the whole library. The index server works them out, and this screen asks again while it is open.
struct LibraryStatusScreen: View {
    var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var stats: LibraryStats?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if let stats {
                    List {
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                        }
                        if let warning = stats.backup?.warning {
                            Label {
                                Text(warning)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                        }
                        StatusOverview(stats: stats)
                        StatusFormats(stats: stats)
                        StatusCoverage(stats: stats)
                        StatusSpace(stats: stats)
                        StatusAdded(stats: stats)
                        StatusCleanup(stats: stats) { id in
                            dismiss()
                            model.selectedID = id
                        }
                    }
                } else if let problem {
                    ContentUnavailableView(
                        "Library Status",
                        systemImage: "chart.bar",
                        description: Text(problem)
                    )
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Library Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task(id: model.connectionID) {
            stats = nil
            problem = nil
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(stats?.mediaReading == true ? 5 : 30))
            }
        }
    }

    private func load() async {
        do {
            let loaded = try await model.libraryStats()
            guard !Task.isCancelled else { return }
            stats = loaded
            problem = nil
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }
}

private struct StatusOverview: View {
    var stats: LibraryStats

    var body: some View {
        Section {
            LazyVGrid(
                columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                alignment: .leading,
                spacing: 16
            ) {
                tile("Videos", Format.decimal(Int64(stats.videos)), note: nil)
                tile("Size", Format.bytes(stats.bytes), note: freeNote)
                tile("Running time", Format.hours(stats.totalSeconds), note: lengthNote)
                tile(
                    "Time watched",
                    Format.hours(stats.watchedSeconds),
                    note: "\(LibraryStats.percent(stats.watchedSeconds, of: stats.totalSeconds)) of the running time"
                )
            }
            .padding(.vertical, 4)
        } footer: {
            Text(([scanLine] + backupLine + [watchedNote]).joined(separator: "\n"))
        }
    }

    private func tile(_ title: String, _ value: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var freeNote: String? {
        guard let free = stats.freeBytes else { return nil }
        return "\(Format.bytes(free)) free on the server"
    }

    private var lengthNote: String? {
        guard stats.unknownLengths > 0 else { return nil }
        return stats.unknownLengths == 1
            ? "1 has no known length"
            : "\(Format.decimal(Int64(stats.unknownLengths))) have no known length"
    }

    private var scanLine: String {
        guard let date = stats.lastScan else { return "Not scanned yet." }
        return "Last rescan: \(Format.fileTimestamp(date))"
    }

    private var backupLine: [String] {
        stats.backup.map { [$0.line + ($0.lastCopy == nil ? "." : "")] } ?? []
    }

    private var watchedNote: String {
        let watched = Format.decimal(Int64(stats.watchedVideos))
        let partial = Format.decimal(Int64(stats.inProgressVideos))
        return "\(watched) watched and \(partial) in progress. Time watched is the full length of each watched video "
            + "plus how far you are into the others. Watching a video twice counts once."
    }
}

/// A name and its figure, with the share of the whole drawn underneath.
private struct StatusBarRow: View {
    var name: String
    var fraction: Double
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(value)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .font(.callout)
            ProgressView(value: fraction)
        }
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}

private struct StatusBreakdown: View {
    var title: String
    var shares: [LibraryStats.Share]

    var body: some View {
        let total = shares.reduce(0) { $0 + $1.videos }
        Section(title) {
            ForEach(shares) { share in
                StatusBarRow(
                    name: share.name,
                    fraction: LibraryStats.fraction(Double(share.videos), of: Double(total)),
                    value: "\(LibraryStats.percent(share.videos, of: total)) · "
                        + "\(Format.decimal(Int64(share.videos))) · \(Format.bytes(share.bytes))"
                )
            }
        }
    }
}

private struct StatusFormats: View {
    var stats: LibraryStats

    var body: some View {
        if !stats.mediaReaderInstalled {
            Section("Formats") {
                Text("Install ffmpeg on the index server to see codecs and resolutions.")
                    .foregroundStyle(.secondary)
            }
        } else if stats.mediaPending > 0 {
            Section("Formats") {
                HStack(spacing: 10) {
                    if stats.mediaReading { ProgressView() }
                    Text(pendingNote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        if !stats.videoCodecs.isEmpty {
            StatusBreakdown(title: "Video", shares: stats.videoCodecs)
            StatusBreakdown(title: "Resolution", shares: stats.resolutions)
            StatusBreakdown(title: "Audio", shares: stats.audioCodecs)
        }
    }

    private var pendingNote: String {
        let left = Format.decimal(Int64(stats.mediaPending))
        if stats.mediaReading {
            return "The server is reading the files. \(left) left."
        }
        return "\(left) not read yet. Rescan to read them."
    }
}

private struct StatusCoverage: View {
    var stats: LibraryStats

    var body: some View {
        Section {
            row("With a thumbnail", pictured - stats.missingThumbnails, of: pictured)
            // An image beside the video came from YouTube with the download.
            row("From YouTube", stats.downloadedThumbnails + stats.sidecarThumbnails, of: pictured)
            row("Made by the server", stats.serverThumbnails, of: pictured)
            row("No thumbnail", stats.missingThumbnails, of: pictured)
        } header: {
            Text("Thumbnails")
        } footer: {
            if soundOnly > 0 {
                Text(soundOnlyNote)
            }
        }
        Section {
            row("Comments", stats.withComments, of: stats.videos)
            row("YouTube tags", stats.withTags, of: stats.videos)
            row("Subjects", stats.withSubjects, of: stats.videos)
        } header: {
            Text("Details")
        } footer: {
            Text(commentNote)
        }
    }

    private var soundOnly: Int { stats.soundOnlyWithoutThumbnail ?? 0 }

    /// Everything except the files with no thumbnail and no picture to make one from.
    private var pictured: Int { stats.videos - soundOnly }

    private var soundOnlyNote: String {
        soundOnly == 1
            ? "1 sound-only file without a thumbnail is not counted here."
            : "\(Format.decimal(Int64(soundOnly))) sound-only files without a thumbnail are not counted here."
    }

    private func row(_ name: String, _ count: Int, of whole: Int) -> some View {
        StatusBarRow(
            name: name,
            fraction: LibraryStats.fraction(Double(count), of: Double(whole)),
            value: "\(LibraryStats.percent(count, of: whole)) · \(Format.decimal(Int64(count)))"
        )
    }

    private var commentNote: String {
        let empty = Format.decimal(Int64(stats.commentsChecked - stats.withComments))
        let waiting = Format.decimal(Int64(stats.videos - stats.commentsChecked))
        return "\(empty) videos were checked and have no comments. \(waiting) have not been checked."
    }
}

private struct StatusSpace: View {
    var stats: LibraryStats

    var body: some View {
        if let free = stats.freeBytes, let volume = stats.volumeBytes, volume > 0 {
            Section("Space") {
                StatusBarRow(
                    name: "Disk used",
                    fraction: LibraryStats.fraction(Double(volume - free), of: Double(volume)),
                    value: "\(Format.bytes(free)) free of \(Format.bytes(volume))"
                )
            }
        }
        if !stats.channels.isEmpty {
            Section(channelTitle) {
                ForEach(stats.channels) { channel in
                    StatusBarRow(
                        name: channel.name,
                        fraction: LibraryStats.fraction(Double(channel.bytes), of: Double(stats.bytes)),
                        value: "\(LibraryStats.percent(Double(channel.bytes), of: Double(stats.bytes))) · "
                            + "\(Format.decimal(Int64(channel.videos))) · \(Format.bytes(channel.bytes))"
                    )
                }
            }
        }
    }

    private var channelTitle: String {
        guard stats.channelCount > stats.channels.count else { return "Channels" }
        return "Largest channels, of \(Format.decimal(Int64(stats.channelCount)))"
    }
}

private struct StatusAdded: View {
    var stats: LibraryStats
    @State private var selected: Date?

    private struct Bar: Identifiable {
        var id: String
        var date: Date
        var videos: Int
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text(headline)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Chart(bars) { bar in
                    BarMark(
                        x: .value("Month", bar.date, unit: .month),
                        y: .value("Videos", bar.videos)
                    )
                    .foregroundStyle(Color.accentColor)
                }
                .chartXSelection(value: $selected)
                .frame(height: 160)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Added per month")
        } footer: {
            Text("This goes by the date on each file. yt-dlp has often set that to the date of the video on YouTube, so older downloads can land in an earlier month.")
        }
    }

    private var bars: [Bar] {
        stats.addedByMonth.compactMap { entry in
            let parts = entry.month.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2,
                  let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: 1))
            else { return nil }
            return Bar(id: entry.month, date: date, videos: entry.videos)
        }
    }

    private var headline: String {
        if let selected,
           let bar = bars.first(where: { Calendar.current.isDate($0.date, equalTo: selected, toGranularity: .month) }) {
            let month = bar.date.formatted(.dateTime.month(.wide).year())
            return "\(month): \(Format.decimal(Int64(bar.videos)))"
        }
        let total = bars.reduce(0) { $0 + $1.videos }
        return "\(Format.decimal(Int64(total))) in the last 24 months"
    }
}

/// Only counts and lists. Comparing copies happens on the Mac.
private struct StatusCleanup: View {
    var stats: LibraryStats
    var show: (Int64) -> Void

    var body: some View {
        Section {
            LabeledContent("Extra copies of the same video") {
                Text(duplicateCount)
                    .monospacedDigit()
            }
            group("No longer on YouTube", stats.gone)
            group("Files the server couldn't read", stats.unreadable)
        } header: {
            Text("Cleanup")
        } footer: {
            Text(
                "Compare extra copies in the Mac app. YouTube has answered for "
                    + "\(Format.decimal(Int64(stats.availabilityChecked))) of \(Format.decimal(Int64(stats.withYouTubeID))). "
                    + "Private videos count as gone."
            )
        }
    }

    private var duplicateCount: String {
        let count = Format.decimal(Int64(stats.duplicateFiles))
        return stats.duplicateFiles > 0 ? "\(count) (\(Format.bytes(stats.duplicateBytes)))" : count
    }

    @ViewBuilder
    private func group(_ title: String, _ items: [LibraryStats.Item]) -> some View {
        let count = Format.decimal(Int64(items.count))
        if items.isEmpty {
            LabeledContent(title, value: count)
        } else {
            DisclosureGroup {
                ForEach(items) { item in
                    Button(item.title) { show(item.id) }
                        .lineLimit(2)
                }
            } label: {
                LabeledContent(title, value: count)
            }
        }
    }
}
