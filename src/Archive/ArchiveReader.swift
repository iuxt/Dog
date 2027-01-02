import Darwin
import Foundation

enum ArchiveReadError: LocalizedError, Equatable {
    case listingTooLarge, previewTooLarge, entryUnavailable, extractionUnavailable, invalidListing
    case unrepresentableName, resourceForkUnavailable, archiveChanged
    var errorDescription: String? {
        switch self {
        case .archiveChanged: "压缩包已更改，请刷新后再预览。"
        case .listingTooLarge: "压缩包目录过大，请解压后查看。"
        case .previewTooLarge: "此文件需要完整读取，超过 64 MiB 的预览上限。请解压后打开。"
        case .entryUnavailable: "无法预览文件夹、链接、重名或路径不安全的项目。"
        case .extractionUnavailable: "无法单独解压链接、重名或路径不安全的项目。"
        case .invalidListing: "无法安全读取压缩包目录。"
        case .unrepresentableName: "7-Zip 无法准确识别包含换行符的文件名，请使用访达中的“解压到同名文件夹”。"
        case .resourceForkUnavailable: "无法完整还原 Mac 资源分支，已停止解压。请保留原压缩包。"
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
        if usesSevenZipForEntries(url) {
            // Composed Unicode with an embedded line break cannot be expressed
            // as either a macOS Process argument or a 7-Zip list-file record.
            if url.pathExtension.lowercased() == "7z", paths.contains(where: {
                ($0.utf8.contains(10) || $0.utf8.contains(13))
                    && !$0.utf8.elementsEqual($0.decomposedStringWithCanonicalMapping.utf8)
            }) {
                do { return try system() }
                catch ArchiveError.failed { throw ArchiveReadError.unrepresentableName }
            }
            return try sevenZip(paths)
        }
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
                entries = try sevenZipEntries(data, at: url, password: password, progress: progress)
            } else {
                entries = try SystemArchiveReader.list(url, encoding: encoding)
            }
            try Task.checkCancellation()
            return entries
        } onCancel: { progress.cancel() }
    }

    /// In a pipe, 7zz prints LF characters in file names as underscores.
    /// An underscore alone is never evidence that the original was a newline.
    static func sevenZipEntries(_ data: Data, at url: URL, password: String?,
                                progress: ArchiveProgress) throws -> [ArchiveEntry] {
        guard let listing = String(data: data, encoding: .utf8) else { throw ArchiveReadError.invalidListing }
        var entries = try parseSevenZipListing(listing)
        guard entries.contains(where: { $0.path.utf8.contains(UInt8(ascii: "_")) }) else { return entries }

        if url.pathExtension.lowercased() == "7z", let originals = try? SystemArchiveReader.list(url),
           originals.count == entries.count {
            // The two readers walk the same 7Z headers in archive order. Keep
            // the literal 7zz spelling (libarchive may decompose Unicode).
            for (i, original) in originals.enumerated() where original.path.utf8.contains(10) {
                try Task.checkCancellation()
                let path = original.normalizedPath
                var markers = path.unicodeScalars.filter { $0 == "_" || $0 == "\n" }.makeIterator()
                var corrected = String.UnicodeScalarView()
                for scalar in entries[i].path.unicodeScalars {
                    corrected.append(scalar == "_" ? markers.next() ?? scalar : scalar)
                }
                guard String(corrected) == path, original.isDirectory == entries[i].isDirectory else {
                    throw ArchiveReadError.unrepresentableName
                }
                entries[i].path = String(corrected)
            }
        } else {
            // Encrypted headers and split sets may not be readable by libarchive.
            // Check exact leaf names with the helper before relying on its listing.
            try confirmLiteralNames(entries, at: url, password: password, progress: progress)
        }
        return entries
    }

    private static func confirmLiteralNames(_ entries: [ArchiveEntry], at url: URL, password: String?,
                                            progress: ArchiveProgress) throws {
        let candidates = entries.filter { $0.path.utf8.contains(UInt8(ascii: "_")) }
        var parents = Set<String>()
        for entry in candidates {
            try Task.checkCancellation()
            var path = entry.normalizedPath
            var depth = 0
            // Selecting a parent folder would include all children, even those
            // whose names did not match the literal selection.
            while let slash = path.lastIndex(of: "/") {
                depth += 1
                guard depth < 256 else { throw ArchiveReadError.listingTooLarge }
                path.removeSubrange(slash...)
                if !parents.insert(path).inserted { break }
            }
        }
        let paths = candidates.filter { !parents.contains($0.normalizedPath) }.map(\.path)
        guard !paths.isEmpty else { throw ArchiveReadError.invalidListing }
        let selected = try SevenZip.withSelection(paths, useList: true) { options, _ in
            let args = ["l", "-slt", "-ba", "-sccUTF-8", "-bd", "-ssc", "-spd"] + options + ["--", url.path]
            return try SevenZip.capture(url: url, arguments: args, password: password, progress: progress)
        }
        guard let listing = String(data: selected, encoding: .utf8) else { throw ArchiveReadError.invalidListing }
        let matched = try parseSevenZipListing(listing)
        guard matched.map(\.path).sorted() == paths.sorted() else { throw ArchiveReadError.unrepresentableName }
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
            fields.removeAll(keepingCapacity: true)
        }
        // A large ZIP can have millions of lines. Scan LF-delimited UTF-8
        // without retaining an array of strings for the entire listing.
        var text = listing
        try text.withUTF8 { bytes in
            var remaining = bytes[...]
            while !remaining.isEmpty {
                let end = remaining.firstIndex(of: UInt8(ascii: "\n")) ?? remaining.endIndex
                let line = remaining[..<end]
                remaining = remaining[end...].dropFirst()
                if line.isEmpty || line.elementsEqual("\r".utf8) { try finish(); continue }
                if entries.isEmpty && fields.isEmpty && line.elementsEqual("Enter password:".utf8) { continue }
                guard let separator = line.firstIndex(of: UInt8(ascii: "=")),
                      separator > line.startIndex, separator + 1 < end,
                      bytes[separator - 1] == 32, bytes[separator + 1] == 32 else {
                    throw ArchiveReadError.invalidListing
                }
                let key = String(decoding: line[..<(separator - 1)], as: UTF8.self)
                guard fields[key] == nil else { throw ArchiveReadError.invalidListing }
                let value = String(decoding: line[(separator + 2)...], as: UTF8.self)
                if key != "Path", value.first?.isNewline == true || value.last?.isNewline == true {
                    fields[key] = value.trimmingCharacters(in: .newlines)
                } else {
                    fields[key] = value
                }
            }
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
