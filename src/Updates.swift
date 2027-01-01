#if canImport(Sparkle)
import AppKit
import Combine
import Sparkle

// Sparkle opens the notes pane before asking whether to download its contents.
// Give scheduled alerts local text so they don't wait indefinitely for a download.
private final class ScheduledUpdateNotice: SPUDownloadData, @unchecked Sendable {
    override var url: URL { Bundle.main.bundleURL }
    override var data: Data {
        Data("如需查看更新日志，请关闭此窗口，再从「关于 Dog」或菜单栏点「检查更新…」。".utf8)
    }
    override var mimeType: String? { "text/plain" }
}

enum UpdateState {
    enum Stage { case available, downloading, preparing, readyToInstall }

    case idle, checking, noUpdate
    case update(version: String, stage: Stage)
    case failed(String)

    var title: String? {
        switch self {
        case .idle: return nil
        case .checking: return "正在检查更新…"
        case .noUpdate: return "暂无可用更新"
        case .failed(let message): return "更新失败：" + message
        case .update(let version, let stage):
            switch stage {
            case .available: return "发现新版本 \(version)"
            case .downloading: return "正在下载 \(version)…"
            case .preparing: return "正在准备 \(version)…"
            case .readyToInstall: return "退出 Dog 时将安装 \(version)"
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
    private var currentCheck: SPUUpdateCheck?
    @Published private(set) var started = false
    @Published private(set) var state: UpdateState = .idle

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
        currentCheck = updateCheck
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
        currentCheck = nil
        state = state.finished(error: error)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        state = .update(version: item.displayVersionString, stage: .available)
    }

    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
        guard case .update(let version, _) = state, version == item.displayVersionString,
              item.releaseNotesURL != nil else { return false }
        if currentCheck == .updates { return true }
        if currentCheck == .updatesInBackground {
            driver.showUpdateReleaseNotes(with: ScheduledUpdateNotice())
        }
        return false
    }

    func standardUserDriverShouldShowVersionHistory(for item: SUAppcastItem) -> Bool { false }

    private func setStage(_ stage: UpdateState.Stage, for item: SUAppcastItem) {
        guard case .update(let version, _) = state, version == item.displayVersionString else { return }
        state = .update(version: version, stage: stage)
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
