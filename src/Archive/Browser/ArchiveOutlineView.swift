import SwiftUI
import UniformTypeIdentifiers

/// NSOutlineView keeps the tree, keyboard navigation, multi-selection and
/// native Finder file promises available on macOS 13.
struct ArchiveOutlineView: NSViewRepresentable {
    @ObservedObject var model: ArchiveBrowserModel
    @Binding var dialog: ArchiveItemDialog?
    let showsCreatedDate: Bool
    let chooseDestination: () -> Void
    let extractAll: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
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
    private var syncing = false
    private(set) var view: ArchiveOutlineView
    var model: ArchiveBrowserModel { view.model }

    init(view: ArchiveOutlineView) {
        self.view = view
        super.init(frame: .zero)
        addColumn("name", title: "名称", width: 250)
        addColumn("size", title: "大小", width: 82)
        addColumn("modified", title: "修改时间", width: 150)
        addColumn("kind", title: "种类", width: 90)
        addColumn("created", title: "创建时间", width: 150)
        outlineTableColumn = tableColumns.first
        sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        allowsMultipleSelection = true
        allowsColumnReordering = false
        style = .inset
        rowHeight = 26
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

    private func addColumn(_ key: String, title: String, width: CGFloat) {
        let column = NSTableColumn(identifier: .init(key))
        column.title = title
        column.minWidth = key == "name" ? 140 : 60
        column.width = width
        if key != "kind" { column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true) }
        addTableColumn(column)
    }

    func update(view: ArchiveOutlineView) {
        self.view = view
        syncing = true
        defer { syncing = false }
        isEnabled = !model.loading && !model.editing
        tableColumns.last?.isHidden = !view.showsCreatedDate
        let changed = tree.id != model.outline.id
        if changed {
            tree = model.outline
            nodes.removeAll(keepingCapacity: true)
            reloadData()
        }
        if changed || expanded != model.expandedFolders {
            expanded = model.expandedFolders
            // Expand from the root down. Collapsed branches are never visited.
            var index = 0
            while index < numberOfRows {
                if let item = item(atRow: index) as? Node, item.entry.isDirectory {
                    if expanded.contains(item.entry.normalizedPath) { expandItem(item) }
                    else { collapseItem(item) }
                }
                index += 1
            }
        }
        let rows = IndexSet(model.selectedIDs.compactMap { id -> Int? in
            guard let node = nodes[id] else { return nil }
            let index = row(forItem: node)
            return index >= 0 ? index : nil
        })
        if selectedRowIndexes != rows { selectRowIndexes(rows, byExtendingSelection: false) }
        if changed, let row = rows.first { scrollRowToVisible(row) }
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
                : NSWorkspace.shared.icon(for: type)
        case "size":
            text = entry.isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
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
                icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
            ])
        } else {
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
