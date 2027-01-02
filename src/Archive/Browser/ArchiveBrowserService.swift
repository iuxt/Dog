import Foundation
import zlib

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
                        encoding: ArchiveNameEncoding = .automatic, verifiedZIP: ArchiveEditor? = nil,
                        progress: ArchiveProgress = ArchiveProgress(),
                        bytesToKeep: (@Sendable (Data) throws -> Int)? = nil) async throws -> Data {
        try await withTaskCancellationHandler {
            try ArchiveReader.validate(url, password: password)
            guard entry.canPreview else { throw ArchiveReadError.entryUnavailable }
            let preview: ArchiveByteStream.Preview?
            if let bytesToKeep, entry.size > ArchiveByteStream.Preview.sampleSize {
                preview = .init(size: entry.size, encrypted: entry.encrypted, bytesToKeep: bytesToKeep)
            } else { preview = nil }
            guard entry.size <= previewLimit || (preview != nil && !entry.encrypted) else {
                throw ArchiveReadError.previewTooLarge
            }
            func readWithSevenZip(_ paths: [String]) throws -> Data {
                // stdout only: archive paths never become filesystem destinations.
                // -spd disables wildcard expansion, so a literal '*' selects one entry.
                let data = try SevenZip.withSelection(paths) { options, names in
                    let arguments = ["x", "-so", "-spd", "-ssc", "-bd", "-bb0"] + options + ["--", url.path] + names
                    return try SevenZip.capture(url: url, arguments: arguments, password: password, progress: progress,
                                                limit: previewLimit, overflow: .previewTooLarge, preview: preview)
                }
                // For sampled reads capture validates the consumed size at EOF,
                // including when encrypted bytes beyond the prefix were discarded.
                guard data.count == entry.size || (preview != nil && data.count < entry.size) else {
                    throw ArchiveReadError.entryUnavailable
                }
                return data
            }

            // For large, reconciled ZIPs, avoid walking all preceding headers.
            // Only use a literal argv spelling. This optimization must not create
            // a names file or skip the archive identity checks for clipped reads.
            if let verifiedZIP, verifiedZIP.url == url, url.pathExtension.lowercased() == "zip",
               encoding == .automatic, !entry.encrypted, let crc = entry.crc,
               entry.path.utf8.elementsEqual(entry.path.decomposedStringWithCanonicalMapping.utf8),
               (try? ArchiveEditor.Stamp(url)) == verifiedZIP.stamp,
               let data = try? readWithSevenZip([entry.path]),
               (try? ArchiveEditor.Stamp(url)) == verifiedZIP.stamp {
                // A short result is only possible on an intentional early stop.
                // Like libarchive, verify the CRC only for complete entries.
                if data.count < entry.size { return data }
                let actual = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
                if String(format: "%08X", UInt32(actual)) == crc { return data }
            }
            try Task.checkCancellation()
            return try ArchiveReader.readEntries(at: url, paths: [entry.path], encoding: encoding, system: {
                try SystemArchiveReader.read(url, entry: entry, limit: previewLimit, encoding: encoding,
                                             password: password, preview: preview)
            }, sevenZip: readWithSevenZip)
        } onCancel: { progress.cancel() }
    }
}
