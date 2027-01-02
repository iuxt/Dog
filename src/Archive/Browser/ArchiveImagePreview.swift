import SwiftUI

/// Zoom is relative to the fitted image. Never allocate a second, enlarged bitmap.
struct ArchiveImageLayout {
    let size: CGSize
    let travel: CGSize

    init(image: CGSize, viewport: CGSize, rotated: Bool, zoom: CGFloat) {
        let oriented = rotated ? CGSize(width: image.height, height: image.width) : image
        let scale = min(viewport.width / oriented.width, viewport.height / oriented.height) * zoom
        size = CGSize(width: image.width * scale, height: image.height * scale)
        travel = CGSize(width: max(0, (oriented.width * scale - viewport.width) / 2),
                        height: max(0, (oriented.height * scale - viewport.height) / 2))
    }

    func constrained(_ offset: CGSize) -> CGSize {
        CGSize(width: min(travel.width, max(-travel.width, offset.width)),
               height: min(travel.height, max(-travel.height, offset.height)))
    }
}

struct ArchiveImagePreview: View {
    let image: CGImage
    let name: String
    @State private var zoom: CGFloat = 1
    @State private var rotation = 0
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    private let levels: [CGFloat] = [0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { box in
                let layout = ArchiveImageLayout(
                    image: CGSize(width: image.width, height: image.height), viewport: box.size,
                    rotated: !rotation.isMultiple(of: 2), zoom: limited(zoom * pinch))
                Image(image, scale: 1, label: Text(verbatim: name))
                    .resizable().interpolation(.high)
                    .frame(width: layout.size.width, height: layout.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .rotationEffect(.degrees(-90 * Double(rotation)))
                    .offset(layout.constrained(CGSize(width: offset.width + drag.width, height: offset.height + drag.height)))
                    .frame(width: box.size.width, height: box.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { scale(to: zoom == 1 ? 2 : 1) }
                    .gesture(DragGesture().updating($drag) { value, drag, _ in
                        drag = value.translation
                    }.onEnded { value in
                        offset = layout.constrained(CGSize(width: offset.width + value.translation.width,
                                                           height: offset.height + value.translation.height))
                    })
                    .simultaneousGesture(MagnificationGesture().updating($pinch) { value, pinch, _ in
                        pinch = value
                    }.onEnded { scale(to: zoom * $0) })
                    .onChange(of: box.size) { _ in offset = layout.constrained(offset) }
            }
            .padding(.horizontal, 20)
            HStack(spacing: 6) {
                control("缩小", "minus.magnifyingglass") { scale(to: levels.last { $0 < zoom } ?? 0.5) }
                    .disabled(zoom <= 0.5)
                Menu {
                    ForEach(levels, id: \.self) { value in
                        Button(label(value)) { scale(to: value) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(label(zoom)).monospacedDigit()
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    }
                    .frame(width: 62, height: 30).contentShape(Rectangle())
                }
                .menuStyle(.button).menuIndicator(.hidden).help("相对于适合窗口的缩放比例")
                control("放大", "plus.magnifyingglass") { scale(to: levels.first { $0 > zoom } ?? 4) }
                    .disabled(zoom >= 4)
                Divider().frame(height: 16).padding(.horizontal, 6)
                control("向左旋转", "rotate.left") {
                    rotation = (rotation + 1) % 4
                    offset = .zero
                }
                control("适合窗口", "arrow.up.left.and.arrow.down.right") { scale(to: 1) }
            }
            .buttonStyle(.plain).frame(height: 54)
        }
    }

    private func control(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15))
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .accessibilityLabel(title).help(title)
    }

    private func label(_ value: CGFloat) -> String {
        value == 1 ? "适合" : "\(Int((value * 100).rounded()))%"
    }

    private func limited(_ value: CGFloat) -> CGFloat { min(4, max(0.5, value)) }

    private func scale(to value: CGFloat) {
        zoom = limited(value)
        offset = .zero
    }
}
