#if canImport(Sparkle)
import SwiftUI

@MainActor
enum FileTools {
    static func choose(_ title: String, folders: Bool = false, multiple: Bool = true,
                       accepting: @escaping (URL) -> Bool = { _ in true }, perform: ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = multiple
        // Matching the complete name also distinguishes .7z.001 and .zip.001 from unrelated parts.
        let filter = FileSelectionFilter(accepting)
        panel.delegate = filter
        withExtendedLifetime(filter) { present(panel, perform: perform) }
    }

    private static func present(_ panel: NSOpenPanel, perform: ([URL]) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        perform(panel.urls)
    }

    static func pgpPanel(for action: PGPAction) -> NSOpenPanel {
        // A custom output name need not use a PGP suffix. Keep the suffix
        // check in Finder's contextual menu and let the engine inspect explicit selections.
        let panel = NSOpenPanel()
        panel.title = action.title
        panel.allowsMultipleSelection = action != .verify
        return panel
    }

    static func choosePGP(_ action: PGPAction) {
        present(pgpPanel(for: action)) { pgp(action, urls: $0) }
    }

    static func chooseArchive(_ shortcut: ArchiveShortcut) {
        if shortcut == .compress {
            choose("选择要压缩的项目", folders: true) { archive(shortcut, urls: $0) }
        } else {
            choose("选择压缩包", multiple: shortcut != .browse, accepting: { ArchiveFormat.suffix(for: $0) != nil }) {
                archive(shortcut, urls: $0)
            }
        }
    }

    static func browse(_ url: URL) {
        ToolWindow.show(url.lastPathComponent, width: 1100, height: 680, document: url) { close in
            ArchiveBrowserWindow(url: url, openArchive: browse, close: close)
        }
    }

    static func archive(_ shortcut: ArchiveShortcut, urls: [URL]) {
        if shortcut == .browse {
            urls.forEach(browse)
            return
        }
        let requests = shortcut.requests(for: urls, level: .loadDefault(from: .standard))
        guard let operation = requests.first?.operation else { return }
        guard shortcut.deletesSources else {
            showArchive(shortcut, requests: requests)
            return
        }
        FileToolTasks.shared.start {
            // Pin the selection before confirmation, including queued items and password retries.
            var prepared = requests
            for (index, request) in requests.enumerated() {
                do {
                    try await request.deletionPlan.prepare(request.urls, extracting: operation.isExtraction)
                } catch is CancellationError { return }
                catch { prepared[index].error = error.localizedDescription }
            }
            let candidates = prepared.filter { $0.error == nil }.flatMap(\.urls)
            guard !Task.isCancelled,
                  candidates.isEmpty || confirmArchiveDeletion(urls: candidates, extracting: operation.isExtraction),
                  !Task.isCancelled else { return }
            showArchive(shortcut, requests: prepared)
        }
    }

    private static func showArchive(_ shortcut: ArchiveShortcut, requests: [ArchiveRequest]) {
        let model = ArchiveViewModel(requests: requests)
        let custom = shortcut == .compress
        let title = shortcut.title
        ToolWindow.show(title.hasSuffix("…") ? String(title.dropLast()) : title, width: custom ? 520 : 590,
                        height: custom ? 496 : 340) { close in
            ArchiveView(model: model, close: close)
        }
    }

    static func confirmArchiveDeletion(urls: [URL], extracting: Bool) -> Bool {
        guard !urls.isEmpty else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = extracting ? "解压成功后永久删除压缩包？" : "压缩并校验成功后永久删除原件？"
        let scope = extracting ? "分卷压缩包会一并删除所有经核实的分卷。" : "所选文件夹中的内容也将删除。"
        alert.informativeText = "已选择 \(urls.count) 个项目。\(scope)删除将跳过废纸篓，无法撤销。"
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 400, height: min(150, 32 + 19 * CGFloat(urls.count)))
        let paths = scroll.documentView as? NSTextView
        paths?.isEditable = false
        paths?.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        paths?.string = urls.map(\.path).joined(separator: "\n")
        alert.accessoryView = scroll
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: extracting ? "解压后删除" : "压缩后删除").hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func pgp(_ action: PGPAction, urls: [URL]) {
        guard let first = urls.first else { return }
        switch action {
        case .protect:
            ToolWindow.show(PGPEncryptionView.title, width: 596, height: 540, form: .customTitleBar) { close in
                PGPEncryptionView(files: urls, close: close)
            }
        case .decrypt:
            var seen = Set<URL>()
            let files = urls.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
            ToolWindow.show("OpenPGP 解密", height: 400) { close in
                PGPDecryptionView(files: files, close: close)
            }
        case .verify:
            ToolWindow.show("验证分离签名", height: 360) { close in
                PGPVerificationView(signature: first, close: close)
            }
        }
    }
}

private final class FileSelectionFilter: NSObject, NSOpenSavePanelDelegate {
    let accepts: (URL) -> Bool
    init(_ accepts: @escaping (URL) -> Bool) { self.accepts = accepts }
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || accepts(url)
    }
}

// Each Finder request owns a window and its tasks until the window closes.
@MainActor
private final class ToolWindow: NSObject, NSWindowDelegate {
    private static let delegate = ToolWindow()
    private var windows: [NSWindow] = []

    static func show<Content: View>(_ title: String, width: CGFloat = 590, height: CGFloat, document: URL? = nil,
                                    form: FinderFormWindow = .centeredTitle,
                                    @ViewBuilder content: (@escaping () -> Void) -> Content) {
        if let document, let existing = delegate.windows.first(where: { $0.representedURL == document.standardizedFileURL }) {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.delegate = delegate
        panel.title = title
        panel.representedURL = document?.standardizedFileURL
        panel.contentMinSize = document == nil ? NSSize(width: 520, height: 290) : NSSize(width: 850, height: 470)
        let root = content { [weak panel] in panel?.close() }
        let style = document == nil ? form : .document
        style.install(root, in: panel)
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
