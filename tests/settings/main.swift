import AppKit
import ServiceManagement
import Sparkle

let dogVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
func writeStderr(_ message: String) { print(message) }

final class TestLoginItem: LoginItem {
    var status: SMAppService.Status = .notRegistered
    var registrations = 0
    var fail = false

    func register() throws {
        if fail { throw CocoaError(.userCancelled) }
        registrations += 1
        status = .enabled
    }
    func unregister() throws { status = .notRegistered }
}

// Run only in a disposable bundle. Never register a real login item or start Dog's socket.
let domain = Bundle.main.bundleIdentifier!
precondition(domain.hasPrefix("iuxt.dog.settings-test."))
let defaults = UserDefaults.standard
defaults.set(Date(), forKey: "SULastCheckTime")

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let login = TestLoginItem()
    let temp = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    let location = FinderLocation(root: temp)
    let settings = SettingsController(loginItem: login, finderLocation: location)
    app.delegate = settings
    defer { defaults.removePersistentDomain(forName: domain) }
    settings.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    precondition(settings.finder.issue == nil)
    settings.finder.change { $0.grouped = true; $0.order.reverse() }
    let saved = try! location.load()
    precondition(saved.grouped && saved.order == FinderAction.allCases.reversed())
    settings.finder.change { $0.grouped = false; $0.order.reverse() }
    precondition(settings.loginEnabled && login.registrations == 1)
    precondition(settings.statusItem?.isVisible == true)
    precondition(SettingsArtwork.lake != nil && SettingsArtwork.menuIcon != nil)
    settings.setLoginEnabled(false)
    precondition(!settings.loginEnabled && login.status == .notRegistered)
    login.fail = true
    settings.setLoginEnabled(true)
    precondition(!settings.loginEnabled && settings.loginError != nil)
    login.fail = false
    settings.setLoginEnabled(true)
    precondition(settings.loginEnabled && settings.loginError == nil)
    login.status = .requiresApproval
    settings.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
    precondition(settings.loginStatus == .requiresApproval && !settings.loginEnabled)
    let count = login.registrations
    settings.setLoginEnabled(true)
    precondition(login.registrations == count && !settings.loginEnabled)
    settings.setLoginEnabled(false)
    precondition(login.status == .notRegistered && !settings.loginEnabled)
    login.status = .enabled
    settings.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
    precondition(settings.loginEnabled)

    let history = "\(repository)/compare/v1...v2"
    let notes = ReleaseNotes.Summary("## 更新日志\r\n- 标题\r\n[完整提交记录](\(history))\r\n## 安装说明\r\n正文", tag: "v2")
    precondition(notes.history?.absoluteString == history && String(notes.content.characters) == "• 标题")
    let legacy = ReleaseNotes.Summary("旧版说明", tag: "v1")
    precondition(legacy.history?.absoluteString == "\(repository)/commits/v1")

    let updates = settings.updates
    precondition(updates.started && updates.automatic && updates.downloads && updates.frequency == .daily)
    updates.frequency = .weekly
    updates.downloads = false
    updates.automatic = false
    precondition(!updates.automatic && !updates.downloads && updates.canCheck)
    updates.automatic = true
    precondition(updates.frequency == .weekly && !updates.downloads)
    precondition(defaults.integer(forKey: "SUScheduledCheckInterval") == 604800)
    precondition(!defaults.bool(forKey: "SUAutomaticallyUpdate"))

    // Exercise Sparkle delegate transitions without starting a second update cycle.
    let sender = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                            userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: nil)
    let release = UpdateRelease(version: "2", tag: "v2", description: "签名清单")
    updates.showRelease(release) { _ in "迟到的 GitHub 日志" }
    precondition(!updates.notesItem.isHidden)
    precondition(updates.state.release?.summary.content == AttributedString("签名清单"))
    try! updates.updater(sender, mayPerform: .updates)
    guard case .checking = updates.state, updates.notesItem.isHidden else { fatalError("stale release") }
    updates.updater(sender, didFinishUpdateCycleFor: .updates, error: URLError(.notConnectedToInternet))
    guard case .failed = updates.state, updates.state.release == nil else { fatalError("missing failure") }

    let noUpdate = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue))
    try! updates.updater(sender, mayPerform: .updatesInBackground)
    updates.updaterDidNotFindUpdate(sender, error: noUpdate)
    updates.updater(sender, didFinishUpdateCycleFor: .updatesInBackground, error: noUpdate)
    guard case .noUpdate = updates.state else { fatalError("lost no-update result") }
    try! updates.updater(sender, mayPerform: .updates)
    updates.updater(sender, didFinishUpdateCycleFor: .updates, error: URLError(.cancelled))
    guard case .idle = updates.state else { fatalError("cancel reported as failure") }

    updates.showRelease(release) { _ in "修订后的说明" }
    let deadline = Date().addingTimeInterval(2)
    while updates.state.release?.githubBody == nil && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    precondition(updates.state.release?.summary.content == AttributedString("修订后的说明"))
    updates.updater(sender, didFinishUpdateCycleFor: .updates, error: URLError(.timedOut))
    precondition(updates.state.release == nil && updates.notesItem.isHidden)

    settings.showMenuBarIcon = false
    precondition(settings.statusItem?.isVisible == false)
    precondition(!SettingsController(loginItem: login).showMenuBarIcon)
    _ = settings.applicationShouldHandleReopen(app, hasVisibleWindows: false)
    precondition(settings.page == .general)
    let window = app.windows.first { $0.isVisible && $0.styleMask.contains(.closable) }!
    precondition(SettingsPage.tools == [.finder, .archive, .pgp])
    for page in [SettingsPage.archive, .pgp] {
        settings.page = page
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        window.contentView?.layoutSubtreeIfNeeded()
        precondition(settings.page == page)
    }
    settings.page = .finder
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    window.contentView?.layoutSubtreeIfNeeded()
    precondition(settings.page == .finder)
    settings.finder.showTemplates = true
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    guard window.attachedSheet != nil else { fatalError("template manager did not open") }
    settings.finder.showTemplates = false
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    precondition(window.attachedSheet == nil)
    settings.page = .about
    window.close()
    _ = settings.applicationShouldHandleReopen(app, hasVisibleWindows: false)
    precondition(window.isVisible && settings.page == .general)
    settings.showMenuBarIcon = true
    precondition(settings.statusItem?.isVisible == true)
    print("Settings tests passed")
}
