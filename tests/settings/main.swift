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
func firstSubview<T: NSView>(_ type: T.Type, in view: NSView, matching: (T) -> Bool = { _ in true }) -> T? {
    if let match = view as? T, matching(match) { return match }
    for child in view.subviews {
        if let match = firstSubview(type, in: child, matching: matching) { return match }
    }
    return nil
}

// SwiftUI exposes controls and labels as virtual accessibility nodes.
@MainActor
func settingsButton(_ title: String, in window: NSWindow, role: NSAccessibility.Role = .button) -> AnyObject? {
    // Some SwiftUI menu titles are attributed strings, even though AppKit declares NSString.
    func text(_ element: AnyObject, _ key: String) -> String? {
        guard let node = element as? NSObject, node.responds(to: NSSelectorFromString(key)) else { return nil }
        let value = node.value(forKey: key)
        return (value as? NSAttributedString)?.string ?? value as? String
    }
    func find(_ element: AnyObject) -> AnyObject? {
        if element.accessibilityRole?() == role,
           text(element, "accessibilityTitle") == title || text(element, "accessibilityLabel") == title ||
           (role == .staticText && text(element, "accessibilityValue") == title) { return element }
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
func pressSettingsButton(_ title: String, in window: NSWindow, role: NSAccessibility.Role = .button,
                         file: StaticString = #file, line: UInt = #line) {
    waitForUI(file: file, line: line) { settingsButton(title, in: window, role: role)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton(title, in: window, role: role)?.accessibilityPerformPress?() == true,
                 "could not press \(title)", file: file, line: line)
}

@MainActor
func checkCapsLock(_ settings: SettingsController, in window: NSWindow) {
    let model = settings.capsLock
    let path = ProcessInfo.processInfo.environment["DOG_KARABINER_CONFIG"]!
    let file = URL(fileURLWithPath: path)
    precondition(file.deletingLastPathComponent() == Bundle.main.bundleURL.deletingLastPathComponent())
    let initial = try! Data(contentsOf: file)
    precondition(model.profile == nil && settings.capsLockTab == .shortcuts)
    settings.page = .capsLock
    waitForUI { model.profile != nil && !model.busy }
    precondition(model.profile?.profile == "Test" && model.profile?.status == .missing)
    precondition(model.draft.keys.count == 18 && model.draft.groups.count == 7 && !model.changed)
    let original = model.draft
    pressSettingsButton("修改键位：向左移动光标", in: window)
    waitForUI { window.attachedSheet?.contentView != nil }
    let sheet = window.attachedSheet!
    pressSettingsButton("J", in: sheet)
    pressSettingsButton("交换键位", in: sheet)
    waitForUI { window.attachedSheet == nil }
    precondition(model.draft.keys["h"] == "j" && model.draft.keys["j"] == "h")
    model.draft.alone = "escape"
    model.draft.log = false
    model.draft.groups["move"] = false
    model.draft.excluded = ["com.apple.Terminal"]
    model.draft.assign("f16", to: "g")
    model.draft.assign("f17", to: "f2")
    let edited = model.draft
    settings.capsLockTab = .window
    waitForUI { settingsButton("打开系统设置…", in: window) != nil }
    settings.capsLockTab = .brightness
    pressSettingsButton("提高预览亮度", in: window)
    settings.page = .general
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    settings.page = .capsLock
    waitForUI { settingsButton("降低预览亮度", in: window) != nil }
    precondition(model.changed && model.draft == edited && (try! Data(contentsOf: file)) == initial)
    settings.capsLockTab = .shortcuts
    pressSettingsButton("应用到当前配置", in: window)
    waitForUI { !model.busy && model.profile?.status == .current }
    precondition(!model.changed && model.error == nil)
    precondition(try! Data(contentsOf: URL(fileURLWithPath: path + ".dog.backup")) == initial)
    pressSettingsButton("重新载入配置", in: window)
    waitForUI { !model.busy }
    precondition(model.draft == edited && model.profile?.settings == edited)
    model.draft.reset()
    precondition(model.draft == original)
    // An external edit between inspection and apply cannot be silently overwritten.
    var modified = try! Data(contentsOf: file)
    modified.append(10)
    try! modified.write(to: file)
    model.apply()
    waitForUI { !model.busy }
    precondition(model.error != nil && model.changed && model.draft == original)
    precondition(try! Data(contentsOf: file) == modified)
    model.discardChanges()
    waitForUI { !model.busy }
    precondition(model.draft == edited && model.error == nil && !model.changed)
    model.refresh()
    model.draft.excluded.append("org.example.New")
    waitForUI { !model.busy }
    precondition(model.draft.excluded.last == "org.example.New" && model.changed)
    model.discardChanges()
    waitForUI { !model.busy }
    try! FileManager.default.removeItem(at: file)
    model.refresh()
    waitForUI { !model.busy }
    precondition(model.error != nil && model.profile == nil)
    precondition(!FileManager.default.fileExists(atPath: path))
    try! modified.write(to: file)
    pressSettingsButton("重新载入配置", in: window)
    waitForUI { !model.busy && model.profile != nil }
    precondition(model.draft == edited && model.error == nil)

    // Switching profiles while editing must not transfer the draft to Other.
    let active = Notification(name: NSApplication.didBecomeActiveNotification)
    var config = try! JSONSerialization.jsonObject(with: modified) as! [String: [[String: Any]]]
    config["profiles"]![0]["selected"] = false
    config["profiles"]![1]["selected"] = true
    let switched = try! JSONSerialization.data(withJSONObject: config)
    model.draft.alone = "none"
    let draft = model.draft
    try! switched.write(to: file)
    settings.applicationDidBecomeActive(active)
    precondition(!model.busy && model.changed && model.draft == draft && model.profile?.profile == "Test")
    pressSettingsButton("撤销更改", in: window)
    waitForUI { !model.busy && model.profile?.profile == "Other" }
    precondition(model.draft == original && !model.changed && model.profile?.status == .missing)
    precondition(try! Data(contentsOf: file) == switched)

    // Manually reversing the last edit must also resume the deferred refresh.
    model.draft.log = false
    try! modified.write(to: file)
    settings.applicationDidBecomeActive(active)
    precondition(!model.busy && !model.draft.log && model.changed && model.profile?.profile == "Other")
    model.draft.log = true
    waitForUI { !model.busy && model.profile?.profile == "Test" }
    precondition(!model.changed && model.draft == edited && model.error == nil)
    precondition(try! Data(contentsOf: file) == modified)

    // A key editor has a local selection even before it changes the model.
    pressSettingsButton("修改键位：向左移动光标", in: window)
    waitForUI { window.attachedSheet?.contentView != nil }
    try! switched.write(to: file)
    settings.applicationDidBecomeActive(active)
    precondition(!model.busy && model.profile?.profile == "Test")
    pressSettingsButton("取消", in: window.attachedSheet!)
    waitForUI { window.attachedSheet == nil && !model.busy && model.profile?.profile == "Other" }
    precondition(!model.changed && model.draft == original && (try! Data(contentsOf: file)) == switched)
}

@MainActor
func checkToolWindow(_ window: NSWindow) {
    precondition(!window.isOpaque && window.titlebarAppearsTransparent && window.styleMask.contains(.fullSizeContentView))
    precondition((window.contentView as? NSVisualEffectView)?.blendingMode == .behindWindow)
}

@MainActor
func enterTestPassword(_ value: String, in window: NSWindow, file: StaticString = #file, line: UInt = #line) {
    waitForUI(file: file, line: line) {
        firstSubview(NSSecureTextField.self, in: window.contentView!)?.currentEditor() is NSTextView
    }
    let editor = firstSubview(NSSecureTextField.self, in: window.contentView!)!.currentEditor() as! NSTextView
    editor.insertText(value, replacementRange: editor.selectedRange())
}

@MainActor
func checkPasswordEditClearsError(_ message: String, action: String, in window: NSWindow) {
    enterTestPassword("x", in: window)
    waitForUI { settingsButton(message, in: window, role: .staticText) == nil }
    let editor = firstSubview(NSSecureTextField.self, in: window.contentView!)!.currentEditor() as! NSTextView
    editor.selectAll(nil)
    editor.deleteBackward(nil)
    waitForUI { settingsButton(action, in: window)?.isAccessibilityEnabled?() == false }
    precondition(settingsButton(message, in: window, role: .staticText) == nil)
}

@MainActor
func checkPGPResults(in directory: URL) {
    func fixture(_ name: String) -> URL {
        let url = directory.appendingPathComponent(name)
        try! Data("fixture".utf8).write(to: url)
        return url
    }
    func openVerification(_ signature: URL) -> NSWindow {
        FileTools.pgp(.verify, urls: [signature])
        let window = NSApp.windows.first { $0.isVisible && $0.title == "验证分离签名" }!
        checkToolWindow(window)
        return window
    }

    let original = fixture("invoice.pdf")
    let matched = openVerification(fixture("invoice.pdf.sig"))
    waitForUI { settingsButton("验证签名", in: matched)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton(original.path, in: matched, role: .staticText) != nil)
    precondition(settingsButton("请确认原文件与这份签名对应，再点按「验证签名」。", in: matched, role: .staticText) != nil)
    pressSettingsButton("验证签名", in: matched)
    waitForUI { settingsButton("签名与密钥匹配", in: matched, role: .staticText) != nil }
    precondition(settingsButton("未核实", in: matched, role: .staticText) != nil)
    matched.close()
    let missing = openVerification(fixture("missing.pdf.sig"))
    waitForUI { settingsButton("请选择这份签名对应的原文件。", in: missing, role: .staticText) != nil }
    precondition(settingsButton("验证签名", in: missing)?.isAccessibilityEnabled?() == false)
    pressSettingsButton("关闭", in: missing)
    waitForUI { !missing.isVisible }

    let ready = fixture("ready.pgp")
    let locked = fixture("locked.pgp")
    let missingKey = fixture("missing-key.pgp")
    FileTools.pgp(.decrypt, urls: [ready, locked, missingKey])
    let batch = NSApp.windows.first { $0.isVisible && $0.title == "OpenPGP 解密" }!
    checkToolWindow(batch)
    waitForUI { settingsButton("可解密 1/3 项", in: batch, role: .staticText) != nil }
    precondition(settingsButton("Dog 密钥环中找不到对应的私钥。", in: batch, role: .staticText) != nil)
    pressSettingsButton("解密", in: batch)
    // A pending password must not hide the Finder action for an already published file.
    waitForUI { settingsButton("在访达中显示", in: batch)?.isAccessibilityEnabled?() == true }
    precondition(FileManager.default.fileExists(atPath: ready.deletingPathExtension().path))
    precondition(!FileManager.default.fileExists(atPath: locked.deletingPathExtension().path))
    precondition(settingsButton("解密", in: batch)?.isAccessibilityEnabled?() == false)
    precondition(settingsButton("已解密 1/3 项", in: batch, role: .staticText) != nil)
    let retry = "未能解密，请核对私钥口令或文件密码。"
    let field = firstSubview(NSSecureTextField.self, in: batch.contentView!)!
    precondition(batch.makeFirstResponder(field))
    enterTestPassword("wrong", in: batch)
    pressSettingsButton("解密", in: batch)
    waitForUI { settingsButton(retry, in: batch, role: .staticText) != nil }
    precondition(settingsButton("在访达中显示", in: batch) != nil)
    checkPasswordEditClearsError(retry, action: "解密", in: batch)
    enterTestPassword("fixture", in: batch)
    waitForUI { settingsButton(retry, in: batch, role: .staticText) == nil }
    pressSettingsButton("解密", in: batch)
    waitForUI { settingsButton("已解密 2/3 项", in: batch, role: .staticText) != nil }
    precondition(FileManager.default.fileExists(atPath: locked.deletingPathExtension().path))
    precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("ready (2)").path))
    batch.close()
}

@MainActor
func checkArchiveVideoFocus(_ outline: ArchiveOutline, in window: NSWindow) {
    waitForUI { outline.numberOfRows == 3 && outline.isEnabled }
    outline.selectRowIndexes([2], byExtendingSelection: false)
    waitForUI { outline.model.selection == "video.mp4" && settingsButton("放大查看", in: window) != nil }
    let previewID = outline.model.preview!.id
    precondition(window.makeFirstResponder(outline))
    pressSettingsButton("放大查看", in: window)
    waitForUI { outline.visibleRect.isEmpty && window.firstResponder !== outline }

    // The same key must leave the enlarged preview intact, then navigate once the list is visible.
    let up = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                             context: nil, characters: "\u{f700}", charactersIgnoringModifiers: "\u{f700}",
                             isARepeat: false, keyCode: 126)!
    window.sendEvent(up)
    precondition(outline.model.selection == "video.mp4" && outline.model.preview?.id == previewID)
    pressSettingsButton("退出放大", in: window)
    waitForUI { !outline.visibleRect.isEmpty && window.firstResponder === outline }
    precondition(outline.model.preview?.id == previewID)

    // Returning via the toolbar must not take focus from an active search field.
    pressSettingsButton("放大查看", in: window)
    waitForUI { outline.visibleRect.isEmpty }
    pressSettingsButton("搜索", in: window)
    waitForUI { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
    let editor = window.firstResponder
    pressSettingsButton("显示文件列表", in: window)
    waitForUI { !outline.visibleRect.isEmpty }
    precondition(window.firstResponder === editor && window.makeFirstResponder(outline))
    window.sendEvent(up)
    waitForUI { outline.model.selection == "table.csv" }
}

@MainActor
func checkArchivePassword(in directory: URL) {
    let archive = directory.appendingPathComponent("locked.zip")
    FileTools.browse(archive)
    let window = NSApp.windows.first { $0.representedURL == archive.standardizedFileURL }!
    defer { window.close() }
    waitForUI { firstSubview(ArchiveOutline.self, in: window.contentView!)?.numberOfRows == 2 }
    let outline = firstSubview(ArchiveOutline.self, in: window.contentView!)!
    pressSettingsButton("隐藏预览", in: window)
    waitForUI { !outline.model.showsPreview }
    outline.selectRowIndexes([0], byExtendingSelection: false)
    outline.model.openQuickLook()
    waitForUI { firstSubview(NSSecureTextField.self, in: window.contentView!)?.currentEditor() is NSTextView }
    let editor = firstSubview(NSSecureTextField.self, in: window.contentView!)!.currentEditor() as! NSTextView
    editor.insertText(String(repeating: "字", count: 342), replacementRange: editor.selectedRange())
    let invalid = ArchiveError.invalidPassword.localizedDescription
    waitForUI { settingsButton(invalid, in: window, role: .staticText) != nil }
    precondition(settingsButton("解锁", in: window)?.isAccessibilityEnabled?() == false)
    precondition(outline.model.error == nil && outline.selectedRow == 0)
    editor.selectAll(nil)
    editor.insertText("fixture", replacementRange: editor.selectedRange())
    waitForUI { settingsButton("解锁", in: window)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton(invalid, in: window, role: .staticText) == nil)

    // The same Quick Look request moves from the status bar into the preview.
    let statusFrame = settingsButton("解锁", in: window)!.accessibilityFrame!()
    pressSettingsButton("显示预览", in: window)
    waitForUI {
        guard let button = settingsButton("解锁", in: window) else { return false }
        return button.accessibilityFrame!() != statusFrame && button.isAccessibilityEnabled?() == true
    }
    // A different entry must start with a blank password.
    outline.selectRowIndexes([1], byExtendingSelection: false)
    waitForUI { settingsButton("解锁", in: window)?.isAccessibilityEnabled?() == false }
}

// Keep the first result visible while the next archive waits for a password.
@MainActor
func checkExtraction(in directory: URL) {
    let ready = directory.appendingPathComponent("ready.zip")
    let locked = directory.appendingPathComponent("locked.zip")
    let requests = [ready, locked].map { ArchiveRequest(operation: .extract, urls: [$0]) }
    let model = ArchiveViewModel(requests: requests) { request, password, _, _ in
        if request.urls.first == locked {
            guard let password else { throw ArchiveError.passwordRequired }
            guard password == "fixture" else { throw ArchiveError.incorrectPassword }
        }
        return directory
    }
    let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.title = "解压"
    let view = ArchiveView(model: model, close: { [weak panel] in panel?.close() })
    FinderFormWindow.centeredTitle.install(view, in: panel)
    panel.makeKeyAndOrderFront(nil)
    waitForUI { settingsButton("解压", in: panel)?.isAccessibilityEnabled?() == false }
    precondition(model.pendingRow?.request.urls == [locked])
    precondition(settingsButton("在访达中显示", in: panel)?.isAccessibilityEnabled?() == true)
    precondition(settingsButton("显示密码", in: panel) != nil)
    enterTestPassword("wrong", in: panel)
    pressSettingsButton("解压", in: panel)
    let incorrect = ArchiveError.incorrectPassword.localizedDescription
    waitForUI { settingsButton(incorrect, in: panel, role: .staticText) != nil }
    precondition(settingsButton("在访达中显示", in: panel) != nil)
    checkPasswordEditClearsError(incorrect, action: "解压", in: panel)
    enterTestPassword("fixture", in: panel)
    waitForUI { settingsButton(incorrect, in: panel, role: .staticText) == nil }
    pressSettingsButton("解压", in: panel)
    waitForUI { !panel.isVisible && model.shouldCloseAutomatically }
}

@MainActor
func checkKeySheets(_ keys: PGPKeyManager, in window: NSWindow) {
    pressSettingsButton("生成密钥对…", in: window)
    waitForUI { window.attachedSheet != nil }
    let generate = window.attachedSheet!
    waitForUI { settingsButton("生成", in: generate)?.isAccessibilityEnabled?() == false }
    pressSettingsButton("取消", in: generate)
    waitForUI { window.attachedSheet == nil }

    setenv("DOG_TEST_PGP_KEYS", "1", 1)
    defer { unsetenv("DOG_TEST_PGP_KEYS") }
    keys.refresh()
    waitForUI { !keys.busy && !keys.rows.isEmpty }
    let key = keys.rows[0]
    keys.selection = [key.id]
    pressSettingsButton("详情…", in: window)
    waitForUI { window.attachedSheet != nil }
    let details = window.attachedSheet!
    waitForUI { settingsButton(key.fingerprint, in: details, role: .staticText) != nil }
    precondition(settingsButton("复制指纹", in: details)?.isAccessibilityEnabled?() == true)
    precondition(settingsButton("有效", in: details, role: .staticText) != nil)
    precondition(settingsButton("自己的密钥", in: details, role: .staticText) != nil)
    precondition(settingsButton("核实指纹…", in: details) == nil)
    pressSettingsButton("完成", in: details)
    waitForUI { window.attachedSheet == nil }

    let recipient = keys.rows[1]
    keys.selection = []
    waitForUI { settingsButton("详情…", in: window)?.isAccessibilityEnabled?() == false }
    keys.selection = [recipient.id]
    pressSettingsButton("详情…", in: window)
    waitForUI { window.attachedSheet != nil }
    let review = window.attachedSheet!
    waitForUI { settingsButton(recipient.fingerprint, in: review, role: .staticText) != nil }
    pressSettingsButton("核实指纹…", in: review)
    let confirm = "标记为已核实"
    waitForUI { settingsButton(confirm, in: review)?.isAccessibilityEnabled?() == false }
    precondition(settingsButton(recipient.fullFingerprint, in: review, role: .staticText) != nil)
    let field = firstSubview(NSTextField.self, in: review.contentView!)!
    precondition(review.makeFirstResponder(field))
    waitForUI { field.currentEditor() is NSTextView }
    let editor = field.currentEditor() as! NSTextView
    editor.insertText(key.fingerprint, replacementRange: editor.selectedRange())
    waitForUI { settingsButton("指纹不一致或不完整，请重新核对。", in: review, role: .staticText) != nil }
    precondition(settingsButton(confirm, in: review)?.isAccessibilityEnabled?() == false)
    editor.selectAll(nil)
    editor.insertText(recipient.fingerprint.lowercased(), replacementRange: editor.selectedRange())
    waitForUI { settingsButton(confirm, in: review)?.isAccessibilityEnabled?() == true }
    pressSettingsButton("取消", in: review)
    waitForUI { settingsButton("未核实", in: review, role: .staticText) != nil }
    pressSettingsButton("核实指纹…", in: review)
    pressSettingsButton("我已核对身份和完整指纹，确认一致", in: review, role: .checkBox)
    pressSettingsButton(confirm, in: review)
    waitForUI { window.attachedSheet == nil && !keys.busy && keys.rows.last?.identityTrust == .verified }
    pressSettingsButton("详情…", in: window)
    waitForUI { window.attachedSheet != nil }
    let verified = window.attachedSheet!
    waitForUI { settingsButton("已核实", in: verified, role: .staticText) != nil }
    pressSettingsButton("取消核实…", in: verified)
    pressSettingsButton("确认取消核实", in: verified)
    waitForUI { window.attachedSheet == nil && !keys.busy && keys.rows.last?.identityTrust == .unverified }
}

@MainActor
func checkPGPProtection(_ first: URL, _ second: URL) {
    func open(_ files: [URL]) -> NSWindow {
        FileTools.pgp(.protect, urls: files)
        return NSApp.windows.first { $0.isVisible && $0.title == "OpenPGP 签名与加密" }!
    }

    let required = "请输入签名私钥的口令"
    func expectSigningError(_ message: String, in window: NSWindow, file: StaticString = #file, line: UInt = #line) {
        waitForUI(file: file, line: line) {
            settingsButton(message, in: window, role: .staticText) != nil &&
                firstSubview(NSSecureTextField.self, in: window.contentView!)?.currentEditor() is NSTextView
        }
        precondition(settingsButton("修改选项", in: window) == nil)
    }

    // Without keys the password option starts on, but an empty password must not enable submission.
    let empty = open([first])
    checkToolWindow(empty)
    waitForUI {
        let password = settingsButton("使用密码加密", in: empty, role: .checkBox) as? NSObject
        return (password?.value(forKey: "accessibilityValue") as? NSNumber)?.boolValue == true
    }
    precondition(settingsButton("加密", in: empty)?.isAccessibilityEnabled?() == false)
    precondition(settingsButton("单独加密每个文件", in: empty, role: .checkBox) == nil)
    pressSettingsButton("取消", in: empty)
    waitForUI { !empty.isVisible }

    // Only the test bundle's helper reads this flag.
    setenv("DOG_TEST_PGP_KEYS", "self", 1)
    defer { unsetenv("DOG_TEST_PGP_KEYS") }
    // A personal key alone still permits encryption without a file password.
    let personal = open([first])
    waitForUI { settingsButton("加密", in: personal)?.isAccessibilityEnabled?() == true }
    let unsupportedZIP = "使用 OpenPGP ZIP 压缩时，所选的每把收件人公钥都必须声明支持 ZIP。"
    pressSettingsButton("OpenPGP ZIP 压缩", in: personal, role: .checkBox)
    pressSettingsButton("加密", in: personal)
    waitForUI { settingsButton(unsupportedZIP, in: personal, role: .staticText) != nil }
    pressSettingsButton("OpenPGP ZIP 压缩", in: personal, role: .checkBox)
    waitForUI { settingsButton(unsupportedZIP, in: personal, role: .staticText) == nil }
    pressSettingsButton("取消", in: personal)
    waitForUI { !personal.isVisible }

    let folder = first.deletingLastPathComponent().appendingPathComponent("sibling")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sameName = folder.appendingPathComponent(first.lastPathComponent)
    try! FileManager.default.copyItem(at: first, to: sameName)
    let combined = open([first, sameName])
    waitForUI { settingsButton("加密", in: combined)?.isAccessibilityEnabled?() == true }
    pressSettingsButton("单独加密每个文件", in: combined, role: .checkBox)
    pressSettingsButton("加密", in: combined)
    let conflict = PGPError.duplicateNames.localizedDescription
    waitForUI { settingsButton(conflict, in: combined, role: .staticText) != nil }
    pressSettingsButton("单独加密每个文件", in: combined, role: .checkBox)
    waitForUI { settingsButton(conflict, in: combined, role: .staticText) == nil }
    pressSettingsButton("取消", in: combined)
    waitForUI { !combined.isVisible }

    // A key removed mid-batch must not offer to resubmit an already published file.
    setenv("DOG_TEST_PGP_KEYS", "partial", 1)
    let partial = open([first, second])
    pressSettingsButton("加密", in: partial)
    waitForUI { settingsButton("完成", in: partial) != nil }
    precondition(settingsButton("在访达中显示", in: partial) != nil)
    precondition(settingsButton("修改选项", in: partial) == nil)
    precondition(settingsButton(PGPError.keyNotFound.localizedDescription, in: partial, role: .staticText) != nil)
    pressSettingsButton("完成", in: partial)
    waitForUI { !partial.isVisible }

    // Locked keys must be checked locally. The helper rejects blank requests with a generic failure.
    setenv("DOG_TEST_PGP_KEYS", "locked", 1)
    let locked = open([first, second])
    waitForUI { settingsButton("加密", in: locked)?.isAccessibilityEnabled?() == true }
    pressSettingsButton("签名身份", in: locked, role: .checkBox)
    pressSettingsButton("签名并加密", in: locked)
    expectSigningError(required, in: locked)
    enterTestPassword("wrong", in: locked)
    waitForUI { settingsButton(required, in: locked, role: .staticText) == nil }
    pressSettingsButton("签名并加密", in: locked)
    let unlockFailed = "无法解锁签名私钥，请检查口令。"
    expectSigningError(unlockFailed, in: locked)
    pressSettingsButton("签名身份", in: locked, role: .checkBox)
    waitForUI { settingsButton("加密", in: locked)?.isAccessibilityEnabled?() == true }
    pressSettingsButton("签名身份", in: locked, role: .checkBox)
    pressSettingsButton("为自己加密", in: locked, role: .checkBox)
    waitForUI { settingsButton("签名", in: locked)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton(unlockFailed, in: locked, role: .staticText) == nil)
    pressSettingsButton("签名", in: locked)
    expectSigningError(required, in: locked)
    pressSettingsButton("取消", in: locked)
    waitForUI { !locked.isVisible }

    setenv("DOG_TEST_PGP_KEYS", "1", 1)
    let panel = open([first, second])
    waitForUI { settingsButton("加密", in: panel)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton("输出格式", in: panel, role: .menuButton) != nil)
    precondition(settingsButton("单独加密每个文件", in: panel, role: .checkBox) != nil)
    pressSettingsButton("为他人加密", in: panel, role: .checkBox)
    waitForUI { settingsButton("加密", in: panel)?.isAccessibilityEnabled?() == false }
    waitForUI { settingsButton("Bob <b@example.org>", in: panel, role: .checkBox) != nil }
    precondition(settingsButton("Alice <a@example.org>", in: panel, role: .checkBox) == nil)
    pressSettingsButton("全选", in: panel, role: .link)
    waitForUI { settingsButton("加密", in: panel)?.isAccessibilityEnabled?() == true }
    pressSettingsButton("签名身份", in: panel, role: .checkBox)
    waitForUI { settingsButton("签名并加密", in: panel)?.isAccessibilityEnabled?() == true }
    pressSettingsButton("签名并加密", in: panel)
    pressSettingsButton("修改选项", in: panel)
    waitForUI { settingsButton("签名并加密", in: panel)?.isAccessibilityEnabled?() == true }
    pressSettingsButton("反选", in: panel, role: .link)
    waitForUI { settingsButton("签名并加密", in: panel)?.isAccessibilityEnabled?() == false }
    pressSettingsButton("为他人加密", in: panel, role: .checkBox)
    pressSettingsButton("为自己加密", in: panel, role: .checkBox)
    waitForUI { settingsButton("签名", in: panel)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton("输出格式", in: panel, role: .menuButton) == nil)
    precondition(settingsButton("OpenPGP ZIP 压缩", in: panel, role: .checkBox) == nil)
    // The keyring can change after the window loaded its unprotected signing key.
    setenv("DOG_TEST_PGP_KEYS", "stale", 1)
    pressSettingsButton("签名", in: panel)
    expectSigningError(required, in: panel)
    pressSettingsButton("取消", in: panel)
    waitForUI { !panel.isVisible }
}

func checkOrderPreview() {
    let row = SettingsOrderDrag.rowHeight
    let preview = SettingsOrderDrag(source: 3, count: 5, distance: -2 * row)
    precondition(preview.destination == 1 && preview.offset(for: 3) == -2 * row)
    precondition(preview.offset(for: 0) == 0 && preview.offset(for: 1) == row && preview.offset(for: 2) == row)
    let last = SettingsOrderDrag(source: 1, count: 5, distance: 100 * row)
    precondition(last.destination == 4 && last.offset(for: last.destination) == -row)
}

@MainActor
func checkReordering<Item: Equatable>(_ title: String, in window: NSWindow, from: Int, to: Int,
                                     read: () throws -> [Item]) {
    let original = try! read()
    let distance = CGFloat(from - to) * SettingsOrderDrag.rowHeight
    // Exercise the actual hit target without sending system-wide mouse events.
    let grip = settingsButton("调整“\(title)”的顺序", in: window, role: .image)!
    let frame = grip.accessibilityFrame!()
    let start = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
    let root = window.contentView!
    let point = root.superview!.convert(start, from: nil)
    let handle = root.hitTest(point)!
    precondition(root.hitTest(NSPoint(x: point.x + 60, y: point.y)) !== handle)
    func event(_ type: NSEvent.EventType, _ dy: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x, y: start.y + dy), modifierFlags: [],
                           timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                           clickCount: 1, pressure: 1)!
    }
    for cancel in [true, false] {
        handle.mouseDown(with: event(.leftMouseDown, 0))
        handle.mouseDragged(with: event(.leftMouseDragged, distance))
        precondition((try! read()) == original)
        if cancel {
            handle.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: start, modifierFlags: [],
                           timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                           charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        }
        handle.mouseUp(with: event(.leftMouseUp, distance))
        var expected = original
        if !cancel { expected.insert(expected.remove(at: from), at: to) }
        precondition((try! read()) == expected)
    }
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
    // Toggle the extension in System Settings while Dog stays in the background.
    let light = NSAppearance(named: .aqua)!
    let dark = NSAppearance(named: .darkAqua)!
    precondition(!FinderMenuHighlight.shouldObserveMenu(for: settings.finder, appearance: light) { false })
    precondition(FinderMenuHighlight.shouldObserveMenu(for: settings.finder, appearance: light) { true })
    precondition(!FinderMenuHighlight.shouldObserveMenu(for: settings.finder, appearance: dark) { true })
    // Both root and submenu rows use the same 16 pt image column.
    let row = CGRect(x: 243, y: 567, width: 231, height: 24)
    precondition(FinderMenuHighlight.iconFrame(in: row, screenHeight: 982, rightToLeft: false)
        == CGRect(x: 258, y: 395, width: 16, height: 16))
    let otherDisplay = CGRect(x: -500, y: -220, width: 152, height: 24)
    precondition(FinderMenuHighlight.iconFrame(in: otherDisplay, screenHeight: 982, rightToLeft: true)
        == CGRect(x: -379, y: 1182, width: 16, height: 16))
    precondition(FinderMenuHighlight.iconFrame(in: .zero, screenHeight: 982, rightToLeft: false) == nil)
    // Finder can display the archived pixels directly, without tinting template images.
    var icons = Set<Data>()
    for icon in FinderIcon.allCases {
        guard let image = icon.image else { fatalError("Missing Finder icon: \(icon)") }
        precondition(image.isTemplate && image.size == NSSize(width: 16, height: 16))
        precondition(icons.insert(image.tiffRepresentation!).inserted, "Duplicate Finder icon: \(icon)")
        func archivedBitmap(_ source: NSImage) -> NSBitmapImageRep {
            let data = try! NSKeyedArchiver.archivedData(withRootObject: source, requiringSecureCoding: true)
            let decoded = try! NSKeyedUnarchiver.unarchivedObject(ofClass: NSImage.self, from: data)!
            precondition(!decoded.isTemplate && decoded.size == image.size)
            return NSBitmapImageRep(data: decoded.tiffRepresentation!)!
        }
        let white = archivedBitmap(icon.highlightedImage!)
        for name in [NSAppearance.Name.aqua, .darkAqua, .vibrantLight, .vibrantDark] {
            let appearance = NSAppearance(named: name)!
            let bitmap = archivedBitmap(icon.menuImage(for: appearance)!)
            precondition(bitmap.pixelsHigh == white.pixelsHigh && bitmap.pixelsWide == white.pixelsWide)
            let dark = name == .darkAqua || name == .vibrantDark
            var hasInk = false
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.genericGray)!
                    let selected = white.colorAt(x: x, y: y)!.usingColorSpace(.genericGray)!
                    precondition((color.alphaComponent > 0) == (selected.alphaComponent > 0))
                    guard color.alphaComponent > 0.5 else { continue }
                    precondition(selected.whiteComponent > 0.98, "Nonwhite highlight for \(icon)")
                    precondition(dark ? color.whiteComponent > 0.8 : color.whiteComponent < 0.2,
                                 "Wrong contrast for \(icon) in \(name)")
                    hasInk = true
                }
            }
            precondition(hasInk && bitmap.colorAt(x: 0, y: 0)!.alphaComponent == 0)
        }
    }
    let menu = settings.statusItem!.menu!
    precondition(menu.items.first?.title == "保持唤醒" && menu.items.first?.view != nil)
    precondition(menu.item(withTitle: "关于 Dog") == nil && menu.item(withTitle: "检查更新…") == nil)
    precondition(!settings.keepAwake.isEnabled)
    checkKeepAwakeFailures()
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
    checkToolWindow(browser)
    browser.setContentSize(NSSize(width: 1100, height: 680))
    waitForUI { firstSubview(ArchiveOutline.self, in: browser.contentView!)?.model.entries.count == 4 }
    let outline = firstSubview(ArchiveOutline.self, in: browser.contentView!)!
    waitForUI {
        outline.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue) == ["name", "modified", "kind", "size"] &&
        outline.frame.width <= outline.visibleRect.width + 1
    }
    browser.setContentSize(browser.contentMinSize)
    waitForUI {
        outline.tableColumns.filter { !$0.isHidden }.count == 1 && outline.rowHeight >= 46 &&
        outline.frame.width <= outline.visibleRect.width + 1
    }
    pressSettingsButton("隐藏预览", in: browser)
    waitForUI { outline.tableColumns.filter { !$0.isHidden }.count == 4 }
    pressSettingsButton("显示预览", in: browser)
    waitForUI { outline.tableColumns.filter { !$0.isHidden }.count == 1 }
    checkArchiveVideoFocus(outline, in: browser)
    checkArchiveOverwrite(outline, in: browser)
    outline.model.search = "hello"
    waitForUI { outline.numberOfRows == 1 }
    pressSettingsButton("清空搜索", in: browser)
    waitForUI { outline.model.search.isEmpty }
    outline.model.search = "hello"
    waitForUI { outline.numberOfRows == 1 }
    outline.selectRowIndexes([0], byExtendingSelection: false)
    waitForUI {
        firstSubview(NSTextView.self, in: browser.contentView!) { $0.string == "Dog archive preview" } != nil
    }
    let reader = firstSubview(NSTextView.self, in: browser.contentView!) { $0.string == "Dog archive preview" }!
    let initialSize = reader.font!.pointSize
    pressSettingsButton("增大字号", in: browser)
    waitForUI { reader.font?.pointSize == initialSize + 1 }
    pressSettingsButton("减小字号", in: browser)
    waitForUI { reader.font?.pointSize == initialSize }
    precondition(outline.model.quickLookURL == nil)
    outline.model.search = "table.csv"
    waitForUI { outline.numberOfRows == 1 && outline.selectedRow == -1 }
    outline.selectRowIndexes([0], byExtendingSelection: false)
    waitForUI {
        firstSubview(NSTableView.self, in: browser.contentView!) { $0.numberOfColumns == 2 && $0.numberOfRows == 2 } != nil
    }
    let csv = "Name,Count\n\"Dog\nApp\",2"
    let csvSize = ByteCountFormatter.string(fromByteCount: Int64(csv.utf8.count), countStyle: .file)
    waitForUI {
        settingsButton("CSV  ·  UTF-8  ·  原文 3 行  ·  \(csvSize)", in: browser, role: .staticText) != nil &&
        settingsButton("2 条记录 · 2 列", in: browser, role: .staticText) != nil
    }
    let mode = firstSubview(NSSegmentedControl.self, in: browser.contentView!) {
        $0.segmentCount == 2 && $0.label(forSegment: 1) == "原文"
    }!
    mode.selectedSegment = 1
    precondition(mode.sendAction(mode.action, to: mode.target))
    waitForUI {
        firstSubview(NSTextView.self, in: browser.contentView!) { $0.string == csv } != nil
    }
    precondition(outline.model.quickLookURL == nil)
    pressSettingsButton("快速查看", in: browser)
    waitForUI { outline.model.quickLookURL != nil }
    let preview = outline.model.quickLookURL!
    precondition(FileManager.default.fileExists(atPath: preview.path))
    browser.close()
    decryptors[0].close()
    waitForUI { !FileManager.default.fileExists(atPath: preview.path) }
    precondition(FileManager.default.fileExists(atPath: archive.path))
    checkArchiveColumnLayout()
    checkArchivePassword(in: archive.deletingLastPathComponent())
    checkPGPProtection(encrypted, archive)
    checkPGPResults(in: temp)
    checkExtraction(in: temp)
    for shortcut in [ArchiveShortcut.encryptedZip, .encryptedSevenZip] {
        FileTools.archive(shortcut, urls: [encrypted])
        let panel = app.windows.first { $0.isVisible && $0.title == shortcut.title.dropLast() }!
        checkToolWindow(panel)
        waitForUI { settingsButton("压缩", in: panel)?.isAccessibilityEnabled?() == false }
        pressSettingsButton("显示密码", in: panel)
        pressSettingsButton("隐藏密码", in: panel)
        pressSettingsButton("取消", in: panel)
        waitForUI { !panel.isVisible }
    }

    // Exercise the custom window without starting an archive or deleting anything.
    defaults.set("7Z", forKey: "archiveCompressionFormat")
    FileTools.archive(.compress, urls: [encrypted, temp.appendingPathComponent("missing")])
    let compression = app.windows.first { $0.title == "自定义压缩" }!
    checkToolWindow(compression)
    let openingHeight = compression.frame.height
    waitForUI { settingsButton("压缩", in: compression)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton("压缩格式", in: compression, role: .menuButton) != nil)
    precondition(settingsButton("分别压缩每个项目", in: compression, role: .checkBox) != nil)
    precondition(settingsButton("固实压缩", in: compression, role: .checkBox) != nil)
    // A scroll before the window grows briefly shifts the entire form, then snaps back to the top.
    let scroll = firstSubview(NSScrollView.self, in: compression.contentView!)!
    let clip = scroll.contentView
    waitForUI {
        scroll.documentView!.frame.height <= clip.bounds.height + 1
            || compression.frame.height >= compression.screen!.visibleFrame.height - 1
    }
    precondition(compression.frame.height == openingHeight, "Compression window resized after appearing")
    clip.postsBoundsChangedNotifications = true
    let observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                         object: clip, queue: nil) { _ in
        MainActor.assumeIsolated {
            if let screen = compression.screen, compression.frame.height < screen.visibleFrame.height - 1 {
                precondition(clip.bounds.minY == 0, "Compression form scrolled before the window finished expanding")
            }
        }
    }
    precondition(settingsButton("密码保护", in: compression, role: .checkBox)?.accessibilityPerformPress?() == true)
    waitForUI { settingsButton("加密文件名", in: compression, role: .checkBox) != nil }
    precondition(settingsButton("压缩", in: compression)?.isAccessibilityEnabled?() == false)
    precondition(settingsButton("密码保护", in: compression, role: .checkBox)?.accessibilityPerformPress?() == true)
    waitForUI { settingsButton("压缩", in: compression)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton("压缩并校验成功后删除源文件", in: compression, role: .checkBox)?.accessibilityPerformPress?() == true)
    waitForUI { settingsButton("压缩后校验", in: compression, role: .checkBox)?.isAccessibilityEnabled?() == false }
    // The missing file fails preflight and adds an error above the options.
    let heightBeforeError = scroll.documentView!.frame.height
    pressSettingsButton("压缩", in: compression)
    waitForUI { scroll.documentView!.frame.height > heightBeforeError }
    NotificationCenter.default.removeObserver(observer)
    pressSettingsButton("取消", in: compression)
    waitForUI { !compression.isVisible }
    defaults.removeObject(forKey: "archiveCompressionFormat")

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
    precondition(SettingsPage.tools == [.capsLock, .finder, .archive, .pgp])
    precondition(CapsLockTab.allCases.map(\.rawValue) == ["快捷键", "窗口", "亮度"])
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
    @MainActor func keepAwakeSwitchValue() -> Bool? {
        let control = settingsButton("保持唤醒", in: window, role: .checkBox) as? NSObject
        return (control?.value(forKey: "accessibilityValue") as? NSNumber)?.boolValue
    }
    // NSSwitch can return false from accessibilityPerformPress even when its action ran.
    _ = settingsButton("保持唤醒", in: window, role: .checkBox)?.accessibilityPerformPress?()
    waitForUI { settings.keepAwake.isEnabled && keepAwakeSwitchValue() == true }
    precondition(!SettingsController(loginItem: login).keepAwake.isEnabled)
    settings.showMenuBarIcon = true
    renderSettings()
    precondition(settings.keepAwake.isEnabled)
    checkKeepAwakeMenu(settings)
    waitForUI { keepAwakeSwitchValue() == false }
    if settingsButton("设置…", in: window) == nil {
        pressSettingsButton("Dog 菜单", in: window)
    }
    waitForUI { settingsButton("设置…", in: window) != nil }
    precondition(settingsButton("检查更新…", in: window) == nil)
    pressSettingsButton("设置…", in: window)
    checkCapsLock(settings, in: window)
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
    renderSettings()
    checkReordering("Markdown", in: window, from: 1, to: 4) { try location.load().templates }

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
    checkReordering(ArchiveShortcut.sevenZip.title, in: window, from: 2, to: 0) { try location.load().archiveMenu.order }
    precondition((try! location.load().archiveMenu.disabled) == ArchiveMenu().disabled)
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
    checkKeySheets(keys, in: window)
    settings.pgpTab = .associations
    waitForUI { settings.pgpAssociations.associated != nil }
    settings.pgpTab = .encryption
    renderSettings()

    settings.page = .finder
    renderSettings()
    settings.showFinder(.menu)
    renderSettings()
    precondition(settings.page == .finder && settings.finderTab == .menu)
    checkOrderPreview()
    checkReordering("复制路径", in: window, from: 3, to: 1) { try location.load().order }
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
    settings.page = .about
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
    checkKeepAwakeMenu(settings, keypad: true)
    waitForUI { keepAwakeSwitchValue() == true }
    settings.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    precondition(!settings.keepAwake.isEnabled)
    print("Settings tests passed")
}
