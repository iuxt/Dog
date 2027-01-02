import Foundation
import UniformTypeIdentifiers

extension ArchiveEntry {
    // The visible rows and the background sort must use the same localized label.
    // NSCache is thread-safe and bounds the number of distinct extensions we keep.
    private static let kindNames: NSCache<NSString, NSString> = {
        let names = NSCache<NSString, NSString>()
        names.countLimit = 512
        return names
    }()

    var kindDescription: String {
        if isLink { return "链接" }
        if isDirectory { return "文件夹" }
        let ext = (normalizedPath as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return "文件" }
        if let name = Self.kindNames.object(forKey: ext as NSString) { return name as String }
        let name = UTType(filenameExtension: ext)?.localizedDescription ?? ext.uppercased()
        Self.kindNames.setObject(name as NSString, forKey: ext as NSString)
        return name
    }
}

enum ArchiveEntryFilter: String, CaseIterable, Sendable {
    case all = "全部", files = "文件", folders = "文件夹"

    func includes(_ entry: ArchiveEntry) -> Bool {
        switch self {
        case .all: true
        case .files: !entry.isDirectory
        case .folders: entry.isDirectory
        }
    }
}

/// One immutable tree per query/sort change; selection and preview updates reuse it.
struct ArchiveBrowserOutline: Sendable {
    let id = UUID()
    var roots: [ArchiveEntry] = []
    var children: [String: [ArchiveEntry]] = [:]
}

/// Built once off the UI thread. Folder navigation and selection are dictionary
/// lookups; preview updates never rescan or sort the archive directory.
struct ArchiveBrowserIndex: Sendable {
    private(set) var entries: [ArchiveEntry]
    private let positions: [String: Int]
    let children: [String: [ArchiveEntry]]
    private let searchPaths: [String]

    init() {
        entries = []; positions = [:]; children = [:]; searchPaths = []
    }

    private init(entries: [ArchiveEntry], positions: [String: Int],
                 children: [String: [ArchiveEntry]], searchPaths: [String]) {
        self.entries = entries; self.positions = positions
        self.children = children; self.searchPaths = searchPaths
    }

    subscript(id: String) -> ArchiveEntry? { positions[id].map { entries[$0] } }

    // The outline keeps its original nodes. Visible cells resolve extra ZIP
    // metadata by ID, so inspection does not rebuild or collapse the tree.
    func applyingMetadata(_ inspected: [ArchiveEntry]) async throws -> Self {
        var result = self
        for entry in inspected {
            try Task.checkCancellation()
            guard let i = positions[entry.id] else { continue }
            result.entries[i].packedSize = entry.packedSize
            result.entries[i].encrypted = entry.encrypted
            result.entries[i].crc = entry.crc
        }
        return result
    }

    static func build(_ listed: [ArchiveEntry]) async throws -> Self {
        let entries = try ArchiveEntry.directoryEntries(listed)
        var named = entries.map { entry in
            let path = entry.normalizedPath
            let parts = path.components(separatedBy: "/")
            return (entry: entry, name: parts.last ?? entry.path, path: path,
                    parent: parts.dropLast().joined(separator: "/"))
        }
        try Task.checkCancellation()
        try named.sort {
            try Task.checkCancellation()
            if $0.entry.isDirectory != $1.entry.isDirectory { return $0.entry.isDirectory }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
        var children: [String: [ArchiveEntry]] = [:]
        var positions = Dictionary<String, Int>(minimumCapacity: named.count)
        for (i, item) in named.enumerated() {
            try Task.checkCancellation()
            children[item.parent, default: []].append(item.entry)
            positions[item.entry.id] = i
        }
        return Self(entries: named.map(\.entry), positions: positions, children: children,
                    searchPaths: named.map(\.path))
    }

    func search(_ query: String, filter: ArchiveEntryFilter = .all) async throws -> [ArchiveEntry] {
        if query.isEmpty { return filter == .all ? entries : entries.filter(filter.includes) }
        if entries.count < 8_192 { return try matches(query, filter, in: entries.indices) }

        // Preserve natural order even if a later chunk finishes first.
        let chunkSize = (entries.count + 3) / 4
        return try await withThrowingTaskGroup(of: (Int, [ArchiveEntry]).self) { group in
            for start in stride(from: 0, to: entries.count, by: chunkSize) {
                let range = start..<min(start + chunkSize, entries.count)
                group.addTask { (start, try matches(query, filter, in: range)) }
            }
            var chunks: [(Int, [ArchiveEntry])] = []
            for try await chunk in group { chunks.append(chunk) }
            return chunks.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        }
    }

    private func matches(_ query: String, _ filter: ArchiveEntryFilter, in range: Range<Int>) throws -> [ArchiveEntry] {
        var result: [ArchiveEntry] = []
        for i in range {
            try Task.checkCancellation()
            if filter.includes(entries[i]), (searchPaths[i] as NSString).localizedStandardContains(query) {
                result.append(entries[i])
            }
        }
        return result
    }

    func outline(folder: String, query: String, filter: ArchiveEntryFilter,
                 sortOrder: [ArchiveEntrySortComparator]) async throws -> ArchiveBrowserOutline {
        let defaultOrder = ArchiveEntrySortComparator.isDefault(sortOrder)
        if !query.isEmpty || filter != .all {
            let matches = try await search(query, filter: filter)
            let roots = defaultOrder ? matches : try Self.sorted(matches, using: sortOrder)
            return ArchiveBrowserOutline(roots: roots)
        }
        if defaultOrder {
            return ArchiveBrowserOutline(roots: children[folder] ?? [], children: children)
        }
        var sortedChildren: [String: [ArchiveEntry]] = [:]
        for (path, items) in children {
            try Task.checkCancellation()
            // The search path above already reads the enriched entries.
            let entries = sortOrder.first?.field == .packed ? items.map { self[$0.id] ?? $0 } : items
            sortedChildren[path] = try Self.sorted(entries, using: sortOrder)
        }
        return ArchiveBrowserOutline(roots: sortedChildren[folder] ?? [], children: sortedChildren)
    }

    // Both the child arrays and filtered matches already use natural name
    // and path order. Stable sorting preserves that tie-break for free.
    private static func sorted(_ entries: [ArchiveEntry], using sortOrder: [ArchiveEntrySortComparator]) throws -> [ArchiveEntry] {
        try Task.checkCancellation()
        guard let primary = sortOrder.first else { return entries }
        // Resolve UTTypes once per row, never in the comparison loop.
        let kinds = primary.field == .kind ? try entries.map { entry in
            try Task.checkCancellation()
            return entry.kindDescription
        } : nil
        let order = try entries.indices.sorted {
            try Task.checkCancellation()
            if let kinds, entries[$0].isDirectory == entries[$1].isDirectory {
                return primary.ordered(kinds[$0].localizedStandardCompare(kinds[$1])) == .orderedAscending
            }
            return primary.compare(entries[$0], entries[$1]) == .orderedAscending
        }
        return order.map { entries[$0] }
    }
}

/// Keep folders first and unavailable metadata last in either direction.
/// Equal values keep the input order.
struct ArchiveEntrySortComparator: SortComparator, Sendable {
    enum Field: String, CaseIterable, Sendable { case name, modified, kind, size, packed, created }
    var field: Field = .name
    var order: SortOrder = .forward

    static func isDefault(_ sortOrder: [Self]) -> Bool {
        sortOrder.isEmpty || sortOrder == [Self()]
    }

    func compare(_ lhs: ArchiveEntry, _ rhs: ArchiveEntry) -> ComparisonResult {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory ? .orderedAscending : .orderedDescending }
        let result: ComparisonResult
        switch field {
        case .name: result = ordered(lhs.name.localizedStandardCompare(rhs.name))
        case .kind: result = ordered(lhs.kindDescription.localizedStandardCompare(rhs.kindDescription))
        case .size: result = compareValues(lhs.isDirectory ? nil : lhs.size, rhs.isDirectory ? nil : rhs.size)
        case .packed: result = compareValues(lhs.isDirectory ? nil : lhs.packedSize, rhs.isDirectory ? nil : rhs.packedSize)
        case .modified: result = compareValues(lhs.modifiedDate, rhs.modifiedDate)
        case .created: result = compareValues(lhs.createdDate, rhs.createdDate)
        }
        return result
    }

    private func compareValues<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (lhs?, rhs?): ordered(lhs == rhs ? .orderedSame : lhs < rhs ? .orderedAscending : .orderedDescending)
        case (nil, nil): .orderedSame
        case (nil, _): .orderedDescending
        case (_, nil): .orderedAscending
        }
    }

    fileprivate func ordered(_ result: ComparisonResult) -> ComparisonResult {
        guard order == .reverse else { return result }
        switch result {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }
}
