import Foundation

func testArchiveOverwrite(in work: URL) async throws {
    let fm = FileManager.default
    let docs = work.appendingPathComponent("docs", isDirectory: true)
    let incoming = work.appendingPathComponent("incoming", isDirectory: true)
    let folder = incoming.appendingPathComponent("附件", isDirectory: true)
    try fm.createDirectory(at: docs.appendingPathComponent("附件"), withIntermediateDirectories: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let original = docs.appendingPathComponent("quote.txt")
    let revision = incoming.appendingPathComponent("quote.txt")
    let draft = incoming.appendingPathComponent("draft.txt")
    let old = Data("old".utf8), new = Data("new".utf8), approved = Data("approved".utf8)
    try old.write(to: original)
    try old.write(to: docs.appendingPathComponent("keep.txt"))
    try old.write(to: docs.appendingPathComponent("附件/obsolete.txt"))
    try old.write(to: docs.appendingPathComponent("附件/data.txt"))
    try new.write(to: folder.appendingPathComponent("data.txt"))
    try approved.write(to: draft)
    // Same size and timestamp must not let 7-Zip skip a confirmed replacement.
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: original.path)

    for operation in [ArchiveOperation.zip, .sevenZip] {
        let archive = try await ArchiveService.perform(.init(operation: operation, urls: [docs]))
        let backup = work.appendingPathComponent("docs (备份)." + archive.pathExtension)
        let bytes = try Data(contentsOf: archive)
        let (editor, entries) = try await editableArchive(archive)
        let quote = entries.first { $0.normalizedPath == "docs/quote.txt" }!
        let attachments = entries.first { $0.normalizedPath == "docs/附件" }!
        let keep = entries.first { $0.normalizedPath == "docs/keep.txt" }!
        try old.write(to: revision)
        let stale = try ArchiveEditor.ImportSource(revision, archive: editor.stamp)
        try new.write(to: revision, options: .atomic)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: revision.path)
        do {
            try await editor.apply(.add([revision], to: "docs"), backup: true, overwriting: [quote],
                                   confirmedSources: [revision: stale])
            fatalError("overwrote an entry using a file changed after confirmation")
        } catch ArchiveEditor.Failure.sourceChanged {}
        try checkData(archive, bytes)
        precondition(!fm.fileExists(atPath: backup.path))

        let batch = ArchiveEditor.Change.add([draft, revision, folder], to: "docs")
        func reject(_ change: ArchiveEditor.Change, overwriting: [ArchiveEntry] = []) async throws {
            do {
                try await editor.apply(change, backup: true, overwriting: overwriting)
                fatalError("accepted unconfirmed archive overwrite")
            } catch ArchiveEditor.Failure.conflict {}
            try checkData(archive, bytes)
            precondition(!fm.fileExists(atPath: backup.path))
        }
        try await reject(batch)
        try await reject(batch, overwriting: [quote])
        try await reject(batch, overwriting: [quote, keep])
        try await reject(batch, overwriting: [quote, attachments, keep])
        try await reject(.add([original, revision], to: "docs"), overwriting: [quote])
        try await reject(.rename(keep, "QUOTE.txt"))

        let confirmed = try [folder: ArchiveEditor.ImportSource(folder, archive: editor.stamp),
                             revision: ArchiveEditor.ImportSource(revision, archive: editor.stamp)]
        try await editor.apply(batch, backup: true, overwriting: [attachments, quote], confirmedSources: confirmed)
        try checkData(backup, bytes)
        let (updated, added) = try await editableArchive(archive)
        let paths = Set(added.filter { !$0.isDirectory }.map(\.normalizedPath))
        precondition(paths == ["docs/quote.txt", "docs/keep.txt", "docs/附件/data.txt", "docs/draft.txt"])
        let output = try await ArchiveService.perform(.init(operation: .extract, urls: [archive]))
        try checkData(output.appendingPathComponent("docs/quote.txt"), new)
        try checkData(output.appendingPathComponent("docs/keep.txt"), old)
        try checkData(output.appendingPathComponent("docs/附件/data.txt"), new)
        try checkData(output.appendingPathComponent("docs/draft.txt"), approved)

        let source = added.first { $0.name == "draft.txt" }!
        let target = added.first { $0.name == "quote.txt" }!
        try await updated.apply(.rename(source, "QUOTE.txt"), backup: false, overwriting: [target])
        let renamed = try await ArchiveReader.list(archive)
        let remaining = Set(renamed.filter { !$0.isDirectory }.map(\.normalizedPath))
        precondition(remaining == ["docs/QUOTE.txt", "docs/keep.txt", "docs/附件/data.txt"])
        let replaced = renamed.first { $0.name == "QUOTE.txt" }!
        let contents = try await ArchiveBrowserService.preview(archive, entry: replaced)
        precondition(contents == approved)
        try checkData(backup, bytes)
    }
}
