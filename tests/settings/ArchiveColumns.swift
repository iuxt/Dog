import SwiftUI

@MainActor
func checkArchiveColumnLayout() {
    let archive = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Nested.zip")
    let model = ArchiveBrowserModel(url: archive)
    func list(modified: Bool) -> ArchiveOutlineView {
        ArchiveOutlineView(model: model, dialog: .constant(nil), showsModifiedDate: modified,
                           showsKind: false, showsCreatedDate: false, chooseDestination: {}, extractAll: {})
    }
    let host = NSHostingView(rootView: list(modified: false))
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 306, height: 380),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { model.close(); window.close() }
    model.load()
    waitForUI { firstSubview(ArchiveOutline.self, in: host)?.numberOfRows == 2 }
    let outline = firstSubview(ArchiveOutline.self, in: host)!
    let size = outline.tableColumns[1].width
    for width: CGFloat in [306, 396] {
        window.setContentSize(NSSize(width: width, height: 380))
        host.rootView = list(modified: true)
        waitForUI { !outline.tableColumns[2].isHidden && outline.frame.width > outline.visibleRect.width }
        outline.scrollColumnToVisible(2)
        host.rootView = list(modified: false)
        waitForUI {
            outline.tableColumns[2].isHidden && outline.tableColumns[1].width == size &&
                outline.visibleRect.minX == 0 && outline.rect(ofColumn: 1).maxX <= outline.visibleRect.maxX + 1
        }
    }

    model.setAllExpanded(true)
    waitForUI { outline.numberOfRows == model.entries.count }
    let leaf = outline.numberOfRows - 1
    precondition(outline.frameOfCell(atColumn: 0, row: leaf).width > 60)
    precondition(outline.enclosingScrollView!.hasHorizontalScroller)
    outline.scrollColumnToVisible(1)
    waitForUI { outline.rect(ofColumn: 1).maxX <= outline.visibleRect.maxX + 1 }
    let branch = outline.item(atRow: 1)!
    outline.collapseItem(branch)
    waitForUI { outline.numberOfRows == 2 && outline.frame.width <= outline.visibleRect.width + 1 }
    outline.expandItem(branch)
    waitForUI { outline.numberOfRows == model.entries.count && outline.frameOfCell(atColumn: 0, row: leaf).width > 60 }
    model.setAllExpanded(false)
    waitForUI { outline.numberOfRows == 1 && outline.frame.width <= outline.visibleRect.width + 1 }
}
