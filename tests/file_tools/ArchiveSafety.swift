import Foundation

func archiveSafetyTests(_ root: URL) async throws {
    let fm = FileManager.default
    let directory = root.appendingPathComponent("archive-safety", isDirectory: true)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let data = Data(repeating: 42, count: 4096)
    let source = directory.appendingPathComponent("文档.txt")
    try data.write(to: source)
    try await checkArchiveExclusions(in: directory, data: data)
    try await checkExtractedLinks(in: directory, target: source, data: data)
    checkCompressionOptions()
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

private func checkCompressionOptions() {
    var form = ArchiveFormState()
    form.format = .zip
    precondition(form.canCompress && !form.deletesSourcesAfterSuccess && !form.passwordProtection && form.zipUsesAES256)
    precondition(ArchiveFormState.volumeSizePresets.allSatisfy { ArchiveFormState.parseVolumeSize($0) != nil })
    form.passwordProtection = true
    precondition(!form.canCompress)
    form.passwordDraft = "temporary"
    form.confirmation = "mismatch"
    precondition(!form.canCompress && form.passwordError == nil && form.confirmationError != nil)
    form.confirmation = form.password
    precondition(form.canCompress)
    form.zipUsesAES256 = false
    form.format = .tarGzip
    precondition(form.zipUsesAES256 && !form.canCompress && form.passwordProtection)
    form.format = .sevenZip
    precondition(form.canCompress && form.password == "temporary")
    form.encryptFileNames = false
    form.passwordProtection = false
    precondition(form.password.isEmpty && form.confirmation.isEmpty && form.encryptFileNames)

    form.volumeSizeText = "invalid"
    precondition(!form.canCompress)
    form.windowsSelfExtracting = true
    precondition(form.volumeSize == nil && form.canCompress)
    form.format = .zip
    precondition(!form.windowsSelfExtracting && !form.canCompress)
    form.volumeSizeText = "1.5 GiB"
    precondition(form.volumeSize == 1_610_612_736 && form.canCompress)
    form.level = .store
    form.format = .dmg
    form.diskImageFormat = .zlib
    precondition(form.volumeSize == nil && form.level == .normal)
    form.level = .fast
    form.volumeName = "invalid/name"
    precondition(!form.canCompress)
    form.volumeName = ""
    form.format = .zip
    precondition(form.level == .store && form.canCompress)
    form.format = .dmg
    precondition(form.level == .fast && form.canCompress)
}

private func checkArchiveExclusions(in directory: URL, data: Data) async throws {
    let fm = FileManager.default
    try fm.createDirectory(at: directory.appendingPathComponent("draft/one/two"), withIntermediateDirectories: true)
    let retained = ["draft/final.txt", "draft/notes.log", "draft/one/two/keep.tmp"]
    let top = ["draft-old.txt", " leading", "\"quoted\"", "trailing "]
    let skipped = top + ["draft/private.txt ", "draft/文档.log", "draft/临时.txt", "draft/one/skip.tmp", "draft/e\u{301}.bak"]
    let settings = ArchiveCompressionSettings(excludeFiles: true, exclusionList:
        "draft*.txt\n*leading\n\"quoted\"\ntrailing*\nprivate*\n??.log\n[临]时.txt\ndraft/*/*.tmp\né.bak")
    let inputs = (["draft"] + top).map { directory.appendingPathComponent($0) }
    for path in retained + skipped { try data.write(to: directory.appendingPathComponent(path)) }
    for operation in [ArchiveOperation.zip, .sevenZip, .tarGzip] {
        let request = ArchiveRequest(operation: operation, urls: inputs, deletesSourcesAfterSuccess: true)
        do {
            _ = try await ArchiveService.perform(request, settings: settings)
            fatalError("deleted excluded sources")
        } catch ArchiveError.sourceDeletionFailed(let output, _) {
            let result = try await ArchiveService.perform(.init(operation: .extract, urls: [output]))
            for path in retained { try checkData(result.appendingPathComponent(path), data) }
            for path in skipped {
                precondition(!fm.fileExists(atPath: result.appendingPathComponent(path).path), "\(operation) included \(path)")
            }
        }
        for path in retained + skipped { try checkData(directory.appendingPathComponent(path), data) }
    }

    // Even a helper that accidentally included a filtered file must not cause deletion.
    let file = directory.appendingPathComponent("trailing ")
    let snapshot = try ArchiveSourceSnapshot([file])
    let entry = ArchiveEntry(path: file.lastPathComponent, size: Int64(data.count), isDirectory: false)
    do {
        try snapshot.requireCoverage(in: [entry], relativeTo: directory, excluding: settings.exclusionPatterns)
        fatalError("accepted an excluded file for deletion")
    } catch ArchiveSourceSnapshot.Failure.notArchived {}

    let multiline = directory.appendingPathComponent("draft/private\r\nrecord")
    try data.write(to: multiline)
    do {
        _ = try await ArchiveService.perform(.init(operation: .zip, urls: inputs, deletesSourcesAfterSuccess: true),
                                             settings: settings)
        fatalError("accepted an unrepresentable exclusion")
    } catch ArchiveError.failed(let message) {
        precondition(message.contains("换行符"))
    }
    try checkData(multiline, data)
}

private func checkExtractedLinks(in directory: URL, target: URL, data: Data) async throws {
    let fm = FileManager.default
    let folder = directory.appendingPathComponent("links", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try data.write(to: folder.appendingPathComponent("main"))
    try fm.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: target)
    for operation in [ArchiveOperation.zip, .sevenZip] {
        let archive = try await ArchiveService.perform(.init(operation: operation, urls: [folder]))
        let original = try Data(contentsOf: archive)
        do {
            _ = try await ArchiveService.perform(.init(operation: .extractAndDelete, urls: [archive]))
            fatalError("deleted archive after extracting an unverified link")
        } catch ArchiveError.sourceDeletionFailed(let output, let detail) {
            precondition(detail == ArchiveSourceSnapshot.Failure.unverifiedLink.localizedDescription)
            try checkData(output.appendingPathComponent("links/main"), data)
            try checkData(archive, original)
            try checkData(target, data)
        }
    }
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
