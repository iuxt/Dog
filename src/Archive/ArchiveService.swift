import Foundation
import Darwin

/// System bsdtar handles TAR compression and extraction; the bundled
/// 7-Zip helper handles ZIP/7Z creation and ZIP/7Z/RAR extraction. Neither is
/// invoked through a shell. Passwords travel only through a private stdin pipe.
/// Work is staged in a private sibling directory; only successful output is
/// published. Originals and existing destinations are never overwritten.
enum ArchiveService {
    static func perform(_ request: ArchiveRequest, password: String? = nil,
                        settings: ArchiveCompressionSettings = ArchiveCompressionSettings(),
                        progress: ArchiveProgress = ArchiveProgress()) async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let (first, parent) = try validate(request, password: password)
            var settings = settings
            if let exclude = request.excludeMacResourceFiles { settings.excludeMacResourceFiles = exclude }
            if !request.operation.isExtraction, !settings.exclusionPatterns.isEmpty,
               request.urls.allSatisfy({ excluded(settings.exclusionPatterns, path: $0.lastPathComponent, name: $0.lastPathComponent) }) {
                throw ArchiveError.allExcluded
            }
            let fm = FileManager.default

            if request.operation == .tarGzip {
                // bsdtar has no native byte percentage, so it still needs size
                // metadata. 7-Zip already scans ZIP/7Z inputs and reports an
                // aggregate percentage; enumerating those trees here would read
                // all metadata twice before useful compression work begins.
                progress.configure(entries: try compressionEntries(request.urls, settings: settings))
            }
            try Task.checkCancellation()
            let staging = parent.appendingPathComponent(".dog-archive-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }
            if request.operation.isDiskImage {
                return try createDiskImage(request, settings: settings, password: password, staging: staging,
                                           progress: progress)
            }

            let (result, name, ext) = try execute(request, first: first, parent: parent, staging: staging,
                                                  settings: settings, password: password, progress: progress)
            try Task.checkCancellation()
            if !request.operation.isExtraction && request.verifyAfterCompression {
                let archive = request.volumeSize == nil ? result : result.appendingPathExtension("001")
                try verifyArchive(at: archive, operation: request.operation, password: password, progress: progress)
                try Task.checkCancellation()
            }
            let published = try publish(request, result: result, name: name, extension: ext,
                                        in: parent, password: password, progress: progress)
            progress.complete()
            return published
        } onCancel: {
            progress.cancel()
        }
    }
}
