import AVFoundation
import Combine

func testStreamingPreview(in root: URL) async throws {
    try await testStoredZIP(in: root)
    try await testSlideSelection(in: root)
    try await testQuickLookSource(in: root)
    let limit = ArchivePreviewText.limit
    for length in [512, limit] {
        let plan = ArchiveByteStream.Preview(size: 10 * 1_024 * 1_024 * 1_024, encrypted: false) { _ in length }
        var requested = 0
        let result = try ArchiveByteStream.read(limit: ArchiveBrowserService.previewLimit, overflow: .previewTooLarge,
                                                preview: plan) { _, size in
            requested += size
            precondition(requested <= length && size <= 32_768)
            return size
        }
        precondition(requested == length && result.data.count == length && result.stopped)
    }
    let zip = root.appendingPathComponent("stream.zip")
    let entries = try await ArchiveReader.list(zip)
    let log = entries.first { $0.name == "large.log" }!
    precondition(log.size > ArchiveBrowserService.previewLimit)
    let preview = try await ArchivePreparedPreview.prepare(zip, entry: log, password: nil)
    guard case let .text(sourceText, note) = preview.content else { fatalError("missing log") }
    let text = sourceText.text
    precondition(sourceText.truncated && sourceText.encoding == "UTF-8")
    precondition(preview.data == nil && note != nil && text.utf8.count == limit - 1)
    precondition(text.contains("中") && !text.contains("�"))
    try await testFullQuickLook(zip, large: log, clipped: entries.first { $0.name == "notes.txt" }!)
    let binary = entries.first { $0.name == "bytes.bin" }!
    let bytes = try await ArchivePreparedPreview.prepare(zip, entry: binary, password: nil)
    guard case let .binary(_, label) = bytes.content else { fatalError("missing bytes") }
    precondition(bytes.data == nil && label.contains("512"))
    for entry in entries where entry.name.hasSuffix(".wav") {
        let region = try ArchiveMediaRegion(zip, entry: entry, encoding: .automatic)
        precondition((region != nil) == (entry.name == "stored.wav"))
    }

    let tar = root.appendingPathComponent("media.tar")
    let audio = try await ArchiveReader.list(tar)[0]
    let movie = try await ArchivePreparedPreview.prepare(tar, entry: audio, password: nil)
    guard case let .media("wav", header, region?) = movie.content else { fatalError("expected a seekable media entry") }
    precondition(movie.data == nil && region.count == audio.size && header.count == 512)
    try await testMediaSeek(header, region: region)
    let tail = try region.read(start: region.count - 3, length: 3)
    precondition(tail == Data("end".utf8))
    do {
        _ = try region.read(start: region.count - 3, length: 4)
        fatalError("read beyond media entry")
    } catch ArchiveReadError.entryUnavailable {}

    let source = root.appendingPathComponent("streamed.log")
    let original = Data(repeating: 65, count: limit) + Data("suffix".utf8)
    try original.write(to: source)
    for operation in [ArchiveOperation.sevenZip, .tarGzip, .encryptedZip, .encryptedSevenZip] {
        let password = operation.isEncryptedCompression ? "test password" : nil
        let url = try await ArchiveService.perform(.init(operation: operation, urls: [source]), password: password)
        let entry = try await ArchiveReader.list(url, password: password)[0]
        let preview = try await ArchivePreparedPreview.prepare(url, entry: entry, password: password)
        guard case let .text(value, note) = preview.content else { fatalError("missing clipped log") }
        precondition(preview.data == nil && value.text.utf8.count == limit && note != nil)
        if password != nil {
            do {
                _ = try await ArchivePreparedPreview.prepare(url, entry: entry, password: "wrong")
                fatalError("incorrect password allowed a prefix")
            } catch ArchiveError.incorrectPassword {}
        }
    }
}

@MainActor
private func testSlideSelection(in root: URL) async throws {
    let zip = root.appendingPathComponent("slides.zip")
    let date = Date(timeIntervalSince1970: 1_730_000_000)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: zip.path)
    let model = ArchiveBrowserModel(url: zip)
    defer { model.close() }
    model.load()
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    model.selection = "lesson.pptx.pgp"
    try await waitForBrowser { !model.previewing }
    guard case .binary? = model.preview?.content else { fatalError("missing binary preview") }
    precondition(model.preview?.data == nil)

    // Finder can update metadata after opening the archive. Volumes without
    // write generations must conservatively reject a ctime change.
    if try zip.resourceValues(forKeys: [.generationIdentifierKey]).generationIdentifier != nil {
        var marker: UInt8 = 1
        precondition(setxattr(zip.path, "user.dog.metadata", &marker, 1, 0, 0) == 0)
    }
    model.selection = "lesson.pptx"
    try await waitForBrowser { !model.previewing }
    guard case let .text(text, _)? = model.preview?.content else { fatalError("missing slides after binary preview") }
    precondition(model.previewError == nil && text.text == "幻灯片 1\nClassroom")

    // Rewrite the one-byte ZIP comment without changing inode, size or mtime.
    let file = try FileHandle(forWritingTo: zip)
    try file.seek(toOffset: file.seekToEnd() - 1)
    try file.write(contentsOf: Data("B".utf8))
    try file.close()
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: zip.path)
    model.selection = "lesson.pptx.pgp"
    try await waitForBrowser { !model.previewing }
    precondition(model.preview == nil && model.previewError == ArchiveReadError.archiveChanged.localizedDescription)
}

private func testStoredZIP(in root: URL) async throws {
    for name in ["stored64", "bad-size"] {
        let zip = root.appendingPathComponent(name + ".zip")
        let entry = try await ArchiveReader.list(zip, encoding: .utf8)[0]
        precondition(entry.name == "first.wav" && entry.packedSize == nil && entry.size == 2_200_012)
        let region = try ArchiveMediaRegion(zip, entry: entry, encoding: .utf8)
        if name == "stored64" {
            guard let region else { fatalError("missing stored ZIP64 region") }
            let end = try region.read(start: region.count - 3, length: 3)
            precondition(end == Data("end".utf8))
            do {
                _ = try region.read(start: region.count - 1, length: 2)
                fatalError("read past end of stored ZIP entry")
            } catch ArchiveReadError.entryUnavailable {}
        } else {
            precondition(region == nil, "allowed a stored range across another entry")
            do {
                _ = try await ArchivePreparedPreview.prepare(zip, entry: entry, password: nil, encoding: .utf8)
                fatalError("previewed an invalid stored entry")
            } catch ArchiveError.failed {} catch ArchiveReadError.entryUnavailable {}
        }
    }
    // Some libarchive versions reject overlapping compressed lengths while
    // listing. Exercise the independent range check even on those systems.
    let file = try FileHandle(forReadingFrom: root.appendingPathComponent("overlap.zip"))
    defer { try? file.close() }
    let offset = 30 + "first.wav".utf8.count
    let overlap = try ArchiveStoredZIP.contains(offset..<(offset + 2_200_012), in: file.fileDescriptor,
                                                fileSize: Int(file.seekToEnd()))
    precondition(!overlap)
}

@MainActor
private func testQuickLookSource(in root: URL) async throws {
    let zip = root.appendingPathComponent("A.zip")
    let replacement = root.appendingPathComponent("B.zip")
    let copies = root.appendingPathComponent("version-copies", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: copies, withIntermediateDirectories: false)
    let model = ArchiveBrowserModel(url: zip, temporaryDirectory: copies)
    defer { model.close() }
    model.load()
    try await waitForBrowser { !model.busy && !model.checkingEditability }
    model.selection = "version.txt"
    try await waitForBrowser { !model.previewing }
    guard case let .text(text, _)? = model.preview?.content else { fatalError("missing version A") }
    precondition(text.text.first == "A" && model.preview?.data == nil)

    // Same archive path, member name and size. Quick Look must not silently
    // switch to another version when it needs to re-read a clipped preview.
    try Data(contentsOf: replacement).write(to: zip, options: .atomic)
    model.openQuickLook()
    try await waitForBrowser { !model.previewing }
    precondition(model.quickLookURL == nil && model.preview == nil)
    precondition(model.previewError == ArchiveReadError.archiveChanged.localizedDescription)
    let remaining = try fm.contentsOfDirectory(atPath: copies.path)
    precondition(remaining.isEmpty)

    model.showsPreview = false
    model.reload()
    try await waitForBrowser { !model.busy }
    var rendered = false
    let observer = model.$preview.sink { if $0 != nil { rendered = true } }
    defer { observer.cancel() }
    model.openQuickLook()
    try await waitForBrowser { !model.previewing }
    guard let file = model.quickLookURL else { fatalError("missing version B") }
    let bytes = try Data(contentsOf: file)
    precondition(!rendered && bytes.count == ArchivePreviewText.limit + 1 && bytes.first == 66 && bytes.last == 66)
    model.dismissQuickLook()
    try await waitForBrowser { !fm.fileExists(atPath: file.deletingLastPathComponent().path) }

    // An immediate explicit request can feed both views from one full read.
    model.showsPreview = true
    model.openQuickLook()
    try await waitForBrowser { !model.previewing }
    guard case let .text(updated, note)? = model.preview?.content else { fatalError("missing updated preview") }
    precondition(note != nil && updated.text.utf8.count == ArchivePreviewText.limit && updated.text.first == "B")
    let full = try Data(contentsOf: model.quickLookURL!)
    precondition(full == bytes)
    model.dismissQuickLook()
}

@MainActor
private func testFullQuickLook(_ zip: URL, large: ArchiveEntry, clipped: ArchiveEntry) async throws {
    let model = ArchiveBrowserModel(url: zip)
    defer { model.close() }
    model.load()
    try await waitForBrowser { !model.busy }
    model.selection = large.id
    try await waitForBrowser { !model.previewing }
    precondition(model.preview != nil && !model.canQuickLook)
    model.selection = clipped.id
    try await waitForBrowser { !model.previewing }
    precondition(model.preview != nil && model.preview?.data == nil && model.canQuickLook)
    model.openQuickLook()
    try await waitForBrowser { !model.previewing }
    let url = model.quickLookURL!
    let contents = try Data(contentsOf: url)
    precondition(contents.count == clipped.size && contents.suffix(3).elementsEqual("文".utf8))
    model.dismissQuickLook()
    try await waitForBrowser { !FileManager.default.fileExists(atPath: url.path) }
}

@MainActor
private func testMediaSeek(_ header: Data, region: ArchiveMediaRegion) async throws {
    let media = ArchiveMediaSource(data: header, fileExtension: "wav", region: region)!
    defer { media.stop() }
    let item = media.player.currentItem!
    let deadline = ContinuousClock.now + .seconds(5)
    while item.status == .unknown && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    precondition(item.status == .readyToPlay && item.duration.seconds > 800)
    let sought = await media.player.seek(to: CMTime(seconds: 800, preferredTimescale: 44_100))
    precondition(sought && media.player.rate == 0)
}
