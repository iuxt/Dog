import Foundation
import Combine

func testArchiveBrowser(in root: URL) async throws {
    try testPreviewText()
    try testOfficePreview()
    try testInlinePreview()
    try await testMediaPreview()
    try await testStreamingPreview(in: root)
    try await testPreviewSelection(in: root)
    let fm = FileManager.default
    let work = root.appendingPathComponent("browser", isDirectory: true)
    let folder = work.appendingPathComponent("目录", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("notes [1]*.txt")
    let text = Data("测试文件\n".utf8)
    try text.write(to: file)
    try Data("other".utf8).write(to: folder.appendingPathComponent("notes 1.txt"))
    for operation in [ArchiveOperation.zip, .sevenZip, .tarGzip, .encryptedZip, .encryptedSevenZip] {
        let password = operation.isEncryptedCompression ? "temporary" : nil
        let url = try await ArchiveService.perform(.init(operation: operation, urls: [folder]), password: password)
        let original = try Data(contentsOf: url)
        let listed = try await ArchiveReader.list(url, password: password)
        let index = try await ArchiveBrowserIndex.build(listed)
        let matches = try await index.search("[1]", filter: .files)
        precondition(matches.count == 1 && matches[0].size == text.count)
        let entry = matches[0]
        precondition(entry.encrypted == operation.isEncryptedCompression)
        let preview = try await ArchivePreparedPreview.prepare(url, entry: entry, password: password)
        guard case let .text(value, nil) = preview.content else { fatalError("missing text preview") }
        precondition(value.text == String(decoding: text, as: UTF8.self) && preview.data == text)
        precondition(value.encoding == "UTF-8" && value.lines.count == 1)
        if operation == .zip {
            try await testQuickLook(url, entry: entry, data: text)
            let large = ArchiveEntry(path: entry.path, size: Int64(ArchiveBrowserService.previewLimit) + 1, isDirectory: false)
            do {
                _ = try await ArchiveBrowserService.preview(url, entry: large, password: nil)
                fatalError("oversized full read accepted")
            } catch ArchiveReadError.previewTooLarge {}
            do {
                _ = try await ArchivePreparedPreview.prepare(url, entry: large, password: nil)
                fatalError("stale size accepted")
            } catch ArchiveReadError.entryUnavailable {}
        }
        let parent = index.entries.first { $0.name == folder.lastPathComponent }!
        let extracted = try await ArchiveDragExtraction.extract(url, selection: [entry, parent], into: work, password: password)
        precondition(extracted.count == 1 && extracted[0] != folder)
        try checkData(extracted[0].appendingPathComponent(file.lastPathComponent), text)
        let promised = work.appendingPathComponent("promised-" + operation.rawValue + ".txt")
        try await ArchiveDragExtraction.extract(url, entry: entry, to: promised, password: password)
        try checkData(promised, text)
        try await ArchiveBrowserService.verify(url, password: password)
        try checkData(url, original)
        let inspection = await ArchiveEditor.inspect(url, listed: listed, stamp: try ArchiveEditor.Stamp(url), encoding: .automatic)
        if operation == .zip || operation == .sevenZip {
            guard let editor = inspection.editor else { fatalError("missing editor for \(operation)") }
            if operation == .zip {
                let item = inspection.entries.first { $0.id == entry.id }!
                precondition(item.crc != nil)
                let direct = try await ArchiveBrowserService.preview(url, entry: item, verifiedZIP: editor)
                precondition(direct == text)
            }
            try await editor.apply(.delete([entry]), backup: true)
            let backup = work.appendingPathComponent(url.deletingPathExtension().lastPathComponent + " (备份)." + url.pathExtension)
            try checkData(backup, original)
            do {
                try await editor.apply(.rename(parent, "stale"), backup: false)
                fatalError("stale edit overwrote an archive")
            } catch ArchiveEditor.Failure.changed {}
            try await testArchiveEdit(url, source: file)
            if operation == .zip { try await testFilteredRename(url) }
        } else {
            precondition(inspection.editor == nil)
        }
        if operation.isEncryptedCompression {
            do {
                try await ArchiveBrowserService.verify(url, password: "wrong")
                fatalError("verified with the wrong password")
            } catch ArchiveError.incorrectPassword {}
            if operation == .encryptedZip { try await testBrowserUnlock(url, entry: entry, text: text) }
        }
    }
    let entries = [ArchiveEntry(path: "dup", size: 1, isDirectory: false),
                   ArchiveEntry(path: "./dup", size: 2, isDirectory: false),
                   ArchiveEntry(path: "../outside", size: 1, isDirectory: false),
                   ArchiveEntry(path: "link", size: 1, isDirectory: false, isLink: true)]
    for entry in entries {
        do {
            _ = try ArchiveEntry.selection([entry], in: entries)
            fatalError("accepted unsafe selection")
        } catch ArchiveReadError.extractionUnavailable {}
    }
    try await testOverwriteFlow(in: work)
    try await testBrowserIndex()
    try await testLegacyZIP(in: work)
    let leftovers = try fm.contentsOfDirectory(atPath: work.path)
    precondition(!leftovers.contains { $0.hasPrefix(".dog-") })
    try checkData(file, text)
}

@MainActor
func waitForBrowser(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !ready() {
        precondition(ContinuousClock.now < deadline, "archive browser timed out")
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
private func testQuickLook(_ url: URL, entry: ArchiveEntry, data: Data) async throws {
    let fm = FileManager.default
    // A missing temp parent makes any attempt to create a preview file fail.
    let root = url.deletingLastPathComponent().appendingPathComponent("copies", isDirectory: true)
    let model = ArchiveBrowserModel(url: url, temporaryDirectory: root)
    defer { model.close() }
    model.load()
    try await waitForBrowser { !model.busy }
    model.selection = entry.id
    try await waitForBrowser { !model.previewing }
    precondition(model.preview?.data == data && model.quickLookURL == nil && !fm.fileExists(atPath: root.path))
    let id = model.preview?.id
    model.openQuickLook()
    try await waitForBrowser { !model.previewing }
    precondition(model.extractionError != nil && model.quickLookURL == nil && model.preview?.id == id)
    model.clearActionResult()

    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    model.openQuickLook()
    model.openQuickLook()
    try await waitForBrowser { !model.previewing }
    let file = model.quickLookURL!
    let directory = file.deletingLastPathComponent()
    let current = try fm.contentsOfDirectory(atPath: root.path)
    precondition(current == [directory.lastPathComponent])
    let permissions = try fm.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
    precondition(permissions == 0o700 && file.lastPathComponent == "预览.txt")
    try checkData(file, data)
    model.dismissQuickLook()
    try await waitForBrowser { !fm.fileExists(atPath: directory.path) }
    precondition(model.preview?.id == id && model.quickLookURL == nil)

    model.showsPreview = false
    precondition(model.preview == nil)
    model.openQuickLook()
    try await waitForBrowser { !model.previewing }
    let hidden = model.quickLookURL!.deletingLastPathComponent()
    precondition(model.preview == nil)
    model.selection = nil
    try await waitForBrowser { !fm.fileExists(atPath: hidden.path) }
    precondition(model.preview == nil && model.quickLookURL == nil)
    model.showsPreview = true
    model.selection = entry.id
    model.openQuickLook()
    model.selection = model.entries.first { $0.name == "notes 1.txt" }!.id
    try await waitForBrowser { !model.previewing }
    precondition(model.quickLookURL == nil && model.preview?.data == Data("other".utf8))
    let final = try fm.contentsOfDirectory(atPath: root.path)
    precondition(final.isEmpty)
}

@MainActor
private func testFilteredRename(_ url: URL) async throws {
    let model = ArchiveBrowserModel(url: url)
    defer { model.close() }
    model.search = "notes 1"
    // Observe publication synchronously, even if the tiny ZIP is checked
    // before the next polling tick.
    var visibleOutline: UUID?
    let observer = model.$loading.dropFirst().sink { loading in
        if !loading && model.checkingEditability {
            precondition(!model.canEdit)
            visibleOutline = model.outline.id
        }
    }
    defer { observer.cancel() }
    model.load()
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    precondition(model.canEdit && model.outline.roots.count == 1 && visibleOutline == model.outline.id)
    let original = model.outline.roots[0]
    model.selection = original.id
    precondition(model.selectedEntry?.packedSize != nil)
    // A sibling hidden by search still occupies its name, regardless of case.
    let before = try Data(contentsOf: url)
    model.dialog = .rename(original)
    model.edit(.rename(original, "NOTES [1]*.TXT"))
    try await waitForBrowser { !model.busy }
    guard let request = model.pendingOverwrite else { fatalError("missing rename confirmation") }
    precondition(request.conflicts.map { $0.original.name } == ["notes [1]*.txt"])
    precondition(request.conflicts[0].incoming.name == original.name)
    model.dialog = nil
    model.confirmOverwrite(request, backup: false)
    precondition(!model.busy && model.selectedEntry?.name == original.name)
    try checkData(url, before)
    // Case-only changes of the source do not overwrite a sibling.
    model.edit(.rename(original, original.name.uppercased()))
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    precondition(model.pendingOverwrite == nil && model.selectedEntry?.name == original.name.uppercased())
    let renamed = model.selectedEntry!
    model.edit(.rename(renamed, "notes 10.txt"))
    try await waitForBrowser { !model.busy && !model.checkingEditability && !model.previewing }
    precondition(model.selectedEntry?.name == "notes 10.txt" && model.preview != nil)
    model.edit(.rename(model.selectedEntry!, "other.txt"))
    try await waitForBrowser { !model.busy && !model.checkingEditability && !model.previewing }
    precondition(model.extractionError == nil && model.entries.contains { $0.name == "other.txt" })
    precondition(model.outline.roots.isEmpty && model.selectedIDs.isEmpty && model.preview == nil)
    model.resetFilters()
    precondition(model.selectedEntries.isEmpty)
}

@MainActor
private func testOverwriteFlow(in work: URL) async throws {
    let fm = FileManager.default
    let folder = work.appendingPathComponent("项目", isDirectory: true)
    let attachments = folder.appendingPathComponent("附件", isDirectory: true)
    let quote = folder.appendingPathComponent("报价.txt")
    let draft = folder.appendingPathComponent("草稿.txt")
    try fm.createDirectory(at: attachments, withIntermediateDirectories: true)
    let old = Data("旧内容".utf8), updated = Data("修订后的内容".utf8)
    try old.write(to: quote)
    try old.write(to: attachments.appendingPathComponent("旧.txt"))
    let archive = try await ArchiveService.perform(.init(operation: .zip, urls: [folder]))
    let bytes = try Data(contentsOf: archive)
    let backup = work.appendingPathComponent("项目 (备份).zip")
    try updated.write(to: quote)
    try old.write(to: draft)
    try fm.removeItem(at: attachments.appendingPathComponent("旧.txt"))
    try updated.write(to: attachments.appendingPathComponent("新.txt"))

    let model = ArchiveBrowserModel(url: archive)
    defer { model.close() }
    model.showsPreview = false
    model.load()
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    model.addDroppedFiles([quote], to: "项目")
    try await waitForBrowser { !model.busy }
    guard let single = model.pendingOverwrite, let file = single.conflicts.first else { fatalError("missing drop confirmation") }
    precondition(file.original.size == old.count && file.incoming.size == updated.count && file.incoming.modifiedDate != nil)
    precondition(model.extractionError == nil && !fm.fileExists(atPath: backup.path))
    try checkData(archive, bytes)
    model.dialog = nil

    let batch = [attachments, quote, draft]
    model.addDroppedFiles(batch, to: "项目")
    try await waitForBrowser { !model.busy }
    guard let request = model.pendingOverwrite else { fatalError("missing batch confirmation") }
    precondition(request.addedCount == 1 && request.conflicts.count == 2)
    let directory = request.conflicts.first { $0.original.isDirectory }!
    precondition(directory.originalFiles == 1 && directory.incomingFiles == 1 && directory.removedFiles == 1)
    precondition(directory.original.size == old.count && directory.incoming.size == updated.count)
    // A cancelled, stale confirmation cannot authorize a subsequent batch.
    model.confirmOverwrite(single, backup: true)
    precondition(model.pendingOverwrite?.id == request.id && !model.busy)
    model.dialog = nil
    try checkData(archive, bytes)
    precondition(!fm.fileExists(atPath: backup.path))

    model.addDroppedFiles(batch, to: "项目")
    try await waitForBrowser { !model.busy }
    model.confirmOverwrite(model.pendingOverwrite!, backup: true)
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    precondition(model.pendingOverwrite == nil && model.extractionError == nil)
    try checkData(backup, bytes)
    precondition(Set(model.entries.filter { !$0.isDirectory }.map(\.name)) == ["报价.txt", "草稿.txt", "新.txt"])
    let source = model.entries.first { $0.name == "草稿.txt" }!
    model.selection = source.id
    model.dialog = .rename(source)
    model.edit(.rename(source, "报价.txt"))
    try await waitForBrowser { !model.busy }
    model.confirmOverwrite(model.pendingOverwrite!, backup: false)
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    precondition(model.selectedEntry?.name == "报价.txt" && model.selectedEntry?.size == Int64(old.count))
    precondition(!model.entries.contains { $0.name == "草稿.txt" } && model.extractionError == nil)
}

@MainActor
private func testBrowserUnlock(_ url: URL, entry: ArchiveEntry, text: Data) async throws {
    let model = ArchiveBrowserModel(url: url)
    defer { model.close() }
    model.showsPreview = false
    model.load()
    try await waitForBrowser { !model.busy }
    try await waitForBrowser { !model.checkingEditability }
    precondition(model.error == nil && !model.needsPassword && !model.canEdit)
    model.selection = entry.id
    model.openQuickLook()
    try await waitForBrowser { !model.previewing }
    precondition(model.needsPassword && model.quickLookURL == nil)
    model.load(password: "temporary")
    try await waitForBrowser { !model.busy && !model.previewing }
    precondition(model.preview == nil)
    let file = model.quickLookURL!
    try checkData(file, text)
    model.load()
    try await waitForBrowser { !model.busy && !FileManager.default.fileExists(atPath: file.path) }
    let destination = url.deletingLastPathComponent().appendingPathComponent("chosen", isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    var revealed: [URL] = []
    var closes = 0
    func extractSelection() {
        model.extract(selection: model.selectedEntries, destination: destination,
                      reveal: { revealed += $0 }, closeWindow: { closes += 1 })
    }
    model.selection = entry.id
    extractSelection()
    try await waitForBrowser { !model.busy }
    precondition(model.needsPassword && model.extractionError != nil)
    precondition(model.passwordFieldError(for: "") == nil)
    precondition(model.passwordFieldError(for: "one\ntwo") == .invalidPassword)
    precondition(model.passwordFieldError(for: String(repeating: "字", count: 342)) == .invalidPassword)
    precondition(model.passwordFieldError(for: String(repeating: "x", count: 1024)) == nil)
    model.selection = nil
    precondition(!model.needsPassword && model.extractionError == nil)
    model.selection = entry.id
    extractSelection()
    try await waitForBrowser { !model.busy }
    model.load(password: "wrong")
    try await waitForBrowser { !model.busy }
    precondition(model.needsPassword && model.extractionError != nil && revealed.isEmpty)
    precondition(model.passwordFieldError(for: nil) == .incorrectPassword)
    precondition(model.passwordFieldError(for: "") == nil)
    precondition(model.passwordFieldError(for: "temporary") == nil)
    model.load(password: "temporary")
    try await waitForBrowser { !model.busy }
    precondition(!model.needsPassword && model.extractionError == nil && closes == 0)
    precondition(revealed == [destination.appendingPathComponent(entry.name)])
    try checkData(revealed[0], text)

    model.load()
    try await waitForBrowser { !model.busy }
    model.extract(reveal: { revealed += $0 }, closeWindow: { closes += 1 })
    try await waitForBrowser { !model.busy }
    precondition(model.needsPassword)
    model.clearActionResult()
    model.load(password: "temporary")
    try await waitForBrowser { !model.busy }
    precondition(revealed.count == 1 && closes == 0)

    model.load()
    try await waitForBrowser { !model.busy }
    model.verify()
    try await waitForBrowser { !model.busy }
    precondition(model.needsPassword)
    model.load(password: "temporary")
    try await waitForBrowser { !model.busy }
    precondition(model.verificationPassed && !model.needsPassword)
    model.load()
    try await waitForBrowser { !model.busy }
    model.extract(reveal: { revealed += $0 }, closeWindow: { closes += 1 })
    try await waitForBrowser { !model.busy }
    precondition(model.needsPassword)
    model.load(password: "temporary")
    try await waitForBrowser { !model.busy }
    precondition(revealed.count == 2 && closes == 1 && !model.needsPassword)
    try checkData(revealed[1].appendingPathComponent(entry.normalizedPath), text)
}

private func testLegacyZIP(in work: URL) async throws {
    // Unflagged ZIP with GBK bytes D6 D0 CE C4 for 中文 in both headers.
    let bytes = Data(base64Encoded: "UEsDBBQAAAAAAOyiml0Mfn/YBAAAAAQAAAAIAAAA1tDOxC50eHR0ZXN0UEsBAhQDFAAAAAAA7KKaXQx+f9gEAAAABAAAAAgAAAAAAAAAAAAAAIABAAAAANbQzsQudHh0UEsFBgAAAAABAAEANgAAACoAAAAAAA==")!
    let archive = work.appendingPathComponent("legacy.zip")
    try bytes.write(to: archive)
    let list = try await ArchiveReader.list(archive, encoding: .gbk)
    precondition(list.count == 1 && list[0].name == "中文.txt")
    let preview = try await ArchiveBrowserService.preview(archive, entry: list[0], encoding: .gbk)
    precondition(preview == Data("test".utf8))
    let output = try await ArchiveDragExtraction.extract(archive, selection: nil, into: work, password: nil, encoding: .gbk)
    try checkData(output[0].appendingPathComponent("中文.txt"), preview)
    try checkData(archive, bytes)
}

private func testArchiveEdit(_ url: URL, source: URL) async throws {
    func inspect() async throws -> (ArchiveEditor, [ArchiveEntry]) {
        let listed = try await ArchiveReader.list(url)
        let inspected = await ArchiveEditor.inspect(url, listed: listed, stamp: try ArchiveEditor.Stamp(url), encoding: .automatic)
        return (inspected.editor!, inspected.entries)
    }
    let (editor, remaining) = try await inspect()
    precondition(remaining.count == 2)
    let parent = remaining.first { $0.isDirectory }!
    try await editor.apply(.rename(parent, "新目录"), backup: false)
    let (next, renamed) = try await inspect()
    let entry = renamed.first { $0.normalizedPath == "新目录/notes 1.txt" }!
    try await next.apply(.replace(entry, source), backup: false)
    let (updated, replaced) = try await inspect()
    let item = replaced.first { $0.normalizedPath == entry.normalizedPath }!
    let data = try await ArchiveBrowserService.preview(url, entry: item)
    let expected = try Data(contentsOf: source)
    precondition(data == expected)
    try await updated.apply(.add([source], to: "新目录"), backup: false)
    let (final, added) = try await inspect()
    precondition(added.contains { $0.normalizedPath == "新目录/" + source.lastPathComponent })
    do {
        try await final.apply(.add([source], to: "新目录"), backup: false)
        fatalError("overwrote an existing entry")
    } catch ArchiveEditor.Failure.conflict {}
}

private func testBrowserIndex() async throws {
    try await testMetadataSorting()
    // Cross search chunk boundaries, with repeated sizes and implicit parents.
    let listed = (1...8_200).reversed().map {
        ArchiveEntry(path: "目录/Café-\($0).txt", size: Int64($0 % 2), isDirectory: false)
    }
    let index = try await ArchiveBrowserIndex.build(listed)
    let matches = try await index.search("cafe", filter: .files)
    precondition(matches == Array(listed.reversed()))
    let order = [ArchiveEntrySortComparator(field: .size, order: .reverse)]
    let tree = try await index.outline(folder: "", query: "", filter: .all, sortOrder: order)
    let flat = try await index.outline(folder: "", query: "目录", filter: .files, sortOrder: order)
    let expected = matches.filter { $0.size == 1 } + matches.filter { $0.size == 0 }
    precondition(tree.children["目录"] == expected && flat.roots == expected)

    let file = ArchiveEntry(path: "a", size: 1, isDirectory: false)
    let child = ArchiveEntry(path: "a/b", size: 1, isDirectory: false)
    do {
        _ = try ArchiveEntry.selection(nil, in: [child, file])
        fatalError("accepted a file as a parent")
    } catch ArchiveReadError.extractionUnavailable {}
    let duplicates = try await ArchiveBrowserIndex.build([file, file])
    var detail = file
    detail.packedSize = 2
    let updated = try await duplicates.applyingMetadata([detail])
    precondition(updated[file.id]?.isLink == true && updated[file.id]?.canExtract == false)

    // Keep literal path bytes and field separators, including a final record without LF.
    let listing = "Path = 日 = 志\r\nSize = 3\nPacked Size = 2\n\nPath = b\nSize = 0"
    let parsed = try ArchiveReader.parseSevenZipListing(listing)
    precondition(parsed.map(\.path) == ["日 = 志\r", "b"] && parsed[0].packedSize == 2)
    do {
        _ = try ArchiveReader.parseSevenZipListing("Path = a\nSize = 1\nSize = 2")
        fatalError("accepted duplicate fields")
    } catch ArchiveReadError.invalidListing {}
}

private func testMetadataSorting() async throws {
    let listed = ["a", "b.png", "c.txt", "d.TXT"].map {
        ArchiveEntry(path: "目录/" + $0, size: 128, isDirectory: false)
    }
    let index = try await ArchiveBrowserIndex.build(listed)
    var inspected = listed
    inspected[1].packedSize = 90
    inspected[2].packedSize = 0
    inspected[3].packedSize = 0
    let updated = try await index.applyingMetadata(inspected)
    precondition(inspected[0].kindDescription == "文件")
    precondition(inspected[2].kindDescription == inspected[3].kindDescription)
    for direction in [SortOrder.forward, .reverse] {
        // Both paths need to use the delayed ZIP sizes. Keep ties in natural
        // order and sort unavailable sizes after all known sizes, including zero.
        let packed = ArchiveEntrySortComparator(field: .packed, order: direction)
        let tree = try await updated.outline(folder: "", query: "", filter: .all, sortOrder: [packed])
        let flat = try await updated.outline(folder: "", query: "目录", filter: .files, sortOrder: [packed])
        let expected = (direction == .forward ? [2, 3, 1, 0] : [1, 2, 3, 0]).map { inspected[$0] }
        precondition(tree.children["目录"] == expected && flat.roots == expected)

        let kind = ArchiveEntrySortComparator(field: .kind, order: direction)
        let kinds = try await updated.outline(folder: "", query: "目录", filter: .all, sortOrder: [kind])
        let names = inspected.sorted {
            $0.kindDescription.localizedStandardCompare($1.kindDescription)
                == (direction == .forward ? .orderedAscending : .orderedDescending)
        }
        precondition(kinds.roots.first?.isDirectory == true && kinds.roots.dropFirst().elementsEqual(names))
    }
}
