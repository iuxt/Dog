import Foundation

// Keep blocking helper I/O off Swift's cooperative pool on systems with task executors.
@available(macOS 15.0, *)
private final class ArchiveExecutor: TaskExecutor {
    static let shared = ArchiveExecutor()
    private let queue = OperationQueue()

    private init() {
        queue.name = "Dog.Archive"
        queue.maxConcurrentOperationCount = 4
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.addOperation { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

/// Work is staged in a private sibling directory and published without overwriting.
/// Only an explicit deletion request may remove verified, unchanged sources.
enum ArchiveService {
    static func perform(_ request: ArchiveRequest, password: String? = nil,
                        settings: ArchiveCompressionSettings = ArchiveCompressionSettings(),
                        progress: ArchiveProgress = ArchiveProgress()) async throws -> URL {
        if #available(macOS 15.0, *) {
            return try await withTaskExecutorPreference(ArchiveExecutor.shared) {
                try await performOnWorker(request, password: password, settings: settings, progress: progress)
            }
        }
        return try await performOnWorker(request, password: password, settings: settings, progress: progress)
    }

    private static func performOnWorker(_ request: ArchiveRequest, password: String?,
                                        settings: ArchiveCompressionSettings, progress: ArchiveProgress) async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let (first, parent) = try validate(request, password: password)
            var settings = settings
            if let exclude = request.excludeMacResourceFiles { settings.excludeMacResourceFiles = exclude }
            let patterns = settings.exclusionPatterns
            if !request.operation.isExtraction, !patterns.isEmpty,
               request.urls.allSatisfy({ excluded(patterns, path: $0.lastPathComponent, name: $0.lastPathComponent) }) {
                throw ArchiveError.allExcluded
            }
            let sources = request.deletesOriginals
                ? try request.deletionPlan.checkedSnapshot(request.urls, extracting: request.operation.isExtraction)
                : nil

            let fm = FileManager.default
            let staging = parent.appendingPathComponent(".dog-archive-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }
            let (result, name, ext) = try execute(request, first: first, parent: parent, staging: staging,
                                                  settings: settings, password: password, progress: progress)
            try Task.checkCancellation()
            let archive = request.volumeSize == nil ? result : result.appendingPathExtension("001")
            if !request.operation.isExtraction, !request.operation.isDiskImage, !patterns.isEmpty,
               try !ArchiveReader.hasEntries(archive, password: password) {
                throw ArchiveError.allExcluded
            }
            if request.requiresVerification {
                try verifyArchive(at: archive, operation: request.operation, password: password, progress: progress)
            }
            // If coverage is uncertain, still publish the successful result but retain all originals.
            var deletionError: Error?
            if let sources {
                do {
                    try Task.checkCancellation()
                    if request.operation.isExtraction {
                        try sources.requireVolumes(await ArchiveReader.sourceVolumes(first, password: password))
                        let entries = try await ArchiveReader.list(first, password: password)
                        try ArchiveSourceSnapshot.requireExtractedCoverage(of: entries, in: result)
                    } else {
                        let entries = request.operation.isDiskImage
                            ? try diskImageEntries(archive, password: password, progress: progress)
                            : try await ArchiveReader.list(archive, password: password)
                        try sources.requireCoverage(in: entries, relativeTo: first.deletingLastPathComponent(),
                                                    excluding: patterns)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    deletionError = error
                }
            }
            try Task.checkCancellation()
            let published = try publish(request, result: result, name: name, extension: ext,
                                        in: parent, password: password, progress: progress)
            progress.complete()
            if let sources {
                do {
                    try Task.checkCancellation()
                    if let deletionError { throw deletionError }
                    try sources.removeUnchanged()
                } catch is CancellationError {
                    return published
                } catch {
                    throw ArchiveError.sourceDeletionFailed(output: published, detail: error.localizedDescription)
                }
            }
            return published
        } onCancel: {
            progress.cancel()
        }
    }
}
