import SwiftUI
import UniformTypeIdentifiers

/// NSOutlineView keeps the tree, keyboard navigation, multi-selection and
/// native Finder file promises available on macOS 13.
struct ArchiveOutlineView: NSViewRepresentable {
    @ObservedObject var model: ArchiveBrowserModel
    @Binding var dialog: ArchiveItemDialog?
    let showsModifiedDate: Bool
    let showsKind: Bool
    let showsCreatedDate: Bool
    let chooseDestination: () -> Void
    let extractAll: () -> Void
    var isCollapsed = false

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = ArchiveOutline(view: self)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? ArchiveOutline)?.update(view: self)
    }
}

final class ArchiveOutline: NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Node: NSObject {
        let entry: ArchiveEntry
        init(_ entry: ArchiveEntry) { self.entry = entry }
    }

    private var tree = ArchiveBrowserOutline()
    private var nodes: [String: Node] = [:]
    private var expanded = Set<String>()
    private var indentedFolders: [Node: CGFloat] = [:]
    private var syncing = false
    private var restoreListFocus = false
    private(set) var view: ArchiveOutlineView
    var model: ArchiveBrowserModel { view.model }

    init(view: ArchiveOutlineView) {
        self.view = view
        super.init(frame: .zero)
        addColumn("name", title: "名称", width: 180)
        addColumn("size", title: "大小", width: 82)
        addColumn("modified", title: "修改时间", width: 150, hidden: !view.showsModifiedDate)
        addColumn("kind", title: "种类", width: 90, hidden: !view.showsKind)
        addColumn("created", title: "创建时间", width: 150, hidden: !view.showsCreatedDate)
        outlineTableColumn = tableColumns.first
        autoresizesOutlineColumn = false
        sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        allowsMultipleSelection = true
        allowsColumnReordering = false
        style = .inset
        backgroundColor = .clear
        rowHeight = 37
        columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        doubleAction = #selector(openItem)
        target = self
        delegate = self
        dataSource = self
        registerForDraggedTypes([.fileURL])
        setDraggingSourceOperationMask(.copy, forLocal: false)
        setAccessibilityLabel("压缩包内容")
    }

    required init?(coder: NSCoder) { nil }

    private func addColumn(_ key: String, title: String, width: CGFloat, hidden: Bool = false) {
        let column = NSTableColumn(identifier: .init(key))
        column.title = title
        column.minWidth = key == "name" ? 140 : 60
        if key != "name" { column.resizingMask = .userResizingMask }
        column.width = width
        column.isHidden = hidden
        if key == "size" { column.headerCell.alignment = .right }
        if key != "kind" { column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true) }
        addTableColumn(column)
    }

    // A zero-width outline can still receive navigation and file shortcuts.
    // Restore its focus only if the user hasn't moved on to another control.
    private func setCollapsed(_ collapsed: Bool) {
        guard isHidden != collapsed else { return }
        if collapsed {
            restoreListFocus = window?.firstResponder === self
            if restoreListFocus { window?.makeFirstResponder(nil) }
        }
        isHidden = collapsed
        if !collapsed && restoreListFocus {
            restoreListFocus = false
            if let window, window.firstResponder === window { window.makeFirstResponder(self) }
        }
    }

    func update(view: ArchiveOutlineView) {
        self.view = view
        syncing = true
        defer { syncing = false }
        isEnabled = !model.loading && !model.editing
        setCollapsed(view.isCollapsed)
        let visibility = ["modified": view.showsModifiedDate, "kind": view.showsKind, "created": view.showsCreatedDate]
        var hidColumn = false
        for column in tableColumns {
            if let visible = visibility[column.identifier.rawValue], column.isHidden == visible {
                column.isHidden = !visible
                if !visible { hidColumn = true }
            }
        }
        let changed = tree.id != model.outline.id
        if changed {
            tree = model.outline
            nodes.removeAll(keepingCapacity: true)
            reloadData()
        }
        if changed || expanded != model.expandedFolders {
            expanded = model.expandedFolders
            indentedFolders.removeAll(keepingCapacity: true)
            // Expand from the root down. Collapsed branches are never visited.
            var index = 0
            while index < numberOfRows {
                if let item = item(atRow: index) as? Node, item.entry.isDirectory {
                    if expanded.contains(item.entry.normalizedPath) {
                        expandItem(item)
                        rememberIndentation(of: item)
                    } else { collapseItem(item) }
                }
                index += 1
            }
            fitNameColumn()
        }
        // Hiding columns can leave the document at its old width. Only the name
        // column resizes, so fitting preserves user-adjusted metadata widths.
        if hidColumn { sizeToFit() }
        let rows = IndexSet(model.selectedIDs.compactMap { id -> Int? in
            guard let node = nodes[id] else { return nil }
            let index = row(forItem: node)
            return index >= 0 ? index : nil
        })
        if selectedRowIndexes != rows { selectRowIndexes(rows, byExtendingSelection: false) }
        if changed, let row = rows.first { scrollRowToVisible(row) }
    }

    // Only deep folders need extra room for their children's icons and filenames.
    private func rememberIndentation(of folder: Node) {
        let width = 96 + CGFloat(level(forItem: folder) + 1) * indentationPerLevel
        if width > 140 { indentedFolders[folder] = width }
    }

    private func fitNameColumn() {
        guard let column = outlineTableColumn else { return }
        // A collapsed ancestor can temporarily hide an expanded branch.
        let width = indentedFolders.lazy.compactMap { self.row(forItem: $0.key) >= 0 ? $0.value : nil }.max() ?? 140
        guard width != column.minWidth else { return }
        // Raising minWidth alone doesn't update the cached cell positions.
        if column.width < width { column.width = width }
        column.minWidth = width
        sizeToFit()
    }

    private func children(_ item: Any?) -> [ArchiveEntry] {
        guard let node = item as? Node else { return tree.roots }
        return tree.children[node.entry.normalizedPath] ?? []
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let entry = children(item)[index]
        if let node = nodes[entry.id] { return node }
        let node = Node(entry)
        nodes[entry.id] = node
        return node
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Node)?.entry.isDirectory == true && !children(item).isEmpty
    }

    func outlineViewItemDidExpand(_ notification: Notification) { expandedItem(notification, state: true) }
    func outlineViewItemDidCollapse(_ notification: Notification) { expandedItem(notification, state: false) }

    private func expandedItem(_ notification: Notification, state: Bool) {
        guard !syncing, let node = notification.userInfo?["NSObject"] as? Node else { return }
        model.setExpanded(state, folder: node.entry.normalizedPath)
        expanded = model.expandedFolders
        if state { rememberIndentation(of: node) }
        else { indentedFolders.removeValue(forKey: node) }
        fitNameColumn()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !syncing else { return }
        model.select(selectedRowIndexes.compactMap { (item(atRow: $0) as? Node)?.entry.id })
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !syncing, let descriptor = sortDescriptors.first else { return }
        let field: ArchiveEntrySortComparator.Field
        switch descriptor.key {
        case "modified": field = .modified
        case "created": field = .created
        case "size": field = .size
        default: field = .name
        }
        model.sortOrder = [.init(field: field, order: descriptor.ascending ? .forward : .reverse)]
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node, let column = tableColumn else { return nil }
        let entry = node.entry
        let cell = makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView
            ?? makeCell(column.identifier)
        let ext = (entry.name as NSString).pathExtension
        let text: String
        let tip: String
        switch column.identifier.rawValue {
        case "name":
            text = entry.name
            tip = entry.normalizedPath
            let type: UTType = entry.isDirectory ? .folder : (UTType(filenameExtension: ext) ?? .data)
            cell.imageView?.image = entry.isLink ? NSImage(systemSymbolName: "link", accessibilityDescription: "链接")
                : Self.icon(for: type)
        case "size":
            text = entry.isDirectory ? "" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
            tip = entry.isDirectory ? text : "\(entry.size) 字节"
        case "kind":
            if entry.isLink { text = "链接" }
            else if entry.isDirectory { text = "文件夹" }
            else { text = UTType(filenameExtension: ext)?.localizedDescription ?? (ext.isEmpty ? "文件" : ext.uppercased()) }
            tip = text
        default:
            let date = column.identifier.rawValue == "modified" ? entry.modifiedDate : entry.createdDate
            text = date?.formatted(date: .numeric, time: .shortened) ?? "—"
            tip = date?.formatted(date: .complete, time: .complete) ?? "—"
        }
        cell.textField?.stringValue = text
        cell.toolTip = tip
        return cell
    }

    // Only the selected entry is read. Other rows use type icons without decoding the archive.
    private static func icon(for type: UTType) -> NSImage {
        let symbol: String
        let color: NSColor
        if type.conforms(to: .audio) {
            symbol = "music.note"
            color = .systemPink
        } else if type.conforms(to: .movie) {
            symbol = "play.fill"
            color = .systemIndigo
        } else if type.conforms(to: .image) {
            symbol = "photo"
            color = .systemTeal
        } else {
            return NSWorkspace.shared.icon(for: type)
        }
        let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [.white])))
        return NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            color.setFill()
            shape.fill()
            if let glyph {
                glyph.draw(at: NSPoint(x: rect.midX - glyph.size.width / 2, y: rect.midY - glyph.size.height / 2),
                           from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        if id.rawValue == "name" {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 23), icon.heightAnchor.constraint(equalToConstant: 23),
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8)
            ])
        } else {
            text.font = .systemFont(ofSize: 12)
            text.textColor = .secondaryLabelColor
            if id.rawValue == "size" { text.alignment = .right }
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor).isActive = true
        }
        text.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        text.trailingAnchor.constraint(equalTo: cell.trailingAnchor).isActive = true
        return cell
    }

    @objc private func openItem() {
        guard clickedRow >= 0, let item = item(atRow: clickedRow) as? Node else { return }
        if item.entry.isDirectory {
            if model.isFiltering { model.resetFilters() }
            else if isItemExpanded(item) { collapseItem(item) }
            else { expandItem(item) }
        } else { model.openQuickLook() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isEnabled else { return nil }
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row < 0 { deselectAll(nil) }
        else if !isRowSelected(row) { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        return contextMenu()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, isEnabled, event.modifierFlags.contains(.command) {
            if [51, 117].contains(event.keyCode), model.canEdit, !model.selectedIDs.isEmpty {
                view.dialog = .delete(model.selectedEntries)
                return true
            }
            if contextMenu(shortcutsOnly: true).performKeyEquivalent(with: event) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", model.canQuickLook { model.openQuickLook() }
        else { super.keyDown(with: event) }
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let entry = (item as? Node)?.entry, model.canDrag(entry) else { return nil }
        var path = entry.parent
        while !path.isEmpty {
            if model.selectedFolderPaths.contains(path) { return nil }
            guard let slash = path.lastIndex(of: "/") else { break }
            path.removeSubrange(slash...)
        }
        let delegate = ArchiveFilePromise(model: model, entry: entry)
        let type: UTType = entry.isDirectory ? .folder : .data
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: delegate)
        provider.userInfo = delegate // NSFilePromiseProvider holds its delegate weakly.
        return provider
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard model.canEdit, info.draggingPasteboard.availableType(from: [.fileURL]) != nil,
              item == nil || (item as? Node)?.entry.isDirectory == true else { return [] }
        setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?,
                     childIndex index: Int) -> Bool {
        guard model.canEdit, let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        model.addDroppedFiles(urls, to: (item as? Node)?.entry.normalizedPath ?? "")
        return true
    }
}

private final class ArchiveFilePromise: NSObject, NSFilePromiseProviderDelegate {
    private weak var model: ArchiveBrowserModel?
    private let entry: ArchiveEntry

    init(model: ArchiveBrowserModel, entry: ArchiveEntry) {
        self.model = model
        self.entry = entry
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        entry.name
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        Task { @MainActor in
            do {
                guard let model else { throw CancellationError() }
                try await model.extractDraggedEntry(entry, to: url)
                completionHandler(nil)
            } catch { completionHandler(error) }
        }
    }
}
