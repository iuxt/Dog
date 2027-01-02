import SwiftUI

/// TextKit addresses characters in UTF-16. Index the bounded preview once, before displaying it.
struct ArchiveTextLines: Sendable {
    let starts: [Int32]
    var count: Int { starts.count }

    init(_ text: String) {
        var offsets: [Int32] = []
        var previous: UInt16 = 10
        for (index, unit) in text.utf16.enumerated() {
            // Like enumerateLines, coalesce CRLF and omit an empty line after a final newline.
            if previous == 10 || (previous == 13 && unit != 10) ||
                previous == 0x85 || previous == 0x2028 || previous == 0x2029 {
                offsets.append(Int32(index))
            }
            previous = unit
        }
        starts = offsets
    }

    /// A wrapped continuation has no matching line start.
    func number(at offset: Int) -> Int? {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            let start = Int(starts[mid])
            if start == offset { return mid + 1 }
            if start < offset { low = mid + 1 } else { high = mid }
        }
        return nil
    }
}

struct ArchiveTextPreview: View {
    let text: String
    let lines: ArchiveTextLines
    @AppStorage("archivePreviewLineNumbers") private var numbered = true
    @AppStorage("archivePreviewFontSize") private var size = 14
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            Reader(text: text, lines: lines, numbered: numbered, size: CGFloat(size))
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator))
            HStack(spacing: 3) {
                Toggle(isOn: $numbered) {
                    Label("行号", systemImage: "list.number")
                        .padding(.horizontal, 7).frame(height: 28)
                        .foregroundStyle(numbered ? Color.accentColor : .secondary)
                        .background(Color.accentColor.opacity(numbered ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
                }
                .toggleStyle(.button).buttonStyle(.plain).help("显示行号")
                Divider().frame(height: 16).padding(.horizontal, 6)
                Button { size -= 1 } label: { Text("A").font(.system(size: 13)).frame(width: 26, height: 28) }
                    .disabled(size <= 12).help("减小字号").accessibilityLabel("减小字号")
                Text(String(size)).monospacedDigit().frame(width: 20)
                Button { size += 1 } label: { Text("A").font(.system(size: 18)).frame(width: 26, height: 28) }
                    .disabled(size >= 22).help("增大字号").accessibilityLabel("增大字号")
                Spacer(minLength: 0)
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(height: 28)
                }
                .help("复制预览文本")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
            .frame(height: 54)
        }
        .padding(.horizontal, 20).padding(.top, 2)
    }
}

private struct Reader: NSViewRepresentable {
    let text: String
    let lines: ArchiveTextLines
    let numbered: Bool
    let size: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.usesRuler = false
        view.autoresizingMask = [.width, .height]
        view.textContainerInset = NSSize(width: 10, height: 13)
        view.layoutManager?.allowsNonContiguousLayout = true
        view.string = text
        scroll.documentView = view
        let ruler = LineNumbers(scrollView: scroll, orientation: .verticalRuler)
        ruler.lines = lines
        ruler.clientView = view
        ruler.reservedThicknessForMarkers = 0
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.hasHorizontalRuler = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, let ruler = scroll.verticalRulerView as? LineNumbers else { return }
        if ruler.textSize != size {
            let initial = ruler.textSize == 0
            ruler.textSize = size
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = (size * 1.88).rounded()
            view.font = .monospacedSystemFont(ofSize: size, weight: .regular)
            if let storage = view.textStorage {
                storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
            }
            ruler.font = .monospacedDigitSystemFont(ofSize: (size * 0.85).rounded(), weight: .regular)
            let width = String(lines.count).size(withAttributes: [.font: ruler.font]).width
            ruler.ruleThickness = max(40, ceil(width) + 20)
            ruler.needsDisplay = true
            if initial { view.scroll(.zero) }
        }
        if scroll.rulersVisible != numbered { scroll.rulersVisible = numbered }
    }
}

private final class LineNumbers: NSRulerView {
    var lines = ArchiveTextLines("")
    var textSize: CGFloat = 0
    var font = NSFont.systemFont(ofSize: 12)

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        guard let view = clientView as? NSTextView, let layout = view.layoutManager,
              let container = view.textContainer else { return }
        let origin = convert(view.textContainerOrigin, from: view)
        let visible = NSRect(x: 0, y: dirtyRect.minY - origin.y, width: container.containerSize.width, height: dirtyRect.height)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
            let index = layout.characterIndexForGlyph(at: range.location)
            guard let number = self.lines.number(at: index) else { return }
            let label = String(number)
            let x = self.bounds.width - 10 - label.size(withAttributes: attrs).width
            let y = origin.y + rect.minY + layout.location(forGlyphAt: range.location).y - self.font.ascender
            label.draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
        }
    }
}
