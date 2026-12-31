import Foundation

struct ArchiveEntry: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let size: Int64
    let isDirectory: Bool
    var isLink = false
    var encrypted = false
    var hasResourceFork = false
    var modifiedDate: Date? = nil
    var createdDate: Date? = nil

    var packedSize: Int64?
    var crc: String?
    var block: String?

    var normalizedPath: String {
        var result = path[...]
        while result.hasPrefix("./") { result.removeFirst(2) }
        while result.hasSuffix("/") { result.removeLast() }
        return String(result)
    }
    var name: String { normalizedPath.components(separatedBy: "/").last ?? path }
    var parent: String { normalizedPath.components(separatedBy: "/").dropLast().joined(separator: "/") }
    var canPreview: Bool { !isDirectory && canExtract }
    var canExtract: Bool {
        !isLink && !normalizedPath.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains("\0")
            && !normalizedPath.components(separatedBy: "/").contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    }

    /// Fill implicit parent directories and mark ambiguous paths as unavailable
    /// for editing, preview and drag extraction.
    static func directoryEntries(_ listed: [ArchiveEntry]) throws -> [ArchiveEntry] {
        var nodes: [String: ArchiveEntry] = [:]
        for entry in listed {
            try Task.checkCancellation()
            let path = entry.normalizedPath
            guard !path.isEmpty else { continue }
            if var duplicate = nodes[path] {
                duplicate.isLink = true
                nodes[path] = duplicate
            } else { nodes[path] = entry }
        }
        for entry in Array(nodes.values) {
            try Task.checkCancellation()
            let parts = entry.normalizedPath.components(separatedBy: "/")
            guard parts.count <= 256 else { throw ArchiveReadError.listingTooLarge }
            guard !parts.contains(".."), !parts.contains("") else { continue }
            var path = ""
            for part in parts.dropLast() {
                path = path.isEmpty ? part : path + "/" + part
                if nodes[path] == nil {
                    guard nodes.count < 100_000 else { throw ArchiveReadError.listingTooLarge }
                    nodes[path] = ArchiveEntry(path: path, size: 0, isDirectory: true)
                }
            }
        }
        return Array(nodes.values)
    }

    /// A selected folder covers its descendants, even in flat search results.
    static func selection(_ selection: [ArchiveEntry]?, in listed: [ArchiveEntry]) throws
        -> (roots: [ArchiveEntry], entries: [ArchiveEntry]) {
        let entries = try directoryEntries(listed)
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.normalizedPath, $0) })
        let requested = selection ?? entries.filter { $0.parent.isEmpty }
        guard !requested.isEmpty || selection == nil else { throw ArchiveReadError.extractionUnavailable }
        let paths = Set(requested.map(\.normalizedPath))
        var roots: [ArchiveEntry] = []
        var seen = Set<String>()
        for item in requested {
            try Task.checkCancellation()
            guard let current = byPath[item.normalizedPath], current.isDirectory == item.isDirectory,
                  current.canExtract else { throw ArchiveReadError.extractionUnavailable }
            if seen.insert(current.normalizedPath).inserted && !hasAncestor(current, in: paths) {
                roots.append(current)
            }
        }
        let result = selection == nil ? entries : entries.filter {
            paths.contains($0.normalizedPath) || hasAncestor($0, in: paths)
        }
        var names = Set<String>()
        for entry in result {
            try Task.checkCancellation()
            guard entry.canExtract,
                  names.insert(entry.normalizedPath.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw ArchiveReadError.extractionUnavailable
            }
            var parent = entry.parent
            while !parent.isEmpty {
                guard let ancestor = byPath[parent], ancestor.isDirectory, ancestor.canExtract else {
                    throw ArchiveReadError.extractionUnavailable
                }
                parent = ancestor.parent
            }
        }
        return (roots, result)
    }

    private static func hasAncestor(_ entry: ArchiveEntry, in paths: Set<String>) -> Bool {
        var path = entry.normalizedPath
        while let slash = path.lastIndex(of: "/") {
            path.removeSubrange(slash...)
            if paths.contains(path) { return true }
        }
        return false
    }
}
