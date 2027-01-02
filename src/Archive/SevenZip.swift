import Darwin
import Foundation

/// Helpers shared by compression, extraction, directory listing and preview.
enum SevenZip {
    static func executableURL() throws -> URL {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/7zz")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw ArchiveError.toolUnavailable }
        return url
    }

    static func handlesExtraction(of url: URL) -> Bool {
        ["zip", "zip.001", "zipx", "7z", "7z.001", "rar", "jar", "war", "apk", "ipa", "xpi"].contains(ArchiveFormat.suffix(for: url) ?? "")
    }

    // 7-Zip trims each line and then removes exactly one enclosing quote pair.
    // Always supply that pair, even when the name itself contains quotes.
    static func listRecord(_ path: String) throws -> Data {
        guard !path.isEmpty, !path.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else {
            throw ArchiveReadError.unrepresentableName
        }
        return Data("\"\(path)\"\n".utf8)
    }

    /// Process converts arguments to the filesystem's decomposed spelling.
    /// Send names that would change through a private, literal UTF-8 list.
    static func withSelection<T>(_ paths: [String], useList: Bool = false,
                                 run: ([String], [String]) throws -> T) throws -> T {
        var literal: [String] = []
        var listed = Data()
        for path in paths {
            if !useList && path.utf8.elementsEqual(path.decomposedStringWithCanonicalMapping.utf8) {
                literal.append(path)
            } else {
                listed.append(try listRecord(path))
            }
        }
        guard !listed.isEmpty else { return try run([], literal) }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("dog-selection-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("names")
        try listed.write(to: file, options: .withoutOverwriting)
        return try run(["-scsUTF-8", "-i@" + file.path], literal)
    }

    static func capture(url: URL, arguments: [String], password: String?, progress: ArchiveProgress,
                        limit: Int = 32 * 1_024 * 1_024, overflow: ArchiveReadError = .listingTooLarge,
                        preview: ArchiveByteStream.Preview? = nil) throws -> Data {
        let process = Process()
        process.executableURL = try executableURL()
        process.arguments = arguments
        process.currentDirectoryURL = url.deletingLastPathComponent()
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let output = Pipe(), diagnostics = Pipe(), input = Pipe()
        process.standardOutput = output
        process.standardError = diagnostics
        if let password { try input.fileHandleForWriting.write(contentsOf: Data((password + "\n").utf8)) }
        try input.fileHandleForWriting.close()
        process.standardInput = input
        defer {
            try? input.fileHandleForReading.close()
            try? output.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()
            try? diagnostics.fileHandleForReading.close()
            try? diagnostics.fileHandleForWriting.close()
        }
        try progress.launch(process)
        try output.fileHandleForWriting.close()
        try diagnostics.fileHandleForWriting.close()
        let drain = DispatchGroup()
        drain.enter()
        // A concurrent batch can occupy every cooperative worker while reading
        // stdout. Give stderr its own thread so draining cannot be starved by
        // those workers waiting for this group to finish.
        let drainThread = Thread {
            defer { drain.leave() }
            var buffer = [UInt8](repeating: 0, count: 8_192)
            while true {
                let count = Darwin.read(diagnostics.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                progress.append(Data(buffer.prefix(count)))
            }
        }
        drainThread.qualityOfService = .userInitiated
        drainThread.start()
        do {
            let (result, stopped, consumed) = try ArchiveByteStream.read(limit: limit, overflow: overflow, preview: preview) { buffer, size in
                while true {
                    let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &buffer, size)
                    if count >= 0 { return count }
                    if errno != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                }
            }
            let interrupted = stopped && process.isRunning
            if interrupted {
                // Do not inflate the rest of a large entry or leave a writer
                // blocked on a full stdout pipe. Reap it before publishing.
                process.terminate()
                try? output.fileHandleForReading.close()
            }
            process.waitUntilExit()
            drain.wait()
            try progress.finish()
            guard process.terminationStatus == 0 || (interrupted && !progress.passwordFailure) else {
                let text = progress.detail + String(decoding: result.prefix(4_096), as: UTF8.self)
                if progress.passwordFailure || text.localizedCaseInsensitiveContains("password")
                    || (password == nil && process.terminationStatus == 255) {
                    throw password == nil ? ArchiveError.passwordRequired : ArchiveError.incorrectPassword
                }
                throw ArchiveError.failed(progress.detail)
            }
            try Task.checkCancellation()
            if let preview, !stopped, consumed != preview.size { throw ArchiveReadError.entryUnavailable }
            return result
        } catch {
            progress.cancel()
            // No reader remains on overflow. Unblock a helper still writing a full pipe.
            try? output.fileHandleForReading.close()
            process.waitUntilExit()
            drain.wait()
            throw error
        }
    }
}
