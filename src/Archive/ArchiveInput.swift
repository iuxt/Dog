import Foundation
import Darwin

extension ArchiveService {
    static func excluded(_ patterns: [String], path: String, name: String) -> Bool {
        patterns.contains { fnmatch($0, path, 0) == 0 || fnmatch($0, name, 0) == 0 }
    }

    // Match user patterns once with fnmatch. bsdtar gets a NUL-separated list
    // of items to include. 7-Zip gets literal exclusions with wildcards disabled.
    static func prepareInputs(_ urls: [URL], staging: URL, tar: Bool,
                              settings: ArchiveCompressionSettings, progress: ArchiveProgress) throws -> [String] {
        let patterns = settings.exclusionPatterns
        let needsList = !patterns.isEmpty && (tar || settings.excludeFiles)
        if !tar && !needsList {
            // Built-in metadata filters use only simple names and a trailing star.
            return patterns.map { "-xrw!" + $0 }
        }
        let list = staging.appendingPathComponent("paths")
        let writer: FileHandle?
        if needsList {
            try Data().write(to: list, options: .withoutOverwriting)
            writer = try FileHandle(forWritingTo: list)
        } else {
            writer = nil
        }
        defer { try? writer?.close() }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        var entries: [ArchiveEntry] = []
        var bounded = true
        var wrotePaths = false
        for source in urls {
            var scanError: Error?
            var enumerator: FileManager.DirectoryEnumerator?
            var next: URL? = source
            while let url = next {
                try Task.checkCancellation()
                // Directory enumeration can canonicalize /var into /private/var.
                // Build relative names from traversal depth, never absolute prefix lengths.
                let depth = enumerator?.level ?? 0
                let path = ([source.lastPathComponent] + url.pathComponents.suffix(depth)).joined(separator: "/")
                let skip = excluded(patterns, path: path, name: url.lastPathComponent)
                if let writer, tar ? !skip : skip {
                    if !tar && (path.contains("\r") || path.contains("\n")) {
                        throw ArchiveError.failed("7-Zip 无法排除名称含换行符的项目。")
                    }
                    let record = tar ? "./" + path + "\0" : path + "\n"
                    try writer.write(contentsOf: Data(record.utf8))
                    wrotePaths = true
                }
                if skip {
                    enumerator?.skipDescendants()
                } else {
                    let values = try url.resourceValues(forKeys: keys)
                    let directory = values.isDirectory == true
                    let link = values.isSymbolicLink == true
                    if enumerator == nil && directory && !link {
                        enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: Array(keys)) { _, error in
                            scanError = error
                            return false
                        }
                        guard enumerator != nil else { throw CocoaError(.fileReadUnknown) }
                    }
                    if tar && bounded {
                        entries.append(ArchiveEntry(path: path, size: Int64(values.fileSize ?? 0),
                                                    isDirectory: directory, isLink: link))
                        if entries.count > 200_000 {
                            if !needsList { return [] }
                            entries.removeAll()
                            bounded = false
                        }
                    }
                }
                next = enumerator?.nextObject() as? URL
                if let scanError { throw scanError }
            }
        }
        if tar { progress.configure(entries: entries) }
        guard wrotePaths else { return [] }
        return tar ? ["--no-recursion", "--null", "-T", list.path] : ["-xr-@" + list.path]
    }
}
