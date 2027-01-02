import Foundation
import os

func testPreviewSelection(in root: URL) async throws {
    let work = root.appendingPathComponent("preview-selection", isDirectory: true)
    let fm = FileManager.default
    func add(_ archive: String, _ paths: [String]) throws {
        try ArchiveService.run(executable: SevenZip.executableURL(), arguments: ["a", archive] + paths,
                               directory: work, password: nil, progress: ArchiveProgress())
    }

    // Two updates can create a file and a descendant without a directory entry.
    // A literal 7zz selection of "foo" would then also send "foo/sub" to stdout.
    let parent = work.appendingPathComponent("foo")
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    let child = Data("child".utf8)
    try child.write(to: parent.appendingPathComponent("sub"))
    try add("conflict.7z", ["foo/sub"])
    try fm.moveItem(at: parent, to: work.appendingPathComponent("folder"))
    try Data(repeating: 0, count: 1_024).write(to: parent)
    try add("conflict.7z", ["foo", "folder"])
    let archive = work.appendingPathComponent("conflict.7z")
    let index = try await ArchiveBrowserIndex.build(ArchiveReader.list(archive))
    let conflict = index["foo"]!
    precondition(!conflict.canPreview && !conflict.canExtract)
    do {
        _ = try await ArchivePreparedPreview.prepare(archive, entry: conflict, password: nil)
        fatalError("previewed an ambiguous file")
    } catch ArchiveReadError.entryUnavailable {}
    precondition(index["folder"]?.canExtract == true && index["folder"]?.isDirectory == true)
    let normal = try await ArchivePreparedPreview.prepare(archive, entry: index["folder/sub"]!, password: nil)
    precondition(normal.data == child)

    let original = Data(repeating: 65, count: 2_048)
    try original.write(to: work.appendingPathComponent("tail.txt"))
    try add("verified.zip", ["tail.txt"])
    let zip = work.appendingPathComponent("verified.zip")
    let listed = try await ArchiveReader.list(zip)
    let inspected = await ArchiveEditor.inspect(zip, listed: listed, stamp: try ArchiveEditor.Stamp(zip), encoding: .automatic)
    guard let editor = inspected.editor, let entry = inspected.entries.first, entry.crc != nil else {
        fatalError("ZIP was not reconciled")
    }

    // Count decoder probes rather than timing a ZIP scan. A wrong CRC on a full
    // read must retry through libarchive. A clipped prefix has no whole-file CRC.
    func samples(_ entry: ArchiveEntry, keeping length: Int) async throws -> Int {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let data = try await ArchiveBrowserService.preview(zip, entry: entry, verifiedZIP: editor) { prefix in
            calls.withLock { $0 += 1 }
            precondition(prefix == original.prefix(ArchiveByteStream.Preview.sampleSize))
            return length
        }
        precondition(data == original.prefix(length))
        return calls.withLock { $0 }
    }
    let full = try await samples(entry, keeping: original.count)
    let clipped = try await samples(entry, keeping: ArchiveByteStream.Preview.sampleSize)
    precondition(full == 1 && clipped == 1)
    var mismatch = entry
    mismatch.crc = entry.crc == "00000000" ? "FFFFFFFF" : "00000000"
    let retried = try await samples(mismatch, keeping: original.count)
    precondition(retried == 2)
    let stale = ArchiveEntry(path: entry.path, size: entry.size + 1, isDirectory: false, crc: entry.crc)
    do {
        _ = try await samples(stale, keeping: original.count + 1)
        fatalError("accepted unexpected EOF as a clipped prefix")
    } catch ArchiveReadError.entryUnavailable {}
}
