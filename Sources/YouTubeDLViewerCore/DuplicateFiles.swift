import Foundation

/// The files of every marked copy, ready to paste on the machine that holds the archive.
/// This only reads folders. Deleting is left to the user.
public struct DuplicateFileList: Codable, Sendable, Equatable {
    /// The archive folder as that machine sees it. Nil until it is set, when the server runs in a container.
    public var archiveFolder: String?
    /// The folder the server itself reads, which can be a path inside a container.
    public var serverFolder: String
    public var videos = 0
    public var files = 0
    public var bytes: Int64 = 0
    /// One path on each line, as it is on disk.
    public var paths = ""
    /// One `rm` command on each line, quoted for a shell.
    public var commands = ""
    /// Marked videos of which no copy would be left.
    public var losing: [String] = []
    /// Marked videos that were left out of the list, and why.
    public var skipped: [String] = []

    public init(archiveFolder: String?, serverFolder: String) {
        self.archiveFolder = archiveFolder
        self.serverFolder = serverFolder
    }
}

enum DuplicateFiles {
    static func list(groups: [DuplicateGroup], archive: String, archiveFolder: String?) -> DuplicateFileList {
        let archive = LibraryPath.normalize(archive)
        var result = DuplicateFileList(archiveFolder: archiveFolder, serverFolder: archive)
        result.losing = groups.filter(\.noneStays).map { $0.copies[0].title }

        // A copy can be in a same-video group and in a likely one.
        var marked: [DuplicateCopy] = []
        var seen: Set<Int64> = []
        for group in groups {
            for copy in group.copies where copy.isMarked && seen.insert(copy.id).inserted {
                let staying = group.copies.filter { !$0.isMarked }
                if let problem = problem(with: copy, staying: staying) {
                    result.skipped.append("\(copy.title): \(problem)")
                } else {
                    marked.append(copy)
                }
            }
        }

        let byFolder = Dictionary(grouping: marked) { ($0.path as NSString).deletingLastPathComponent }
        for (folder, copies) in byFolder.sorted(by: { $0.key < $1.key }) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            let removing = Set(copies.map { ($0.path as NSString).lastPathComponent })
            var listed: Set<String> = []
            for copy in copies.sorted(by: { $0.path < $1.path }) {
                let name = (copy.path as NSString).lastPathComponent
                guard let relative = LibraryPath.relativePath(filePath: copy.path, rootPath: archive) else {
                    result.skipped.append("\(copy.title): It is not in the archive folder.")
                    continue
                }
                result.videos += 1
                let relativeFolder = (relative as NSString).deletingLastPathComponent
                for name in [name] + sidecars(of: name, removing: removing, in: names).sorted()
                where listed.insert(name).inserted {
                    let values = try? FileManager.default.attributesOfItem(atPath: folder + "/" + name)
                    guard values?[.type] as? FileAttributeType != .typeDirectory else { continue }
                    let base = archiveFolder == "/" ? "" : archiveFolder ?? archive
                    let path = [base, relativeFolder, name].enumerated()
                        .filter { $0.offset == 0 || !$0.element.isEmpty }.map(\.element).joined(separator: "/")
                    result.files += 1
                    result.bytes += (values?[.size] as? NSNumber)?.int64Value ?? 0
                    result.paths += path + "\n"
                    result.commands += "rm -v -- \(shellQuoted(path))\n"
                }
            }
        }
        return result
    }

    /// Why a marked copy should not be deleted on the strength of what the index says about it.
    private static func problem(with copy: DuplicateCopy, staying: [DuplicateCopy]) -> String? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: copy.path) else {
            return "The file is already gone. Rescan to update the library."
        }
        let modified = (values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let isLink = values[.type] as? FileAttributeType == .typeSymbolicLink
        if !isLink,
           (values[.size] as? NSNumber)?.int64Value != copy.fileSize || abs(modified - copy.fileMTime) >= 0.001 {
            return "The file changed since the last rescan. Rescan and compare it again."
        }
        guard staying.isEmpty || staying.contains(where: isIntact) else {
            return "The copy you keep is missing or changed. Rescan before you delete this one."
        }
        func target(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        if !isLink, staying.contains(where: { $0.path != copy.path && target($0.path) == target(copy.path) }) {
            return "The copy you keep is only a link to this file."
        }
        return nil
    }

    /// True when the file is still the one the index describes.
    private static func isIntact(_ copy: DuplicateCopy) -> Bool {
        guard let values = try? FileManager.default.attributesOfItem(atPath: copy.path) else { return false }
        if values[.type] as? FileAttributeType == .typeSymbolicLink {
            return FileManager.default.fileExists(atPath: copy.path)
        }
        let modified = (values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return (values[.size] as? NSNumber)?.int64Value == copy.fileSize && abs(modified - copy.fileMTime) < 0.001
    }

    /// The archive folder a user typed. Nil clears it.
    static func validatedFolder(_ raw: String) throws -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard text.hasPrefix("/"), !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              !text.split(separator: "/").contains("..") else {
            throw StoreError(message: "Enter the whole folder path, starting with a slash.")
        }
        let parts = text.split(separator: "/").joined(separator: "/")
        return "/" + parts
    }

    /// One shell word. A name with a line break or another control character uses the `$'…'` form of bash.
    static func shellQuoted(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        var quoted = "$'"
        for scalar in text.unicodeScalars {
            switch scalar {
            case "'", "\\": quoted += "\\" + String(scalar)
            case _ where scalar.value < 32 || scalar.value == 127: quoted += String(format: "\\%03o", scalar.value)
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "'"
    }

    private static let sidecarExtensions: Set<String> = [
        "json", "description", "jpg", "jpeg", "png", "webp", "vtt", "srt", "ass", "ssa", "ttml", "lrc", "sbv",
        "srv1", "srv2", "srv3", "json3", "xml", "url", "webloc", "desktop", "nfo",
    ]

    /// Files beside `video` that belong to it. One that also belongs to a video that stays is left out.
    static func sidecars(of video: String, removing: Set<String>, in names: [String]) -> [String] {
        func claim(_ video: String, on name: String) -> Int {
            // `a.mkv.info.json` belongs to `a.mkv` and not to `a.mp4`.
            if name.hasPrefix(video + ".") { return video.count }
            let stem = (video as NSString).deletingPathExtension
            return name.hasPrefix(stem + ".") ? stem.count : 0
        }
        func isVideo(_ name: String) -> Bool {
            VideoFiles.extensions.contains((name as NSString).pathExtension.lowercased())
        }
        let candidates = names.filter {
            sidecarExtensions.contains(($0 as NSString).pathExtension.lowercased()) && claim(video, on: $0) > 0
        }
        guard !candidates.isEmpty else { return [] }
        let staying = names.filter { isVideo($0) && !removing.contains($0) }
        return candidates.filter { name in
            let own = claim(video, on: name)
            return !staying.contains { claim($0, on: name) >= own }
        }
    }
}
