import SwiftUI

/// Keep the first record as data. CSV and TSV files need not have a header.
struct ArchivePreviewTable {
    let rows: [[String]]
    let columnCount: Int
    let truncated: Bool

    init?(_ text: String, separator: Character, truncated: Bool) throws {
        enum State { case plain, quoted, afterQuote }
        var state = State.plain
        var rows: [[String]] = [], row: [String] = [], field = ""
        var clipped = truncated
        for character in text {
            if rows.count == 1_000 { clipped = true; break }
            if state == .quoted {
                if character == "\"" { state = .afterQuote }
                else { field.append(character) }
            } else if character == separator || character.isNewline {
                row.append(field)
                field = ""
                state = .plain
                if character.isNewline {
                    rows.append(row)
                    row = []
                    try Task.checkCancellation()
                } else if row.count >= 64 { return nil }
            } else if character == "\"" && (field.isEmpty || state == .afterQuote) {
                if state == .afterQuote { field.append(character) }
                state = .quoted
            } else {
                guard state != .afterQuote else { return nil }
                field.append(character)
            }
            // Very wide records and malformed input are better viewed as text.
            guard field.utf8.count <= 4_096 else { return nil }
        }
        // Only a real EOF terminates the last record without a newline. A
        // byte-limited preview may stop inside a number or a quoted field.
        if !clipped {
            guard state != .quoted else { return nil }
            if !row.isEmpty || !field.isEmpty || state == .afterQuote {
                row.append(field)
                rows.append(row)
            }
        }
        guard let columns = rows.map(\.count).max(), columns > 1 else { return nil }
        self.rows = rows
        self.columnCount = columns
        self.truncated = clipped
    }
}

struct ArchiveTableView: NSViewRepresentable {
    let table: ArchivePreviewTable

    func makeCoordinator() -> Coordinator { Coordinator(table.rows) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let view = NSTableView()
        view.style = .fullWidth
        view.rowHeight = 23
        view.usesAlternatingRowBackgroundColors = true
        view.gridStyleMask = .solidVerticalGridLineMask
        view.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        view.allowsColumnReordering = false
        view.setAccessibilityLabel("表格预览")
        for index in 0..<table.columnCount {
            let column = NSTableColumn(identifier: .init(String(index)))
            column.title = "第 \(index + 1) 列"
            column.minWidth = 55
            column.width = 118
            view.addTableColumn(column)
        }
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let rows: [[String]]
        init(_ rows: [[String]]) { self.rows = rows }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, let index = Int(column.identifier.rawValue), index < rows[row].count else { return nil }
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTextField
                ?? NSTextField(labelWithString: "")
            cell.identifier = column.identifier
            cell.isSelectable = true
            cell.lineBreakMode = .byTruncatingTail
            cell.stringValue = rows[row][index]
            cell.toolTip = cell.stringValue
            return cell
        }
    }
}
