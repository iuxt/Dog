import Combine
import Foundation

/// Keep key operations and the current selection alive when switching settings pages.
@MainActor
final class PGPKeyManager: ObservableObject {
    enum Filter: String, CaseIterable {
        case all = "全部密钥", secret = "含私钥", publicOnly = "仅公钥"
    }

    let home: URL
    @Published private(set) var keys: [PGPKey] = []
    @Published private(set) var rows: [PGPKey] = []
    @Published var search = "" { didSet { filterRows() } }
    @Published var filter = Filter.all { didSet { filterRows() } }
    @Published var selection = Set<PGPKey.ID>()
    @Published private(set) var feedback: String?
    @Published private(set) var problem: String?
    @Published private(set) var loadError: String?
    @Published private(set) var task: Task<Void, Never>?
    var busy: Bool { task != nil }

    init(home: URL) { self.home = home }

    private func filterRows() {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = query.filter { !$0.isWhitespace }
        rows = keys.filter { key in
            guard filter == .all || key.hasSecret == (filter == .secret) else { return false }
            return query.isEmpty || key.fingerprint.localizedCaseInsensitiveContains(hex)
                || key.keyID.localizedCaseInsensitiveContains(hex)
                || key.subkeyIDs.contains { $0.localizedCaseInsensitiveContains(hex) }
                || key.identities.contains { $0.value.localizedStandardContains(query) }
        }
        selection.formIntersection(rows.map(\.id))
    }

    func refreshOnAppear() {
        run(reload: false) { await self.reloadKeys() }
    }

    func refresh(selecting fingerprint: String? = nil) {
        run(reload: false) {
            await self.reloadKeys()
            guard self.loadError == nil || !self.keys.isEmpty else { return }
            self.problem = nil
            self.feedback = nil
            if let fingerprint, let key = self.keys.first(where: { $0.id == fingerprint }) {
                self.search = ""
                self.filter = .all
                self.selection = [fingerprint]
                self.feedback = "已生成密钥对。"
                if key.identityTrust != .own && self.loadError == nil {
                    self.problem = "未能保存密钥归属，请检查密钥环目录的写入权限。"
                }
            }
        }
    }

    func importFiles(_ files: [URL]) {
        guard !files.isEmpty else { return }
        run {
            var failures: [String] = []
            for file in files {
                try Task.checkCancellation()
                do { try await PGPService.importKeys(from: file, home: self.home) }
                catch is CancellationError { throw CancellationError() }
                catch { failures.append("\(file.lastPathComponent)\n\(error.localizedDescription)") }
            }
            let accepted = files.count - failures.count
            self.feedback = accepted > 0 ? "已导入 \(accepted) 个密钥文件。" : nil
            self.problem = failures.isEmpty ? nil : failures.joined(separator: "\n\n")
        }
    }

    func export(_ keys: [PGPKey], to destination: URL) {
        run(reload: false) {
            try await PGPService.exportPublicKeys(keys.map(\.id), to: destination, home: self.home)
            self.problem = nil
            self.feedback = "已导出 \(keys.count) 把公钥。"
        }
    }

    func delete(_ keys: [PGPKey]) {
        run {
            try await PGPService.deleteKeys(keys.map(\.id), home: self.home)
            self.problem = nil
            self.feedback = "已删除 \(keys.count) 把密钥。"
        }
    }

    func setVerification(_ verified: Bool, for key: PGPKey) {
        run {
            try await PGPService.setVerification(verified, for: key, home: self.home)
            self.problem = nil
            self.feedback = verified ? "已核实「\(key.name)」的指纹。" : "已取消「\(key.name)」的指纹核实。"
        }
    }

    private func run(reload: Bool = true, operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        task = FileToolTasks.shared.start { [self] in
            defer { task = nil }
            do { try await operation() }
            catch is CancellationError { return }
            catch {
                feedback = nil
                problem = error.localizedDescription
            }
            if reload && !Task.isCancelled { await reloadKeys() }
        }
    }

    // Automatic reloads, including tab switches, preserve per-file import failures.
    private func reloadKeys() async {
        do {
            let listing = try await PGPService.keyListing(home: home)
            keys = listing.keys
            loadError = listing.identityStorageUnavailable ? PGPError.identityStorage.localizedDescription : nil
        } catch {
            keys = []
            loadError = error.localizedDescription
        }
        filterRows()
    }
}
