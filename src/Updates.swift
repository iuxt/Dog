#if canImport(Sparkle)
import AppKit
import Combine
import Sparkle

let repository = "https://github.com/iuxt/Dog"

struct ReleaseNotes: Decodable {
    let body: String?

    // Limit the whole transfer as well as the time waiting for the next packet.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    static func fetch(tag: String) async -> String? {
        let api = "https://api.github.com/repos/iuxt/Dog/releases/tags/"
        guard let url = URL(string: api + tag) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Dog/\(dogVersion)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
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

    struct Summary {
        let content: AttributedString
        let history: URL?

        init(_ body: String, tag: String) {
            // The DMG installation guide belongs on the release page. Render
            // the generated history link separately for keyboard navigation.
            let text = body.replacingOccurrences(of: "\r\n", with: "\n")
            var lines = text.components(separatedBy: "\n## 安装说明")[0].components(separatedBy: "\n")
            if lines.first == "## 更新日志" { lines.removeFirst() }
            let prefix = "[完整提交记录]("
            if let index = lines.firstIndex(where: { $0.hasPrefix(prefix + repository + "/") && $0.hasSuffix(")") }) {
                let line = lines.remove(at: index)
                history = URL(string: String(line.dropFirst(prefix.count).dropLast()))
            } else {
                history = URL(string: "\(repository)/commits/\(tag)")
            }
            content = render(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
        }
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

struct UpdateRelease {
    enum Stage { case available, downloading, preparing, readyToInstall }
    let version: String
    let tag: String
    var stage: Stage = .available
    var summary: ReleaseNotes.Summary
    var githubBody: String?

    init(version: String, tag: String, description: String?) {
        self.version = version
        self.tag = tag
        let fallback = "[查看发布说明](\(repository)/releases/tag/\(tag))"
        summary = ReleaseNotes.Summary(description ?? fallback, tag: tag)
    }
}

enum UpdateState {
    case idle, checking, noUpdate
    case update(UpdateRelease)
    case failed(String)

    var release: UpdateRelease? {
        if case .update(let release) = self { return release }
        return nil
    }

    var title: String {
        switch self {
        case .idle: return "Dog 软件更新"
        case .checking: return "正在检查更新…"
        case .noUpdate: return "暂无可用更新"
        case .failed: return "更新失败"
        case .update(let release):
            switch release.stage {
            case .available: return "发现新版本 \(release.version)"
            case .downloading: return "正在下载 \(release.version)…"
            case .preparing: return "正在准备 \(release.version)…"
            case .readyToInstall: return "退出 Dog 时将安装 \(release.version)"
            }
        }
    }

    func finished(error: Error?) -> Self {
        guard let error = error as NSError? else {
            if case .checking = self { return .idle }
            return self
        }
        if error.domain == SUSparkleErrorDomain {
            switch SUError(rawValue: Int32(clamping: error.code)) {
            case .noUpdateError: return .noUpdate
            case .installationCanceledError: return .idle
            default: break
            }
        }
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return .idle }
        return .failed(error.localizedDescription)
    }
}

@MainActor
final class DogUpdates: NSObject, ObservableObject, NSMenuItemValidation, SPUUpdaterDelegate,
                        @preconcurrency SPUStandardUserDriverDelegate {
    private lazy var driver = SPUStandardUserDriver(hostBundle: .main, delegate: self)
    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                                          userDriver: driver, delegate: self)
    private var observations = Set<AnyCancellable>()
    private var notesTask: Task<Void, Never>?
    let notesItem = NSMenuItem()
    @Published private(set) var started = false
    @Published private(set) var state: UpdateState = .idle {
        didSet {
            if let release = state.release {
                notesItem.title = "Dog \(release.version) 更新日志…"
                notesItem.isHidden = false
            } else {
                notesTask?.cancel()
                notesTask = nil
                notesItem.isHidden = true
            }
        }
    }

    // Sparkle stores these preferences in the app's UserDefaults and reschedules
    // checks when its setters run. Keep a single source of truth, including changes
    // made from Sparkle's own dialogs.
    var automatic: Bool {
        get { updater.automaticallyChecksForUpdates }
        set { updater.automaticallyChecksForUpdates = newValue }
    }
    var downloads: Bool {
        get { updater.automaticallyDownloadsUpdates }
        set { updater.automaticallyDownloadsUpdates = newValue }
    }
    var frequency: UpdateFrequency {
        get { UpdateFrequency(rawValue: Int(updater.updateCheckInterval)) ?? .daily }
        set { updater.updateCheckInterval = TimeInterval(newValue.rawValue) }
    }
    var canCheck: Bool { started && updater.canCheckForUpdates }

    func install(in menu: NSMenu) {
        notesItem.isHidden = true
        menu.addItem(notesItem)
        menu.addItem(withTitle: "检查更新…", action: #selector(check), keyEquivalent: "").target = self
        do {
            try updater.start()
            started = true
        } catch {
            writeStderr("无法启动 Sparkle：\(error)")
            return
        }
        observe(\.automaticallyChecksForUpdates)
        observe(\.automaticallyDownloadsUpdates)
        observe(\.updateCheckInterval)
        observe(\.canCheckForUpdates)
    }

    // A session includes the result dialog. Reset only when a new check begins.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        state = .checking
    }

    private func observe<Value>(_ key: KeyPath<SPUUpdater, Value>) {
        updater.publisher(for: key, options: [.new])
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
    }

    @objc func check() {
        guard canCheck else { return }
        updater.checkForUpdates()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { canCheck }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        state = .noUpdate
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        state = state.finished(error: error)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        let tag = item.fileURL?.deletingLastPathComponent().lastPathComponent == version
            ? version : "v" + version
        showRelease(UpdateRelease(version: version, tag: tag, description: item.itemDescription))
    }

    // Let the standard driver present the signed appcast immediately. An edited
    // GitHub release can enrich Settings without holding up installation prompts.
    func showRelease(_ release: UpdateRelease,
                     fetch: @escaping (String) async -> String? = ReleaseNotes.fetch) {
        notesTask?.cancel()
        state = .update(release)
        notesTask = Task { [weak self] in
            guard let body = await fetch(release.tag), !Task.isCancelled,
                  var current = self?.state.release, current.tag == release.tag else { return }
            current.githubBody = ReleaseNotes.withHistory(body, tag: current.tag)
            current.summary = ReleaseNotes.Summary(body, tag: current.tag)
            self?.state = .update(current)
        }
    }

    private func setStage(_ stage: UpdateRelease.Stage, for item: SUAppcastItem) {
        guard var release = state.release, release.version == item.displayVersionString else { return }
        release.stage = stage
        state = .update(release)
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        setStage(.downloading, for: item)
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        setStage(.preparing, for: item)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        setStage(.readyToInstall, for: item)
        return false // Keep scheduling and installation under Sparkle's control.
    }

    func userDidCancelDownload(_ updater: SPUUpdater) {
        state = .idle
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { self.state = .idle }
    }

    func standardUserDriverWillShowReleaseNotesText(_ text: NSAttributedString,
        forUpdate item: SUAppcastItem, withBundleDisplayVersion display: String,
        bundleVersion: String) -> NSAttributedString? {
        guard let release = state.release, release.version == item.displayVersionString,
              let fetched = release.githubBody else { return nil }
        let result = NSMutableAttributedString(ReleaseNotes.render(fetched))
        result.addAttributes([.font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                              .foregroundColor: NSColor.textColor],
                             range: NSRange(location: 0, length: result.length))
        return result
    }
}

enum UpdateFrequency: Int, CaseIterable {
    case hourly = 3600, daily = 86400, weekly = 604800

    var title: String {
        switch self {
        case .hourly: return "每小时"
        case .daily: return "每天"
        case .weekly: return "每周"
        }
    }
}
#endif
