#if canImport(Sparkle)
import AppKit
import FinderSync
import SwiftUI

extension FinderApp {
    var url: URL? {
        if let path, FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
    }
}

@MainActor
final class FinderService: ObservableObject {
    let location: FinderLocation
    private var listener: FinderListener?
    private var manage: (() -> Void)?
    @Published private(set) var configurationLoaded = false
    @Published private(set) var config = FinderConfiguration()
    @Published private(set) var enabled = false
    @Published private(set) var issue: String?
    @Published var showTemplates = false

    init(location: FinderLocation = .current) { self.location = location }

    func start(manage: @escaping () -> Void) {
        self.manage = manage
        reload()
    }

    func reload() {
        guard listener == nil, let manage else { return }
        configurationLoaded = false
        do {
            if FileManager.default.fileExists(atPath: location.settings.path) {
                config = try location.load()
            } else {
                config.editor = FinderApp.editors.first { $0.url != nil } ?? config.editor
                try location.save(config)
            }
            configurationLoaded = true
            let plugin = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/DogFinder.appex")
            listener = try FinderListener(location: location, plugin: plugin) { [weak self] request in
                Task { @MainActor in
                    guard let self else { return }
                    do { try await self.perform(request, manage: manage) }
                    catch { self.report(error) }
                }
            }
            issue = nil
            refresh()
        } catch {
            issue = error.localizedDescription
            writeStderr("右键菜单启动失败：\(error.localizedDescription)")
        }
    }

    func resetAfterBackup() throws {
        guard !configurationLoaded, listener == nil else { return }
        let backup = location.directory.appendingPathComponent("menu-\(UUID()).json.bak")
        try FileManager.default.copyItem(at: location.settings, to: backup)
        try location.save(FinderConfiguration())
        reload()
    }

    func refresh() { enabled = FIFinderSyncController.isExtensionEnabled }

    func change(_ edit: (inout FinderConfiguration) -> Void) {
        guard configurationLoaded else { return }
        var next = config
        edit(&next)
        do {
            try location.save(next)
            config = next
        } catch { report(error) }
    }

    func store(_ item: FinderTemplate, replacing id: UUID?, text: String?, source: URL?) throws {
        guard configurationLoaded else { throw FinderError("请先重新载入菜单配置。") }
        guard let text else { throw FinderError("请先重新载入模板内容。") }
        config = try location.saveTemplate(item, replacing: id, text: text, source: source, in: config)
    }

    func delete(_ id: UUID) {
        guard configurationLoaded else { return }
        change { $0.templates.removeAll { $0.id == id } }
        if !config.templates.contains(where: { $0.id == id }) {
            try? FileManager.default.removeItem(at: location.contentURL(id))
        }
    }

    func report(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Dog 未能完成操作"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private func perform(_ request: FinderRequest, manage: () -> Void) async throws {
        guard config.accepts(request) else { throw FinderError("菜单已更改，请重新打开右键菜单。") }
        let urls = request.target.urls
        switch request.operation {
        case .archive(let operation):
            FileTools.archive(operation, urls: urls)
        case .pgp(let operation):
            FileTools.pgp(operation, urls: urls)
        case .manage:
            manage()
            showTemplates = true
        case .create(let id):
            guard let template = config.templates.first(where: { $0.id == id }) else { return }
            let url = try await Task.detached(priority: .userInitiated) { [location] in
                try FinderFiles.create(template, in: urls[0], location: location)
            }.value
            renameCreated(url)
        case .editor, .terminal:
            let terminal = request.operation == .terminal
            let app = terminal ? config.terminal : config.editor
            guard let application = app.url else { throw FinderError("找不到 \(app.name)，请在右键菜单设置中重新选择。") }
            let documents = terminal && !request.target.singleFolder ? [urls[0].deletingLastPathComponent()] : urls
            _ = try await NSWorkspace.shared.open(documents, withApplicationAt: application, configuration: .init())
        case .hidden(let hidden):
            let errors = await Task.detached(priority: .userInitiated) {
                urls.compactMap { url -> String? in
                    do { try FinderFiles.setHidden(hidden, at: url); return nil }
                    catch { return "\(url.lastPathComponent)  \(error.localizedDescription)" }
                }
            }.value
            if !errors.isEmpty { throw FinderError(errors.prefix(10).joined(separator: "\n")) }
        case .digest(let algorithm):
            let results = await Task.detached(priority: .userInitiated) {
                urls.map { url -> String in
                    do {
                        let value = try FinderFiles.digest(algorithm, of: url)
                        return urls.count == 1 ? value : "\(value)  \(url.path)"
                    } catch { return "\(url.path)  \(error.localizedDescription)" }
                }.joined(separator: "\n")
            }.value
            showResults(results, title: "\(algorithm.rawValue) · " + (urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) 个文件"))
        }
    }

    // Keep Return local to this dialog. Simulating a key press in Finder could
    // rename a different item if focus changed while the file was being copied.
    private func renameCreated(_ url: URL) {
        let alert = NSAlert()
        alert.messageText = "重命名新文件"
        alert.informativeText = "已在「\(url.deletingLastPathComponent().lastPathComponent)」中创建文件。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.stringValue = url.lastPathComponent
        alert.accessoryView = field
        alert.addButton(withTitle: "完成")
        alert.addButton(withTitle: "保留原名").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: url.deletingPathExtension().lastPathComponent.utf16.count)
        }
        var created = url
        while alert.runModal() == .alertFirstButtonReturn {
            do { created = try FinderFiles.rename(url, to: field.stringValue); break }
            catch { alert.informativeText = "无法重命名，\(error.localizedDescription)" }
        }
        NSWorkspace.shared.activateFileViewerSelecting([created])
    }

    private func showResults(_ text: String, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 510, height: text.contains("\n") ? 220 : 66)
        let field = scroll.documentView as? NSTextView
        field?.isEditable = false
        field?.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field?.string = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "复制")
        alert.addButton(withTitle: "关闭").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}
#endif
