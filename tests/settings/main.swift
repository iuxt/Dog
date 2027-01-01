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
// Drive the real AppKit quit path in a separate process without opening settings.
if CommandLine.arguments.count == 2 {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let marker = URL(fileURLWithPath: CommandLine.arguments[1])
        let controller = SettingsController(loginItem: TestLoginItem(),
                                            finderLocation: FinderLocation(root: marker.deletingLastPathComponent()))
        DispatchQueue.main.async {
            app.delegate = controller
            FileToolTasks.shared.start {
                try! Data("working".utf8).write(to: marker)
                if marker.lastPathComponent == "queue" {
                    DispatchQueue.main.async { app.terminate(nil) }
                } else if marker.lastPathComponent == "menu" {
                    RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
                }
                do {
                    try await Task.sleep(for: .seconds(15))
                    fatalError("AppKit did not cancel the job")
                } catch is CancellationError {
                    try! Data("cleaned".utf8).write(to: marker)
                } catch { fatalError(error.localizedDescription) }
            }
        }
        withExtendedLifetime(controller) { app.run() }
    }
}
@MainActor
func firstSubview<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for child in view.subviews {
        if let match = firstSubview(type, in: child) { return match }
    }
    return nil
}

// SwiftUI exposes buttons as virtual accessibility nodes.
@MainActor
func settingsButton(_ title: String, in window: NSWindow) -> AnyObject? {
    func find(_ element: AnyObject) -> AnyObject? {
        if element.accessibilityRole?() == .button,
           element.accessibilityTitle?() == title || element.accessibilityLabel?() == title { return element }
        for child in element.accessibilityChildren?() ?? [] {
            if let button = find(child as AnyObject) { return button }
        }
        return nil
    }
    return find(window)
}

@MainActor
func waitForUI(file: StaticString = #file, line: UInt = #line, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !condition(), deadline > Date() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(condition(), "timed out waiting for UI", file: file, line: line)
}

@MainActor
func pressSettingsButton(_ title: String, in window: NSWindow, file: StaticString = #file, line: UInt = #line) {
    waitForUI(file: file, line: line) { settingsButton(title, in: window)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton(title, in: window)?.accessibilityPerformPress?() == true,
                 "could not press \(title)", file: file, line: line)
}

let defaults = UserDefaults.standard
defaults.set(Date(), forKey: "SULastCheckTime")

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // Ask SwiftUI to build this process's accessibility tree without an external AX client.
    if app.responds(to: NSSelectorFromString("setAccessibilityEnhancedUserInterface:")) {
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
    }
    let login = TestLoginItem()
    let temp = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    let location = FinderLocation(root: temp)
    let broken = FinderLocation(root: temp.appendingPathComponent("broken"))
    try! broken.save(FinderConfiguration())
    let bad = Data(#"{"order":["unknown"]}"#.utf8)
    try! bad.write(to: broken.settings)
    let service = FinderService(location: broken)
    service.start {}
    precondition(!service.configurationLoaded && service.issue != nil)
    service.change { $0.grouped = true }
    let sample = FinderTemplate(title: "Example", filename: "Example.txt")
    do {
        try service.store(sample, replacing: nil, text: "example", source: nil)
        fatalError("overwrote unreadable menu")
    } catch {}
    precondition((try! Data(contentsOf: broken.settings)) == bad)
    try! service.resetAfterBackup()
    let backup = try! FileManager.default.contentsOfDirectory(at: broken.directory, includingPropertiesForKeys: nil)
        .first { $0.pathExtension == "bak" }!
    precondition((try! Data(contentsOf: backup)) == bad)
    precondition(service.configurationLoaded && service.issue == nil)
    precondition(FileManager.default.fileExists(atPath: broken.socketPath))

    let recovered = FinderLocation(root: temp.appendingPathComponent("retry"))
    try! recovered.save(FinderConfiguration())
    try! bad.write(to: recovered.settings)
    let retry = FinderService(location: recovered)
    retry.start {}
    precondition(!retry.configurationLoaded)
    var repaired = FinderConfiguration()
    repaired.grouped = true
    try! recovered.save(repaired)
    retry.reload()
    precondition(retry.config.grouped && retry.issue == nil)
    precondition(FileManager.default.fileExists(atPath: recovered.socketPath))

    try! service.store(sample, replacing: nil, text: "example", source: nil)
    var edited = service.config.templates.last!
    let content = broken.contentURL(edited.id)
    let invalidUTF8 = Data([0xff, 0x80])
    try! invalidUTF8.write(to: content)
    let text = try? broken.templateText(edited)
    precondition(text == nil)
    edited.title = "Renamed"
    do {
        try service.store(edited, replacing: edited.id, text: text, source: nil)
        fatalError("discarded unreadable template")
    } catch {}
    precondition((try! Data(contentsOf: content)) == invalidUTF8)
    precondition((try! broken.load()).templates.last?.id == edited.id)
    try! service.store(edited, replacing: edited.id, text: "", source: nil)
    precondition(service.config.templates.last?.content == .empty)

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
    let menu = settings.statusItem!.menu!
    for title in ["打开压缩包…", "压缩文件或文件夹…", "自动解压…", "OpenPGP 签名或加密…", "OpenPGP 解密…", "验证分离签名…"] {
        precondition(menu.item(withTitle: title)?.target === settings)
    }

    for action in [PGPAction.decrypt, .verify] {
        let panel = FileTools.pgpPanel(for: action)
        precondition(panel.canChooseFiles && !panel.canChooseDirectories)
        precondition(panel.allowsMultipleSelection == (action != .verify))
        precondition(panel.allowedContentTypes.isEmpty)
        for name in ["custom.bin", "without-extension"] {
            let url = temp.appendingPathComponent(name)
            precondition(panel.delegate?.panel?(panel, shouldEnable: url) ?? true)
            precondition(!action.supports([url])) // Finder still filters by suffix.
        }
    }

    let documents = Bundle.main.infoDictionary!["CFBundleDocumentTypes"] as! [[String: Any]]
    let types = Set(documents.flatMap { $0["LSItemContentTypes"] as! [String] })
    precondition(documents.allSatisfy { $0["CFBundleTypeRole"] as? String == "Viewer"
        && $0["LSHandlerRank"] as? String == "Alternate" })
    precondition(types.isSuperset(of: ["public.zip-archive", "org.7-zip.7-zip-archive", "com.rarlab.rar-archive",
                                       "public.tar-archive", "org.gnu.gnu-zip-tar-archive", "iuxt.dog.openpgp-encrypted"]))
    let extensions = Set(documents.flatMap { $0["CFBundleTypeExtensions"] as! [String] })
    let expected = Set(ArchiveFormat.suffixes.map { String($0.split(separator: ".").last!) })
    precondition(extensions == expected.union(["pgp", "gpg"]))
    precondition(AssociatedFormat.pgp.flatMap(\.extensions) == ["pgp", "gpg"])

    // Route a mixed Finder open event and check selection, preview and window reuse.
    let archive = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Test.ZIP")
    let encrypted = temp.appendingPathComponent("sample.gpg")
    try! Data("fixture".utf8).write(to: encrypted)
    settings.application(app, open: [encrypted, archive, encrypted])
    settings.application(app, open: [archive])
    let browsers = app.windows.filter { $0.representedURL == archive.standardizedFileURL }
    let decryptors = app.windows.filter { $0.title == "OpenPGP 解密" }
    precondition(browsers.count == 1 && decryptors.count == 1)
    let browser = browsers[0]
    waitForUI { firstSubview(ArchiveOutline.self, in: browser.contentView!)?.model.entries.count == 3 }
    let outline = firstSubview(ArchiveOutline.self, in: browser.contentView!)!
    outline.model.search = "hello"
    waitForUI { outline.numberOfRows == 1 }
    outline.selectRowIndexes([0], byExtendingSelection: false)
    waitForUI { outline.model.previewText == "Dog archive preview" }
    let preview = outline.model.previewURL!
    browser.close()
    decryptors[0].close()
    waitForUI { !FileManager.default.fileExists(atPath: preview.path) }
    precondition(FileManager.default.fileExists(atPath: archive.path))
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
    let item = SUAppcastItem.empty()
    item.setValue("2.0.0", forKey: "displayVersionString")
    item.setValue(URL(string: "https://example.com/Dog-2.0.0.md"), forKey: "releaseNotesURL")
    func allowsNotes() -> Bool {
        updates.updater(sender, shouldDownloadReleaseNotesForUpdate: item)
    }
    precondition(menu.item(withTitle: "检查更新…")?.target === updates)
    precondition(!allowsNotes() && !updates.standardUserDriverShouldShowVersionHistory(for: item))
    for check in [SPUUpdateCheck.updates, .updatesInBackground, .updateInformation] {
        try! updates.updater(sender, mayPerform: check)
        precondition(!allowsNotes())
        updates.updater(sender, didFindValidUpdate: item)
        precondition(updates.state.title == "发现新版本 2.0.0")
        precondition(allowsNotes() == (check == .updates))
        precondition(!menu.items.contains { $0.title.contains("更新日志") })
        updates.updater(sender, didFinishUpdateCycleFor: check, error: nil)
        precondition(!allowsNotes())
    }
    try! updates.updater(sender, mayPerform: .updates)
    guard case .checking = updates.state else { fatalError("missing check") }
    updates.updater(sender, didFinishUpdateCycleFor: .updates, error: URLError(.notConnectedToInternet))
    guard case .failed = updates.state, !allowsNotes() else { fatalError("missing failure") }

    let noUpdate = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue))
    try! updates.updater(sender, mayPerform: .updates)
    updates.updaterDidNotFindUpdate(sender, error: noUpdate)
    updates.updater(sender, didFinishUpdateCycleFor: .updates, error: noUpdate)
    guard case .noUpdate = updates.state, !allowsNotes() else { fatalError("lost no-update result") }
    try! updates.updater(sender, mayPerform: .updates)
    updates.updater(sender, didFinishUpdateCycleFor: .updates, error: URLError(.cancelled))
    guard case .idle = updates.state else { fatalError("cancel reported as failure") }

    settings.showMenuBarIcon = false
    precondition(settings.statusItem?.isVisible == false)
    precondition(!SettingsController(loginItem: login).showMenuBarIcon)
    _ = settings.applicationShouldHandleReopen(app, hasVisibleWindows: false)
    precondition(settings.page == .general)
    let window = app.windows.first { $0.isVisible && $0.styleMask.contains(.closable) }!
    precondition(SettingsPage.tools == [.finder, .archive, .pgp])
    precondition(SettingsPage.primary == [.general, .about])
    precondition(FinderTab.allCases.map(\.rawValue) == ["扩展与显示", "菜单项目", "文件模板"])
    precondition(ArchiveTab.allCases.map(\.rawValue) == ["压缩偏好", "快捷操作", "文件关联"])
    precondition(PGPTab.allCases.map(\.rawValue) == ["密钥管理", "加密偏好", "文件关联"])
    precondition(settings.finderTab == .display && settings.archiveTab == .preferences && settings.pgpTab == .keys)
    func renderSettings() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        window.contentView?.layoutSubtreeIfNeeded()
        precondition(window.isVisible && window.attachedSheet == nil)
    }
    renderSettings()
    precondition(settingsButton("检查更新…", in: window) == nil)
    settings.showMenuBarIcon = true
    renderSettings()
    if settingsButton("设置…", in: window) == nil {
        pressSettingsButton("Dog 菜单", in: window)
    }
    waitForUI { settingsButton("设置…", in: window) != nil }
    precondition(settingsButton("检查更新…", in: window) == nil)
    pressSettingsButton("设置…", in: window)
    settings.page = .archive
    defaults.set(true, forKey: "archiveExcludeFiles")
    renderSettings()

    // Outside navigation must wait for the user to save or cancel the sheet.
    @MainActor func enterRule(_ draft: String) -> NSWindow {
        pressSettingsButton("添加规则", in: window)
        waitForUI { window.attachedSheet?.contentView != nil }
        let sheet = window.attachedSheet!
        waitForUI { firstSubview(NSTextView.self, in: sheet.contentView!) != nil }
        let editor = firstSubview(NSTextView.self, in: sheet.contentView!)!
        editor.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
        precondition(editor.string == draft)
        return sheet
    }
    let adding = enterRule("*.dog-test\ndraft/*.txt\n*.dog-test")
    settings.showFinder(.templates)
    precondition(settings.page == .archive && settings.finderTab == .display && window.attachedSheet === adding)
    pressSettingsButton("添加", in: adding)
    waitForUI { window.attachedSheet == nil && settings.page == .finder && settings.finderTab == .templates }
    let savedRules = ArchiveCompressionSettings.load(from: defaults).exclusionPatterns
    precondition(savedRules == [".DS_Store", "__MACOSX", "*.dog-test", "draft/*.txt"])

    settings.page = .archive
    let cancelling = enterRule("*.discard")
    settings.showFinder(.menu)
    settings.openSettings()
    precondition(settings.page == .archive && settings.finderTab == .templates && window.attachedSheet === cancelling)
    pressSettingsButton("取消", in: cancelling)
    waitForUI { window.attachedSheet == nil && settings.page == .general }
    precondition(settings.finderTab == .templates)
    precondition(ArchiveCompressionSettings.load(from: defaults).exclusionPatterns == savedRules)

    settings.page = .archive
    settings.archiveTab = .shortcuts
    renderSettings()
    precondition(settings.archiveAssociations.associated == nil)
    settings.archiveTab = .associations
    waitForUI { settings.archiveAssociations.associated != nil }
    precondition(settings.pgpAssociations.associated == nil)

    settings.page = .pgp
    renderSettings()
    // An import can finish while another tab is visible. Returning to the
    // key list must keep the result until the user explicitly refreshes it.
    let keys = settings.pgpKeys
    waitForUI { !keys.busy }
    let invalidKey = temp.appendingPathComponent("not-a-key.txt")
    try! Data("ordinary document".utf8).write(to: invalidKey)
    keys.importFiles([invalidKey])
    settings.pgpTab = .encryption
    renderSettings()
    waitForUI { !keys.busy }
    let failure = keys.problem
    precondition(failure?.contains(invalidKey.lastPathComponent) == true && keys.loadError == nil)
    settings.pgpTab = .keys
    renderSettings()
    waitForUI { !keys.busy }
    precondition(keys.problem == failure && keys.loadError == nil)
    pressSettingsButton("刷新密钥", in: window)
    waitForUI { !keys.busy && keys.problem == nil }
    precondition(keys.loadError == nil)
    settings.pgpTab = .associations
    waitForUI { settings.pgpAssociations.associated != nil }
    settings.pgpTab = .encryption
    renderSettings()

    settings.page = .finder
    renderSettings()
    settings.showFinder(.menu)
    renderSettings()
    precondition(settings.page == .finder && settings.finderTab == .menu)
    settings.page = .archive
    renderSettings()
    precondition(settings.archiveTab == .associations)
    settings.page = .pgp
    renderSettings()
    precondition(settings.pgpTab == .encryption)
    // The Finder extension must land on the templates page even if the window was closed.
    window.close()
    let target = FinderTarget(selection: false, selected: [], container: temp)!
    let host = try! FinderChannel.designatedRequirement(at: Bundle.main.executableURL!)
    try! FinderChannel.submit(.init(operation: .manage, target: target), location: location, host: host)
    waitForUI { window.isVisible && settingsButton("新建模板…", in: window)?.isAccessibilityEnabled?() == true }
    precondition(window.attachedSheet == nil)
    precondition(settings.page == .finder && settings.finderTab == .templates)
    precondition(Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") != nil)
    menu.performActionForItem(at: menu.indexOfItem(withTitle: "关于 Dog"))
    renderSettings()
    precondition(settings.page == .about)
    waitForUI { settingsButton("检查更新…", in: window)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton("查看更新日志", in: window) == nil)
    pressSettingsButton("查看声明", in: window)
    waitForUI { window.attachedSheet != nil }
    pressSettingsButton("完成", in: window.attachedSheet!)
    waitForUI { window.attachedSheet == nil }
    window.close()
    _ = settings.applicationShouldHandleReopen(app, hasVisibleWindows: false)
    precondition(window.isVisible && settings.page == .general)
    settings.showMenuBarIcon = true
    precondition(settings.statusItem?.isVisible == true)
    print("Settings tests passed")
}
