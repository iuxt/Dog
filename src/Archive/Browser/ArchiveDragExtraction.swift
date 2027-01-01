import Foundation

/// All extraction paths validate a fresh listing and publish only checked, staged output.
enum ArchiveDragExtraction {
    static func extract(_ archive: URL, entry: ArchiveEntry, to destination: URL, password: String?,
                        encoding: ArchiveNameEncoding = .automatic, progress: ArchiveProgress = ArchiveProgress()) async throws {
        _ = try await extract(archive, selection: [entry], into: destination.deletingLastPathComponent(),
                              password: password, encoding: encoding, promisedURL: destination, progress: progress)
    }

    /// A nil selection extracts the complete archive into a new folder.
    static func extract(_ archive: URL, selection: [ArchiveEntry]?, into directory: URL, password: String?,
                        encoding: ArchiveNameEncoding = .automatic, promisedURL: URL? = nil,
                        progress: ArchiveProgress = ArchiveProgress()) async throws -> [URL] {
        try await withTaskCancellationHandler {
            guard directory.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
            let request = ArchiveRequest(operation: .extract, urls: [archive])
            let listed = try await ArchiveReader.list(archive, password: password, encoding: encoding, progress: progress)
            let (roots, selected) = try ArchiveEntry.selection(selection, in: listed)
            let staging = directory.appendingPathComponent(".dog-drag-\(UUID())", isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }
            let contents = staging.appendingPathComponent("contents", isDirectory: true)
            try ArchiveReader.readEntries(at: archive, paths: roots.map(\.path), encoding: encoding) {
                try fm.createDirectory(at: contents, withIntermediateDirectories: false)
                try SystemArchiveReader.extract(archive, entries: selected, to: contents, encoding: encoding, password: password)
            } sevenZip: { paths in
                // A 7-Zip codec fallback cannot restore AppleDouble or PAX forks.
                guard !selected.contains(where: \.hasResourceFork) else { throw ArchiveReadError.resourceForkUnavailable }
                // A codec fallback can happen after writing earlier entries.
                if fm.fileExists(atPath: contents.path) { try fm.removeItem(at: contents) }
                try fm.createDirectory(at: contents, withIntermediateDirectories: false)
                try ArchiveService.extractEntries(at: archive, paths: paths, to: contents,
                                                  password: password, progress: progress)
            }
            try Task.checkCancellation()
            try validateOutput(contents, roots: roots, selected: selected)
            if selection == nil {
                return [try ArchiveService.publish(request, result: contents, name: ArchiveFormat.extractionName(for: archive),
                                                   extension: "", in: directory, password: password, progress: progress)]
            }
            return try roots.map { root in
                try Task.checkCancellation()
                let output = contents.appendingPathComponent(root.normalizedPath)
                if let promisedURL {
                    try ArchiveService.moveExclusively(from: output, to: promisedURL)
                    return promisedURL
                }
                return try ArchiveService.publishItem(output, directory: root.isDirectory, in: directory)
            }
        } onCancel: { progress.cancel() }
    }

    private static func validateOutput(_ staging: URL, roots: [ArchiveEntry], selected: [ArchiveEntry]) throws {
        let fm = FileManager.default
        // Recheck actual output before moving it outside the private directory.
        let allowed = Set(selected.map(\.normalizedPath))
        var parents = Set<String>()
        for root in roots {
            var path = root.normalizedPath
            while let slash = path.lastIndex(of: "/") {
                path.removeSubrange(slash...)
                parents.insert(path)
            }
        }
        // Relative names also avoid /var versus /private/var URL aliases.
        guard let enumerator = fm.enumerator(atPath: staging.path) else {
            throw ArchiveReadError.extractionUnavailable
        }
        for case let path as String in enumerator {
            try Task.checkCancellation()
            let file = staging.appendingPathComponent(path)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            let isParent = parents.contains(path)
            guard values.isSymbolicLink != true,
                  values.isRegularFile == true || values.isDirectory == true,
                  allowed.contains(path) || (isParent && values.isDirectory == true) else {
                throw ArchiveReadError.extractionUnavailable
            }
        }
        for item in selected {
            try Task.checkCancellation()
            let file = staging.appendingPathComponent(item.normalizedPath)
            let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
            guard item.isDirectory ? values.isDirectory == true : values.isRegularFile == true && Int64(values.fileSize ?? -1) == item.size else {
                throw ArchiveReadError.extractionUnavailable
            }
        }
    }
}
