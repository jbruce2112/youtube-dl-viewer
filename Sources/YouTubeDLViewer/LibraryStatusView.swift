import Charts
import SwiftUI
import YouTubeDLViewerCore

/// Figures for the whole library. The index server works them out, and this window asks again while it is open.
struct LibraryStatusView: View {
    static let windowID = "library-status"

    var model: LibraryModel
    @State private var stats: LibraryStats?
    @State private var problem: String?

    var body: some View {
        Group {
            if let stats {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                        }
                        StatusOverview(stats: stats)
                        StatusFormats(stats: stats)
                        StatusCoverage(stats: stats)
                        StatusSpace(stats: stats)
                        StatusAdded(stats: stats)
                        StatusCleanup(model: model, stats: stats)
                        Text(scanLine(stats))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let problem {
                ContentUnavailableView {
                    Label("Library Status", systemImage: "chart.bar")
                } description: {
                    Text(problem)
                }
            } else {
                ProgressView()
            }
        }
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
        .task(id: model.folderURL) {
            stats = nil
            problem = nil
            while !Task.isCancelled {
                await load()
                let busy = stats?.mediaReading == true || model.availabilityCheckRunning
                try? await Task.sleep(for: .seconds(busy ? 5 : 30))
            }
        }
    }

    private func load() async {
        do {
            let loaded = try await model.libraryStats()
            guard !Task.isCancelled else { return }
            stats = loaded
            problem = loaded == nil ? "Set the index server in Settings." : nil
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }

    private func scanLine(_ stats: LibraryStats) -> String {
        guard let date = stats.lastScan else { return "Not scanned yet" }
        return "Last rescan: \(Format.fileTimestamp(date))"
    }
}

private struct StatusOverview: View {
    var stats: LibraryStats

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                StatusTile(title: "Videos", value: Format.decimal(Int64(stats.videos)), note: nil)
                StatusTile(title: "Size", value: Format.bytes(stats.bytes), note: freeNote)
                StatusTile(title: "Running time", value: Format.hours(stats.totalSeconds), note: lengthNote)
                StatusTile(
                    title: "Time watched",
                    value: Format.hours(stats.watchedSeconds),
                    note: "\(LibraryStats.percent(stats.watchedSeconds, of: stats.totalSeconds)) of the running time"
                )
            }
            Text(watchedNote)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var freeNote: String? {
        guard let free = stats.freeBytes else { return nil }
        return "\(Format.bytes(free)) free on the server"
    }

    private var lengthNote: String? {
        guard stats.unknownLengths > 0 else { return nil }
        return "\(Format.decimal(Int64(stats.unknownLengths))) have no known length"
    }

    private var watchedNote: String {
        let watched = Format.decimal(Int64(stats.watchedVideos))
        let partial = Format.decimal(Int64(stats.inProgressVideos))
        return "\(watched) watched and \(partial) in progress. Time watched is the full length of each watched video "
            + "plus how far you are into the others. Watching a video twice counts once."
    }
}

private struct StatusTile: View {
    var title: String
    var value: String
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct StatusSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text(title)
                .font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One labeled bar. The bar is the share of the whole, and the text beside it says the same thing.
private struct StatusBarRow: View {
    var name: String
    var fraction: Double
    var value: String

    var body: some View {
        HStack(spacing: 10) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 170, alignment: .leading)
                .help(name)
            GeometryReader { area in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.quaternary)
                    if fraction > 0 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.accentColor)
                            .frame(width: max(area.size.width * fraction, 2))
                    }
                }
            }
            .frame(height: 8)
            Text(value)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 210, alignment: .trailing)
        }
        .font(.callout)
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
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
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
        StatusSection(title: "Formats") {
            if !stats.mediaReaderInstalled {
                Text("Install ffmpeg on the index server to see codecs and resolutions.")
                    .foregroundStyle(.secondary)
            } else if stats.mediaPending > 0 {
                HStack(spacing: 8) {
                    if stats.mediaReading {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(pendingNote)
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            if !stats.videoCodecs.isEmpty {
                StatusBreakdown(title: "Video", shares: stats.videoCodecs)
                StatusBreakdown(title: "Resolution", shares: stats.resolutions)
                StatusBreakdown(title: "Audio", shares: stats.audioCodecs)
            }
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
        StatusSection(title: "Thumbnails") {
            row("With a thumbnail", pictured - stats.missingThumbnails, of: pictured)
            // An image beside the video came from YouTube with the download.
            row("From YouTube", stats.downloadedThumbnails + stats.sidecarThumbnails, of: pictured)
            row("Made by the server", stats.serverThumbnails, of: pictured)
            row("No thumbnail", stats.missingThumbnails, of: pictured)
            if soundOnly > 0 {
                Text(soundOnlyNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        StatusSection(title: "Details") {
            row("Comments", stats.withComments, of: stats.videos)
            row("YouTube tags", stats.withTags, of: stats.videos)
            row("Subjects", stats.withSubjects, of: stats.videos)
            Text(commentNote)
                .font(.caption)
                .foregroundStyle(.secondary)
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
        StatusSection(title: "Space") {
            if let free = stats.freeBytes, let volume = stats.volumeBytes, volume > 0 {
                StatusBarRow(
                    name: "Disk used",
                    fraction: LibraryStats.fraction(Double(volume - free), of: Double(volume)),
                    value: "\(Format.bytes(free)) free of \(Format.bytes(volume))"
                )
            }
            Text(channelTitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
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
        StatusSection(title: "Added per month") {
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
            Text("This goes by the date on each file. yt-dlp has often set that to the date of the video on YouTube, so older downloads can land in an earlier month.")
                .font(.caption)
                .foregroundStyle(.secondary)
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

private struct StatusCleanup: View {
    var model: LibraryModel
    var stats: LibraryStats
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        StatusSection(title: "Cleanup") {
            DisclosureGroup(duplicateTitle) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(stats.duplicates) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(group.copies) { item in
                                link(item)
                            }
                            Text("\(Format.bytes(group.extraBytes)) without the largest copy")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .disabled(stats.duplicates.isEmpty)
            Button("Review Duplicates") { openWindow(id: DuplicatesView.windowID) }
                .buttonStyle(.borderless)
                .font(.caption)
                .padding(.leading, 18)
                .help("Compare copies and list the files to delete")

            DisclosureGroup("No longer on YouTube: \(Format.decimal(Int64(stats.gone.count)))") {
                list(stats.gone)
            }
            .disabled(stats.gone.isEmpty)
            availability

            DisclosureGroup("Files the server couldn't read: \(Format.decimal(Int64(stats.unreadable.count)))") {
                list(stats.unreadable)
            }
            .disabled(stats.unreadable.isEmpty)
        }
    }

    private var duplicateTitle: String {
        guard stats.duplicateFiles > 0 else { return "Extra copies of the same video: 0" }
        return "Extra copies of the same video: \(Format.decimal(Int64(stats.duplicateFiles))) "
            + "(\(Format.bytes(stats.duplicateBytes)))"
    }

    @ViewBuilder
    private var availability: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.availabilityCheckRunning {
                ProgressView(
                    value: Double(model.availabilityCheckCompleted),
                    total: Double(max(model.availabilityCheckTotal, 1))
                )
                Text("Checking YouTube · \(model.availabilityCheckCompleted) of \(model.availabilityCheckTotal)")
                Button("Stop Check") { model.stopAvailabilityCheck() }
                    .buttonStyle(.borderless)
            } else {
                Text(
                    "YouTube has answered for \(Format.decimal(Int64(stats.availabilityChecked))) "
                        + "of \(Format.decimal(Int64(stats.withYouTubeID))). Private videos count as gone."
                )
                if let note = model.availabilityCheckNote {
                    Text(note)
                }
                Button("Check YouTube") { model.checkAvailabilityNow() }
                    .buttonStyle(.borderless)
                    .help("Asks about one video at a time. A large library takes hours.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 18)
    }

    private func list(_ items: [LibraryStats.Item]) -> some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(items) { item in
                link(item)
            }
        }
        .padding(.vertical, 6)
    }

    private func link(_ item: LibraryStats.Item) -> some View {
        Button(item.title) { model.showVideo(item.id) }
            .buttonStyle(.link)
            .lineLimit(1)
            .help("Show this video in the library")
    }
}
