import Darwin
import Foundation

/// Destructive archive actions must account for every source, including entries
/// omitted by exclusion rules. Never recursively remove a live source directory.
struct ArchiveSourceSnapshot: Sendable {
    enum Failure: LocalizedError {
        case changed, notArchived, incompleteExtraction, ambiguousVolumes

        var errorDescription: String? {
            switch self {
            case .changed: FileDeletionSnapshot.Failure.changed.localizedDescription
            case .ambiguousVolumes: "无法确认分卷范围，已保留全部原始分卷。"
            case .notArchived: "有源文件被排除，或无法确认压缩包包含全部内容，已保留源文件。"
            case .incompleteExtraction: "无法确认所有项目都已解压，已保留原压缩包。"
            }
        }
    }

    private static func protectedPaths() -> Set<[String]> {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let userFolders = ["Desktop", "Desktop/danger", "Documents", "Downloads", "Applications",
                           "Library", "Pictures", "Movies", "Music"].map { home.appendingPathComponent($0) }
        let systemFolders = ["/", "/Applications", "/System", "/Library", "/Users", "/usr", "/bin",
                             "/sbin", "/var", "/Volumes"].map { URL(fileURLWithPath: $0) }
        return Set((systemFolders + userFolders).map { $0.standardizedFileURL.resolvingSymlinksInPath().pathComponents })
    }

    private let snapshot: FileDeletionSnapshot

    init(_ sources: [URL]) throws {
        do {
            snapshot = try FileDeletionSnapshot(sources, maximumCount: 100_000, maximumPathBytes: 32 * 1_024 * 1_024)
        } catch FileDeletionSnapshot.Failure.tooLarge {
            throw Failure.notArchived
        }
        guard snapshot.nodes.values.allSatisfy({ $0.isDirectory || $0.isLink || $0.isRegularFile }) else {
            throw Failure.notArchived
        }
    }

    func matches(_ other: Self) -> Bool {
        snapshot.sources == other.snapshot.sources && snapshot.nodes == other.snapshot.nodes
    }

    func requireVolumes(_ verified: [URL]) throws {
        guard snapshot.sources == verified else { throw Failure.ambiguousVolumes }
    }

    func requireCoverage(in entries: [ArchiveEntry], relativeTo parent: URL) throws {
        var archived: [String: ArchiveEntry] = [:]
        for entry in entries {
            guard archived.updateValue(entry, forKey: entry.normalizedPath) == nil else { throw Failure.notArchived }
        }
        let prefix = parent.path == "/" ? "/" : parent.path + "/"
        for (url, info) in snapshot.nodes {
            try Task.checkCancellation()
            guard url.path.hasPrefix(prefix),
                  let entry = archived[String(url.path.dropFirst(prefix.count))],
                  info.isDirectory == entry.isDirectory, info.isLink == entry.isLink,
                  info.isDirectory || info.isLink || info.size == entry.size else { throw Failure.notArchived }
        }
    }

    static func requireExtractedCoverage(of entries: [ArchiveEntry], in directory: URL) throws {
        let output = try Self([directory])
        let prefix = directory.path + "/"
        var extracted: [String: FileDeletionSnapshot.Fingerprint] = [:]
        for (url, info) in output.snapshot.nodes where url != directory {
            guard url.path.hasPrefix(prefix) else { throw Failure.incompleteExtraction }
            extracted[String(url.path.dropFirst(prefix.count))] = info
        }
        var seen: Set<String> = []
        for entry in entries {
            try Task.checkCancellation()
            guard !entry.hasResourceFork else { throw Failure.incompleteExtraction }
            let path = entry.normalizedPath
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            if entry.isDirectory && (path == "." || (path.isEmpty && entry.path.hasPrefix("./"))) { continue }
            guard !path.isEmpty, !parts.contains(""), !parts.contains("..") else { throw Failure.incompleteExtraction }
            let relativePath = parts.filter { $0 != "." }.joined(separator: "/")
            guard seen.insert(relativePath).inserted, let actual = extracted[relativePath],
                  actual.isDirectory == entry.isDirectory else { throw Failure.incompleteExtraction }
            if entry.isLink {
                // Listings can mark a hard link as a link even though lstat
                // reports the extracted directory entry as a regular file.
                guard actual.isLink || actual.isRegularFile else { throw Failure.incompleteExtraction }
            } else if !entry.isDirectory {
                guard actual.isRegularFile, actual.size == entry.size else { throw Failure.incompleteExtraction }
            }
        }
    }

    func removeUnchanged(protectedPaths: Set<[String]> = Self.protectedPaths()) throws {
        // Never traverse a nested mount while deleting an input folder.
        guard let source = snapshot.sources.first,
              let device = try? FileDeletionSnapshot.Fingerprint(source.deletingLastPathComponent()).id.device,
              snapshot.nodes.values.allSatisfy({ $0.id.device == device }) else { throw Failure.notArchived }
        // st_size covers only the data fork. Do not unlink any member of the
        // selection if a resource fork could be lost or cannot be inspected.
        for (url, info) in snapshot.nodes where info.isRegularFile {
            try Task.checkCancellation()
            let length = getxattr(url.path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW)
            guard length == 0 || (length == -1 && errno == ENOATTR) else { throw Failure.notArchived }
        }
        do {
            try snapshot.removeUnchanged(protectedPaths: protectedPaths)
        } catch FileDeletionSnapshot.Failure.changed {
            throw Failure.changed
        }
    }
}

/// Copies of a request share the original selection across queueing and password retries.
final class ArchiveDeletionPlan: @unchecked Sendable {
    private let lock = NSLock()
    private var baseline: ArchiveSourceSnapshot?

    func prepare(_ urls: [URL], extracting: Bool) async throws {
        _ = try checkedSnapshot(urls, extracting: extracting)
    }

    func checkedSnapshot(_ urls: [URL], extracting: Bool) throws -> ArchiveSourceSnapshot {
        guard let first = urls.first, urls.allSatisfy({ $0.isFileURL && $0.standardizedFileURL.path != "/" }) else {
            throw ArchiveError.invalidSelection
        }
        if extracting {
            guard urls.count == 1, ArchiveFormat.suffix(for: first) != nil,
                  try FileDeletionSnapshot.Fingerprint(first).isRegularFile else { throw ArchiveError.notArchive }
        }
        var candidates = urls
        // Encrypted headers may require a password before membership can be verified.
        // Pin consecutive parts now, but never delete on the strength of their names.
        if extracting, ["zip.001", "7z.001"].contains(ArchiveFormat.suffix(for: first) ?? "") {
            let base = first.deletingPathExtension()
            for index in 2...100_000 {
                try Task.checkCancellation()
                let part = base.appendingPathExtension(String(format: "%03d", index))
                var info = stat()
                guard lstat(part.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { break }
                candidates.append(part)
            }
        }
        let current = try ArchiveSourceSnapshot(candidates)
        return try lock.withLock {
            if let baseline {
                guard baseline.matches(current) else { throw ArchiveSourceSnapshot.Failure.changed }
                return baseline
            }
            baseline = current
            return current
        }
    }
}
