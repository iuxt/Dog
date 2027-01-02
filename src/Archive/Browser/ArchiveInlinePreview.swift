import PDFKit
import SwiftUI

struct ArchiveInlinePreview: View {
    let preview: ArchivePreparedPreview
    let name: String
    @State private var showSource = false

    var body: some View {
        switch preview.content {
        case .empty:
            Label("空文件", systemImage: "doc").foregroundStyle(.secondary)
        case .unavailable(let reason):
            Text(reason + "可尝试上方的“快速查看”。")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
        case let .text(text, note):
            VStack(spacing: 0) {
                ArchiveTextPreview(text: text)
                if let note {
                    Divider()
                    Text(note).font(.caption).foregroundStyle(.secondary).padding(8)
                }
            }
        case let .binary(dump, note):
            VStack(spacing: 0) {
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: dump).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).fixedSize().padding(10)
                }
                Divider()
                Text(note).font(.caption).foregroundStyle(.secondary).padding(8)
            }
        case let .table(table, source, truncated):
            VStack(spacing: 0) {
                if showSource { ArchiveTextPreview(text: source) }
                else { ArchiveTableView(table: table) }
                Divider()
                HStack {
                    if !showSource {
                        let count = "\(table.rows.count) 行 × \(table.columnCount) 列"
                        Text(truncated || table.truncated ? "部分内容 · " + count : count)
                    } else if truncated { Text("仅显示开头部分") }
                    Spacer(minLength: 0)
                    Picker("预览方式", selection: $showSource) {
                        Text("表格").tag(false)
                        Text("原文").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).frame(minHeight: 32)
            }
        case .image(let image):
            Image(image, scale: 1, label: Text(name)).resizable().scaledToFit().padding(16)
        case .pdf(let document):
            ArchivePDFPreview(document: document)
        case let .media(ext, data, region):
            ArchiveMediaPreview(data: data, fileExtension: ext, region: region)
        }
    }
}

private struct ArchivePDFPreview: NSViewRepresentable {
    let document: PDFDocument

    // Keep navigation inside this document. Do not open external links or files.
    final class Reader: PDFView {
        override func perform(_ action: PDFAction) {
            if action is PDFActionGoTo { super.perform(action) }
        }
    }

    func makeNSView(context: Context) -> PDFView {
        let view = Reader()
        view.displayMode = .singlePageContinuous
        view.document = document
        view.autoScales = true
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}

/// Use AppKit's lazy layout for large text previews instead of measuring the whole string.
private struct ArchiveTextPreview: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.layoutManager?.allowsNonContiguousLayout = true
            view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            view.textContainerInset = NSSize(width: 8, height: 8)
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
