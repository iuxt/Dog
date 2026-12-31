import Darwin
import Foundation

enum ArchiveReadError: LocalizedError, Equatable {
    case listingTooLarge, previewTooLarge, entryUnavailable, extractionUnavailable, invalidListing
    var errorDescription: String? {
        switch self {
        case .listingTooLarge: "压缩包目录过大，请解压后查看。"
        case .previewTooLarge: "仅支持预览不超过 64 MiB 的文件，请解压后打开。"
        case .entryUnavailable: "无法预览文件夹、链接、重名或路径不安全的项目。"
        case .extractionUnavailable: "无法单独解压链接、重名或路径不安全的项目。"
        case .invalidListing: "无法安全读取压缩包目录。"
        }
    }
}

/// Reads archive contents for browsing and for coverage checks before deleting sources.
enum ArchiveReader {
    // Use the same reader for listing and selecting individual entries.
    // libarchive can decompose ZIP names that 7-Zip matches byte for byte.
    private static func usesSevenZipForEntries(_ url: URL) -> Bool {
        ["7z", "7z.001", "zip.001", "rar"].contains(ArchiveFormat.suffix(for: url) ?? "")
    }

    static func readEntries<T>(at url: URL, paths: [String], encoding: ArchiveNameEncoding,
                               system: () throws -> T, sevenZip: ([String]) throws -> T) throws -> T {
        if usesSevenZipForEntries(url) { return try sevenZip(paths) }
        do {
            return try system()
        } catch ArchiveError.failed(let detail) where encoding == .automatic && SevenZip.handlesExtraction(of: url)
            && detail.contains("Unsupported ZIP compression method") {
            // macOS libarchive lists Deflate64 entries but cannot decode them.
            // Supply both literal spellings to 7-Zip, since their original
            // normalization is no longer available from the ZIP listing.
            try Task.checkCancellation()
            return try sevenZip(paths.flatMap { path in
                let composed = path.precomposedStringWithCanonicalMapping
                return path.utf8.elementsEqual(composed.utf8) ? [path] : [path, composed]
            })
        }
    }

    /// Ask the split-container reader how many parts belong to this archive;
    /// unrelated or orphaned numbered files must never be swept up by a glob.
    static func sourceVolumes(_ url: URL, password: String? = nil,
                              progress: ArchiveProgress = ArchiveProgress()) async throws -> [URL] {
        guard ["zip.001", "7z.001"].contains(ArchiveFormat.suffix(for: url) ?? "") else { return [url] }
        return try await withTaskCancellationHandler {
            try validate(url, password: password)
            let data = try SevenZip.capture(url: url, arguments: ["l", "-slt", "-sccUTF-8", "-bd", "--", url.path],
                                            password: password, progress: progress)
            return try verifiedVolumes(url, listing: String(decoding: data, as: UTF8.self))
        } onCancel: { progress.cancel() }
    }

    // The Split reader counts every consecutive suffix, even a leftover part
    // beyond the inner archive. Only delete if both readers and the files agree.
    private static func verifiedVolumes(_ first: URL, listing: String) throws -> [URL] {
        let failure = ArchiveSourceSnapshot.Failure.ambiguousVolumes
        guard let end = listing.range(of: "\n----------") else { throw failure }
        let header = listing[..<end.lowerBound].split(separator: "\n")
        func values(_ key: String) -> [Substring] {
            let prefix = key + " = "
            return header.filter { $0.hasPrefix(prefix) }.map { $0.dropFirst(prefix.count) }
        }

        let base = first.deletingPathExtension()
        let counts = values("Volumes")
        let totals = values("Total Physical Size")
        let sizes = values("Physical Size")
        guard values("Type") == ["Split", Substring(base.pathExtension.lowercased())],
              !header.contains("WARNINGS:"), values("Tail Size").isEmpty,
              counts.count == 1, let count = Int(counts[0]), (1...100_000).contains(count),
              totals.count == 1, let total = Int64(totals[0]), total > 0,
              sizes.count == 2, Int64(sizes[1]) == total else { throw failure }

        var remaining = total
        var volumes: [URL] = []
        for index in 1...count {
            try Task.checkCancellation()
            let part = base.appendingPathExtension(String(format: "%03d", index))
            var info = stat()
            guard lstat(part.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0, info.st_size <= remaining else { throw failure }
            remaining -= info.st_size
            volumes.append(part)
        }
        guard remaining == 0 else { throw failure }
        return volumes
    }

    static func list(_ url: URL, password: String? = nil, encoding: ArchiveNameEncoding = .automatic,
                     progress: ArchiveProgress = ArchiveProgress()) async throws -> [ArchiveEntry] {
        try await withTaskCancellationHandler {
            try validate(url, password: password)
            let entries: [ArchiveEntry]
            if usesSevenZipForEntries(url) {
                let data = try SevenZip.capture(url: url, arguments: ["l", "-slt", "-ba", "-sccUTF-8", "-bd", "--", url.path],
                                                password: password, progress: progress)
                entries = try parseSevenZipListing(String(decoding: data, as: UTF8.self))
            } else {
                entries = try SystemArchiveReader.list(url, encoding: encoding)
            }
            try Task.checkCancellation()
            return entries
        } onCancel: { progress.cancel() }
    }

    /// Check the tool's actual result without building a full listing of large archives.
    static func hasEntries(_ url: URL, password: String?) throws -> Bool {
        guard usesSevenZipForEntries(url) else { return try SystemArchiveReader.hasEntries(url) }
        do {
            let data = try SevenZip.capture(url: url, arguments: ["l", "-slt", "-ba", "-sccUTF-8", "-bd", "--", url.path],
                                            password: password, progress: ArchiveProgress(), limit: 4096)
            // Only presence matters. Avoid parsing dates or other user-supplied fields.
            return String(decoding: data, as: UTF8.self).split(separator: "\n").contains { $0.hasPrefix("Path = ") }
        } catch ArchiveReadError.listingTooLarge {
            // A bare entry listing with no entries cannot overflow this buffer.
            try Task.checkCancellation()
            return true
        }
    }

    static func parseSevenZipListing(_ listing: String) throws -> [ArchiveEntry] {
        var entries: [ArchiveEntry] = []
        var fields: [String: String] = [:]
        // 7-Zip prints entry times in the local time zone, with optional
        // fractional seconds. Missing times are common (especially creation).
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.timeZone = .current
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        dateFormatter.isLenient = false
        // Archive entries often share a timestamp to the second. Keep the
        // cache local and bounded, and parse fractional seconds per entry.
        var datesBySecond: [Substring: Date] = [:]
        func date(_ text: String?) -> Date? {
            guard let text, !text.isEmpty else { return nil }
            let parts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            let second = parts[0]
            guard second.count == 19 else { return nil }
            let base: Date
            if let cached = datesBySecond[second] {
                base = cached
            } else {
                guard let parsed = dateFormatter.date(from: String(second)) else { return nil }
                base = parsed
                if datesBySecond.count < 4_096 { datesBySecond[second] = base }
            }
            guard parts.count == 2 else { return base }
            guard !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let fraction = Double("0." + parts[1]) else { return nil }
            return base.addingTimeInterval(fraction)
        }
        func finish() throws {
            guard !fields.isEmpty else { return }
            try Task.checkCancellation()
            guard let path = fields["Path"], let sizeText = fields["Size"], let size = Int64(sizeText), size >= 0 else {
                throw ArchiveReadError.invalidListing
            }
            guard entries.count < 100_000 else { throw ArchiveReadError.listingTooLarge }
            entries.append(ArchiveEntry(path: path, size: size,
                                        isDirectory: fields["Folder"] == "+" || fields["Attributes"]?.hasPrefix("D") == true,
                                        isLink: fields["Symbolic Link"]?.isEmpty == false || fields["Hard Link"]?.isEmpty == false
                                            || fields["Attributes"]?.contains("lrwx") == true,
                                        encrypted: fields["Encrypted"] == "+",
                                        modifiedDate: date(fields["Modified"]),
                                        createdDate: date(fields["Created"]),
                                        packedSize: fields["Packed Size"].flatMap(Int64.init),
                                        crc: fields["CRC"], block: fields["Block"]))
            fields = [:]
        }
        for line in listing.components(separatedBy: "\n") {
            if line.isEmpty || line == "\r" { try finish(); continue }
            if entries.isEmpty && fields.isEmpty && line == "Enter password:" { continue }
            guard let separator = line.range(of: " = ") else { throw ArchiveReadError.invalidListing }
            let key = String(line[..<separator.lowerBound])
            guard fields[key] == nil else { throw ArchiveReadError.invalidListing }
            fields[key] = String(line[separator.upperBound...]).trimmingCharacters(in: .newlines)
        }
        try finish()
        // Solid 7z blocks only report a combined packed size on their first file.
        let shared = Set(entries.compactMap { $0.packedSize == nil ? $0.block : nil })
        for i in entries.indices {
            if let block = entries[i].block, !block.isEmpty, shared.contains(block) { entries[i].packedSize = nil }
        }
        return entries
    }

    static func validate(_ url: URL, password: String?) throws {
        try Task.checkCancellation()
        _ = try ArchiveService.validate(.init(operation: .extract, urls: [url]), password: password)
    }
}
