import Darwin
import Foundation

/// A selection captured before confirmation, copying, or archiving. Only
/// recorded entries can be removed, and symbolic links are never traversed.
struct FileDeletionSnapshot: Sendable {
    enum Failure: LocalizedError {
        case changed, tooLarge

        var errorDescription: String? {
            switch self {
            case .changed: "处理期间源文件已变化，已停止删除。"
            case .tooLarge: "文件过多或路径过长，无法核对所有源文件。"
            }
        }
    }

    struct FileID: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    struct Fingerprint: Equatable, Sendable {
        let id: FileID
        let mode: mode_t
        let size: off_t
        let links: nlink_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ url: URL) throws {
            var value = stat()
            guard lstat(url.path, &value) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            id = FileID(device: value.st_dev, inode: value.st_ino)
            mode = value.st_mode
            size = value.st_size
            links = value.st_nlink
            modifiedSeconds = value.st_mtimespec.tv_sec
            modifiedNanoseconds = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec
            changedNanoseconds = value.st_ctimespec.tv_nsec
        }

        var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
        var isLink: Bool { mode & S_IFMT == S_IFLNK }
        var isRegularFile: Bool { mode & S_IFMT == S_IFREG }

        func matchesAfterUnlink(_ current: Self) -> Bool {
            id == current.id && mode == current.mode && links > 1 && links - 1 == current.links
                && size == current.size && modifiedSeconds == current.modifiedSeconds
                && modifiedNanoseconds == current.modifiedNanoseconds
        }
    }

    // Finder can update extended attributes (and ctime) without writing file
    // data. Only use this comparison for reads, never for deletion or publication.
    struct ContentStamp: Sendable {
        let file: Fingerprint
        private let generation: Data?

        init(_ url: URL, file: Fingerprint) {
            self.file = file
            // URL caches resource values, including a previously read generation.
            let fresh = URL(fileURLWithPath: url.path, isDirectory: false)
            let values = try? fresh.resourceValues(forKeys: [.generationIdentifierKey])
            generation = values?.generationIdentifier as? Data
        }

        func matches(_ current: Self) -> Bool {
            guard let generation, let other = current.generation else { return file == current.file }
            return generation == other && file.id == current.file.id && file.size == current.file.size
                && file.modifiedSeconds == current.file.modifiedSeconds
                && file.modifiedNanoseconds == current.file.modifiedNanoseconds
        }
    }

    let sources: [URL]
    let nodes: [URL: Fingerprint]
    private let pathBytes: Int

    init(_ sources: [URL], maximumCount: Int = .max, maximumPathBytes: Int = .max) throws {
        self.sources = sources
        var nodes: [URL: Fingerprint] = [:]
        var pending = sources
        var pathBytes = 0
        while let url = pending.popLast() {
            try Task.checkCancellation()
            guard nodes[url] == nil else { continue }
            pathBytes += url.path.utf8.count
            guard nodes.count < maximumCount, pathBytes <= maximumPathBytes else { throw Failure.tooLarge }
            let info = try Fingerprint(url)
            nodes[url] = info
            if info.isDirectory {
                // Keep names relative to the selected spelling, including /var
                // vs /private/var. File URLs from an enumerator may differ.
                pending.append(contentsOf: try FileManager.default.contentsOfDirectory(atPath: url.path)
                    .map { url.appendingPathComponent($0) })
            }
        }
        self.nodes = nodes
        self.pathBytes = pathBytes
    }

    // File size and CRC cover only the data fork. If a resource fork cannot be
    // inspected, neither replacing an archive entry nor deleting its source is safe.
    func hasNoResourceForks() throws -> Bool {
        for (url, info) in nodes where info.isRegularFile {
            try Task.checkCancellation()
            let length = getxattr(url.path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW)
            guard length == 0 || (length == -1 && errno == ENOATTR) else { return false }
        }
        return true
    }

    func removeUnchanged(protectedPaths: Set<[String]>) throws {
        for source in sources {
            let path = source.standardizedFileURL.resolvingSymlinksInPath().pathComponents.map { $0.lowercased() }
            if let protected = protectedPaths.first(where: { $0.map { $0.lowercased() }.starts(with: path) }) {
                throw ArchiveError.protectedDirectory(NSString.path(withComponents: protected))
            }
        }

        // Reject changes anywhere in the selection before removing even one
        // item. Recheck each entry again just before unlinking it.
        do {
            let current = try Self(sources, maximumCount: nodes.count, maximumPathBytes: pathBytes)
            guard current.nodes == nodes else { throw Failure.changed }
        } catch Failure.tooLarge {
            throw Failure.changed
        }

        var hardLinks: [FileID: [URL]] = [:]
        var directories: [(url: URL, depth: Int)] = []
        for (url, expected) in nodes {
            if expected.isDirectory {
                directories.append((url, url.pathComponents.count))
            } else if expected.links > 1 {
                hardLinks[expected.id, default: []].append(url)
            } else {
                try unlinkUnchanged(url, matching: expected)
            }
        }
        for names in hardLinks.values {
            guard let first = names.first, var expected = nodes[first] else { continue }
            for index in names.indices {
                try unlinkUnchanged(names[index], matching: expected)
                // Our own unlink changes ctime and the link count. Capture the
                // new ctime immediately, then compare it again before unlinking.
                if index + 1 < names.count {
                    let next = try Fingerprint(names[index + 1])
                    guard expected.matchesAfterUnlink(next) else { throw Failure.changed }
                    expected = next
                }
            }
        }
        for (url, _) in directories.sorted(by: { $0.depth > $1.depth }) {
            try Task.checkCancellation()
            guard let expected = nodes[url] else { continue }
            let current = try Fingerprint(url)
            // Removing our children changed the directory's timestamps and
            // size. rmdir still refuses any unrecorded children added since.
            guard expected.id == current.id, expected.mode == current.mode else { throw Failure.changed }
            guard rmdir(url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    private func unlinkUnchanged(_ url: URL, matching expected: Fingerprint) throws {
        try Task.checkCancellation()
        guard try Fingerprint(url) == expected else { throw Failure.changed }
        guard unlink(url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
