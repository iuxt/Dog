#if canImport(Sparkle)
import ServiceManagement
import SwiftUI

protocol LoginItem {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItem {}

enum FinderTab: String, CaseIterable {
    case display = "扩展与显示", menu = "菜单项目", templates = "文件模板"
}

enum ArchiveTab: String, CaseIterable {
    case preferences = "压缩偏好", shortcuts = "快捷操作", associations = "文件关联"
}

enum PGPTab: String, CaseIterable {
    case keys = "密钥管理", encryption = "加密偏好", associations = "文件关联"
}

enum CapsLockTab: String, CaseIterable {
    case shortcuts = "快捷键", window = "窗口", brightness = "亮度"
}

@MainActor
final class SettingsController: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    static let shared = SettingsController(loginItem: SMAppService.mainApp)
    let updates = DogUpdates()
    let keepAwake = KeepAwake()
    let capsLock = CapsLockController()
    let finder: FinderService
    let pgpKeys: PGPKeyManager
    let archiveAssociations = FileAssociationModel(AssociatedFormat.archives)
    let pgpAssociations = FileAssociationModel(AssociatedFormat.pgp)
    private var openedDocument = false
    private let loginItem: LoginItem
    private var window: NSWindow?
    private var pendingNavigation: (page: SettingsPage, tab: FinderTab?)?
    private var refreshCapsLockAfterSheet = false
    private(set) var statusItem: NSStatusItem?
    @Published var page: SettingsPage = .general
    // Keep each selection with the window when SwiftUI replaces the detail view.
    @Published var finderTab: FinderTab = .display
    @Published var archiveTab: ArchiveTab = .preferences
    @Published var pgpTab: PGPTab = .keys
    @Published var capsLockTab: CapsLockTab = .shortcuts
    @Published private(set) var loginStatus: SMAppService.Status
    @Published private(set) var loginError: String?
    @AppStorage("didConfigureLoginItem") private var didConfigureLoginItem = false
    @AppStorage("showMenuBarIcon") var showMenuBarIcon = true {
        willSet { objectWillChange.send() }
        didSet { statusItem?.isVisible = showMenuBarIcon }
    }

    init(loginItem: LoginItem, finderLocation: FinderLocation = .current) {
        finder = FinderService(location: finderLocation)
        pgpKeys = PGPKeyManager(home: finderLocation.keyring)
        self.loginItem = loginItem
        loginStatus = loginItem.status
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        updates.start()
        finder.start { [weak self] in self?.showFinder(.templates) }
        // Register once. Removing Dog in System Settings must survive later launches.
        if !didConfigureLoginItem { setLoginEnabled(true) }

        let event = NSAppleEventManager.shared().currentAppleEvent
        let source = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        if !showMenuBarIcon && source != keyAELaunchedAsLogInItem && source != keyAELaunchedAsServiceItem {
            // Launch Services may deliver the open event just after launch.
            DispatchQueue.main.async { [weak self] in
                if let self, !self.openedDocument { self.openSettings() }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openedDocument = true
        var messages: [URL] = []
        var unsupported: [String] = []
        for url in urls {
            guard url.isFileURL, !url.hasDirectoryPath else {
                unsupported.append(url.lastPathComponent)
                continue
            }
            if PGPAction.decrypt.supports([url]) {
                messages.append(url)
            } else if ArchiveFormat.suffix(for: url) != nil {
                FileTools.browse(url)
            } else {
                unsupported.append(url.lastPathComponent)
            }
        }
        if !messages.isEmpty { FileTools.pgp(.decrypt, urls: messages) }
        if !unsupported.isEmpty {
            finder.report(FinderError("请选择支持的压缩包或 OpenPGP 加密文件。\n" + unsupported.joined(separator: "\n")))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Keep an external quit event (logout, installer) pending for its caller.
        // A local terminate() can run inside a main-queue block. AppKit's nested
        // termination loop would then prevent our main-actor tasks from finishing.
        let external = NSAppleEventManager.shared().currentAppleEvent?.eventID == kAEQuitApplication
        let waiting = FileToolTasks.shared.cancelForTermination {
            if external {
                sender.reply(toApplicationShouldTerminate: true)
            } else {
                sender.terminate(nil)
            }
        }
        guard waiting else { return .terminateNow }
        return external ? .terminateLater : .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        keepAwake.setEnabled(false)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshLoginStatus()
        finder.refresh()
        if page == .capsLock {
            if window?.attachedSheet != nil { refreshCapsLockAfterSheet = true }
            else { capsLock.refresh() }
        }
    }

    var loginEnabled: Bool { loginStatus == .enabled }
    private var loginRegistered: Bool { loginEnabled || loginStatus == .requiresApproval }

    private func refreshLoginStatus() {
        let status = loginItem.status
        if loginStatus != status { loginError = nil }
        loginStatus = status
    }

    func setLoginEnabled(_ enabled: Bool) {
        loginError = nil
        loginStatus = loginItem.status
        do {
            // A pending registration can be cancelled, but registering again
            // cannot grant the user's consent.
            if enabled != loginRegistered {
                if enabled { try loginItem.register() }
                else { try loginItem.unregister() }
            }
            loginStatus = loginItem.status
            if enabled == loginRegistered {
                didConfigureLoginItem = true
            } else {
                loginError = "登录项状态未改变，请在系统设置中确认。"
            }
        } catch {
            loginStatus = loginItem.status
            loginError = "无法更改登录项：\(error.localizedDescription)"
            writeStderr("无法更改登录项：\(error as NSError)")
        }
    }

    private func installMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let image = SettingsArtwork.menuIcon {
            image.isTemplate = true
            item.button?.image = image
        } else {
            item.button?.title = "Dog"
        }
        item.button?.toolTip = "Dog"
        item.button?.setAccessibilityLabel("Dog")
        let menu = NSMenu(title: "Dog")
        let awake = menu.addItem(withTitle: "保持唤醒", action: #selector(toggleKeepAwake), keyEquivalent: "")
        awake.target = self
        let row = KeepAwakeMenuView(rootView: KeepAwakeMenuRow(model: keepAwake))
        row.sizingOptions = []
        row.setFrameSize(NSSize(width: 250, height: 54))
        row.autoresizingMask = [.width]
        awake.view = row
        menu.delegate = row
        menu.addItem(.separator())
        menu.addItem(withTitle: "打开压缩包…", action: #selector(openArchive), keyEquivalent: "o").target = self
        menu.addItem(withTitle: "压缩文件或文件夹…", action: #selector(compress), keyEquivalent: "").target = self
        menu.addItem(withTitle: "自动解压…", action: #selector(extract), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "OpenPGP 签名或加密…", action: #selector(protect), keyEquivalent: "").target = self
        menu.addItem(withTitle: "OpenPGP 解密…", action: #selector(decrypt), keyEquivalent: "").target = self
        menu.addItem(withTitle: "验证分离签名…", action: #selector(verify), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Dog", action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q").target = NSApp
        item.menu = menu
        item.isVisible = showMenuBarIcon
        statusItem = item

        // An accessory app has no default main menu to handle key equivalents.
        let commands = NSMenu(title: "Dog")
        commands.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        commands.addItem(withTitle: "打开压缩包…", action: #selector(openArchive), keyEquivalent: "o").target = self
        commands.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        commands.addItem(withTitle: "退出 Dog", action: #selector(NSApplication.terminate(_:)),
                         keyEquivalent: "q").target = NSApp
        let main = NSMenu()
        main.addItem(NSMenuItem())
        main.items[0].submenu = commands
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [("剪切", "cut:", "x"), ("复制", "copy:", "c"),
                                     ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
                                     ("撤销", "undo:", "z"), ("重做", "redo:", "Z")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        main.addItem(NSMenuItem())
        main.items[1].submenu = edit
        NSApp.mainMenu = main
    }

    @objc private func toggleKeepAwake() { keepAwake.setEnabled(!keepAwake.isEnabled) }
    @objc private func openArchive() { FileTools.chooseArchive(.browse) }
    @objc private func compress() { FileTools.chooseArchive(.compress) }
    @objc private func extract() { FileTools.chooseArchive(.autoExtract) }
    @objc private func protect() { FileTools.choosePGP(.protect) }
    @objc private func decrypt() { FileTools.choosePGP(.decrypt) }
    @objc private func verify() { FileTools.choosePGP(.verify) }

    @objc func openSettings() { show(.general) }

    func showFinder(_ tab: FinderTab) {
        show(.finder, tab: tab)
    }

    func windowDidEndSheet(_ notification: Notification) {
        applyPendingNavigation()
        if refreshCapsLockAfterSheet {
            refreshCapsLockAfterSheet = false
            if page == .capsLock { capsLock.refresh() }
        }
    }

    private func applyPendingNavigation() {
        guard let destination = pendingNavigation else { return }
        pendingNavigation = nil
        if let tab = destination.tab { finderTab = tab }
        page = destination.page
    }

    private func show(_ selection: SettingsPage, tab: FinderTab? = nil) {
        refreshLoginStatus()
        // Replacing the form would discard its sheet's draft. Keep only the
        // latest menu or Finder request until the user finishes editing.
        pendingNavigation = (selection, tab)
        if window?.attachedSheet == nil { applyPendingNavigation() }
        if window == nil {
            let view = SettingsView(settings: self, updates: updates)
            let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
            panel.delegate = self
            panel.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
            panel.title = selection.rawValue
            panel.toolbar = NSToolbar(identifier: "DogSettings")
            panel.toolbarStyle = .unified
            panel.isReleasedWhenClosed = false
            panel.setContentSize(NSSize(width: 870, height: 585))
            panel.center()
            panel.setFrameAutosaveName("DogSettings")
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
#endif
