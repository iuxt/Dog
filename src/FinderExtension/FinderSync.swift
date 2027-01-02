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
        let appearance = root.effectiveAppearance
        @discardableResult
        func add(_ menu: NSMenu, _ label: (String, FinderIcon?), _ command: Command? = nil) -> NSMenuItem {
            let (title, icon) = label
            let item = menu.addItem(withTitle: title, action: command == nil ? nil : #selector(run(_:)), keyEquivalent: "")
            if let command {
                item.target = self
                item.tag = tag(for: Click(command: command, selection: selection))
            } else {
                item.submenu = NSMenu(title: title)
                item.submenu?.autoenablesItems = false
            }
            if config?.icons != false { item.image = icon?.menuImage(for: appearance) }
            return item
        }

        guard let config, !NSRunningApplication.runningApplications(withBundleIdentifier: "iuxt.dog").isEmpty
        else {
            add(root, ("打开 Dog…", .dog), .launch)
            return root
        }
        let actions = config.actions(for: context)
        guard !actions.isEmpty else { return root }
        let menu = config.grouped ? add(root, FinderConfiguration.group).submenu! : root
        let kind: FinderConfiguration.Context = !selection ? .background : (context.singleFolder ? .folder : .file)
        for action in actions {
            let label = (config.menuTitle(for: action, in: kind), action.label.icon)
            switch action {
            case .newFile:
                let sub = add(menu, label).submenu!
                for template in config.templates {
                    add(sub, (template.menuTitle, .template), .execute(.create(template.id)))
                }
                if !sub.items.isEmpty { sub.addItem(.separator()) }
                add(sub, FinderConfiguration.manage, .execute(.manage))
            case .terminal:
                add(menu, label, .execute(.terminal))
            case .editor:
                add(menu, label, .execute(.editor))
            case .path, .name, .stem:
                add(menu, label, .copy(action))
            case .checksum:
                let sub = add(menu, label).submenu!
                for digest in FinderDigest.allCases {
                    add(sub, (digest.rawValue, nil), .execute(.digest(digest)))
                }
            case .compress, .extract:
                let options = config.archiveMenu
                let destination = options.grouped ? add(menu, label).submenu! : menu
                for shortcut in options.shortcuts(for: action) {
                    add(destination, (shortcut.title, shortcut.icon(grouped: options.grouped)), .execute(.archive(shortcut)))
                }
            case .pgp:
                let sub = add(menu, label).submenu!
                for operation in PGPAction.allCases where operation.supports(context.urls) {
                    add(sub, (operation.title, operation.icon), .execute(.pgp(operation)))
                }
            case .visibility:
                let sub = add(menu, label).submenu!
                add(sub, FinderConfiguration.hide, .execute(.hidden(true)))
                add(sub, FinderConfiguration.reveal, .execute(.hidden(false)))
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
