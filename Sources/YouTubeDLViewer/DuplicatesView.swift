import SwiftUI
import YouTubeDLViewerCore

/// Compares copies of the same video, marks the ones to delete, and lists their files.
/// The server finds the copies and keeps the marks. Nothing here deletes a file.
struct DuplicatesView: View {
    static let windowID = "duplicates"

    var model: LibraryModel
    @State private var groups: [DuplicateGroup]?
    @State private var selection: DuplicateGroup.ID?
    @State private var problem: String?
    @State private var saving = false
    @State private var showingFiles = false
    /// Kept while the server still has files to read.
    @State private var reading: LibraryStats?

    var body: some View {
        Group {
            if let groups {
                if groups.isEmpty {
                    ContentUnavailableView(
                        "No Duplicates",
                        systemImage: "checkmark.circle",
                        description: Text("No two files look like the same video.")
                    )
                } else {
                    review(groups)
                }
            } else if let problem {
                ContentUnavailableView("Duplicates", systemImage: "square.on.square", description: Text(problem))
            } else {
                ProgressView()
            }
        }
        .frame(minWidth: 860, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .task(id: Source(folder: model.folderURL, scan: model.lastScan)) {
            await refresh()
            await followReading()
        }
        .sheet(isPresented: $showingFiles) {
            DuplicateFilesSheet(model: model)
        }
    }

    /// The list is asked for again when another library opens or a rescan ends.
    private struct Source: Equatable {
        var folder: URL?
        var scan: Date?
    }

    private func review(_ groups: [DuplicateGroup]) -> some View {
        VStack(spacing: 0) {
            if let reading {
                DuplicateReadingProgress(stats: reading, busy: saving) { Task { await refresh() } }
                Divider()
            }
            HSplitView {
                List(selection: $selection) {
                    section("Same YouTube video", groups.filter { $0.kind == .sameVideo })
                    section("Likely the same video", groups.filter { $0.kind == .likely })
                }
                .frame(minWidth: 260, idealWidth: 320, maxWidth: 460)
                Group {
                    if let group = groups.first(where: { $0.id == selection }) {
                        DuplicateComparison(model: model, group: group, saving: saving) { ids, marked in
                            mark(ids, marked)
                        }
                        .id(group.id)
                    } else {
                        ContentUnavailableView("Select a video to compare its copies", systemImage: "square.on.square")
                    }
                }
                .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer(groups)
        }
    }

    private func section(_ title: String, _ groups: [DuplicateGroup]) -> some View {
        Section("\(title) (\(groups.count))") {
            ForEach(groups) { group in
                DuplicateGroupRow(group: group)
            }
        }
    }

    private func footer(_ groups: [DuplicateGroup]) -> some View {
        let marked = Self.markedCopies(groups)
        let extras = Self.suggestedExtras(groups)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(marked.count) marked · \(Format.bytes(marked.reduce(0) { $0 + $1.fileSize }))")
                    .monospacedDigit()
                if let problem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Spacer()
            Button("Mark Suggested (\(extras.count))") { mark(extras, true) }
                .disabled(extras.isEmpty || saving)
                .help("Marks every extra copy of the same YouTube video, except where a copy needs a closer look")
            Button("Clear Marks") { mark(marked.map(\.id), false) }
                .disabled(marked.isEmpty || saving)
            Button("List Files to Delete…") { showingFiles = true }
                .buttonStyle(.borderedProminent)
                .disabled(marked.isEmpty || saving)
        }
        .padding(12)
    }

    /// A copy can be in two groups and still counts once.
    private static func markedCopies(_ groups: [DuplicateGroup]) -> [DuplicateCopy] {
        var seen: Set<Int64> = []
        return groups.flatMap(\.copies).filter { $0.isMarked && seen.insert($0.id).inserted }
    }

    /// Groups where a choice was already made are left alone.
    private static func suggestedExtras(_ groups: [DuplicateGroup]) -> [Int64] {
        groups.filter { group in
            group.kind == .sameVideo && group.caution == nil && !group.copies.contains(where: \.isMarked)
        }.flatMap { $0.copies.dropFirst().map(\.id) }
    }

    private func refresh() async {
        await update { try await model.duplicateReport() }
    }

    /// Asks how far the server is until it has read every file, then compares the copies again.
    /// The comparison stays put until then, so a column can't change places under the pointer.
    private func followReading() async {
        reading = nil
        while !Task.isCancelled {
            if let stats = try? await model.libraryStats(), !Task.isCancelled {
                if stats.mediaPending == 0 {
                    let wasReading = reading != nil
                    reading = nil
                    if wasReading { await refresh() }
                    return
                }
                reading = stats
            }
            try? await Task.sleep(for: .seconds(reading?.mediaReading == false ? 30 : 5))
        }
    }

    private func mark(_ ids: [Int64], _ marked: Bool) {
        Task { await update { try await model.markDuplicates(ids, marked: marked) } }
    }

    private func update(_ request: () async throws -> DuplicateReport?) async {
        saving = true
        defer { saving = false }
        do {
            let report = try await request()
            guard !Task.isCancelled else { return }
            groups = report?.groups
            problem = report == nil ? "Set the index server in Settings." : nil
            if let groups, !groups.contains(where: { $0.id == selection }) { selection = groups.first?.id }
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }
}

/// How many files the server has read. Until it has read a copy, its resolution and codecs are not known.
private struct DuplicateReadingProgress: View {
    var stats: LibraryStats
    var busy: Bool
    var refresh: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if stats.mediaReaderInstalled {
                ProgressView(value: Double(stats.videos - stats.mediaPending), total: Double(max(stats.videos, 1)))
                    .frame(width: 180)
            }
            Text(text)
                .monospacedDigit()
            Spacer(minLength: 0)
            Button("Refresh", action: refresh)
                .disabled(busy)
                .help("Compares the copies again with what the server has read so far")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var text: String {
        guard stats.mediaReaderInstalled else {
            return "Install ffmpeg on the index server to compare resolution and codecs."
        }
        let count = "\(Format.decimal(Int64(stats.videos - stats.mediaPending))) of \(Format.decimal(Int64(stats.videos)))"
        return stats.mediaReading
            ? "The server is reading resolution and codecs · \(count) files"
            : "The server has read \(count) files. Rescan to read the rest."
    }
}

private struct DuplicateGroupRow: View {
    var group: DuplicateGroup

    var body: some View {
        let marked = group.copies.count(where: \.isMarked)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.copies[0].title)
                    .lineLimit(1)
                Text("\(group.copies.count) copies · \(Format.bytes(group.copies.reduce(0) { $0 + $1.fileSize }))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if group.noneStays {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("Every copy is marked")
            } else if marked > 0 {
                Text("\(marked) marked")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .help(group.copies[0].title)
    }
}

/// One column for each copy. Rows where the copies differ stand out.
private struct DuplicateComparison: View {
    var model: LibraryModel
    var group: DuplicateGroup
    var saving: Bool
    var mark: ([Int64], Bool) -> Void

    private static let columnWidth: CGFloat = 250

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 14) {
                if group.noneStays {
                    note("Every copy is marked. Deleting all of them loses this video.", "exclamationmark.triangle.fill", .orange)
                }
                if let caution = group.caution {
                    note(caution, "eye", .secondary)
                }
                Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        Color.clear.frame(width: 90, height: 1)
                        ForEach(group.copies) { copy in
                            heading(copy)
                        }
                    }
                    Divider()
                    row("Length") { Format.duration($0.duration) }
                    row("Size") { Format.bytes($0.fileSize) }
                    row("Bitrate") { Self.bitrate($0) }
                    row("Resolution") { $0.resolutionLabel }
                    row("Video") { $0.videoLabel }
                    row("Audio") { $0.audioLabel }
                    row("Channel") { $0.channel.isEmpty ? "Unknown" : $0.channel }
                    row("Uploaded") { $0.uploadDate.flatMap { Format.isoDay(from: $0) } ?? "Unknown" }
                    row("YouTube id") { $0.youtubeID.isEmpty ? "None" : $0.youtubeID }
                    row("On YouTube") { $0.goneFromYouTube.map { $0 ? "Gone" : "Yes" } ?? "Not checked" }
                    row("Details file") { $0.hasInfoJSON ? "Yes" : "No" }
                    row("Watched") { Self.watched($0) }
                    row("Favorite") { $0.isFavorite ? "Yes" : "No" }
                    row("File") { $0.path }
                }
                Text("Bitrate alone can mislead. AV1 and VP9 look as good as H.264 at a lower bitrate.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
        }
        .defaultScrollAnchor(.topLeading)
    }

    private func note(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .foregroundStyle(color)
    }

    private func heading(_ copy: DuplicateCopy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DuplicateThumbnail(model: model, copy: copy)
                .frame(width: Self.columnWidth, height: Self.columnWidth * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .opacity(copy.isMarked ? 0.45 : 1)
            Text(copy.title)
                .font(.callout.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .help(copy.title)
            Toggle("Delete this copy", isOn: Binding(
                get: { copy.isMarked },
                set: { mark([copy.id], $0) }
            ))
            .toggleStyle(.checkbox)
            .disabled(saving)
            Text(copy.id == group.suggestedID ? "Suggested to keep: \(group.suggestionReason)" : " ")
                .font(.caption)
                .foregroundStyle(.green)
                .lineLimit(2, reservesSpace: true)
            Button("Show in Library") { model.showVideo(copy.id) }
                .buttonStyle(.link)
                .font(.caption)
        }
        .frame(width: Self.columnWidth, alignment: .leading)
    }

    private func row(_ title: String, _ value: @escaping (DuplicateCopy) -> String) -> some View {
        let differs = Set(group.copies.map(value)).count > 1
        return GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            ForEach(group.copies) { copy in
                Text(value(copy))
                    .fontWeight(differs ? .semibold : .regular)
                    .foregroundStyle(differs ? .primary : .secondary)
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: Self.columnWidth, alignment: .leading)
            }
        }
        .font(.callout)
    }

    private static func bitrate(_ copy: DuplicateCopy) -> String {
        guard let bitrate = copy.bitrate else { return "Unknown" }
        if bitrate < 1_000_000 { return "\(Int((bitrate / 1000).rounded())) kbps" }
        return String(format: "%.1f Mbps", bitrate / 1_000_000)
    }

    private static func watched(_ copy: DuplicateCopy) -> String {
        copy.watchStatus == .inProgress ? "Up to \(Format.duration(copy.watchPosition))" : copy.watchStatus.label
    }
}

private struct DuplicateThumbnail: View {
    var model: LibraryModel
    var copy: DuplicateCopy
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: copy.isSoundOnly ? "music.note" : "film")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: copy.id) {
            guard copy.hasThumbnail, let data = await model.thumbnailData(videoID: copy.id) else { return }
            image = NSImage(data: data)
        }
        .accessibilityHidden(true)
    }
}

/// The files of every marked copy, with paths for the machine that holds the archive.
private struct DuplicateFilesSheet: View {
    var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var list: DuplicateFileList?
    @State private var folder = ""
    @State private var problem: String?
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Files to Delete")
                .font(.title2.weight(.semibold))
            if let list {
                content(list)
            } else if problem == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
            if list == nil { Spacer(minLength: 0) }
            buttons
        }
        .padding(20)
        .frame(width: 780, height: 560)
        .task { await update { try await model.duplicateFiles() } }
    }

    @ViewBuilder
    private func content(_ list: DuplicateFileList) -> some View {
        Text(
            "\(list.videos) \(list.videos == 1 ? "video" : "videos") and the files that belong to them: "
                + "\(list.files) \(list.files == 1 ? "file" : "files"), \(Format.bytes(list.bytes)). "
                + "This app does not delete them. Run the commands on the server, then rescan. "
                + "Watch progress and favorites move to the copy you keep during that rescan."
        )
        .fixedSize(horizontal: false, vertical: true)
        HStack {
            TextField("Archive folder on the server", text: $folder, prompt: Text("/path/to/youtube-dl"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(saveFolder)
            Button("Save Folder", action: saveFolder)
                .disabled(folder.trimmingCharacters(in: .whitespacesAndNewlines) == (list.archiveFolder ?? ""))
        }
        Text(
            list.archiveFolder == nil
                ? "Enter the folder that is mounted as \(list.serverFolder). It is on the left of “:\(list.serverFolder)” in compose.yaml on the server."
                : "This folder is \(list.serverFolder) to the index server."
        )
        .font(.caption)
        .foregroundStyle(list.archiveFolder == nil ? .primary : .secondary)
        warnings("No copy of these would be left:", list.losing, .orange)
        warnings("Left out of the list:", list.skipped, .secondary)
        ScrollView([.horizontal, .vertical]) {
            Text(list.paths)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize()
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .defaultScrollAnchor(.topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func warnings(_ title: String, _ lines: [String], _ color: Color) -> some View {
        if !lines.isEmpty {
            ScrollView {
                Text(([title] + lines).joined(separator: "\n"))
                    .font(.callout)
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 70)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        // Paths from inside the container would not exist in a shell on the server.
        let ready = list?.archiveFolder != nil && list?.files ?? 0 > 0
        return HStack {
            Button("Copy Paths") {
                model.copy(list?.paths ?? "")
                copied = "Paths copied"
            }
            .disabled(!ready)
            Button("Copy rm Commands") {
                model.copy(list?.commands ?? "")
                copied = "Commands copied"
            }
            .disabled(!ready)
            .help("One quoted command for each file, to paste into a shell on the server")
            if let copied {
                Text(copied)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(model.isScanning ? "Scanning…" : "Rescan") {
                model.rescan()
                dismiss()
            }
            .disabled(model.isScanning)
            .help("Press this after you delete the files")
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func saveFolder() {
        let folder = folder
        Task { await update { try await model.setArchiveFolder(folder) } }
    }

    private func update(_ request: () async throws -> DuplicateFileList?) async {
        do {
            let loaded = try await request()
            list = loaded
            folder = loaded?.archiveFolder ?? ""
            problem = loaded == nil ? "Set the index server in Settings." : nil
            copied = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}
