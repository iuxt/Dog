import SwiftUI
import UniformTypeIdentifiers

struct ArchiveOutlineView: View {
    typealias Field = ArchiveEntrySortComparator.Field
    @ObservedObject var model: ArchiveBrowserModel
    let fields: Set<Field>
    let chooseDestination: () -> Void
    let extractAll: () -> Void
    var isCollapsed = false
    @State private var widths: [Field: CGFloat] = [:]

    var body: some View {
        GeometryReader { geometry in
            // The inset outline adds margins and a gutter for each visible column.
            let margins = CGFloat(16 + 17 * fields.count)
            let needed = fields.reduce(margins) { $0 + (widths[$1] ?? $1.initialWidth) }
            let compact = !isCollapsed && geometry.size.width < needed && fields.count > 1
            VStack(spacing: 0) {
                if compact {
                    sortBar
                    Divider()
                }
                ArchiveOutlineTable(view: self, compact: compact)
            }
        }
    }

    fileprivate func rememberWidth(_ width: CGFloat, for field: Field) {
        guard field != .name, width != (widths[field] ?? field.initialWidth) else { return }
        widths[field] = width
    }

    private var sortBar: some View {
        let sort = model.sortOrder.first ?? .init()
        return HStack(spacing: 6) {
            Picker("排序方式", selection: Binding(get: { sort.field }, set: { field in
                let order: SortOrder = field == .name || field == .kind ? .forward : .reverse
                model.sortOrder = [.init(field: field, order: order)]
            })) {
                ForEach(Field.allCases.filter(fields.contains), id: \.self) { Text($0.title) }
            }
            .fixedSize()
            Spacer()
            Button {
                model.sortOrder = [.init(field: sort.field, order: sort.order == .forward ? .reverse : .forward)]
            } label: {
                Label(sort.order == .forward ? "改为降序" : "改为升序",
                      systemImage: sort.order == .forward ? "arrow.up" : "arrow.down")
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .labelStyle(.iconOnly).buttonStyle(.plain)
        }
        .controlSize(.small).font(.system(size: 12)).padding(.horizontal, 12).frame(height: 31)
    }
}

/// Keep one outline mounted across layout changes so selection, focus and
/// expanded branches belong to the same tree in both presentations.
private struct ArchiveOutlineTable: NSViewRepresentable {
    let view: ArchiveOutlineView
    let compact: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = ArchiveOutline(view: view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? ArchiveOutline)?.update(view: view, compact: compact)
    }
}

final class ArchiveOutline: NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private typealias Field = ArchiveEntrySortComparator.Field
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
    private var compact = false
    private var columnHeader: NSTableHeaderView?
    private var metadataRevision = 0
    private(set) var view: ArchiveOutlineView
    var model: ArchiveBrowserModel { view.model }

    init(view: ArchiveOutlineView) {
        self.view = view
        super.init(frame: .zero)
        for field in Field.allCases { addColumn(field) }
        columnHeader = headerView
        outlineTableColumn = tableColumns.first
        autoresizesOutlineColumn = false
        sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        allowsMultipleSelection = true
        allowsColumnReordering = false
        style = .inset
        backgroundColor = .clear
        usesAlternatingRowBackgroundColors = true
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

    private func addColumn(_ field: Field) {
        let column = NSTableColumn(identifier: .init(field.rawValue))
        column.title = field.title
        column.minWidth = field == .name ? 140 : 60
        if field != .name { column.resizingMask = .userResizingMask }
        column.width = field.initialWidth
        column.isHidden = !view.fields.contains(field)
        if field == .size || field == .packed { column.headerCell.alignment = .right }
        column.sortDescriptorPrototype = NSSortDescriptor(key: field.rawValue, ascending: field == .name || field == .kind)
        addTableColumn(column)
    }

    func outlineViewColumnDidResize(_ notification: Notification) {
        guard !syncing, !compact, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
              let field = Field(rawValue: column.identifier.rawValue) else { return }
        view.rememberWidth(column.width, for: field)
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

    func update(view: ArchiveOutlineView, compact: Bool) {
        let modeChanged = !view.isCollapsed && self.compact != compact
        let fieldsChanged = self.view.fields != view.fields
        let metadataChanged = metadataRevision != view.model.metadataRevision
        metadataRevision = view.model.metadataRevision
        let selectionVisible = modeChanged && selectedRow >= 0 && visibleRect.intersects(rect(ofRow: selectedRow))
        self.view = view
        syncing = true
        defer { syncing = false }
        isEnabled = !model.loading && !model.editing
        setCollapsed(view.isCollapsed)
        if modeChanged {
            self.compact = compact
            headerView = compact ? nil : columnHeader
            rowHeight = compact ? 48 : 37
        }
        if modeChanged || fieldsChanged {
            for column in tableColumns.dropFirst() {
                guard let field = Field(rawValue: column.identifier.rawValue) else { continue }
                column.isHidden = self.compact || !view.fields.contains(field)
            }
            sizeToFit()
        }
        let sort = model.sortOrder.first ?? .init()
        if sortDescriptors.first?.key != sort.field.rawValue || sortDescriptors.first?.ascending != (sort.order == .forward) {
            sortDescriptors = [NSSortDescriptor(key: sort.field.rawValue, ascending: sort.order == .forward)]
        }
        let changed = tree.id != model.outline.id
        if changed {
            tree = model.outline
            nodes.removeAll(keepingCapacity: true)
            reloadData()
        }
        let expansionChanged = expanded != model.expandedFolders
        if changed || expansionChanged {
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
        }
        if changed || modeChanged || expansionChanged { fitNameColumn() }
        // Refresh cell content without resetting the outline's expansion or selection.
        if !changed && (modeChanged || fieldsChanged || metadataChanged) {
            let visible = self.rows(in: visibleRect)
            if visible.length > 0 {
                reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)),
                           columnIndexes: IndexSet(integersIn: 0..<numberOfColumns))
            }
        }
        let rows = IndexSet(model.selectedIDs.compactMap { id -> Int? in
            guard let node = nodes[id] else { return nil }
            let index = row(forItem: node)
            return index >= 0 ? index : nil
        })
        if selectedRowIndexes != rows { selectRowIndexes(rows, byExtendingSelection: false) }
        if changed || selectionVisible, let row = rows.first { scrollRowToVisible(row) }
    }

    // Only deep folders need extra room for their children's icons and filenames.
    private func rememberIndentation(of folder: Node) {
        let width = 96 + CGFloat(level(forItem: folder) + 1) * indentationPerLevel
        if width > 140 { indentedFolders[folder] = width }
    }

    private func fitNameColumn() {
        guard let column = outlineTableColumn else { return }
        // A collapsed ancestor can temporarily hide an expanded branch.
        let deepWidth = indentedFolders.lazy.compactMap { self.row(forItem: $0.key) >= 0 ? $0.value : nil }.max()
        // The compact name cell also contains the size and modification time.
        let width = deepWidth.map { $0 + (compact ? 128 : 0) } ?? 140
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
        guard !syncing, let descriptor = sortDescriptors.first,
              let key = descriptor.key, let field = Field(rawValue: key) else { return }
        model.sortOrder = [.init(field: field, order: descriptor.ascending ? .forward : .reverse)]
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node, let column = tableColumn,
              let field = Field(rawValue: column.identifier.rawValue) else { return nil }
        let entry = model.entryWithMetadata(node.entry)
        if field == .name {
            let id = NSUserInterfaceItemIdentifier(compact ? "compactName" : "name")
            let cell = makeView(withIdentifier: id, owner: self) as? ArchiveNameCell ?? ArchiveNameCell(compact: compact)
            cell.identifier = id
            let ext = (entry.name as NSString).pathExtension
            let type: UTType = entry.isDirectory ? .folder : (UTType(filenameExtension: ext) ?? .data)
            let image = entry.isLink ? NSImage(systemSymbolName: "link", accessibilityDescription: "链接")
                : Self.icon(for: type)
            cell.configure(entry, fields: view.fields, image: image)
            return cell
        }
        let cell = makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView
            ?? makeCell(column.identifier, field: field)
        cell.textField?.stringValue = field.value(for: entry)
        cell.toolTip = field.value(for: entry, format: .full)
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

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, field: Field) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingTail
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        text.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        text.textColor = .secondaryLabelColor
        if field == .size || field == .packed { text.alignment = .right }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor)
        ])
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
                model.dialog = .delete(model.selectedEntries)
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
