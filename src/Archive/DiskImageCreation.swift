import Foundation
import Darwin

extension ArchiveService {
    static func isValidVolumeName(_ name: String) -> Bool {
        name.utf8.count <= 255 && !name.contains { $0 == "/" || $0 == ":" || $0.isNewline || $0 == "\0" }
            && name != "." && name != ".."
    }

    private final class ImageCopyFilter: NSObject, FileManagerDelegate {
        let patterns: [String]
        let root: URL

        init(patterns: [String], root: URL) {
            self.patterns = patterns
            self.root = root
        }

        func fileManager(_ fileManager: FileManager, shouldCopyItemAt srcURL: URL, to dstURL: URL) -> Bool {
            let path = dstURL.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            return !ArchiveService.excluded(patterns, path: path, name: srcURL.lastPathComponent)
        }
    }

    static func createDiskImage(_ request: ArchiveRequest, settings: ArchiveCompressionSettings,
                                       password: String?, staging: URL,
                                       progress: ArchiveProgress) throws -> URL {
        let fm = FileManager.default
        guard isValidVolumeName(request.volumeName), let first = request.urls.first else {
            throw ArchiveError.failed("卷名不能包含斜杠、冒号或换行，且不能超过 255 个 UTF-8 字节。")
        }
        let parent = first.deletingLastPathComponent()
        let payload = staging.appendingPathComponent("contents", isDirectory: true)
        try fm.createDirectory(at: payload, withIntermediateDirectories: false)
        // Use a private manager so concurrent image jobs cannot share filters.
        let copier = FileManager()
        let filter = ImageCopyFilter(patterns: settings.exclusionPatterns, root: payload)
        try withExtendedLifetime(filter) {
            if !filter.patterns.isEmpty { copier.delegate = filter }
            for source in request.urls {
                try Task.checkCancellation()
                try copier.copyItem(at: source, to: payload.appendingPathComponent(source.lastPathComponent))
            }
        }
        guard try !fm.contentsOfDirectory(atPath: payload.path).isEmpty else { throw ArchiveError.allExcluded }
        let result = staging.appendingPathComponent("archive.dmg")
        let name = request.urls.count == 1 ? first.lastPathComponent : "归档"
        let defaultName = String(name.prefix(60))
        let volumeName = request.volumeName.isEmpty
            ? (isValidVolumeName(defaultName) ? defaultName : "归档")
            : request.volumeName
        let format = request.diskImageFormat
        var arguments = ["create", "-srcfolder", payload.path, "-volname", volumeName,
                         "-fs", "HFS+", "-format", format.rawValue, "-puppetstrings"]
        if format == .zlib {
            let level = request.compressionLevel == .store ? .normal : request.compressionLevel ?? .normal
            arguments += ["-imagekey", "zlib-level=\(level.rawValue)"]
        }
        if password != nil { arguments += ["-encryption", "AES-256", "-stdinpass"] }
        arguments.append(result.path)
        try run(executable: URL(fileURLWithPath: "/usr/bin/hdiutil"), arguments: arguments,
                directory: parent, password: password, progress: progress, passwordTerminator: "\0")
        return result
    }

    /// Check the read-only image itself since the staged payload may not match its contents.
    static func diskImageEntries(_ image: URL, password: String?, progress: ArchiveProgress) throws -> [ArchiveEntry] {
        let staging = image.deletingLastPathComponent()
        let mount = staging.appendingPathComponent("mounted", isDirectory: true)
        let tool = URL(fileURLWithPath: "/usr/bin/hdiutil")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        var needsDetach = true
        defer {
            // Use separate progress so cancellation cannot interrupt cleanup.
            if needsDetach {
                try? run(executable: tool, arguments: ["detach", "-force", mount.path],
                         directory: staging, password: nil, progress: ArchiveProgress())
            }
        }
        var attach = ["attach", image.path, "-readonly", "-nobrowse", "-mountpoint", mount.path]
        if password != nil { attach.append("-stdinpass") }
        try run(executable: tool, arguments: attach, directory: staging, password: password,
                progress: progress, passwordTerminator: "\0")
        let tree = try FileDeletionSnapshot([mount], maximumCount: 100_001, maximumPathBytes: 32 * 1_024 * 1_024)
        let prefix = mount.path + "/"
        var entries: [ArchiveEntry] = []
        for (url, info) in tree.nodes where url != mount {
            try Task.checkCancellation()
            guard url.path.hasPrefix(prefix) else { throw ArchiveSourceSnapshot.Failure.notArchived }
            entries.append(ArchiveEntry(path: String(url.path.dropFirst(prefix.count)), size: info.size,
                                        isDirectory: info.isDirectory, isLink: info.isLink))
        }
        try run(executable: tool, arguments: ["detach", mount.path],
                directory: staging, password: nil, progress: ArchiveProgress())
        needsDetach = false
        return entries
    }
}
