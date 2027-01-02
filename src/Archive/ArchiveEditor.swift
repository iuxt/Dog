import Darwin
import Foundation
import zlib

/// A writable session is tied to the exact file that supplied the visible directory.
struct ArchiveEditor: Sendable {
    typealias Stamp = FileDeletionSnapshot.Fingerprint

    enum Change: Sendable {
        case delete([ArchiveEntry])
        case rename(ArchiveEntry, String)
        case replace(ArchiveEntry, URL)
        case add([URL], to: String)
    }

    enum Failure: LocalizedError {
        case readOnly, changed, invalidName, conflict, verification, invalidSource, sourceChanged, unsupportedResourceFork

        var errorDescription: String? {
            switch self {
            case .readOnly: "只能编辑可写、未加密且路径明确的单卷 ZIP 或 7Z 压缩包。"
            case .changed: "压缩包已更改，请刷新后再编辑。"
            case .invalidName: "请输入有效的文件名。"
            case .conflict: "压缩包中已有同名项目。"
            case .verification: "未能校验修改后的压缩包，已保留原文件。"
            case .invalidSource: "请选择普通文件或文件夹，不能包含链接或当前压缩包。"
            case .sourceChanged: "复制期间源文件已变化，请重试。原压缩包未改变。"
            case .unsupportedResourceFork: "编辑 ZIP 或 7Z 时无法保留所选文件的 Mac 资源分支，已停止操作，原压缩包未改变。"
            }
        }
    }

    let url: URL
    let stamp: Stamp
    private let hasMacMetadata: Bool

    func isHiddenMetadataDirectory(_ name: String) -> Bool {
        hasMacMetadata && name.lowercased() == "__macosx"
    }

    // macOS hides AppleDouble sidecars when reading ZIPs. Recognize only
    // metadata attached to a visible entry, never arbitrary hidden payloads.
    private static func isMetadata(_ path: String) -> Bool {
        path == "__MACOSX" || path.hasPrefix("__MACOSX/")
    }

    private static func sidecar(_ path: String) -> String {
        let prefix = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
        return "__MACOSX/" + prefix + "._" + path.dropFirst(prefix.count)
    }

    private static func checkMetadata(_ hidden: [String: ArchiveEntry], visible: [ArchiveEntry]) throws {
        guard !hidden.isEmpty else { return }
        guard !visible.contains(where: { isMetadata($0.normalizedPath) }) else { throw Failure.readOnly }
        let allowed = Set(visible.map { sidecar($0.normalizedPath) })
        for (path, item) in hidden {
            guard isMetadata(path), item.isDirectory || allowed.contains(path) else { throw Failure.readOnly }
        }
    }

    /// Obtain the literal names used by 7-Zip, including ZIP compression metadata.
    static func editListing(_ url: URL, progress: ArchiveProgress) throws -> [ArchiveEntry] {
        guard let format = ArchiveFormat.suffix(for: url), ["zip", "7z"].contains(format) else {
            throw Failure.readOnly
        }
        let data = try SevenZip.capture(url: url, arguments: ["l", "-t" + format, "-slt", "-ba", "-sccUTF-8", "-bd", "--", url.path],
                                        password: nil, progress: progress)
        if format == "7z" {
            return try ArchiveReader.sevenZipEntries(data, at: url, password: nil, progress: progress)
        }
        guard let listing = String(data: data, encoding: .utf8) else { throw ArchiveReadError.invalidListing }
        return try ArchiveReader.parseSevenZipListing(listing)
    }

    /// Keep the system reader's spelling for preview and extraction. Only enable
    /// editing when the browser and the update tool agree about the directory.
    static func inspect(_ url: URL, listed: [ArchiveEntry], stamp: Stamp?, encoding: ArchiveNameEncoding,
                        progress: ArchiveProgress = ArchiveProgress()) async -> (entries: [ArchiveEntry], editor: Self?) {
        guard let stamp, ["zip", "7z"].contains(ArchiveFormat.suffix(for: url)), encoding == .automatic else {
            return (listed, nil)
        }
        return await withTaskCancellationHandler {
            var entries = listed
            do {
                let raw = url.pathExtension.lowercased() == "zip"
                    ? try Self.editListing(url, progress: progress) : listed
                var details = Dictionary<String, Int>(minimumCapacity: raw.count)
                for i in raw.indices {
                    try Task.checkCancellation()
                    guard details.updateValue(i, forKey: raw[i].normalizedPath) == nil else { throw Failure.readOnly }
                }
                for i in entries.indices {
                    try Task.checkCancellation()
                    guard let j = details.removeValue(forKey: entries[i].normalizedPath) else { throw Failure.readOnly }
                    let info = raw[j]
                    guard info.size == entries[i].size, info.isDirectory == entries[i].isDirectory else { throw Failure.readOnly }
                    // A ZIP preview may use the helper only for the exact spelling
                    // it listed. Canonically equivalent names can differ in bytes.
                    if entries[i].path.utf8.elementsEqual(info.path.utf8) { entries[i].crc = info.crc }
                    entries[i].packedSize = info.packedSize
                    entries[i].encrypted = entries[i].encrypted || info.encrypted
                }
                try checkMetadata(details.mapValues { raw[$0] }, visible: entries)
                guard stamp.isRegularFile, stamp.links == 1, stamp.mode & 0o222 != 0,
                      FileManager.default.isWritableFile(atPath: url.path),
                      FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path),
                      try Stamp(url) == stamp,
                      entries.allSatisfy({ !$0.hasResourceFork && !$0.encrypted && $0.canExtract }) else { throw Failure.readOnly }
                try validate(raw)
                return (entries, Self(url: url, stamp: stamp, hasMacMetadata: !details.isEmpty))
            } catch {
                return (entries, nil)
            }
        } onCancel: { progress.cancel() }
    }

    private static func validate(_ entries: [ArchiveEntry]) throws {
        var paths = Set<String>()
        for entry in entries {
            try Task.checkCancellation()
            guard entry.canExtract, !entry.encrypted, entry.path == entry.normalizedPath,
                  paths.insert(entry.path.lowercased()).inserted else { throw Failure.readOnly }
        }
        _ = try ArchiveEntry.selection(nil, in: entries)
    }

    static func validName(_ name: String, allowLineBreaks: Bool = false) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
            && (allowLineBreaks || !name.contains(where: \.isNewline))
    }

    func apply(_ change: Change, backup: Bool, overwriting: [ArchiveEntry] = [],
               confirmedSources: [URL: ImportSource] = [:], progress: ArchiveProgress = ArchiveProgress()) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let fm = FileManager.default
            let parent = url.deletingLastPathComponent()
            let work = parent.appendingPathComponent(".dog-edit-\(UUID())", isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: work) }
            let staged = work.appendingPathComponent("edited." + url.pathExtension)
            guard try Stamp(url) == stamp else { throw Failure.changed }
            try fm.copyItem(at: url, to: staged)
            let original = try Self.editListing(staged, progress: progress)
            try Self.validate(original)
            let tree = try ArchiveEntry.directoryEntries(original)
            var expected = Dictionary(uniqueKeysWithValues: original.map { ($0.path, $0) })
            let all = Dictionary(uniqueKeysWithValues: tree.map { ($0.normalizedPath, $0) })
            let names = Set(all.keys.map { $0.lowercased() })
            func require(_ item: ArchiveEntry) throws -> ArchiveEntry {
                guard let entry = all[item.normalizedPath], entry.isDirectory == item.isDirectory else { throw Failure.changed }
                guard !hasMacMetadata || !Self.isMetadata(entry.path) else { throw Failure.conflict }
                return entry
            }
            func relatedPaths(_ entry: ArchiveEntry) -> [String] {
                guard hasMacMetadata else { return [entry.path] }
                // The mirror of “._name” can also be the sidecar of a sibling
                // named “name”. Only claim a sidecar file or a mirrored folder.
                var paths = [entry.path]
                if let sidecar = all[Self.sidecar(entry.path)], !sidecar.isDirectory { paths.append(sidecar.path) }
                if entry.isDirectory, let mirror = all["__MACOSX/" + entry.path], mirror.isDirectory { paths.append(mirror.path) }
                return paths
            }
            func run(_ command: String, _ paths: [String]) throws {
                try Task.checkCancellation()
                guard !paths.isEmpty else { throw Failure.invalidName }
                var args = [command, "-t" + url.pathExtension.lowercased(), "-y", "-spd", "-ssc", "-scsUTF-8",
                            "-bd", "-bb0", staged.path]
                if paths.contains(where: { $0.utf8.contains(10) || $0.utf8.contains(13) }) {
                    // Newlines require argv. Never let Process change the spelling
                    // of an existing name or reorder source/target rename pairs.
                    guard paths.allSatisfy({ $0.utf8.elementsEqual($0.decomposedStringWithCanonicalMapping.utf8) }),
                          paths.reduce(0, { $0 + $1.utf8.count + 16 }) <= 64 * 1024 else {
                        throw ArchiveReadError.unrepresentableName
                    }
                    args += ["--"] + paths
                } else {
                    let list = work.appendingPathComponent("names")
                    var records = Data()
                    for path in paths { records.append(try SevenZip.listRecord(path)) }
                    try records.write(to: list)
                    args.append("@" + list.path)
                }
                try ArchiveService.run(executable: SevenZip.executableURL(), arguments: args,
                                       directory: inputs, password: nil, progress: progress)
            }
            let inputs = work.appendingPathComponent("input", isDirectory: true)
            try fm.createDirectory(at: inputs, withIntermediateDirectories: false)
            func remove(_ selection: [ArchiveEntry]) throws {
                let targets = try selection.flatMap { relatedPaths(try require($0)) }.compactMap { all[$0] }
                let plan = try ArchiveEntry.selection(targets, in: original)
                for entry in plan.entries { expected[entry.normalizedPath] = nil }
                try run("d", plan.roots.map(\.normalizedPath))
            }
            // Delete only the exact roots confirmed for this archive. Duplicate
            // inputs must never authorize replacing one another.
            func removeConflicts(at paths: [String]) throws {
                let requested = Set(paths.map { $0.lowercased() })
                var conflicts = names.intersection(requested)
                guard requested.count == paths.count, conflicts.count == overwriting.count else { throw Failure.conflict }
                for item in overwriting {
                    guard all[item.normalizedPath]?.isDirectory == item.isDirectory,
                          conflicts.remove(item.normalizedPath.lowercased()) != nil else { throw Failure.conflict }
                }
                if !overwriting.isEmpty { try remove(overwriting) }
            }
            switch change {
            case .delete(let selection):
                guard overwriting.isEmpty else { throw Failure.conflict }
                try remove(selection)
            case .rename(let item, let name):
                guard Self.validName(name) else { throw Failure.invalidName }
                let from = try require(item)
                let path = from.parent.isEmpty ? name : from.parent + "/" + name
                try removeConflicts(at: path.lowercased() == from.path.lowercased() ? [] : [path])
                var pairs = [String]()
                for source in relatedPaths(from) {
                    let target = source == from.path ? path :
                        (source == Self.sidecar(from.path) ? Self.sidecar(path) : "__MACOSX/" + path)
                    for entry in original where entry.path == source || entry.path.hasPrefix(source + "/") {
                        expected[entry.path] = nil
                        expected[target + entry.path.dropFirst(source.count)] = entry
                    }
                    pairs += [source, target]
                }
                try run("rn", pairs)
            case .replace(let item, let source):
                guard overwriting.isEmpty else { throw Failure.conflict }
                let target = try require(item)
                guard !target.isDirectory, try Stamp(source).isRegularFile else { throw Failure.invalidSource }
                let path = target.path.decomposedStringWithCanonicalMapping
                try stage(source, as: path, in: inputs, expected: &expected)
                // Delete first so matching size and modification time cannot skip replacement.
                let removed = relatedPaths(target)
                for metadata in removed.dropFirst() { expected[metadata] = nil }
                try run("d", removed)
                try run("a", [path])
            case .add(let urls, let folder):
                guard folder.isEmpty || all[folder]?.isDirectory == true else { throw Failure.changed }
                guard !hasMacMetadata || !Self.isMetadata(folder) else { throw Failure.conflict }
                let paths = try urls.map { source in
                    let name = source.lastPathComponent
                    guard Self.validName(name, allowLineBreaks: true) else { throw Failure.invalidName }
                    return (folder.isEmpty ? name : folder + "/" + name).decomposedStringWithCanonicalMapping
                }
                try removeConflicts(at: paths)
                for (source, path) in zip(urls, paths) {
                    let confirmed = confirmedSources[source]
                    if !confirmedSources.isEmpty, confirmed == nil, names.contains(path.lowercased()) { throw Failure.sourceChanged }
                    try stage(source, as: path, in: inputs, expected: &expected, confirmed: confirmed)
                }
                try run("a", paths)
            }
            try ArchiveService.testArchive(at: staged, operation: .extract, progress: progress)
            let result = try Self.editListing(staged, progress: progress)
            try Self.validate(result)
            for entry in result {
                guard let wanted = expected.removeValue(forKey: entry.path), wanted.size == entry.size,
                      wanted.isDirectory == entry.isDirectory,
                      entry.isDirectory || entry.size == 0 || (wanted.crc != nil && wanted.crc == entry.crc) else {
                    throw Failure.verification
                }
            }
            guard expected.isEmpty else { throw Failure.verification }
            if staged.pathExtension.lowercased() == "zip" {
                let visible = try SystemArchiveReader.list(staged)
                var remaining = Dictionary(uniqueKeysWithValues: result.map { ($0.path, $0) })
                for entry in visible {
                    guard let match = remaining.removeValue(forKey: entry.normalizedPath),
                          match.size == entry.size, match.isDirectory == entry.isDirectory else { throw Failure.verification }
                }
                guard hasMacMetadata || remaining.isEmpty else { throw Failure.verification }
                try Self.checkMetadata(remaining, visible: visible)
            }
            try publish(staged, backup: backup)
        } onCancel: { progress.cancel() }
    }

    struct ImportSource: Sendable {
        let snapshot: FileDeletionSnapshot
        private let selectedFile: FileDeletionSnapshot.ContentStamp?

        init(_ source: URL, archive: Stamp) throws {
            snapshot = try FileDeletionSnapshot([source], maximumCount: 100_000, maximumPathBytes: 32 * 1_024 * 1_024)
            guard snapshot.nodes.values.allSatisfy({ ($0.isRegularFile || $0.isDirectory) && $0.id != archive.id }) else {
                throw Failure.invalidSource
            }
            // Only a directly selected regular file can tolerate Finder's metadata
            // updates. Keep the full snapshot check for every node of a folder.
            selectedFile = snapshot.nodes[source].flatMap { $0.isRegularFile ? .init(source, file: $0) : nil }
            guard try snapshot.hasNoResourceForks() else { throw Failure.unsupportedResourceFork }
        }

        func verifyUnchanged(stagedCopy: URL? = nil) throws {
            for (url, info) in snapshot.nodes {
                try Task.checkCancellation()
                let current = try Stamp(url)
                if current == info { continue }
                guard let selectedFile, current.mode == info.mode, current.links == info.links,
                      selectedFile.matches(.init(url, file: current)) else { throw Failure.sourceChanged }
                // Resource forks are extended attributes too, and cannot be discarded.
                guard try snapshot.hasNoResourceForks() else { throw Failure.unsupportedResourceFork }
                // A path swapped out and restored during copy can also change only ctime.
                if let stagedCopy {
                    guard try Stamp(stagedCopy).isRegularFile,
                          FileManager.default.contentsEqual(atPath: url.path, andPath: stagedCopy.path) else {
                        throw Failure.sourceChanged
                    }
                }
            }
        }
    }

    private func stage(_ source: URL, as path: String, in directory: URL, expected: inout [String: ArchiveEntry],
                       confirmed: ImportSource? = nil) throws {
        let fm = FileManager.default
        let input = try confirmed ?? ImportSource(source, archive: stamp)
        if let confirmed {
            // Verify the snapshot shown to the user before traversing the source,
            // then check that same snapshot again after copying.
            guard confirmed.snapshot.sources == [source],
                  !confirmed.snapshot.nodes.values.contains(where: { $0.id == stamp.id }) else { throw Failure.invalidSource }
            try confirmed.verifyUnchanged()
        }
        let target = directory.appendingPathComponent(path)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: target)
        try input.verifyUnchanged(stagedCopy: target)
        for (url, info) in input.snapshot.nodes {
            try Task.checkCancellation()
            let name = path + url.path.dropFirst(source.path.count)
            guard !name.contains("\\") else { throw Failure.invalidName }
            if self.url.pathExtension.lowercased() != "7z" && name.contains(where: \.isNewline) {
                throw ArchiveReadError.unrepresentableName
            }
            let file = directory.appendingPathComponent(name)
            let crc = info.isDirectory ? nil : try Self.checksum(file)
            expected[name] = ArchiveEntry(path: name, size: info.isDirectory ? 0 : info.size, isDirectory: info.isDirectory, crc: crc)
        }
    }

    private static func checksum(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var value = crc32(0, nil, 0)
        while let bytes = try file.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            value = bytes.withUnsafeBytes { crc32(value, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
        }
        return String(format: "%08X", UInt32(value))
    }

    private func publish(_ staged: URL, backup: Bool) throws {
        let fm = FileManager.default
        try Task.checkCancellation()
        guard try Stamp(url) == stamp else { throw Failure.changed }
        guard copyfile(url.path, staged.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try fm.setAttributes([.posixPermissions: NSNumber(value: stamp.mode & 0o777)], ofItemAtPath: staged.path)
        if backup {
            let parent = url.deletingLastPathComponent()
            let name = url.deletingPathExtension().lastPathComponent + " (备份)." + url.pathExtension
            let copy = staged.deletingLastPathComponent().appendingPathComponent(name)
            try fm.copyItem(at: url, to: copy)
            _ = try ArchiveService.publishItem(copy, directory: false, in: parent)
        }
        try Task.checkCancellation()
        guard try Stamp(url) == stamp else { throw Failure.changed }
        // Same volume atomic replacement. Never unlink the original before publication.
        guard Darwin.rename(staged.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
