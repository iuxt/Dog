#if canImport(Sparkle)
import ServiceManagement
import SwiftUI

protocol LoginItem {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItem {}

@MainActor
final class SettingsController: NSObject, NSApplicationDelegate, ObservableObject {
    static let shared = SettingsController(loginItem: SMAppService.mainApp)
    let updates = DogUpdates()
    let finder: FinderService
    private let loginItem: LoginItem
    private var window: NSWindow?
    private(set) var statusItem: NSStatusItem?
    @Published var page: SettingsPage = .general
    @Published private(set) var loginStatus: SMAppService.Status
    @Published private(set) var loginError: String?
    @AppStorage("didConfigureLoginItem") private var didConfigureLoginItem = false
    @AppStorage("showMenuBarIcon") var showMenuBarIcon = true {
        willSet { objectWillChange.send() }
        didSet { statusItem?.isVisible = showMenuBarIcon }
    }

    init(loginItem: LoginItem, finderLocation: FinderLocation = .current) {
        finder = FinderService(location: finderLocation)
        self.loginItem = loginItem
        loginStatus = loginItem.status
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        finder.start { [weak self] in self?.show(.finder) }
        // Register once. Removing Dog in System Settings must survive later launches.
        if !didConfigureLoginItem { setLoginEnabled(true) }

        let event = NSAppleEventManager.shared().currentAppleEvent
        let source = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        if !showMenuBarIcon && source != keyAELaunchedAsLogInItem && source != keyAELaunchedAsServiceItem {
            openSettings()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshLoginStatus()
        finder.refresh()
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
        menu.addItem(withTitle: "关于 Dog", action: #selector(openAbout), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        updates.notesItem.target = self
        updates.notesItem.action = #selector(openUpdates)
        updates.install(in: menu)
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Dog", action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q").target = NSApp
        item.menu = menu
        item.isVisible = showMenuBarIcon
        statusItem = item

        // An accessory app has no default main menu to handle key equivalents.
        let commands = NSMenu(title: "Dog")
        commands.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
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

    @objc func openSettings() { show(.general) }
    @objc private func openAbout() { show(.about) }
    @objc private func openUpdates() { show(.updates) }

    private func show(_ selection: SettingsPage) {
        refreshLoginStatus()
        page = selection
        if window == nil {
            let view = SettingsView(settings: self, updates: updates)
            let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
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
