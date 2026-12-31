import Foundation

func archiveSafetyTests(_ root: URL) async throws {
    let fm = FileManager.default
    let directory = root.appendingPathComponent("archive-safety", isDirectory: true)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let data = Data(repeating: 42, count: 4096)
    let source = directory.appendingPathComponent("文档.txt")
    try data.write(to: source)
    precondition(!ArchiveFormState().deletesSourcesAfterSuccess && ArchiveFormState().zipUsesAES256)
    precondition(ArchiveFormState.volumeSizePresets.allSatisfy { ArchiveFormState.parseVolumeSize($0) != nil })
    for aes in [true, false] {
        let request = ArchiveRequest(operation: .encryptedZip, urls: [source], verifyAfterCompression: true,
                                     zipUsesAES256: aes)
        let archive = try await ArchiveService.perform(request, password: "temporary")
        let listing = try SevenZip.capture(url: archive, arguments: ["l", "-slt", "-ba", "--", archive.path],
                                           password: nil, progress: ArchiveProgress())
        precondition(String(decoding: listing, as: UTF8.self).contains(aes ? "AES-256" : "ZipCrypto"))
        let output = try await ArchiveService.perform(.init(operation: .extract, urls: [archive]), password: "temporary")
        try checkData(output.appendingPathComponent(source.lastPathComponent), data)
        try checkData(source, data)
    }

    let folder = directory.appendingPathComponent("folder", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appendingPathComponent("file.txt")
    let excluded = folder.appendingPathComponent("excluded.tmp")
    try data.write(to: file)
    try data.write(to: excluded)
    for operation in [ArchiveOperation.zip, .sevenZip, .tarGzip] {
        // The result remains available, but even included siblings must survive an exclusion.
        let filtered = ArchiveRequest(operation: operation, urls: [folder, source], deletesSourcesAfterSuccess: true)
        do {
            _ = try await ArchiveService.perform(filtered, settings: .init(excludeFiles: true, exclusionList: "*.tmp"))
            fatalError("deleted originals after partial compression")
        } catch ArchiveError.sourceDeletionFailed(let output, _) {
            precondition(fm.fileExists(atPath: output.path))
        }
        for original in [source, file, excluded] { try checkData(original, data) }

        let input = directory.appendingPathComponent(operation.rawValue)
        try data.write(to: input)
        let request = ArchiveRequest(operation: operation, urls: [input], deletesSourcesAfterSuccess: true)
        try await request.deletionPlan.prepare(request.urls, extracting: false)
        let archive = try await ArchiveService.perform(request)
        precondition(!fm.fileExists(atPath: input.path))
        let result = try await ArchiveService.perform(.init(operation: .extractAndDelete, urls: [archive]))
        precondition(!fm.fileExists(atPath: archive.path))
        try checkData(result.appendingPathComponent(input.lastPathComponent), data)
    }

    let snapshot = try ArchiveSourceSnapshot([source, folder])
    do {
        try snapshot.removeUnchanged(protectedPaths: [folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents])
        fatalError("protected folder deleted")
    } catch ArchiveError.protectedDirectory {}
    try data.write(to: file, options: .atomic)
    do {
        try snapshot.removeUnchanged()
        fatalError("changed source deleted")
    } catch ArchiveSourceSnapshot.Failure.changed {}
    for original in [source, file, excluded] { try checkData(original, data) }

    let split = ArchiveRequest(operation: .encryptedSevenZip, urls: [source], compressionLevel: .store, volumeSize: 1024)
    let first = try await ArchiveService.perform(split, password: "temporary")
    let parts = try await ArchiveReader.sourceVolumes(first, password: "temporary")
    precondition(parts.count > 1)
    let extraction = ArchiveRequest(operation: .extractAndDelete, urls: [first])
    do {
        _ = try await ArchiveService.perform(extraction)
        fatalError("encrypted split archive accepted without password")
    } catch ArchiveError.passwordRequired {}
    let last = parts[parts.count - 1]
    try Data(contentsOf: last).write(to: last, options: .atomic)
    do {
        _ = try await ArchiveService.perform(extraction, password: "temporary")
        fatalError("replaced part deleted after password retry")
    } catch ArchiveSourceSnapshot.Failure.changed {}
    precondition(parts.allSatisfy { fm.fileExists(atPath: $0.path) })

    let extra = first.deletingPathExtension().appendingPathExtension(String(format: "%03d", parts.count + 1))
    try data.write(to: extra)
    do {
        _ = try await ArchiveService.perform(.init(operation: .extractAndDelete, urls: [first]), password: "temporary")
        fatalError("unverified volumes deleted")
    } catch ArchiveError.sourceDeletionFailed(let output, _) {
        try checkData(output.appendingPathComponent(source.lastPathComponent), data)
    }
    precondition(parts.allSatisfy { fm.fileExists(atPath: $0.path) })
    try checkData(extra, data)
    let orphan = first.deletingPathExtension().appendingPathExtension("999")
    try fm.moveItem(at: extra, to: orphan)
    let result = try await ArchiveService.perform(.init(operation: .extractAndDelete, urls: [first]), password: "temporary")
    precondition(parts.allSatisfy { !fm.fileExists(atPath: $0.path) })
    try checkData(orphan, data)
    try checkData(result.appendingPathComponent(source.lastPathComponent), data)

    let fork = file.appendingPathComponent("..namedfork/rsrc")
    try data.write(to: fork)
    do {
        _ = try await ArchiveService.perform(.init(operation: .zip, urls: [folder, source],
                                                   deletesSourcesAfterSuccess: true))
        fatalError("unverified resource fork deleted")
    } catch ArchiveError.sourceDeletionFailed {}
    try checkData(fork, data)
    try checkData(source, data)

    let selected = [source, file]
    for shortcut in ArchiveShortcut.allCases {
        let requests = shortcut.requests(for: selected, level: .fast)
        if shortcut == .browse {
            precondition(requests.isEmpty)
            continue
        }
        let split = shortcut.separately || shortcut.action == .extract
        precondition(requests.map(\.urls) == (split ? [[source], [file]] : [selected]))
        precondition(requests.allSatisfy {
            $0.deletesOriginals == shortcut.deletesSources && $0.compressionLevel == .fast
                && $0.requiresVerification == (shortcut.deletesSources && shortcut.action == .compress)
        })
    }
    try await checkArchiveBatch(selected)
    let files = try fm.contentsOfDirectory(atPath: directory.path)
    precondition(!files.contains { $0.hasPrefix(".dog-archive-") })
}

@MainActor
private func checkArchiveBatch(_ urls: [URL]) async throws {
    // A failed row must keep its output visible and allow the next row to run.
    let model = ArchiveViewModel(requests: [.init(operation: .compress, urls: urls)]) { request, password, _, _ in
        precondition(request.requiresVerification && !request.zipUsesAES256 && password == "temporary")
        let input = request.urls[0]
        let output = input.appendingPathExtension("zip")
        if input == urls[0] { throw ArchiveError.sourceDeletionFailed(output: output, detail: "test") }
        return output
    }
    model.start()
    let ready = await model.prepareDeletion(for: 0, separately: true)
    precondition(ready)
    model.submitCompression(for: 0, format: .zip, level: .normal, password: "temporary",
                            deletesSourcesAfterSuccess: true, separately: true, zipUsesAES256: false)
    while model.isRunning { try await Task.sleep(for: .milliseconds(5)) }
    precondition(model.rows.compactMap(\.output) == urls.map { $0.appendingPathExtension("zip") })
    precondition(model.rows[0].error != nil && model.rows[1].error == nil && !model.shouldCloseAutomatically)
}
