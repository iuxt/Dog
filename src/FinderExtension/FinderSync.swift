import AppKit
import FinderSync

private enum Command: Hashable {
    case copy(FinderAction), execute(FinderOperation), launch
}

private struct Click: Hashable {
    let command: Command
    let selection: Bool
}

final class DogFinder: FIFinderSync, @unchecked Sendable {
    private let host = Bundle.main.bundleURL.deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private let lock = NSLock()
    // Finder rebuilds menu items across processes. Tags survive that round trip.
    private var tags: [Click: Int] = [:]
    private var commands: [Int: Click] = [:]
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                      NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: event, object: nil, queue: .main) { _ in
                DogFinder.refreshVolumes()
            })
        }
        Self.refreshVolumes()
    }

    deinit {
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }

    private static func refreshVolumes() {
        var roots: Set<URL> = [URL(fileURLWithPath: "/", isDirectory: true)]
        if let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                             options: [.skipHiddenVolumes]) {
            roots.formUnion(volumes)
        }
        FIFinderSyncController.default().directoryURLs = roots
    }

    private func target(selection: Bool) -> FinderTarget? {
        let controller = FIFinderSyncController.default()
        return FinderTarget(selection: selection, selected: selection ? controller.selectedItemURLs() ?? [] : [],
                            container: selection ? nil : controller.targetedURL())
    }

    private func tag(for click: Click) -> Int {
        lock.lock()
        defer { lock.unlock() }
        if let tag = tags[click] { return tag }
        let tag = tags.count + 1
        tags[click] = tag
        commands[tag] = click
        return tag
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let root = NSMenu()
        root.autoenablesItems = false
        let selection = menuKind == .contextualMenuForItems
        guard selection || menuKind == .contextualMenuForContainer || menuKind == .contextualMenuForSidebar,
              let context = target(selection: selection) else { return root }

        let config = try? FinderLocation.current.load()
        @discardableResult
        func add(_ menu: NSMenu, _ title: String, _ symbol: String?, _ command: Command? = nil) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: command == nil ? nil : #selector(run(_:)), keyEquivalent: "")
            if let command {
                item.target = self
                item.tag = tag(for: Click(command: command, selection: selection))
            } else {
                item.submenu = NSMenu(title: title)
                item.submenu?.autoenablesItems = false
            }
            if config?.icons != false, let symbol {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            return item
        }

        guard let config, !NSRunningApplication.runningApplications(withBundleIdentifier: "iuxt.dog").isEmpty
        else {
            add(root, "打开 Dog…", "pawprint", .launch)
            return root
        }
        let actions = config.actions(for: context)
        guard !actions.isEmpty else { return root }
        let menu = config.grouped ? add(root, "Dog", "pawprint.fill").submenu! : root
        for action in actions {
            let (title, icon) = action.label
            switch action {
            case .newFile:
                let sub = add(menu, title, icon).submenu!
                for template in config.templates {
                    let ext = (template.filename as NSString).pathExtension
                    let name = template.title + (ext.isEmpty ? "" : "  (.\(ext))")
                    add(sub, name, "doc", .execute(.create(template.id)))
                }
                if !sub.items.isEmpty { sub.addItem(.separator()) }
                add(sub, "管理模板…", "gearshape", .execute(.manage))
            case .terminal:
                let text = context.singleFolder ? "在\(config.terminal.name)中打开" : "在\(config.terminal.name)中打开所在目录"
                add(menu, text, icon, .execute(.terminal))
            case .editor:
                add(menu, "用 \(config.editor.name) 打开", icon, .execute(.editor))
            case .path, .name, .stem:
                let text = action == .path && !selection ? "复制当前目录路径" :
                    (action == .name && context.singleFolder ? "复制文件夹名称" : title)
                add(menu, text, icon, .copy(action))
            case .checksum:
                let sub = add(menu, title, icon).submenu!
                for digest in FinderDigest.allCases {
                    add(sub, digest.rawValue, nil, .execute(.digest(digest)))
                }
            case .compress, .extract:
                let options = config.archiveMenu
                let destination = options.grouped ? add(menu, title, icon).submenu! : menu
                for shortcut in options.shortcuts(for: action) {
                    let symbol = shortcut.icon ?? (options.grouped ? nil : icon)
                    add(destination, shortcut.title, symbol, .execute(.archive(shortcut)))
                }
            case .pgp:
                let sub = add(menu, title, icon).submenu!
                for operation in PGPAction.allCases where operation.supports(context.urls) {
                    add(sub, operation.title, nil, .execute(.pgp(operation)))
                }
            case .visibility:
                let sub = add(menu, title, icon).submenu!
                add(sub, "隐藏所选项目", "eye.slash", .execute(.hidden(true)))
                add(sub, "取消隐藏", "eye", .execute(.hidden(false)))
            }
        }
        return root
    }

    @objc private func run(_ sender: NSMenuItem) {
        lock.lock()
        let click = commands[sender.tag]
        lock.unlock()
        guard let click else { return }
        if case .launch = click.command {
            NSWorkspace.shared.openApplication(at: host, configuration: .init())
            return
        }
        guard let context = target(selection: click.selection) else { return }
        switch click.command {
        case .launch: break
        case .copy(let action):
            guard let text = action.clipboard(context.urls) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .execute(let operation):
            let request = FinderRequest(operation: operation, target: context)
            DispatchQueue.global(qos: .userInitiated).async {
                do { try FinderChannel.submit(request, location: .current, host: FinderChannel.hostRequirement()) }
                catch {
                    DispatchQueue.main.async {
                        let alert = NSAlert()
                        alert.messageText = "Dog 无法接收操作"
                        alert.informativeText = error.localizedDescription
                        alert.runModal()
                    }
                }
            }
        }
    }
}
