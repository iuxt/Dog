import Foundation

/// Only the items shown in this confirmation may be removed by the pending edit.
struct ArchiveOverwriteRequest: Identifiable, Sendable {
    struct Conflict: Identifiable, Sendable {
        var id: String { original.normalizedPath }
        let original: ArchiveEntry
        let incoming: ArchiveEntry
        let originalFiles: Int
        let incomingFiles: Int
        let removedFiles: Int
    }

    let id = UUID()
    let change: ArchiveEditor.Change
    let conflicts: [Conflict]
    let confirmedSources: [URL: ArchiveEditor.ImportSource]

    var addedCount: Int {
        if case .add(let urls, _) = change { return urls.count - conflicts.count }
        return 0
    }

    // Use the unfiltered tree. A search can hide both a sibling and its descendants.
    static func prepare(_ change: ArchiveEditor.Change, in index: ArchiveBrowserIndex,
                        editor: ArchiveEditor) async throws -> Self? {
        var sources: [URL: ArchiveEditor.ImportSource] = [:]
        var conflicts: [Conflict] = []
        switch change {
        case .add(let urls, let folder):
            var inputs: [String: URL] = [:]
            for url in urls {
                try Task.checkCancellation()
                let name = url.lastPathComponent
                guard ArchiveEditor.validName(name, allowLineBreaks: true) else { throw ArchiveEditor.Failure.invalidName }
                guard !folder.isEmpty || !editor.isHiddenMetadataDirectory(name) else { throw ConflictError.metadata }
                guard inputs.updateValue(url, forKey: name.lowercased()) == nil else {
                    throw ConflictError.duplicateInput(name)
                }
            }
            for entry in index.children[folder] ?? [] {
                try Task.checkCancellation()
                guard let url = inputs[entry.name.lowercased()] else { continue }
                let source = try ArchiveEditor.ImportSource(url, archive: editor.stamp)
                sources[url] = source
                let incoming = try Contents(url, snapshot: source.snapshot)
                conflicts.append(try Contents(entry, in: index).compare(with: incoming))
            }
        case .rename(let item, let name):
            guard ArchiveEditor.validName(name) else { throw ArchiveEditor.Failure.invalidName }
            let target = name.lowercased()
            guard !item.parent.isEmpty || !editor.isHiddenMetadataDirectory(name) else { throw ConflictError.metadata }
            guard let entry = index.children[item.parent]?.first(where: {
                $0.id != item.id && $0.name.lowercased() == target
            }) else { return nil }
            let incoming = try Contents(item, in: index)
            conflicts.append(try Contents(entry, in: index).compare(with: incoming))
        case .delete, .replace: return nil
        }
        guard !conflicts.isEmpty else { return nil }
        return Self(change: change, conflicts: conflicts, confirmedSources: sources)
    }

    private enum ConflictError: LocalizedError {
        case duplicateInput(String), metadata
        var errorDescription: String? {
            switch self {
            case .duplicateInput(let name): "本次添加的多个项目都叫“\(name)”，请先重命名。"
            case .metadata: "“__MACOSX”用于存放压缩包的 Mac 元数据，请使用其他名称。"
            }
        }
    }

    /// Compare relative paths, not the difference in file counts. An equally
    /// sized incoming folder can still remove every file in the old one.
    private struct Contents {
        let entry: ArchiveEntry
        var files = Set<String>()
        var bytes: Int64 = 0

        init(_ item: ArchiveEntry, in index: ArchiveBrowserIndex) throws {
            entry = item
            guard item.isDirectory else { return }
            let prefix = item.normalizedPath.count + 1
            var pending = [item]
            while let folder = pending.popLast() {
                for child in index.children[folder.normalizedPath] ?? [] {
                    try Task.checkCancellation()
                    if child.isDirectory { pending.append(child) }
                    else { try addFile(child.normalizedPath.dropFirst(prefix), size: child.size) }
                }
            }
        }

        init(_ url: URL, snapshot: FileDeletionSnapshot) throws {
            guard let info = snapshot.nodes[url] else { throw ArchiveEditor.Failure.invalidSource }
            let date = Date(timeIntervalSince1970: TimeInterval(info.modifiedSeconds))
            entry = ArchiveEntry(path: url.lastPathComponent, size: info.size, isDirectory: info.isDirectory, modifiedDate: date)
            guard info.isDirectory else { return }
            let prefix = url.path.count + 1
            for (file, node) in snapshot.nodes where node.isRegularFile {
                try Task.checkCancellation()
                try addFile(file.path.dropFirst(prefix), size: node.size)
            }
        }

        mutating func addFile(_ path: Substring, size: Int64) throws {
            let sum = bytes.addingReportingOverflow(size)
            guard !sum.overflow, size >= 0 else { throw ArchiveReadError.listingTooLarge }
            bytes = sum.partialValue
            files.insert(path.lowercased())
        }

        var summary: ArchiveEntry {
            guard entry.isDirectory else { return entry }
            return ArchiveEntry(path: entry.path, size: bytes, isDirectory: true)
        }

        func compare(with incoming: Self) -> Conflict {
            Conflict(original: summary, incoming: incoming.summary, originalFiles: files.count,
                     incomingFiles: incoming.files.count, removedFiles: files.subtracting(incoming.files).count)
        }
    }
}
