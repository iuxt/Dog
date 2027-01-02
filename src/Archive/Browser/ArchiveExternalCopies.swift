import AppKit

/// Finder and external editors must still see their copies after the preview window closes.
@MainActor
final class ArchiveExternalCopies: NSObject {
    enum Failure: LocalizedError {
        case clipboard
        var errorDescription: String? { "未能复制文件，请重试。" }
    }

    static let shared = ArchiveExternalCopies()
    private var directories = Set<URL>()

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(cleanUp),
                                               name: NSApplication.willTerminateNotification, object: nil)
    }

    // System Quick Look needs a URL. Write once, only on an explicit request,
    // using a private directory and never an archive-supplied path.
    nonisolated static func quickLookFile(_ data: Data, name: String, in root: URL) async throws -> URL {
        try Task.checkCancellation()
        let fm = FileManager.default
        let directory = root.appendingPathComponent("dog-preview-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let ext = (name as NSString).pathExtension
            let safe = !ext.isEmpty && ext.utf8.count <= 64 && ext.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains)
            let file = directory.appendingPathComponent(safe ? "预览." + ext : "预览")
            try data.write(to: file, options: .withoutOverwriting)
            try Task.checkCancellation()
            return file
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    nonisolated static func removeDirectory(_ directory: URL) async {
        try? FileManager.default.removeItem(at: directory)
    }

    func keep(_ directory: URL, pasteboard: NSPasteboard? = nil) {
        directories.insert(directory)
        guard let pasteboard else { return }
        let version = pasteboard.changeCount
        Task {
            repeat { try? await Task.sleep(for: .seconds(15)) } while pasteboard.changeCount == version && !Task.isCancelled
            // Allow a paste already in progress to finish reading its sources.
            try? await Task.sleep(for: .seconds(300))
            await Self.removeDirectory(directory)
            directories.remove(directory)
        }
    }

    func remove(_ directory: URL) {
        // Each preview owns at most one file. Keep it registered until deletion
        // completes, including if the app exits with a browser window open.
        FileToolTasks.shared.start { [self] in
            await Self.removeDirectory(directory)
            directories.remove(directory)
        }
    }

    @objc private func cleanUp() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories.removeAll()
    }
}
