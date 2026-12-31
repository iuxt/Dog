import Foundation

enum ArchiveBrowserService {
    static let previewLimit = 64 * 1_024 * 1_024

    static func verify(_ url: URL, password: String? = nil,
                       progress: ArchiveProgress = ArchiveProgress()) async throws {
        try await withTaskCancellationHandler {
            try ArchiveReader.validate(url, password: password)
            let operation: ArchiveOperation = ["tar.gz", "tgz"].contains(ArchiveFormat.suffix(for: url) ?? "") ? .tarGzip : .extract
            try ArchiveService.testArchive(at: url, operation: operation, password: password, progress: progress)
            try Task.checkCancellation()
        } onCancel: { progress.cancel() }
    }

    static func preview(_ url: URL, entry: ArchiveEntry, password: String? = nil,
                        encoding: ArchiveNameEncoding = .automatic, progress: ArchiveProgress = ArchiveProgress()) async throws -> Data {
        try await withTaskCancellationHandler {
            try ArchiveReader.validate(url, password: password)
            guard entry.canPreview else { throw ArchiveReadError.entryUnavailable }
            guard entry.size <= previewLimit else { throw ArchiveReadError.previewTooLarge }
            return try ArchiveReader.readEntries(at: url, paths: [entry.path], encoding: encoding) {
                try SystemArchiveReader.read(url, entry: entry, limit: previewLimit, encoding: encoding, password: password)
            } sevenZip: { paths in
                // stdout only: archive paths never become filesystem destinations.
                // -spd disables wildcard expansion, so a literal '*' selects one entry.
                let data = try SevenZip.withSelection(paths) { options, names in
                    let arguments = ["x", "-so", "-spd", "-ssc", "-bd", "-bb0"] + options + ["--", url.path] + names
                    return try SevenZip.capture(url: url, arguments: arguments, password: password, progress: progress,
                                                limit: previewLimit, overflow: .previewTooLarge)
                }
                guard data.count == entry.size else { throw ArchiveReadError.entryUnavailable }
                return data
            }
        } onCancel: { progress.cancel() }
    }
}
