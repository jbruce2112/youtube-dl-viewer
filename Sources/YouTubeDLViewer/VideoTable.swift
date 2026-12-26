import AppKit
import SwiftUI
import YouTubeDLViewerCore

/// The video list is an AppKit table with reused text cells.
/// A SwiftUI `Table` builds an `NSHostingView` per row. Removing those during a
/// resize walks every view observing the window, and a few thousand rows blocks
/// the main thread for minutes.
struct VideoTable: View {
    @Bindable var model: LibraryModel

    var body: some View {
        VideoTableRepresentable(
            model: model,
            rows: model.rows,
            selection: model.selection,
            sortOrder: model.sortOrder
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct VideoTableRepresentable: NSViewRepresentable {
    var model: LibraryModel
    var rows: [VideoListRow]
    var selection: Set<Int64>
    var sortOrder: [KeyPathComparator<VideoListRow>]

    func makeCoordinator() -> VideoTableCoordinator {
        VideoTableCoordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = VideoLibraryTableView()
        table.owner = context.coordinator
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(VideoTableCoordinator.openClickedRow(_:))
        table.headerView = NSTableHeaderView()
        table.usesAlternatingRowBackgroundColors = false
        table.style = .inset
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.allowsColumnSelection = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.gridStyleMask = []
        for spec in VideoTableColumns.all {
            table.addTableColumn(VideoTableColumns.makeColumn(spec))
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        context.coordinator.sync(table: table, rows: rows, selection: selection, sortOrder: sortOrder)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? VideoLibraryTableView else { return }
        context.coordinator.model = model
        context.coordinator.sync(table: table, rows: rows, selection: selection, sortOrder: sortOrder)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: VideoTableCoordinator) {
        guard let table = scroll.documentView as? NSTableView else { return }
        table.delegate = nil
        table.dataSource = nil
        table.target = nil
    }
}

private final class VideoLibraryTableView: NSTableView {
    weak var owner: VideoTableCoordinator?

    override func menu(for event: NSEvent) -> NSMenu? {
        nonisolated(unsafe) var built: NSMenu?
        MainActor.assumeIsolated {
            built = owner?.menu(for: event, in: self)
        }
        return built
    }
}

@MainActor
private final class VideoTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var model: LibraryModel
    private(set) var rows: [VideoListRow] = []
    private var selection: Set<Int64> = []
    private var updating = false

    init(model: LibraryModel) {
        self.model = model
    }

    func sync(
        table: NSTableView,
        rows: [VideoListRow],
        selection: Set<Int64>,
        sortOrder: [KeyPathComparator<VideoListRow>]
    ) {
        let previous = self.rows
        let selectionChanged = selection != self.selection
        self.rows = rows
        self.selection = selection
        let idsChanged = previous.count != rows.count
            || zip(previous, rows).contains(where: { $0.0.id != $0.1.id })
        if idsChanged {
            updating = true
            table.reloadData()
            updating = false
            applySelection(table)
        } else {
            var changed = IndexSet()
            for index in rows.indices where rows[index] != previous[index] {
                changed.insert(index)
            }
            if !changed.isEmpty {
                updating = true
                table.reloadData(
                    forRowIndexes: changed,
                    columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns)
                )
                updating = false
            }
            if selectionChanged {
                applySelection(table)
            }
        }
        applySortDescriptors(VideoTableColumns.descriptors(from: sortOrder), on: table)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, rows.indices.contains(row) else { return nil }
        let identifier = tableColumn.identifier
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView)
            ?? VideoTableColumns.makeCell(identifier: identifier)
        VideoTableColumns.configure(cell, row: rows[row], columnID: identifier.rawValue)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, let table = notification.object as? NSTableView else { return }
        let chosen = Set(table.selectedRowIndexes.compactMap { index -> Int64? in
            rows.indices.contains(index) ? rows[index].id : nil
        })
        guard chosen != selection else { return }
        selection = chosen
        model.selection = chosen
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !updating else { return }
        let comparators = VideoTableColumns.comparators(from: tableView.sortDescriptors)
        guard comparators != model.sortOrder else { return }
        model.sortOrder = comparators
        model.applySort()
    }

    @objc func openClickedRow(_ sender: NSTableView) {
        let index = sender.clickedRow
        guard rows.indices.contains(index) else { return }
        let id = rows[index].id
        let ids = selection.contains(id) ? selection : [id]
        model.playInline(ids: ids)
    }

    func menu(for event: NSEvent, in table: NSTableView) -> NSMenu {
        let point = table.convert(event.locationInWindow, from: nil)
        let index = table.row(at: point)
        let ids: Set<Int64>
        if rows.indices.contains(index) {
            let id = rows[index].id
            if selection.contains(id) {
                ids = selection
            } else {
                ids = [id]
                selection = ids
                applySelection(table)
                model.selection = ids
            }
        } else {
            ids = selection
        }
        return VideoTableMenu.menu(model: model, ids: ids)
    }

    private func applySelection(_ table: NSTableView) {
        let wanted = IndexSet(rows.enumerated().compactMap { selection.contains($0.element.id) ? $0.offset : nil })
        guard table.selectedRowIndexes != wanted else { return }
        updating = true
        table.selectRowIndexes(wanted, byExtendingSelection: false)
        updating = false
    }

    private func applySortDescriptors(_ descriptors: [NSSortDescriptor], on table: NSTableView) {
        guard !sameSort(table.sortDescriptors, descriptors) else { return }
        updating = true
        table.sortDescriptors = descriptors
        updating = false
    }

    private func sameSort(_ lhs: [NSSortDescriptor], _ rhs: [NSSortDescriptor]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.key == $1.key && $0.ascending == $1.ascending }
    }
}

@MainActor
private enum VideoTableColumns {
    struct Spec {
        var id: String
        var title: String
        var width: CGFloat
        var min: CGFloat
        var max: CGFloat
        var flexible: Bool
        var ascending: Bool
        var alignment: NSTextAlignment
        var monospaced: Bool
    }

    static let all: [Spec] = [
        Spec(id: "title", title: "Title", width: 360, min: 200, max: 4000, flexible: true, ascending: true, alignment: .left, monospaced: false),
        Spec(id: "progress", title: "Progress", width: 96, min: 72, max: 120, flexible: false, ascending: true, alignment: .left, monospaced: true),
        Spec(id: "channel", title: "Channel", width: 160, min: 110, max: 240, flexible: false, ascending: true, alignment: .left, monospaced: false),
        Spec(id: "date", title: "Date", width: 112, min: 96, max: 130, flexible: false, ascending: false, alignment: .left, monospaced: true),
        Spec(id: "duration", title: "Duration", width: 84, min: 72, max: 110, flexible: false, ascending: true, alignment: .right, monospaced: true),
        Spec(id: "size", title: "Size", width: 88, min: 72, max: 120, flexible: false, ascending: true, alignment: .right, monospaced: true),
    ]

    static func makeColumn(_ spec: Spec) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.id))
        column.title = spec.title
        column.width = spec.width
        column.minWidth = spec.min
        column.maxWidth = spec.max
        column.resizingMask = spec.flexible ? [.autoresizingMask, .userResizingMask] : .userResizingMask
        column.sortDescriptorPrototype = NSSortDescriptor(key: spec.id, ascending: spec.ascending)
        return column
    }

    static func makeCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let spec = all.first { $0.id == identifier.rawValue }
        let cell = NSTableCellView()
        let text = NSTextField(labelWithString: "")
        text.translatesAutoresizingMaskIntoConstraints = false
        text.lineBreakMode = .byTruncatingTail
        text.maximumNumberOfLines = 1
        text.alignment = spec?.alignment ?? .left
        text.font = spec?.monospaced == true
            ? .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            : .systemFont(ofSize: NSFont.systemFontSize)
        cell.identifier = identifier
        cell.addSubview(text)
        cell.textField = text
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    static func configure(_ cell: NSTableCellView, row: VideoListRow, columnID: String) {
        let text = cell.textField
        text?.attributedStringValue = NSAttributedString(string: "")
        switch columnID {
        case "title":
            text?.attributedStringValue = title(row)
            cell.toolTip = row.filename
        case "progress":
            switch row.watchStatus {
            case .unwatched:
                text?.stringValue = "—"
                text?.textColor = .tertiaryLabelColor
                cell.toolTip = nil
            case .inProgress:
                text?.stringValue = row.progressLabel
                text?.textColor = .secondaryLabelColor
                cell.toolTip = "Stopped at \(row.progressLabel)"
            case .watched:
                text?.attributedStringValue = symbol("checkmark", description: "Watched", color: .secondaryLabelColor)
                cell.toolTip = "Watched"
            }
        case "channel":
            let missing = row.channel.isEmpty
            text?.stringValue = missing ? "—" : row.channel
            text?.textColor = missing ? .tertiaryLabelColor : .labelColor
            cell.toolTip = nil
        case "date":
            text?.stringValue = row.dateLabel
            text?.textColor = row.dateIsUploadDate ? .labelColor : .secondaryLabelColor
            cell.toolTip = row.dateIsUploadDate ? "Upload date" : "File modification date"
        case "duration":
            text?.stringValue = row.durationLabel
            text?.textColor = .secondaryLabelColor
            cell.toolTip = nil
        case "size":
            text?.stringValue = row.sizeLabel
            text?.textColor = .secondaryLabelColor
            cell.toolTip = nil
        default:
            text?.stringValue = ""
            cell.toolTip = nil
        }
    }

    static func comparators(from descriptors: [NSSortDescriptor]) -> [KeyPathComparator<VideoListRow>] {
        let mapped = descriptors.compactMap { descriptor -> KeyPathComparator<VideoListRow>? in
            guard let id = descriptor.key else { return nil }
            let order: SortOrder = descriptor.ascending ? .forward : .reverse
            switch id {
            case "title": return KeyPathComparator(\.titleSort, order: order)
            case "progress": return KeyPathComparator(\.progressSort, order: order)
            case "channel": return KeyPathComparator(\.channelSort, order: order)
            case "date": return KeyPathComparator(\.dateSort, order: order)
            case "duration": return KeyPathComparator(\.durationSort, order: order)
            case "size": return KeyPathComparator(\.sizeSort, order: order)
            default: return nil
            }
        }
        return mapped.isEmpty ? [KeyPathComparator(\.dateSort, order: .reverse)] : mapped
    }

    static func descriptors(from comparators: [KeyPathComparator<VideoListRow>]) -> [NSSortDescriptor] {
        let source = comparators.isEmpty ? [KeyPathComparator(\VideoListRow.dateSort, order: .reverse)] : comparators
        return source.compactMap { comparator in
            let id: String
            switch comparator.keyPath {
            case \VideoListRow.titleSort: id = "title"
            case \VideoListRow.progressSort: id = "progress"
            case \VideoListRow.channelSort: id = "channel"
            case \VideoListRow.dateSort: id = "date"
            case \VideoListRow.durationSort: id = "duration"
            case \VideoListRow.sizeSort: id = "size"
            default: return nil
            }
            return NSSortDescriptor(key: id, ascending: comparator.order == .forward)
        }
    }

    private static func title(_ row: VideoListRow) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if row.isFavorite {
            text.append(symbol("heart.fill", description: "Favorite", color: .systemRed))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: row.title, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.labelColor,
        ]))
        return text
    }

    private static func symbol(_ name: String, description: String, color: NSColor) -> NSAttributedString {
        let base = NSImage(systemSymbolName: name, accessibilityDescription: description)
        let configuration = NSImage.SymbolConfiguration(paletteColors: [color])
            .applying(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
        let image = base?.withSymbolConfiguration(configuration) ?? base
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -1, width: 12, height: 12)
        return NSAttributedString(attachment: attachment)
    }
}

@MainActor
private enum VideoTableMenu {
    static func menu(model: LibraryModel, ids: Set<Int64>) -> NSMenu {
        let menu = NSMenu()
        if ids.isEmpty {
            if model.serverLibraries.count > 1 {
                let library = NSMenuItem(title: "Library", action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                for entry in model.serverLibraries {
                    submenu.addItem(item(entry.title) { model.openLibrary(entry.database) })
                }
                library.submenu = submenu
                menu.addItem(library)
            }
            let rescan = item("Rescan Archive") { model.rescan() }
            rescan.isEnabled = model.folderURL != nil && !model.isScanning
            menu.addItem(rescan)
            return menu
        }

        let chosen = model.rows.filter { ids.contains($0.id) }
        let canResume = ids.count == 1 && (chosen.first?.resumePosition ?? 0) > 0
        menu.addItem(item(canResume ? "Resume" : "Play") { model.playInline(ids: ids) })
        if canResume {
            menu.addItem(item("Play from Start") { model.playInline(ids: ids, fromStart: true) })
        }
        menu.addItem(item("Open in External Player") {
            model.open(ids: ids, playerID: model.preferredPlayerID)
        })
        menu.addItem(item("Open with Default App") { model.open(ids: ids, playerID: "system") })
        let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        let players = NSMenu()
        for player in Players.options().filter({ $0.id != "system" }) {
            players.addItem(item(player.title) { model.open(ids: ids, playerID: player.id) })
        }
        players.addItem(.separator())
        players.addItem(item("Choose App…") { model.chooseAppAndOpen(ids: ids) })
        openWith.submenu = players
        menu.addItem(openWith)
        menu.addItem(.separator())
        menu.addItem(item("Mark as Watched") { model.mark(ids, watched: true) })
        menu.addItem(item("Mark as Unwatched") { model.mark(ids, watched: false) })
        let allFavorited = !chosen.isEmpty && chosen.allSatisfy(\.isFavorite)
        menu.addItem(item(allFavorited ? "Unfavorite" : "Favorite") {
            model.setFavorite(ids, isFavorite: !allFavorited)
        })
        menu.addItem(.separator())
        menu.addItem(item("Reveal in Finder") { model.reveal(ids: ids) })
        if let url = model.youtubeURL(for: ids) {
            menu.addItem(item(sourceTitle(url)) { model.openYouTube(url) })
            menu.addItem(item("Copy Link") { model.copy(url.absoluteString) })
        }
        menu.addItem(item("Copy File Path") { model.copyPaths(ids: ids) })
        return menu
    }

    private static func item(_ title: String, action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(MenuCommand.run(_:)), keyEquivalent: "")
        let command = MenuCommand(action)
        item.target = command
        item.representedObject = command
        return item
    }

    private static func sourceTitle(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host.contains("youtube") || host.contains("youtu.be") {
            return "Open on YouTube"
        }
        return "Open Source Video"
    }
}

/// Keeps the menu action alive for as long as the item does.
@MainActor
private final class MenuCommand: NSObject {
    let action: @MainActor () -> Void

    init(_ action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    @objc func run(_ sender: Any?) {
        action()
    }
}
