#if canImport(Sparkle)
import SwiftUI

@MainActor
enum FileTools {
    static func choose(_ title: String, folders: Bool = false, multiple: Bool = true, perform: ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = multiple
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        perform(panel.urls)
    }

    static func archive(_ operation: ArchiveOperation, urls: [URL]) {
        guard !urls.isEmpty else { return }
        let groups = operation.isExtraction ? urls.map { [$0] } : [urls]
        let level = ArchiveCompressionLevel.loadDefault(from: .standard)
        let requests = groups.map { ArchiveRequest(operation: operation, urls: $0, compressionLevel: level) }
        let model = ArchiveViewModel(requests: requests)
        ToolWindow.show(operation.title, height: operation == .compress ? 540 : 310) { close in
            ArchiveView(model: model, close: close)
        }
    }

    static func pgp(_ action: PGPAction, urls: [URL]) {
        guard let first = urls.first else { return }
        switch action {
        case .protect:
            ToolWindow.show("OpenPGP 签名与加密", height: 540) { close in
                PGPEncryptionView(files: urls, close: close)
            }
        case .decrypt:
            var seen = Set<URL>()
            let files = urls.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
            ToolWindow.show("OpenPGP 解密", height: 400) { close in
                PGPDecryptionView(files: files, close: close)
            }
        case .verify:
            ToolWindow.show("验证分离签名", height: 360) { _ in
                PGPVerificationView(signature: first)
            }
        }
    }
}

// Each Finder request owns a window and its tasks until the window closes.
@MainActor
private final class ToolWindow: NSObject, NSWindowDelegate {
    private static let delegate = ToolWindow()
    private var windows: [NSWindow] = []

    static func show<Content: View>(_ title: String, height: CGFloat,
                                    @ViewBuilder content: (@escaping () -> Void) -> Content) {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 590, height: height),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.delegate = delegate
        panel.title = title
        panel.contentMinSize = NSSize(width: 520, height: 290)
        panel.contentView = NSHostingView(rootView: content { [weak panel] in panel?.close() })
        panel.setContentSize(NSSize(width: 590, height: height))
        panel.center()
        delegate.windows.append(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow else { return }
        windows.removeAll { $0 === panel }
        panel.contentView = nil
    }
}

struct ShowInFinderButton: View {
    let urls: [URL]
    var body: some View {
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}
#endif
