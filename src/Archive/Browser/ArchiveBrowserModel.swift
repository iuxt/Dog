import AppKit
import Combine

@MainActor
final class ArchiveBrowserModel: ObservableObject {
    let url: URL
    var entries: [ArchiveEntry] { index.entries }
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var archivePasswordError: ArchiveError?
    @Published private(set) var previewPasswordError: ArchiveError?
    var needsPassword: Bool { archivePasswordError != nil || previewPasswordError != nil }
    @Published var showsPreview = true {
        didSet {
            guard showsPreview != oldValue else { return }
            if showsPreview { showPreview() }
            else if !quickLookRequested && quickLookURL == nil { resetPreview() }
        }
    }
    @Published var quickLookURL: URL?
    @Published private(set) var previewing = false
    @Published private(set) var previewURL: URL?
    @Published private(set) var previewName: String?
    @Published private(set) var previewText: String?
    @Published private(set) var previewImage: CGImage?
    @Published private(set) var previewError: String?
    @Published private(set) var outline = ArchiveBrowserOutline()
    @Published private(set) var expandedFolders = Set<String>()
    private var openedInitialTree = false
    @Published private(set) var fileCount = 0
    @Published private(set) var folderCount = 0
    @Published private(set) var archiveSize: Int64 = 0
    @Published var filter: ArchiveEntryFilter = .all { didSet { updateVisibleEntries() } }
    @Published var search = "" { didSet { updateVisibleEntries() } }
    @Published var sortOrder = [ArchiveEntrySortComparator()] {
        didSet { if sortOrder != oldValue { updateVisibleEntries() } }
    }
    private(set) var selectedFolderPaths = Set<String>()
    @Published var selectedIDs: [String] = [] {
        didSet {
            selectedFolderPaths = Set(selectedIDs.compactMap { id in
                guard let entry = index[id], entry.isDirectory else { return nil }
                return entry.normalizedPath
            })
            guard selectedIDs != oldValue else { return }
            if passwordRetry != nil { clearActionResult() }
            // Invalidate the old preview synchronously, before handling a double click.
            resetPreview(keepingContent: showsPreview && selection != nil)
            if showsPreview { showPreview() }
        }
    }
    var selection: String? {
        get { selectedIDs.count == 1 ? selectedIDs.first : nil }
        set { selectedIDs = newValue.map { [$0] } ?? [] }
    }
    @Published private(set) var encoding: ArchiveNameEncoding = .automatic
    private var dragTasks: [UUID: Task<Void, Never>] = [:]

    @Published private var index = ArchiveBrowserIndex()
    private var searchTask: Task<Void, Never>?
    private var password: String?
    private var task: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var previewDirectory: URL?
    private var quickLookRequested = false
    private var closed = false
    @Published private(set) var extracting = false
    @Published private(set) var dragExtracting = false
    @Published private(set) var extractionError: String?
    @Published private(set) var verifying = false
    @Published private(set) var verificationPassed = false
    @Published private(set) var verificationError: String?
    private var verificationTask: Task<Void, Never>?
    private enum PasswordRetry {
        case verify
        case extract(selection: [ArchiveEntry]?, destination: URL?,
                     reveal: @MainActor ([URL]) -> Void, closeWindow: () -> Void)
    }
    @Published private var passwordRetry: PasswordRetry?
    var unlockTitle: String {
        switch passwordRetry {
        case .verify: "解锁并校验"
        case .extract: "解锁并解压"
        case nil: "解锁"
        }
    }
    private var extractionTask: Task<Void, Never>?
    private var dragExtractionTask: Task<Void, Never>?
    @Published private(set) var checkingEditability = false
    private var inspectionTask: Task<Void, Never>?
    private var editor: ArchiveEditor?
    private var editTask: Task<Void, Never>?
    @Published private(set) var editing = false
    @Published var actionNotice: String?
    var busy: Bool { loading || editing || extracting || dragExtracting || verifying }
    var canEdit: Bool { !closed && !busy && editor != nil && error == nil && !needsPassword }
    var selectedEntries: [ArchiveEntry] { selectedIDs.compactMap { index[$0] } }

    init(url: URL) {
        self.url = url
    }

    private static func passwordFailure(_ error: Error) -> ArchiveError? {
        guard let issue = error as? ArchiveError,
              [.passwordRequired, .incorrectPassword, .invalidPassword].contains(issue) else { return nil }
        return issue
    }

    func passwordFieldError(for input: String?) -> ArchiveError? {
        if let input { return input.isEmpty || ArchiveService.isValidPassword(input) ? nil : .invalidPassword }
        let issue = archivePasswordError ?? previewPasswordError
        return issue == .passwordRequired ? nil : issue
    }

    private var previewEntryID: String?
    var hasCurrentPreview: Bool {
        previewURL != nil && previewEntryID == selection && !previewing && !loading && error == nil
    }

    var canQuickLook: Bool {
        guard !closed, !busy, error == nil, let entry = selectedEntry else { return false }
        return entry.canPreview && entry.size <= ArchiveBrowserService.previewLimit
    }

    func openQuickLook() {
        guard canQuickLook else { return }
        if hasCurrentPreview {
            quickLookURL = previewURL
        } else {
            quickLookRequested = true
            if previewPasswordError == nil { showPreview() }
        }
    }

    var isFiltering: Bool {
        filter != .all || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func resetFilters() {
        search = ""
        filter = .all
    }

    var selectedEntry: ArchiveEntry? { selection.flatMap { index[$0] } }

    func changeEncoding(_ value: ArchiveNameEncoding) {
        guard !closed, !busy, value != encoding else { return }
        encoding = value
        selection = nil
        reload()
    }

    func reload() {
        passwordRetry = nil
        load(password: password)
    }

    private func updateVisibleEntries() {
        searchTask?.cancel()
        guard !closed else { return }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let sortOrder = self.sortOrder
        if query.isEmpty && filter == .all && ArchiveEntrySortComparator.isDefault(sortOrder) {
            applyOutline(ArchiveBrowserOutline(roots: index.children[""] ?? [], children: index.children))
            return
        }
        let snapshot = index
        let filter = self.filter
        searchTask = FileToolTasks.shared.start { [weak self] in
            do {
                if !query.isEmpty { try await Task.sleep(for: .milliseconds(80)) }
                let outline = try await snapshot.outline(folder: "", query: query, filter: filter, sortOrder: sortOrder)
                try Task.checkCancellation()
                self?.applyOutline(outline)
            } catch { /* A new query or closing the window cancels stale results. */ }
        }
    }

    // Keep the directory's original ID for selection. The expansion keys are
    // normalized paths, shared by synthetic folders and names ending in "/".
    private func applyOutline(_ next: ArchiveBrowserOutline, revealSelection: Bool = false) {
        let restoringTree = outline.children.isEmpty && !next.children.isEmpty
        outline = next
        if isFiltering {
            if !selectedIDs.isEmpty {
                let visible = Set(next.roots.map(\.id))
                selectedIDs.removeAll { !visible.contains($0) }
            }
            return
        }
        if !openedInitialTree, let root = next.roots.first {
            openedInitialTree = true
            if next.roots.count == 1, root.isDirectory { expandedFolders.insert(root.normalizedPath) }
        }
        if (restoringTree || revealSelection), !selectedIDs.isEmpty {
            var expanded = expandedFolders
            for entry in selectedEntries {
                var path = entry.normalizedPath
                while let slash = path.lastIndex(of: "/") {
                    path.removeSubrange(slash...)
                    expanded.insert(path)
                }
            }
            expandedFolders = expanded
        }
    }

    func setExpanded(_ expanded: Bool, folder: String) {
        if expanded {
            expandedFolders.insert(folder)
        } else {
            expandedFolders.remove(folder)
            let prefix = folder + "/"
            selectedIDs.removeAll { index[$0]?.normalizedPath.hasPrefix(prefix) == true }
        }
    }

    func setAllExpanded(_ expanded: Bool) {
        expandedFolders = expanded ? Set(outline.children.keys.filter { !$0.isEmpty }) : []
        if !expanded { selectedIDs.removeAll { index[$0]?.parent != "" } }
    }

    func select(_ ids: [String]) {
        guard ids != selectedIDs else { return }
        selectedIDs = ids
    }

    func load(password: String? = nil, selecting path: String? = nil) {
        guard !closed, !editing, !verifying, !extracting, !dragExtracting else { return }
        task?.cancel()
        inspectionTask?.cancel()
        checkingEditability = false
        editor = nil
        actionNotice = nil
        let retryQuickLook = previewPasswordError != nil && quickLookRequested && password != nil ? selection : nil
        let retry = password == nil ? nil : passwordRetry
        resetPreview()
        self.password = password
        clearActionResult()
        error = nil; archivePasswordError = nil; loading = true
        task = FileToolTasks.shared.start { [weak self] in
            guard let self else { return }
            do {
                let stamp = try? ArchiveEditor.Stamp(url)
                let listed = try await ArchiveReader.list(url, password: password, encoding: encoding)
                try Task.checkCancellation()
                let built = try await ArchiveBrowserIndex.build(listed)
                try Task.checkCancellation()
                // Keep the old table mounted until the new sorted/filtered rows
                // and selection are ready together after an edit.
                let refreshed = try await refreshedOutline(built)
                try Task.checkCancellation()
                searchTask?.cancel()
                index = built
                fileCount = built.entries.lazy.filter { !$0.isDirectory }.count
                folderCount = built.entries.count - fileCount
                archiveSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                // Resolve the rename before filtering so a hidden row cannot stay selected.
                if let path {
                    selection = built[path]?.id ?? built[path + "/"]?.id
                }
                applyOutline(refreshed, revealSelection: path != nil)
                if let stamp, encoding == .automatic, ["zip", "7z"].contains(ArchiveFormat.suffix(for: url)) {
                    inspectForEditing(listed, stamp: stamp)
                }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                archivePasswordError = Self.passwordFailure(error)
            }
            loading = false
            selectedIDs = error == nil ? selectedIDs.filter { self.index[$0] != nil } : []
            if let retryQuickLook, retryQuickLook == selection { openQuickLook() }
            else if selectedEntry != nil { showPreview() }
            guard error == nil else {
                if archivePasswordError != nil { passwordRetry = retry }
                return
            }
            switch retry {
            case .verify: verify()
            case let .extract(selection, destination, reveal, closeWindow):
                extract(selection: selection, destination: destination, reveal: reveal, closeWindow: closeWindow)
            case nil: break
            }
        }
    }

    // Browsing and extraction use the original reader. Only edits and the
    // extra ZIP metadata depend on the second, independent directory check.
    private func inspectForEditing(_ listed: [ArchiveEntry], stamp: ArchiveEditor.Stamp) {
        checkingEditability = true
        inspectionTask = FileToolTasks.shared.start { [weak self, url, index] in
            let inspection = await ArchiveEditor.inspect(url, listed: listed, stamp: stamp, encoding: .automatic)
            guard let self, !Task.isCancelled else { return }
            let updated = url.pathExtension.lowercased() == "zip"
                ? try? await index.applyingMetadata(inspection.entries) : index
            guard !Task.isCancelled else { return }
            defer { checkingEditability = false }
            guard let updated, (try? ArchiveEditor.Stamp(url)) == stamp else { return }
            self.index = updated
            editor = inspection.editor
        }
    }

    private func refreshedOutline(_ built: ArchiveBrowserIndex) async throws -> ArchiveBrowserOutline {
        while true {
            try Task.checkCancellation()
            let text = search, filter = self.filter, order = sortOrder
            let result = try await built.outline(folder: "", query: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                                 filter: filter, sortOrder: order)
            if text == search && filter == self.filter && order == sortOrder { return result }
        }
    }

    func showPreview() {
        guard showsPreview || quickLookRequested, !closed, !loading, !editing, error == nil,
              !previewing, !hasCurrentPreview else { return }
        previewError = nil
        guard let entry = selectedEntry, !entry.isDirectory else {
            clearPreview()
            return
        }
        guard entry.canPreview else {
            clearPreview()
            previewError = ArchiveReadError.entryUnavailable.localizedDescription
            return
        }
        // Keep the current content mounted until its replacement is ready.
        previewing = true
        previewTask = FileToolTasks.shared.start { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                // Starting the helper costs more than a short sequential scan.
                let prepared = try await ArchivePreparedPreview.prepare(url, entry: entry, password: password,
                    encoding: encoding, verifiedZIP: fileCount >= 8_192 ? editor : nil)
                guard !Task.isCancelled else {
                    await ArchivePreparedPreview.removeDirectory(prepared.directory)
                    return
                }
                let previous = previewDirectory
                ArchiveExternalCopies.shared.keep(prepared.directory)
                previewDirectory = prepared.directory
                previewEntryID = entry.id
                previewURL = prepared.file
                previewName = entry.name
                previewText = prepared.text
                previewImage = prepared.image
                if quickLookRequested { quickLookURL = prepared.file }
                if let previous { ArchiveExternalCopies.shared.remove(previous) }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                clearPreview()
                previewError = error.localizedDescription
                previewPasswordError = Self.passwordFailure(error)
            }
            if previewPasswordError == nil { quickLookRequested = false }
            previewing = false
        }
    }

    private func resetPreview(keepingContent: Bool = false) {
        previewTask?.cancel()
        previewTask = nil
        quickLookRequested = false
        if quickLookURL != nil { quickLookURL = nil }
        if previewing { previewing = false }
        if previewError != nil { previewError = nil }
        if previewPasswordError != nil { previewPasswordError = nil }
        if !keepingContent { clearPreview() }
    }

    private func clearPreview() {
        guard let directory = previewDirectory else { return }
        previewDirectory = nil
        previewEntryID = nil
        previewURL = nil; previewName = nil; previewText = nil; previewImage = nil
        ArchiveExternalCopies.shared.remove(directory)
    }


    func addDroppedFiles(_ urls: [URL], to folder: String) {
        guard canEdit, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return }
        edit(.add(urls, to: folder))
    }

    func extractSelected(into folder: URL) {
        let selected = selectedEntries
        guard !selected.isEmpty, selected.count == selectedIDs.count else { return }
        extract(selection: selected, destination: folder, closeWindow: {})
    }

    func extract(selection: [ArchiveEntry]? = nil, destination: URL? = nil,
                 reveal: @escaping @MainActor ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
                 closeWindow: @escaping () -> Void) {
        guard !closed, !busy else { return }
        extracting = true
        actionNotice = nil
        clearActionResult()
        extractionTask = FileToolTasks.shared.start { [self] in
            defer { extracting = false }
            do {
                if let selection, let destination {
                    let outputs = try await ArchiveDragExtraction.extract(url, selection: selection, into: destination,
                                                                          password: password, encoding: encoding)
                    try Task.checkCancellation()
                    reveal(outputs)
                    return
                }
                let outputs: [URL]
                if encoding == .automatic {
                    outputs = [try await ArchiveService.perform(.init(operation: .extract, urls: [url]), password: password)]
                } else {
                    outputs = try await ArchiveDragExtraction.extract(url, selection: nil, into: url.deletingLastPathComponent(),
                                                                 password: password, encoding: encoding)
                }
                try Task.checkCancellation()
                reveal(outputs)
                close()
                closeWindow()
            } catch is CancellationError {
                // Closing the browser cancels extraction and its temporary output.
            } catch {
                guard !closed else { return }
                extractionError = error.localizedDescription
                archivePasswordError = Self.passwordFailure(error)
                if archivePasswordError != nil {
                    passwordRetry = .extract(selection: selection, destination: destination,
                                             reveal: reveal, closeWindow: closeWindow)
                }
            }
        }
    }

    func verify() {
        guard !closed, !busy else { return }
        verifying = true
        actionNotice = nil
        clearActionResult()
        let password = self.password
        verificationTask = FileToolTasks.shared.start { [weak self] in
            guard let self else { return }
            defer { verifying = false }
            do {
                try await ArchiveBrowserService.verify(url, password: password)
                try Task.checkCancellation()
                if let error { verificationError = error }
                else { verificationPassed = true }
            } catch is CancellationError {
                // Closing the browser cancels the archive test process.
            } catch {
                guard !closed, !Task.isCancelled else { return }
                verificationError = error.localizedDescription
                archivePasswordError = Self.passwordFailure(error)
                if archivePasswordError != nil {
                    passwordRetry = .verify
                }
            }
        }
    }

    func clearActionResult() {
        passwordRetry = nil
        if error == nil { archivePasswordError = nil }
        extractionError = nil
        verificationPassed = false
        verificationError = nil
    }

    func canDrag(_ entry: ArchiveEntry) -> Bool {
        !closed && !busy && entry.canExtract
    }

    func extractDraggedEntry(_ entry: ArchiveEntry, to destination: URL) async throws {
        guard !closed, !loading, !editing, !extracting, !verifying, entry.canExtract else {
            throw ArchiveReadError.extractionUnavailable
        }
        // Finder asks for multiple promised files concurrently. Run them in order
        // to bound memory and the number of simultaneous archive readers.
        let previous = dragExtractionTask
        if dragTasks.isEmpty { clearActionResult() }
        dragExtracting = true
        let archive = url
        let password = self.password
        let encoding = self.encoding
        let id = UUID()
        var result: Result<Void, Error> = .failure(CancellationError())
        let extraction = FileToolTasks.shared.start { [weak self] in
            await previous?.value
            guard self?.closed == false, !Task.isCancelled else { return }
            do {
                try await ArchiveDragExtraction.extract(archive, entry: entry, to: destination,
                                                        password: password, encoding: encoding)
                result = .success(())
            } catch {
                result = .failure(error)
            }
        }
        dragExtractionTask = extraction
        dragTasks[id] = extraction
        defer {
            dragTasks[id] = nil
            if dragTasks.isEmpty { dragExtracting = false; dragExtractionTask = nil }
        }
        do {
            await withTaskCancellationHandler { await extraction.value } onCancel: { extraction.cancel() }
            try result.get()
        } catch {
            if !closed, !(error is CancellationError) {
                extractionError = error.localizedDescription
                archivePasswordError = Self.passwordFailure(error)
            }
            throw error
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        editTask?.cancel()
        inspectionTask?.cancel()
        checkingEditability = false
        task?.cancel(); searchTask?.cancel(); extractionTask?.cancel(); verificationTask?.cancel()
        for drag in dragTasks.values { drag.cancel() }
        password = nil
        passwordRetry = nil
        resetPreview()
    }
}

extension ArchiveBrowserModel {
    func hasRenameConflict(_ entry: ArchiveEntry, name: String) -> Bool {
        // The filtered outline may hide an existing sibling. Check the full directory on submit.
        let target = name.lowercased()
        if entry.parent.isEmpty, editor?.isHiddenMetadataDirectory(name) == true { return true }
        return index.children[entry.parent]?.contains {
            $0.id != entry.id && $0.name.lowercased() == target
        } == true
    }

    func edit(_ change: ArchiveEditor.Change, backup: Bool = false) {
        guard canEdit, let editor else { return }
        editing = true
        clearActionResult()
        actionNotice = nil
        editTask = FileToolTasks.shared.start { [self] in
            do {
                try await editor.apply(change, backup: backup)
                guard !closed else { return }
                editing = false
                if case .rename(let item, let name) = change {
                    load(password: password, selecting: item.parent.isEmpty ? name : item.parent + "/" + name)
                } else {
                    reload()
                }
            } catch {
                editing = false
                guard !closed, !Task.isCancelled else { return }
                extractionError = error.localizedDescription
                if selectedEntry != nil && !hasCurrentPreview { showPreview() }
            }
        }
    }

    func copyFiles(to pasteboard: NSPasteboard = .general) {
        let version = pasteboard.changeCount
        exportSelection { [weak self] urls, directory in
            guard pasteboard.changeCount == version else { throw ArchiveExternalCopies.Failure.clipboard }
            pasteboard.clearContents()
            guard pasteboard.writeObjects(urls as [NSURL]) else { throw ArchiveExternalCopies.Failure.clipboard }
            ArchiveExternalCopies.shared.keep(directory, pasteboard: pasteboard)
            self?.actionNotice = "已复制，可粘贴到访达。"
        }
    }

    func openWith(_ application: URL) {
        guard selectedEntry?.isDirectory == false else { return }
        exportSelection { [weak self] urls, directory in
            ArchiveExternalCopies.shared.keep(directory)
            NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: .init()) { [weak self] _, error in
                Task { @MainActor in
                    if let error { self?.extractionError = error.localizedDescription }
                    else { self?.actionNotice = "已打开临时副本。要保留更改，请另存文件。" }
                }
            }
        }
    }

    private func exportSelection(_ finish: @escaping ([URL], URL) throws -> Void) {
        let selection = selectedEntries
        guard !closed, !busy, !selection.isEmpty, selection.allSatisfy(\.canExtract) else { return }
        clearActionResult()
        actionNotice = nil
        extracting = true
        extractionTask = FileToolTasks.shared.start { [self] in
            defer { extracting = false }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dog-export-\(UUID())", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                let outputs = try await ArchiveDragExtraction.extract(url, selection: selection, into: directory,
                                                                      password: password, encoding: encoding)
                try Task.checkCancellation()
                try finish(outputs, directory)
            } catch {
                await ArchivePreparedPreview.removeDirectory(directory)
                guard !closed, !Task.isCancelled else { return }
                extractionError = error.localizedDescription
                archivePasswordError = Self.passwordFailure(error)
            }
        }
    }
}
