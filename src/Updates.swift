#if canImport(Sparkle)
import AppKit
import Sparkle
import SwiftUI

private let repository = "https://github.com/iuxt/Dog"

struct ReleaseNotes: Decodable {
    let body: String?

    static func fetch(tag: String) async -> String? {
        let api = "https://api.github.com/repos/iuxt/Dog/releases/tags/"
        guard let url = URL(string: api + tag) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Dog/\(dogVersion)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Self.self, from: data),
              let body = release.body?.trimmingCharacters(in: .whitespacesAndNewlines),
              !body.isEmpty else { return nil }
        return body
    }

    static func withHistory(_ body: String, tag: String) -> String {
        if body.contains("/compare/") || body.contains("/commits/") { return body }
        return body + "\n\n[完整提交记录](\(repository)/commits/\(tag))"
    }

    // Preserve line breaks and old plain-text releases. Only allow HTTPS links.
    static func render(_ markdown: String) -> AttributedString {
        let text = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "(?m)^```[a-zA-Z0-9_-]*$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^## ", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^- ", with: "• ", options: .regularExpression)
        var result = (try? AttributedString(markdown: text, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        for run in result.runs where run.link != nil && run.link?.scheme != "https" {
            result[run.range].link = nil
        }
        return result
    }
}

// Give GitHub a bounded chance to supply edited notes before Sparkle draws its alert.
// Downloads, installation, authorization and all other prompts stay with Sparkle.
@MainActor
private final class DogUserDriver: SPUStandardUserDriver {
    var notes: Task<Void, Never>?
    private var presentation: Task<Void, Never>?

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        presentation = Task { [weak self] in
            await self?.notes?.value
            guard !Task.isCancelled else { return }
            self?.present(item, state, reply)
        }
    }

    private func present(_ item: SUAppcastItem, _ state: SPUUserUpdateState,
                         _ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        super.showUpdateFound(with: item, state: state, reply: reply)
    }

    override func dismissUpdateInstallation() {
        presentation?.cancel()
        super.dismissUpdateInstallation()
    }
}

@MainActor
final class DogUpdates: NSObject, ObservableObject, SPUUpdaterDelegate,
                        @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = DogUpdates()
    private lazy var driver = DogUserDriver(hostBundle: .main, delegate: self)
    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                                          userDriver: driver, delegate: self)
    private var window: NSWindow?
    private let notesItem = NSMenuItem()
    @Published private(set) var available: String?
    @Published private(set) var notes = ""
    @Published private(set) var interval = 86400
    private var fetched: String?

    func install(in menu: NSMenu) {
        do {
            try updater.start()
        } catch {
            writeStderr("无法启动 Sparkle：\(error)")
            return
        }
        interval = updater.automaticallyChecksForUpdates ? Int(updater.updateCheckInterval) : 0
        notesItem.target = self
        notesItem.action = #selector(about)
        notesItem.isHidden = true
        menu.addItem(notesItem)
        menu.addItem(withTitle: "检查更新…", action: #selector(check), keyEquivalent: "").target = self
        let settings = NSMenu(title: "设置")
        settings.addItem(withTitle: "关于 Dog…", action: #selector(about), keyEquivalent: ",").target = self
        menu.addItem(withTitle: settings.title, action: nil, keyEquivalent: "").submenu = settings
        menu.addItem(.separator())
    }

    func setInterval(_ seconds: Int) {
        if seconds > 0 { updater.updateCheckInterval = TimeInterval(seconds) }
        updater.automaticallyChecksForUpdates = seconds > 0
        interval = seconds
    }

    @objc func check() {
        guard updater.canCheckForUpdates else { return }
        updater.checkForUpdates()
    }

    @objc private func about() {
        if window == nil {
            let panel = NSWindow(contentViewController: NSHostingController(rootView: AboutView(updates: self)))
            panel.title = "关于 Dog"
            panel.styleMask = [.titled, .closable]
            panel.isReleasedWhenClosed = false
            panel.center()
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        let tag = item.fileURL?.deletingLastPathComponent().lastPathComponent == version
            ? version : "v" + version
        available = version
        notesItem.title = "Dog \(version) 更新日志…"
        notesItem.isHidden = false
        fetched = nil
        let fallback = item.itemDescription ?? "[查看发布说明](\(repository)/releases/tag/\(tag))"
        notes = ReleaseNotes.withHistory(fallback, tag: tag)
        driver.notes?.cancel()
        driver.notes = Task { [weak self] in
            let body = await ReleaseNotes.fetch(tag: tag)
            if let body, !Task.isCancelled {
                let description = ReleaseNotes.withHistory(body, tag: tag)
                self?.fetched = description
                self?.notes = description
            }
        }
    }

    func standardUserDriverWillShowReleaseNotesText(_ text: NSAttributedString,
        forUpdate item: SUAppcastItem, withBundleDisplayVersion display: String,
        bundleVersion: String) -> NSAttributedString? {
        guard available == item.displayVersionString, let fetched else { return nil }
        let result = NSMutableAttributedString(ReleaseNotes.render(fetched))
        result.addAttributes([.font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                              .foregroundColor: NSColor.textColor],
                             range: NSRange(location: 0, length: result.length))
        return result
    }
}

private struct AboutView: View {
    @ObservedObject var updates: DogUpdates

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading) {
                    Text("Dog").font(.title2.bold())
                    Text("版本 \(dogVersion)").foregroundColor(.secondary)
                }
                Spacer()
                Button("检查更新…", action: updates.check)
            }
            Divider()
            Picker("检查更新频率", selection: Binding(get: { updates.interval }, set: updates.setInterval)) {
                Text("每小时").tag(3600)
                Text("每天").tag(86400)
                Text("每周").tag(604800)
                Text("仅手动").tag(0)
            }
            if updates.interval > 0 {
                Text("自动下载更新，退出 Dog 时安装。").font(.callout).foregroundColor(.secondary)
            }
            if let version = updates.available {
                Divider()
                Text("Dog \(version) 更新日志").font(.headline)
                ScrollView {
                    Text(ReleaseNotes.render(updates.notes))
                        .textSelection(.enabled).lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(height: 240)
            }
        }.padding(20).frame(width: 460)
    }
}
#endif
