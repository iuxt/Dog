import SwiftUI

@MainActor
func checkArchiveColumnLayout() {
    let archive = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Nested.zip")
    let model = ArchiveBrowserModel(url: archive)
    let standard: Set<ArchiveEntrySortComparator.Field> = [.name, .modified, .kind, .size]
    func list(_ fields: Set<ArchiveEntrySortComparator.Field>, collapsed: Bool = false) -> ArchiveOutlineView {
        ArchiveOutlineView(model: model, fields: fields, chooseDestination: {}, extractAll: {}, isCollapsed: collapsed)
    }
    let host = NSHostingView(rootView: list(standard))
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 630, height: 380),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { model.close(); window.close() }
    model.load()
    waitForUI { firstSubview(ArchiveOutline.self, in: host)?.numberOfRows == 2 }
    let outline = firstSubview(ArchiveOutline.self, in: host)!
    func visibleColumns() -> [String] {
        outline.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue)
    }
    func cell(_ key: String) -> NSTableCellView {
        let column = outline.column(withIdentifier: .init(key))
        return outline.view(atColumn: column, row: 0, makeIfNecessary: true) as! NSTableCellView
    }
    func fits() -> Bool {
        outline.visibleRect.minX == 0 && outline.frame.width <= outline.visibleRect.width + 1
    }
    let columns = ["name", "modified", "kind", "size"]
    waitForUI { visibleColumns() == columns && fits() }
    let singleHeight = outline.rowHeight
    let sizeIndex = outline.column(withIdentifier: .init("size"))
    let sizeColumn = outline.tableColumns[sizeIndex]
    let size = sizeColumn.width + 6
    sizeColumn.width = size

    // Search puts the deeply nested file at the top level. Compare the actual
    // localized values across layouts, independent of the system date format.
    model.search = "leaf.txt"
    waitForUI { outline.numberOfRows == 1 && cell("name").textField?.stringValue == "leaf.txt" }
    outline.selectRowIndexes([0], byExtendingSelection: false)
    let metadata = columns.dropFirst().map { cell($0).textField!.stringValue }
    precondition(metadata.allSatisfy { !$0.isEmpty && $0 != "—" })
    for width: CGFloat in [396, 306] {
        window.setContentSize(NSSize(width: width, height: 380))
        waitForUI { visibleColumns() == ["name"] && outline.rowHeight >= 46 && fits() }
        let name = cell("name")
        precondition(name.textField?.stringValue == "leaf.txt")
        for value in metadata {
            precondition(firstSubview(NSTextField.self, in: name) {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(value)
            } != nil, "Missing compact metadata: \(value)")
        }
        precondition(outline.selectedRow == 0 && model.selectedEntry?.name == "leaf.txt")

        host.rootView = list([.name, .size])
        waitForUI {
            visibleColumns() == ["name", "size"] && outline.rowHeight == singleHeight && sizeColumn.width == size && fits()
        }
        host.rootView = list(standard)
        waitForUI { visibleColumns() == ["name"] && outline.rowHeight >= 46 }
        window.setContentSize(NSSize(width: 630, height: 380))
        waitForUI { visibleColumns() == columns && outline.rowHeight == singleHeight && fits() }
        precondition(outline.selectedRow == 0 && sizeColumn.width == size)
    }

    // Both header styles must read and change the same sort order.
    outline.sortDescriptors = [NSSortDescriptor(key: "modified", ascending: false)]
    waitForUI { model.sortOrder == [.init(field: .modified, order: .reverse)] }
    window.setContentSize(NSSize(width: 350, height: 380))
    waitForUI { visibleColumns() == ["name"] && outline.headerView == nil }
    pressSettingsButton("改为升序", in: window)
    waitForUI { model.sortOrder == [.init(field: .modified, order: .forward)] }
    window.setContentSize(NSSize(width: 630, height: 380))
    waitForUI {
        outline.headerView != nil && outline.sortDescriptors.first?.key == "modified" &&
            outline.sortDescriptors.first?.ascending == true && outline.selectedRow == 0
    }
    model.sortOrder = [.init()]
    host.rootView = list(standard, collapsed: true)
    waitForUI { outline.isHidden }
    window.setContentSize(NSSize(width: 396, height: 380))
    host.rootView = list(standard)
    waitForUI { !outline.isHidden && visibleColumns() == ["name"] && outline.rowHeight >= 46 && fits() }
    precondition(outline.selectedRow == 0)

    window.setContentSize(NSSize(width: 960, height: 380))
    host.rootView = list(standard.union([.packed, .created]))
    waitForUI { visibleColumns() == columns + ["packed", "created"] && fits() }
    // Nested.zip stores its only file without compression.
    waitForUI { cell("packed").textField?.stringValue == metadata.last! }

    model.selection = nil
    model.search = ""
    host.rootView = list([.name, .size])
    window.setContentSize(NSSize(width: 396, height: 380))
    waitForUI { outline.numberOfRows == 2 && visibleColumns() == ["name", "size"] && fits() }
    model.setAllExpanded(true)
    waitForUI { outline.numberOfRows == model.entries.count }
    let leaf = outline.numberOfRows - 1
    precondition(outline.frameOfCell(atColumn: 0, row: leaf).width > 60)
    precondition(outline.enclosingScrollView!.hasHorizontalScroller)
    outline.scrollColumnToVisible(sizeIndex)
    waitForUI { outline.rect(ofColumn: sizeIndex).maxX <= outline.visibleRect.maxX + 1 }
    let branch = outline.item(atRow: 1)!
    outline.collapseItem(branch)
    waitForUI { outline.numberOfRows == 2 && outline.frame.width <= outline.visibleRect.width + 1 }
    outline.expandItem(branch)
    waitForUI { outline.numberOfRows == model.entries.count && outline.frameOfCell(atColumn: 0, row: leaf).width > 60 }
    model.setAllExpanded(false)
    waitForUI { outline.numberOfRows == 1 && outline.frame.width <= outline.visibleRect.width + 1 }

    host.rootView = list(standard)
    model.setAllExpanded(true)
    waitForUI { visibleColumns() == ["name"] && outline.numberOfRows == model.entries.count }
    precondition(outline.frameOfCell(atColumn: 0, row: leaf).width > 180)
    model.setAllExpanded(false)
    waitForUI { outline.numberOfRows == 1 && fits() }
}
