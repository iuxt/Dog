import AppKit
import UniformTypeIdentifiers

private final class ArchiveMenuItem: NSMenuItem {
    private let operation: () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
         enabled: Bool = true, operation: @escaping () -> Void) {
        self.operation = operation
        super.init(title: title, action: #selector(performOperation), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func performOperation() { operation() }
}

extension ArchiveOutline {
    func contextMenu(shortcutsOnly: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let entries = model.selectedEntries
        let model = model
        let view = view
        let ready = !model.busy
        guard let first = entries.first else {
            menu.addItem(ArchiveMenuItem("全部解压到同名文件夹", enabled: ready, operation: view.extractAll))
            menu.addItem(ArchiveMenuItem("添加文件…", enabled: model.canEdit) { model.chooseFiles(to: "") })
            menu.addItem(.separator())
            menu.addItem(ArchiveMenuItem("全部展开", enabled: !model.isFiltering) { model.setAllExpanded(true) })
            menu.addItem(ArchiveMenuItem("全部折叠", enabled: !model.isFiltering) { model.setAllExpanded(false) })
            menu.addItem(.separator())
            menu.addItem(ArchiveMenuItem("校验压缩包", enabled: ready) { model.verify() })
            menu.addItem(ArchiveMenuItem("刷新", key: "r", enabled: ready) { model.reload() })
            return menu
        }
        let canExtract = ready && entries.allSatisfy(\.canExtract)
        menu.addItem(ArchiveMenuItem("解压所选项目到…", key: "e", enabled: canExtract, operation: view.chooseDestination))
        menu.addItem(ArchiveMenuItem("解压所选项目到当前目录", key: "e", modifiers: [.command, .shift], enabled: canExtract) {
            model.extractSelected(into: model.url.deletingLastPathComponent())
        })
        menu.addItem(.separator())
        if entries.count == 1 {
            if !first.isDirectory {
                menu.addItem(ArchiveMenuItem("快速查看", key: " ", modifiers: [], enabled: model.canQuickLook) {
                    model.openQuickLook()
                })
                if !shortcutsOnly { menu.addItem(applicationMenu(for: first, enabled: canExtract)) }
            } else if !model.isFiltering {
                let expanded = model.expandedFolders.contains(first.normalizedPath)
                menu.addItem(ArchiveMenuItem(expanded ? "折叠" : "展开") {
                    model.setExpanded(!expanded, folder: first.normalizedPath)
                })
            }
            if model.isFiltering {
                menu.addItem(ArchiveMenuItem("在所在文件夹中显示") { model.resetFilters() })
            }
        }
        menu.addItem(ArchiveMenuItem("显示简介", key: "i") { model.dialog = .info(entries) })
        menu.addItem(.separator())
        menu.addItem(ArchiveMenuItem("复制", key: "c", enabled: canExtract) { model.copyFiles() })
        menu.addItem(ArchiveMenuItem("复制名称") { Self.copyText(entries.map(\.name)) })
        menu.addItem(ArchiveMenuItem("复制包内路径", key: "c", modifiers: [.command, .option]) {
            Self.copyText(entries.map(\.normalizedPath))
        })
        menu.addItem(.separator())
        if entries.count == 1 {
            menu.addItem(ArchiveMenuItem("重命名…", enabled: model.canEdit) { model.dialog = .rename(first) })
            if !first.isDirectory {
                menu.addItem(ArchiveMenuItem("替换文件…", enabled: model.canEdit) {
                    let panel = NSOpenPanel()
                    panel.title = "选择替换文件"
                    guard panel.runModal() == .OK, let file = panel.url, model.canEdit,
                          first == model.selectedEntry else { return }
                    model.dialog = .replace(first, file)
                })
            }
            menu.addItem(ArchiveMenuItem("添加文件…", enabled: model.canEdit) {
                model.chooseFiles(to: first.isDirectory ? first.normalizedPath : first.parent)
            })
        }
        menu.addItem(ArchiveMenuItem("从压缩包中删除…", key: "\u{8}", enabled: model.canEdit) {
            model.dialog = .delete(entries)
        })
        if !model.canEdit && ready {
            let item = NSMenuItem(title: model.checkingEditability ? "正在检查能否编辑…" : "压缩包只读", action: nil, keyEquivalent: "")
            if !model.checkingEditability { item.toolTip = ArchiveEditor.Failure.readOnly.localizedDescription }
            item.isEnabled = false
            menu.addItem(item)
        }
        return menu
    }

    private static func copyText(_ lines: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    private func applicationMenu(for entry: ArchiveEntry, enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: "打开方式", action: nil, keyEquivalent: "")
        item.isEnabled = enabled
        let submenu = NSMenu()
        let model = model
        let type = UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data
        for app in NSWorkspace.shared.urlsForApplications(toOpen: type) {
            let name = FileManager.default.displayName(atPath: app.path)
            let open = ArchiveMenuItem(name) { model.openWith(app) }
            open.image = NSWorkspace.shared.icon(forFile: app.path)
            submenu.addItem(open)
        }
        if !submenu.items.isEmpty { submenu.addItem(.separator()) }
        submenu.addItem(ArchiveMenuItem("其他…") {
            let panel = NSOpenPanel()
            panel.title = "选择打开方式"
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.applicationBundle]
            if panel.runModal() == .OK, let app = panel.url { model.openWith(app) }
        })
        item.submenu = submenu
        return item
    }
}

extension ArchiveBrowserModel {
    func chooseFiles(to folder: String) {
        guard canEdit else { return }
        let panel = NSOpenPanel()
        panel.title = "添加文件到 " + url.lastPathComponent + "/" + folder
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { addDroppedFiles(panel.urls, to: folder) }
    }
}
