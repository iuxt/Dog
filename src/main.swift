import AppKit
import Darwin
import ServiceManagement

let dogVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

private let help = """
用法：dog <命令>
  --version                   显示客户端版本
  sync-rules                  将应用内的规则同步到当前 Karabiner 配置
  serve                       在终端前台运行命令接收服务
  status                      查询常驻进程、登录自启、辅助功能权限和命令计数
  window <操作>               next | prev | 1..9 | fullscreen | resize | tile | tile-select
  brightness <操作> [显示器]   list | get | up | down
"""

private func loginStatus() -> String {
    guard #available(macOS 13.0, *) else { return "unsupported" }
    switch SMAppService.mainApp.status {
    case .enabled: return "enabled"
    case .notRegistered: return "disabled"
    case .requiresApproval: return "requiresApproval"
    case .notFound: return "notFound"
    @unknown default: return "unknown"
    }
}

// Register once. Removing the app in System Settings must survive later updates.
private func configureLoginItem() {
    guard #available(macOS 13.0, *) else { return }
    let defaults = UserDefaults.standard
    let key = "didConfigureLoginItem"
    guard !defaults.bool(forKey: key) else { return }
    let item = SMAppService.mainApp
    do {
        // macOS can return .notFound before the first login item record exists.
        var status = item.status
        if status == .notRegistered || status == .notFound {
            try item.register()
            status = item.status
        }
        if status == .enabled || status == .requiresApproval {
            defaults.set(true, forKey: key)
        }
    } catch {
        writeStderr("无法注册登录项：\(error as NSError)")
    }
}

private func openServiceLog() throws {
    let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Dog", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let fd = open(folder.appendingPathComponent("service.log").path,
                  O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw ServiceError.system("打开 service.log") }
    defer { close(fd) }
    guard dup2(fd, STDERR_FILENO) >= 0, dup2(fd, STDOUT_FILENO) >= 0 else {
        throw ServiceError.system("重定向 service.log")
    }
}

// Drain the socket independently of AppKit. In particular, never replay a backlog
// of resize/move commands after a modal picker or a macOS fullscreen animation.
private final class ShortcutService {
    private let brightness = BrightnessService()
    private let windows = DispatchQueue(label: "iuxt.dog.windows", qos: .userInitiated)
    private let windowGate = DispatchSemaphore(value: 1)
    private var windowCount = 0
    private var brightnessCount = 0

    func receive(_ shortcut: Shortcut) -> String? {
        switch shortcut {
        case .status:
            return """
            {"pid":\(getpid()),"login":"\(loginStatus())","accessibility":\(AXIsProcessTrusted()),"window":\(windowCount),"brightness":\(brightnessCount)}
            """
        case .brightness(let action):
            brightnessCount &+= 1
            DispatchQueue.main.async { self.brightness.submit(action) }
        case .window(let action):
            windowCount &+= 1
            guard windowGate.wait(timeout: .now()) == .success else { return nil }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.25
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let work = DispatchWorkItem { [windowGate] in
                defer { windowGate.signal() }
                guard ProcessInfo.processInfo.systemUptime < deadline, let command = Command(action) else { return }
                guard AXIsProcessTrusted() else {
                    writeStderr("窗口操作需要为 Dog 开启窗口控制权限")
                    return
                }
                if case .tile = command {
                    guard let display = shortcutTilingDisplay() else { return }
                    _ = performWindowCommand(command, expectedWindow: nil, expectedDisplay: display)
                } else {
                    guard let pid, let window = focusedWindow(), let id = WindowIdentity.capture(window),
                          id.pid == pid, ProcessInfo.processInfo.systemUptime < deadline else { return }
                    _ = performWindowCommand(command, expectedWindow: id, expectedDisplay: nil)
                }
            }
            if action == "tile-select" {
                // The modal panel spins a nested run loop. Start it outside of a main
                // queue task so AppKit can keep servicing brightness previews.
                let loop = CFRunLoopGetMain()
                CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { work.perform() }
                CFRunLoopWakeUp(loop)
            } else {
                windows.async(execute: work)
            }
        }
        return nil
    }
}

private func makeStatusItem() -> NSStatusItem? {
    guard let url = Bundle.main.url(forResource: "DogMenuTemplate", withExtension: "svg"),
          let image = NSImage(contentsOf: url) else {
        writeStderr("无法加载菜单栏图标 DogMenuTemplate.svg")
        return nil
    }
    image.isTemplate = true
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = image
    item.button?.toolTip = "Dog"
    item.button?.setAccessibilityLabel("Dog")

    let menu = NSMenu(title: "Dog")
    #if canImport(Sparkle)
    MainActor.assumeIsolated { DogUpdates.shared.install(in: menu) }
    #endif
    menu.addItem(withTitle: "退出 Dog", action: #selector(NSApplication.terminate(_:)),
                 keyEquivalent: "q").target = NSApp
    item.menu = menu
    return item
}

private func serve(asApp: Bool) throws {
    if asApp { try openServiceLog() }
    let socket = try CommandSocket(path: CommandSocket.defaultPath, server: true)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let statusItem = asApp ? makeStatusItem() : nil
    if asApp { configureLoginItem() }
    _ = NSScreen.screens
    _ = NSWorkspace.shared.frontmostApplication
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
    warmUpPicker()
    let service = ShortcutService()
    let queue = DispatchQueue(label: "iuxt.dog.socket", qos: .userInteractive)
    let source = socket.listen(queue: queue, handle: service.receive)
    if !AXIsProcessTrusted() {
        writeStderr("请在系统设置的隐私与安全中允许 Dog 控制窗口（\(Bundle.main.bundlePath)）")
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
    withExtendedLifetime((source, statusItem)) { app.run() }
}

private func syncRules() throws -> Int32 {
    guard let script = Bundle.main.url(forResource: "sync_rules", withExtension: "py"),
          let rules = Bundle.main.url(forResource: "Karabiner-Elements", withExtension: "json") else {
        throw ServiceError("请使用 Dog.app 内的程序同步规则")
    }
    let env = ProcessInfo.processInfo.environment
    let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/karabiner")
    let config = env["DOG_KARABINER_CONFIG"] ?? folder.appendingPathComponent("karabiner.json").path
    let assets = env["DOG_KARABINER_ASSETS_DIR"] ??
        folder.appendingPathComponent("assets/complex_modifications").path
    guard FileManager.default.fileExists(atPath: config) else {
        throw ServiceError("请先启动一次 Karabiner-Elements，找不到配置：\(config)")
    }
    try FileManager.default.createDirectory(atPath: assets, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", script.path, rules.path, assets, config, CommandSocket.defaultPath]
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

private func main() throws -> Int32 {
    let args = CommandLine.arguments.dropFirst()
    let tail = Array(args.dropFirst())
    switch args.first {
    case "--version" where tail.isEmpty: print(dogVersion)
    case "sync-rules" where tail.isEmpty: return try syncRules()
    case "window": return runWindowCLI(tail)
    case "brightness": return try runBrightnessCLI(tail)
    case "serve" where tail.isEmpty: try serve(asApp: false)
    case "status" where tail.isEmpty: print(try CommandSocket.status(path: CommandSocket.defaultPath))
    case nil:
        // Finder and login items run the bundle executable. The CLI symlink keeps its own argv[0].
        if (CommandLine.arguments[0] as NSString).lastPathComponent == "dog" {
            print(help)
        } else {
            try serve(asApp: true)
        }
    case "help", "--help", "-h": print(help)
    default: writeStderr(help); return 2
    }
    return 0
}

do { exit(try main()) }
catch { writeStderr("dog: \(error)"); exit(1) }
