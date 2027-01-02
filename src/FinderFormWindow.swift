import SwiftUI

extension NSVisualEffectView {
    static func toolBackdrop(in panel: NSWindow) -> NSVisualEffectView {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let backdrop = NSVisualEffectView()
        backdrop.material = .sidebar
        backdrop.blendingMode = .behindWindow
        panel.contentView = backdrop
        return backdrop
    }
}

@MainActor
enum FinderFormWindow {
    case centeredTitle, customTitleBar, document

    func install<Content: View>(_ root: Content, in panel: NSWindow) {
        panel.styleMask.insert(.fullSizeContentView)
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.titleVisibility = .hidden
        if self == .document { panel.standardWindowButton(.documentIconButton)?.isHidden = true }
        let backdrop = NSVisualEffectView.toolBackdrop(in: panel)
        if self == .centeredTitle {
            let heading = NSTextField(labelWithString: panel.title)
            heading.font = .systemFont(ofSize: 16, weight: .semibold)
            heading.translatesAutoresizingMaskIntoConstraints = false
            backdrop.addSubview(heading)
            NSLayoutConstraint.activate([
                heading.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
                heading.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 9)
            ])
        }
        var pendingHeight: CGFloat = 0
        let fitIfNeeded = { [weak panel] in
            guard let panel, pendingHeight > 0 else { return }
            let height = pendingHeight
            pendingHeight = 0
            fit(panel, contentHeight: height)
        }
        let host = NSHostingView(rootView: root.onPreferenceChange(ToolFormHeight.self) { height in
            pendingHeight = height
            // Avoid resizing the hosting view during SwiftUI's layout pass.
            DispatchQueue.main.async { fitIfNeeded() }
        })
        host.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            host.topAnchor.constraint(equalTo: self == .centeredTitle ? backdrop.safeAreaLayoutGuide.topAnchor : backdrop.topAnchor),
            host.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor)
        ])
        // Apply the first measurement before the window is centered and shown.
        backdrop.layoutSubtreeIfNeeded()
        fitIfNeeded()
    }

    private func fit(_ panel: NSWindow, contentHeight: CGFloat) {
        guard self != .document, let screen = panel.screen,
              !panel.inLiveResize, !panel.styleMask.contains(.fullScreen) else { return }
        let titleHeight = self == .centeredTitle ? panel.frame.height - panel.contentLayoutRect.height : 0
        let target = min(max(panel.minSize.height, ceil(contentHeight) + titleHeight), screen.visibleFrame.height)
        guard target != panel.frame.height else { return }
        // Keep the title bar stationary unless the new bottom edge would be off screen.
        var frame = panel.frame
        frame.origin.y = max(screen.visibleFrame.minY, frame.maxY - target)
        frame.size.height = target
        panel.setFrame(frame, display: true)
    }
}

// Sum the unscrolled form and its fixed bars.
private struct ToolFormHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

struct ToolFormHeightReader: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: ToolFormHeight.self, value: proxy.size.height)
        }
    }
}

struct ToolGlassGroup: ViewModifier {
    static let radius: CGFloat = 19
    var horizontalPadding: CGFloat = 16

    func body(content: Content) -> some View {
        let group = content.padding(.horizontal, horizontalPadding).frame(maxWidth: .infinity)
        if #available(macOS 26, *) {
            group.glassEffect(.regular, in: .rect(cornerRadius: Self.radius))
        } else {
            group.background(.regularMaterial, in: RoundedRectangle(cornerRadius: Self.radius))
        }
    }
}

struct ToolGlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

struct ToolGlassButton: ViewModifier {
    var prominent = false

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            if prominent { content.buttonStyle(.glassProminent).buttonBorderShape(.capsule) }
            else { content.buttonStyle(.glass).buttonBorderShape(.capsule) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent) }
            else { content.buttonStyle(.bordered) }
        }
    }
}

struct ToolFormRow: LabeledContentStyle {
    var labelWidth: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.frame(width: labelWidth, alignment: .leading)
            Spacer(minLength: 12)
            configuration.content
        }
    }
}

extension Binding where Value == String? {
    // SecureField can write back an empty string on focus. Keep nil until the
    // user actually edits the field, so focusing a retry won't clear its error.
    var passwordText: Binding<String> {
        Binding<String>(get: { wrappedValue ?? "" }, set: { value in
            if !value.isEmpty || wrappedValue != nil { wrappedValue = value }
        })
    }
}

struct ToolFieldStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var invalid = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 11)
            .frame(minHeight: 32)
            .background(.black.opacity(scheme == .dark ? 0.16 : 0.055), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(invalid ? Color.red : .primary.opacity(0.07), lineWidth: invalid ? 1.5 : 0.5)
                    .allowsHitTesting(false)
            }
    }
}

struct ToolFieldError: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
            Text(message).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(.red)
    }
}

struct ToolSourceSummary: View {
    let files: [URL]
    var multipleLabel = "项目"

    var body: some View {
        HStack(spacing: 12) {
            if files.count == 1, let file = files.first {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                    .resizable().frame(width: 52, height: 52).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.lastPathComponent).help(file.path)
                    if let info = try? file.resourceValues(forKeys: [.localizedTypeDescriptionKey, .isRegularFileKey, .fileSizeKey]) {
                        let size = info.isRegularFile == true ? info.fileSize.map {
                            ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
                        } : nil
                        Text([info.localizedTypeDescription, size].compactMap { $0 }.joined(separator: "  ·  "))
                            .font(.system(size: 13, weight: .regular)).foregroundStyle(.secondary)
                    }
                }
            } else {
                Image(systemName: "doc.on.doc.fill").font(.system(size: 32))
                    .foregroundStyle(.blue.gradient).frame(width: 52).accessibilityHidden(true)
                Text("已选择 \(files.count) 个\(multipleLabel)").help(files.map(\.path).joined(separator: "\n"))
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 20, weight: .semibold))
        .lineLimit(1).truncationMode(.middle)
        .frame(minHeight: 60)
    }
}
