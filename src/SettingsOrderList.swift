#if canImport(Sparkle)
import SwiftUI

// Keep the original order until mouse-up. Only rows between the source and
// destination need to move out of the way while the handle tracks the mouse.
struct SettingsOrderDrag {
    static let rowHeight: CGFloat = 42
    let source: Int
    let destination: Int
    let translation: CGFloat

    init(source: Int, count: Int, distance: CGFloat) {
        self.source = source
        let position = min(max(CGFloat(source) + distance / Self.rowHeight, 0), CGFloat(count - 1))
        destination = Int(position.rounded())
        translation = (position - CGFloat(source)) * Self.rowHeight
    }

    func offset(for index: Int) -> CGFloat {
        if index == source { return translation }
        if source < index && index <= destination { return -Self.rowHeight }
        if destination <= index && index < source { return Self.rowHeight }
        return 0
    }
}

struct SettingsOrderList<Item: Identifiable, Content: View>: View {
    let items: [Item]
    let title: (Item) -> String
    let onMove: ([Item]) -> Void
    @ViewBuilder let content: (Item) -> Content
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Item.ID?
    @State private var drag: SettingsOrderDrag?

    var body: some View {
        // A single form cell lets the lifted row draw over its neighbours.
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let lifted = drag?.source == index
                HStack(spacing: 8) {
                    handle(item, at: index)
                    content(item)
                }
                .padding(.leading, 7).padding(.trailing, 12)
                .frame(height: SettingsOrderDrag.rowHeight)
                .contentShape(Rectangle())
                .contextMenu {
                    Button("上移") { move(index, index - 1) }.disabled(index == 0)
                    Button("下移") { move(index, index + 1) }.disabled(index + 1 == items.count)
                }
                .overlay(alignment: .top) {
                    if index > 0 && drag == nil { Divider().padding(.horizontal, 13) }
                }
                .background {
                    if lifted {
                        RoundedRectangle(cornerRadius: 9).fill(.regularMaterial)
                            .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                    }
                }
                .zIndex(lifted ? 1 : 0)
                .offset(y: drag?.offset(for: index) ?? 0)
                .animation(lifted || drag == nil || reduceMotion ? nil : .easeOut(duration: 0.15),
                           value: drag?.destination)
            }
        }
        .background(alignment: .top) {
            if let drag {
                RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.1))
                    .frame(height: SettingsOrderDrag.rowHeight)
                    .offset(y: CGFloat(drag.destination) * SettingsOrderDrag.rowHeight)
            }
        }
        .listRowInsets(EdgeInsets())
    }

    private func handle(_ item: Item, at index: Int) -> some View {
        let highlighted = enabled && (drag.map { $0.source == index } ?? (hovered == item.id))
        return Image(systemName: "line.3.horizontal")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(highlighted ? .primary : .secondary)
            .frame(width: 28, height: 28)
            .background(.primary.opacity(highlighted ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                if enabled {
                    OrderHandle(onDrag: { distance in
                        drag = SettingsOrderDrag(source: index, count: items.count, distance: distance)
                    }, onFinish: { commit in
                        let destination = drag?.destination
                        drag = nil
                        if commit, let destination { move(index, destination) }
                    })
                }
            }
            .onHover { hovered = $0 ? item.id : nil }
            .help("拖动以调整顺序")
            .accessibilityLabel("调整“\(title(item))”的顺序")
            .accessibilityAdjustableAction { direction in
                move(index, direction == .increment ? index + 1 : index - 1)
            }
    }

    private func move(_ from: Int, _ to: Int) {
        guard enabled, from != to, items.indices.contains(to) else { return }
        var order = items
        let item = order.remove(at: from)
        order.insert(item, at: to)
        onMove(order)
    }
}

private struct OrderHandle: NSViewRepresentable {
    let onDrag: (CGFloat) -> Void
    let onFinish: (Bool) -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) { view.handle = self }

    final class HandleView: NSView {
        var handle: OrderHandle?
        private var startY: CGFloat?

        override var acceptsFirstResponder: Bool { true }

        override func resetCursorRects() {
            addCursorRect(visibleRect, cursor: startY == nil ? .openHand : .closedHand)
        }

        // Use the scroll document, not the handle itself, which moves as we drag.
        private func position(_ event: NSEvent) -> CGFloat {
            guard let document = enclosingScrollView?.documentView else { return -event.locationInWindow.y }
            let y = document.convert(event.locationInWindow, from: nil).y
            return document.isFlipped ? y : -y
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            startY = position(event)
            NSCursor.closedHand.set()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startY else { return }
            autoscroll(with: event)
            NSCursor.closedHand.set()
            handle?.onDrag(position(event) - startY)
        }

        override func mouseUp(with event: NSEvent) { finish(commit: true) }

        override func keyDown(with event: NSEvent) {
            guard startY != nil else { return super.keyDown(with: event) }
            interpretKeyEvents([event])
        }

        override func cancelOperation(_ sender: Any?) {
            guard startY != nil else { return super.cancelOperation(sender) }
            finish(commit: false)
        }

        override func resignFirstResponder() -> Bool {
            finish(commit: false)
            return super.resignFirstResponder()
        }

        private func finish(commit: Bool) {
            guard startY != nil else { return }
            startY = nil
            window?.invalidateCursorRects(for: self)
            handle?.onFinish(commit)
        }
    }
}
#endif
