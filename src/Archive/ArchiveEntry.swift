import Foundation

struct ArchiveEntry: Identifiable, Equatable, Sendable {
    var id: String { path }
    var path: String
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
        guard path.hasPrefix("./") || path.hasSuffix("/") else { return path }
        var result = path[...]
        while result.hasPrefix("./") { result.removeFirst(2) }
        while result.hasSuffix("/") { result.removeLast() }
        return String(result)
    }
    var name: String { normalizedPath.components(separatedBy: "/").last ?? path }
    var parent: String { normalizedPath.components(separatedBy: "/").dropLast().joined(separator: "/") }
    var canPreview: Bool { !isDirectory && canExtract }
    var canExtract: Bool {
        let normalized = normalizedPath
        return !isLink && !normalized.isEmpty && !path.hasPrefix("/") && !path.utf8.contains(UInt8(ascii: "\\")) && !path.utf8.contains(0)
            && !normalized.components(separatedBy: "/").contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    }

    /// Fill implicit parent directories and mark ambiguous paths as unavailable
    /// for editing, preview and drag extraction.
    static func directoryEntries(_ listed: [ArchiveEntry]) throws -> [ArchiveEntry] {
        // Preserve the archive order. A naturally ordered listing then needs
        // only a linear pass through the browser's stable sort.
        var positions = Dictionary<String, Int>(minimumCapacity: listed.count)
        var nodes: [ArchiveEntry] = []
        nodes.reserveCapacity(listed.count)
        for entry in listed {
            try Task.checkCancellation()
            let path = entry.normalizedPath
            guard !path.isEmpty else { continue }
            if let i = positions[path] {
                nodes[i].isLink = true
            } else {
                positions[path] = nodes.count
                nodes.append(entry)
            }
        }
        // Only original entries need scanning, even as we append missing parents.
        for i in nodes.indices {
            try Task.checkCancellation()
            let parts = nodes[i].normalizedPath.components(separatedBy: "/")
            guard parts.count <= 256 else { throw ArchiveReadError.listingTooLarge }
            let addParents = !parts.contains("..") && !parts.contains("")
            var path = ""
            for part in parts.dropLast() {
                guard !part.isEmpty, part != ".." else { break }
                path = path.isEmpty ? part : path + "/" + part
                if let parent = positions[path] {
                    // 7zz selects descendants even for a literal filename. A
                    // file also used as a parent is ambiguous just like a duplicate.
                    if !nodes[parent].isDirectory { nodes[parent].isLink = true }
                } else if addParents {
                    guard nodes.count < 100_000 else { throw ArchiveReadError.listingTooLarge }
                    positions[path] = nodes.count
                    nodes.append(ArchiveEntry(path: path, size: 0, isDirectory: true))
                }
            }
        }
        return nodes
    }

    /// A selected folder covers its descendants, even in flat search results.
    static func selection(_ selection: [ArchiveEntry]?, in listed: [ArchiveEntry]) throws
        -> (roots: [ArchiveEntry], entries: [ArchiveEntry]) {
        let entries = try directoryEntries(listed)
        let byPath = Dictionary(uniqueKeysWithValues: entries.indices.lazy.map { (entries[$0].normalizedPath, $0) })
        let requested = selection ?? entries.filter { $0.parent.isEmpty }
        guard !requested.isEmpty || selection == nil else { throw ArchiveReadError.extractionUnavailable }
        let paths = Set(requested.map(\.normalizedPath))
        var roots: [ArchiveEntry] = []
        var seen = Set<String>()
        for item in requested {
            try Task.checkCancellation()
            guard let i = byPath[item.normalizedPath] else { throw ArchiveReadError.extractionUnavailable }
            let current = entries[i]
            guard current.isDirectory == item.isDirectory, current.canExtract else { throw ArchiveReadError.extractionUnavailable }
            if seen.insert(current.normalizedPath).inserted && !hasAncestor(current, in: paths) {
                roots.append(current)
            }
        }
        let result = selection == nil ? entries : entries.filter {
            paths.contains($0.normalizedPath) || hasAncestor($0, in: paths)
        }
        var names = Set<String>(minimumCapacity: result.count)
        var checkedParents = Set<String>()
        for entry in result {
            try Task.checkCancellation()
            guard entry.canExtract,
                  names.insert(entry.normalizedPath.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw ArchiveReadError.extractionUnavailable
            }
            var parent = entry.parent
            // Siblings share the entire parent chain. A previous walk either
            // validated every ancestor or already threw.
            while !parent.isEmpty && checkedParents.insert(parent).inserted {
                guard let i = byPath[parent], entries[i].isDirectory, entries[i].canExtract else {
                    throw ArchiveReadError.extractionUnavailable
                }
                parent = entries[i].parent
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
