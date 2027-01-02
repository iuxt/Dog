import Foundation

func testArchiveMetadata(_ root: URL) async throws {
    let work = root.appendingPathComponent("archive-metadata", isDirectory: true)
    let folder = work.appendingPathComponent("files", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let source = folder.appendingPathComponent("resource.bin")
    let resource = Data("nonempty Mac resource fork".utf8)
    try Data().write(to: source)
    try resource.write(to: source.appendingPathComponent("..namedfork/rsrc"))
    let document = folder.appendingPathComponent("document.txt")
    let body = Data("document contents".utf8)
    try body.write(to: document)
    try resource.write(to: document.appendingPathComponent("..namedfork/rsrc"))

    // AppleDouble in a Finder ZIP, PAX attributes alone, and TAR with both representations.
    let zip = work.appendingPathComponent("metadata.zip")
    try ArchiveService.run(executable: URL(fileURLWithPath: "/usr/bin/ditto"),
                           arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, zip.path],
                           directory: work, password: nil, progress: ArchiveProgress())
    var archives = [zip]
    for flag in [[], ["--no-mac-metadata"]] {
        let tar = work.appendingPathComponent("metadata-\(archives.count).tar.gz")
        try ArchiveService.run(executable: URL(fileURLWithPath: "/usr/bin/tar"),
                               arguments: ["-czf", tar.path, "--format", "pax"] + flag + ["files"],
                               directory: work, password: nil, progress: ArchiveProgress())
        archives.append(tar)
    }
    for archive in archives {
        let listed = try await ArchiveReader.list(archive)
        guard let file = listed.first(where: { $0.name == source.lastPathComponent }) else { fatalError("missing forked file") }
        precondition(file.hasResourceFork && file.size == 0)
        let other = listed.first { $0.name == document.lastPathComponent }!
        let output = try await ArchiveDragExtraction.extract(archive, selection: [file, other], into: work, password: nil)
        try checkData(output[0], Data())
        try checkData(output[0].appendingPathComponent("..namedfork/rsrc"), resource)
        try checkData(output[1], body)
        try checkData(output[1].appendingPathComponent("..namedfork/rsrc"), resource)
        let promised = work.appendingPathComponent(archive.lastPathComponent + "-promised")
        try await ArchiveDragExtraction.extract(archive, entry: file, to: promised, password: nil)
        try checkData(promised.appendingPathComponent("..namedfork/rsrc"), resource)
    }

    let old = work.appendingPathComponent("old.txt")
    try Data("original".utf8).write(to: old)
    // Finder's hidden metadata directory still occupies a name at the root.
    let metadata = work.appendingPathComponent("__MACOSX")
    try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: false)
    let hidden = work.appendingPathComponent("hidden.zip")
    try ArchiveService.run(executable: URL(fileURLWithPath: "/usr/bin/zip"),
                           arguments: ["-q", hidden.path, "old.txt", "__MACOSX/"],
                           directory: work, password: nil, progress: ArchiveProgress())
    let visible = try await ArchiveReader.list(hidden).filter { $0.name == "old.txt" }
    let inspection = await ArchiveEditor.inspect(hidden, listed: visible, stamp: try ArchiveEditor.Stamp(hidden), encoding: .automatic)
    precondition(inspection.editor?.isHiddenMetadataDirectory("__macosx") == true)
    precondition(inspection.editor?.isHiddenMetadataDirectory("normal") == false)
    let hiddenData = try Data(contentsOf: hidden)
    do {
        let reserved = ArchiveEntry(path: "__MACOSX", size: 0, isDirectory: true)
        try await inspection.editor!.apply(.add([metadata], to: ""), backup: false, overwriting: [reserved])
        fatalError("overwrote hidden Finder metadata")
    } catch ArchiveEditor.Failure.conflict {}
    try checkData(hidden, hiddenData)
    for operation in [ArchiveOperation.zip, .sevenZip] {
        let archive = try await ArchiveService.perform(.init(operation: operation, urls: [old]))
        let original = try Data(contentsOf: archive)
        let (editor, entries) = try await editableArchive(archive)
        for change in [ArchiveEditor.Change.replace(entries[0], source), .add([folder], to: "")] {
            do {
                try await editor.apply(change, backup: false)
                fatalError("archive update dropped a resource fork")
            } catch ArchiveEditor.Failure.unsupportedResourceFork {}
            try checkData(archive, original)
        }
        if operation == .zip { try await testDroppedFile(in: work, archive: archive) }
    }
    try await testArchiveOverwrite(in: work)
    try await testLiteralNames(in: work)
}

@MainActor
private func testDroppedFile(in work: URL, archive: URL) async throws {
    let fm = FileManager.default
    let stamp = try ArchiveEditor.Stamp(archive)
    let source = work.appendingPathComponent("拖入.txt")
    let original = Data("hello".utf8)
    try original.write(to: source)
    let date = Date(timeIntervalSince1970: 1_730_000_000)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
    let link = work.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: source)
    for invalid in [link, archive] {
        do {
            _ = try ArchiveEditor.ImportSource(invalid, archive: stamp)
            fatalError("accepted a symlink or the archive itself")
        } catch ArchiveEditor.Failure.invalidSource {}
    }

    // Simulate Finder updating metadata between the two staging checks.
    let input = try ArchiveEditor.ImportSource(source, archive: stamp)
    let copy = work.appendingPathComponent("staged.txt")
    try fm.copyItem(at: source, to: copy)
    if try source.resourceValues(forKeys: [.generationIdentifierKey]).generationIdentifier != nil {
        var marker: UInt8 = 1
        precondition(setxattr(source.path, "user.dog.metadata", &marker, 1, 0, 0) == 0)
        let current = try ArchiveEditor.Stamp(source)
        precondition(input.snapshot.nodes[source] != current)
        try input.verifyUnchanged(stagedCopy: copy)
        try Data("other".utf8).write(to: copy)
        do {
            try input.verifyUnchanged(stagedCopy: copy)
            fatalError("accepted a different copy after a metadata update")
        } catch ArchiveEditor.Failure.sourceChanged {}
    }

    // The drop handler must work without a key window or active selection.
    let model = ArchiveBrowserModel(url: archive)
    defer { model.close() }
    model.load()
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    model.addDroppedFiles([source], to: "")
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    guard model.extractionError == nil, let entry = model.entries.first(where: { $0.name == source.lastPathComponent })
        else { fatalError("dropped file was not added") }
    let added = try await ArchiveBrowserService.preview(archive, entry: entry)
    precondition(added == original)
    try checkData(source, original)

    // Preserve the inode, length and modification time while changing the bytes.
    let file = try FileHandle(forWritingTo: source)
    try file.write(contentsOf: Data("other".utf8))
    try file.close()
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
    try Data("other".utf8).write(to: copy)
    do {
        try input.verifyUnchanged(stagedCopy: copy)
        fatalError("accepted a rewritten drop source")
    } catch ArchiveEditor.Failure.sourceChanged {}

    let updated = try ArchiveEditor.ImportSource(source, archive: stamp)
    try original.write(to: source.appendingPathComponent("..namedfork/rsrc"))
    do {
        try updated.verifyUnchanged(stagedCopy: copy)
        fatalError("accepted a newly added resource fork")
    } catch ArchiveEditor.Failure.unsupportedResourceFork, ArchiveEditor.Failure.sourceChanged {}
}

func editableArchive(_ archive: URL) async throws -> (ArchiveEditor, [ArchiveEntry]) {
    let list = try await ArchiveReader.list(archive)
    let inspection = await ArchiveEditor.inspect(archive, listed: list, stamp: try ArchiveEditor.Stamp(archive), encoding: .automatic)
    guard let editor = inspection.editor else { fatalError("unexpected read-only archive") }
    return (editor, inspection.entries)
}

private func testLiteralNames(in work: URL) async throws {
    let names = [" leading", "trailing ", "\"quoted\"", "line\nbreak", "line_break"]
    let files = names.map { work.appendingPathComponent($0) }
    for (name, file) in zip(names, files) { try Data(name.utf8).write(to: file) }
    let archive = try await ArchiveService.perform(.init(operation: .sevenZip, urls: files))
    let listed = try await ArchiveReader.list(archive)
    precondition(Set(listed.map(\.name)) == Set(names))
    for entry in listed {
        let preview = try await ArchiveBrowserService.preview(archive, entry: entry)
        precondition(preview == Data(entry.name.utf8))
    }
    let output = try await ArchiveDragExtraction.extract(archive, selection: listed, into: work, password: nil)
    for (entry, file) in zip(listed, output) { try checkData(file, Data(entry.name.utf8)) }

    for (index, name) in names.enumerated() {
        let (editor, entries) = try await editableArchive(archive)
        let entry = entries.first { $0.name == name }!
        try await editor.apply(.rename(entry, " renamed-\(index) "), backup: false)
    }
    let (adding, renamed) = try await editableArchive(archive)
    precondition(Set(renamed.map(\.name)) == Set(names.indices.map { " renamed-\($0) " }))
    try await adding.apply(.add([files[3]], to: ""), backup: false)
    let (replacing, updated) = try await editableArchive(archive)
    let lineBreak = updated.first { $0.name == names[3] }!
    try await replacing.apply(.replace(lineBreak, files[4]), backup: false)
    let (deleting, replaced) = try await editableArchive(archive)
    let item = replaced.first { $0.name == names[3] }!
    let content = try await ArchiveBrowserService.preview(archive, entry: item)
    precondition(content == Data(names[4].utf8))
    try await deleting.apply(.delete([item]), backup: false)

    // 7-Zip masks line feeds as underscores in terminal listings. A genuine
    // underscore remains selectable even when libarchive cannot read the headers.
    let ordinary = try await ArchiveService.perform(.init(operation: .encryptedSevenZip, urls: [files[4]]), password: "demo")
    let entries = try await ArchiveReader.list(ordinary, password: "demo")
    precondition(entries.count == 1 && entries[0].name == names[4])
    let encrypted = try await ArchiveService.perform(.init(operation: .encryptedSevenZip, urls: [files[3]]), password: "demo")
    do {
        let listed = try await ArchiveReader.list(encrypted, password: "demo")
        precondition(listed.count == 1 && listed[0].name == names[3])
    } catch ArchiveReadError.unrepresentableName {}
}
