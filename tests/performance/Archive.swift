import Foundation

func benchmarkArchive(entries count: Int) async throws {
    precondition((100...100_000).contains(count) && count.isMultiple(of: 100))
    // Each folder contributes one explicit directory and 99 files.
    // Permute file numbers and sizes so neither sort receives sorted input.
    let folders = count / 100
    var listed: [ArchiveEntry] = []
    listed.reserveCapacity(count)
    for folder in 0..<folders {
        let path = "目录\(folder)"
        listed.append(ArchiveEntry(path: path, size: 0, isDirectory: true))
        for i in 0..<99 {
            let number = i * 37 % 99 + 1
            listed.append(ArchiveEntry(path: "\(path)/报告-\(number).txt",
                                       size: Int64(number * 73 % 99), isDirectory: false))
        }
    }

    let index = try await measure("archive_build") { try await ArchiveBrowserIndex.build(listed) }
    precondition(index.entries.count == count && index.children[""]?.count == folders)
    precondition(index.children["目录0"]?.first?.name == "报告-1.txt")

    for number in [12, 34, 56, 78, 99] {
        let query = "报告-\(number).txt"
        let matches = try await measure("archive_search") { try await index.search(query, filter: .files) }
        precondition(matches.count == folders && matches.allSatisfy { $0.name == query })
    }

    let order = [ArchiveEntrySortComparator(field: .size, order: .reverse)]
    for _ in 0..<5 {
        let tree = try await measure("archive_sort") {
            try await index.outline(folder: "", query: "", filter: .all, sortOrder: order)
        }
        precondition(tree.roots.count == folders && tree.children.count == folders + 1)
        for path in tree.roots {
            let files = tree.children[path.id]
            precondition(files?.count == 99 && files?.first?.size == 98 && files?.last?.size == 0)
        }
    }
}
