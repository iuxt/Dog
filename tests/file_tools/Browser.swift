import Foundation

func testArchiveBrowser(in root: URL) async throws {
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
        precondition(preview.text == String(decoding: text, as: UTF8.self))
        try checkData(preview.file, text)
        await ArchivePreparedPreview.removeDirectory(preview.directory)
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
            try await editor.apply(.delete([entry]), backup: true)
            let backup = work.appendingPathComponent(url.deletingPathExtension().lastPathComponent + " (备份)." + url.pathExtension)
            try checkData(backup, original)
            do {
                try await editor.apply(.rename(parent, "stale"), backup: false)
                fatalError("stale edit overwrote an archive")
            } catch ArchiveEditor.Failure.changed {}
            try await testArchiveEdit(url, source: file)
        } else {
            precondition(inspection.editor == nil)
        }
        if operation.isEncryptedCompression {
            do {
                try await ArchiveBrowserService.verify(url, password: "wrong")
                fatalError("verified with the wrong password")
            } catch ArchiveError.incorrectPassword {}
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
    try await testLegacyZIP(in: work)
    let leftovers = try fm.contentsOfDirectory(atPath: work.path)
    precondition(!leftovers.contains { $0.hasPrefix(".dog-") })
    try checkData(file, text)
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
