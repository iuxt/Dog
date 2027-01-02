import Foundation

// Both the command line and settings must use the same profile, template and socket.
enum KarabinerSync {
    static func process(option: String? = nil) throws -> Process {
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
            throw ServiceError("未找到 Karabiner 配置。请先安装并启动 Karabiner-Elements，再重新载入。")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", script.path] + [option].compactMap { $0 } +
            [rules.path, assets, config, CommandSocket.defaultPath]
        return process
    }
}

#if canImport(Sparkle)
import SwiftUI

struct CapsLockRules: Codable, Equatable {
    var enabled: Bool
    var groups: [String: Bool]
    // The original key identifies the action even when the actual binding changes.
    var keys: [String: String]
    var alone: String
    var log: Bool
    var excluded: [String]

    mutating func reset() {
        enabled = true
        groups = groups.mapValues { _ in true }
        keys = Dictionary(uniqueKeysWithValues: keys.keys.map { ($0, $0) })
        alone = "none"
        log = true
        excluded = []
    }

    mutating func assign(_ code: String, to action: String) {
        guard let previous = keys[action], previous != code else { return }
        if let other = keys.first(where: { $0.value == code })?.key { keys[other] = previous }
        keys[action] = code
    }
}

struct CapsLockProfile: Codable {
    enum Status: String, Codable { case missing, outdated, current }

    let profile: String
    let revision: String
    let status: Status
    let supportedKeys: [String]
    var settings: CapsLockRules

    // This runs off the main actor. Never launch a separate sync for every keystroke.
    static func sync(applying request: Self?) throws -> Self {
        let process = try KarabinerSync.process(option: request == nil ? "--inspect" : "--apply")
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let input = Pipe()
        let data = try request.map { try JSONEncoder().encode($0) }
        if data != nil {
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                throw ServiceError.system("创建规则同步管道")
            }
            process.standardInput = input
        }
        do { try process.run() }
        catch { throw ServiceError("无法启动系统 Python 3。请安装 Xcode 命令行工具后重试。") }
        if let data {
            let writer = input.fileHandleForWriting
            defer { try? writer.close() }
            // An early exit (e.g. missing developer tools) still has diagnostics to read.
            try? writer.write(contentsOf: data)
        }
        let result = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text.contains("xcode-select:") {
                throw ServiceError("无法运行规则同步脚本。请确认已安装 Xcode 命令行工具。")
            }
            throw ServiceError(text)
        }
        guard let profile = try? JSONDecoder().decode(Self.self, from: result) else {
            throw ServiceError("无法读取规则同步结果。请重新载入。")
        }
        return profile
    }
}

@MainActor
final class CapsLockController: ObservableObject {
    @Published private(set) var profile: CapsLockProfile?
    @Published var draft = CapsLockRules(enabled: true, groups: [:], keys: [:], alone: "none", log: true, excluded: []) {
        didSet { refreshIfReady() }
    }
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var trusted = false
    private var refreshPending = false

    var changed: Bool { profile.map { $0.settings != draft } ?? false }

    func refresh(discard: Bool = false) {
        trusted = AXIsProcessTrusted()
        if discard { execute(nil); return }
        refreshPending = true
        refreshIfReady()
    }

    // Activation can mean a different Karabiner profile. Keep edits attached to
    // their original profile until the user undoes the last change or applies.
    private func refreshIfReady() {
        guard refreshPending, !busy, !changed else { return }
        execute(nil)
    }

    func apply() {
        guard var request = profile else { return }
        request.settings = draft
        execute(request)
    }

    func discardChanges() {
        guard !busy, let profile else { return }
        refreshPending = true
        draft = profile.settings
    }

    private func execute(_ request: CapsLockProfile?) {
        guard !busy else { return }
        let original = draft
        refreshPending = false
        busy = true
        error = nil
        Task {
            defer {
                busy = false
                refreshIfReady()
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try CapsLockProfile.sync(applying: request)
                }.value
                // A pending app picker can finish during an activation refresh.
                // Never associate its edits with a newly selected profile.
                if draft == original {
                    draft = result.settings
                } else if request == nil {
                    refreshPending = true
                    return
                }
                profile = result
            } catch {
                // A failed apply leaves the user's draft intact for retry.
                if request == nil && !changed { profile = nil }
                if changed { refreshPending = true }
                self.error = (error as? ServiceError)?.description ?? error.localizedDescription
            }
        }
    }
}
#endif
