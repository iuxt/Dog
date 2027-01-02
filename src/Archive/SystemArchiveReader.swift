import Darwin
import Foundation

/// The system libarchive is used for TAR filters and the other libarchive formats
/// already supported by extraction. Resolve its stable C API without a Homebrew dependency.
private struct SystemArchiveAPI: @unchecked Sendable {
    static let shared = try? SystemArchiveAPI()
    let create: @convention(c) () -> OpaquePointer?
    let filters: @convention(c) (OpaquePointer) -> Int32
    let formats: @convention(c) (OpaquePointer) -> Int32
    let zip: (@convention(c) (OpaquePointer) -> Int32)?
    let setFormatOption: @convention(c) (OpaquePointer, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>?) -> Int32
    let addPassphrase: @convention(c) (OpaquePointer, UnsafePointer<CChar>) -> Int32
    let open: @convention(c) (OpaquePointer, UnsafePointer<CChar>, Int) -> Int32
    let openMemory: @convention(c) (OpaquePointer, UnsafeRawPointer, Int) -> Int32
    let format: (@convention(c) (OpaquePointer) -> Int32)?
    let formatName: (@convention(c) (OpaquePointer) -> UnsafePointer<CChar>?)?
    let filterCount: (@convention(c) (OpaquePointer) -> Int32)?
    let filterBytes: (@convention(c) (OpaquePointer, Int32) -> Int64)?
    let sparseCount: (@convention(c) (OpaquePointer) -> Int32)?
    let next: @convention(c) (OpaquePointer, UnsafeMutablePointer<OpaquePointer?>) -> Int32
    let pathname: @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
    let size: @convention(c) (OpaquePointer) -> Int64
    let encrypted: @convention(c) (OpaquePointer) -> Int32
    let filetype: @convention(c) (OpaquePointer) -> UInt32
    let permissions: @convention(c) (OpaquePointer) -> UInt16
    let hardlink: @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
    let macMetadata: @convention(c) (OpaquePointer, UnsafeMutablePointer<Int>) -> UnsafeRawPointer?
    let resetAttributes: @convention(c) (OpaquePointer) -> Int32
    let nextAttribute: @convention(c) (OpaquePointer, UnsafeMutablePointer<UnsafePointer<CChar>?>,
                                      UnsafeMutablePointer<UnsafeRawPointer?>, UnsafeMutablePointer<Int>) -> Int32
    let mtimeIsSet: @convention(c) (OpaquePointer) -> Int32
    let mtime: @convention(c) (OpaquePointer) -> Int
    let mtimeNanoseconds: @convention(c) (OpaquePointer) -> Int
    let birthtimeIsSet: @convention(c) (OpaquePointer) -> Int32
    let birthtime: @convention(c) (OpaquePointer) -> Int
    let birthtimeNanoseconds: @convention(c) (OpaquePointer) -> Int
    let read: @convention(c) (OpaquePointer, UnsafeMutableRawPointer, Int) -> Int
    let skip: @convention(c) (OpaquePointer) -> Int32
    let error: @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
    let free: @convention(c) (OpaquePointer) -> Int32

    init() throws {
        guard let library = dlopen("/usr/lib/libarchive.2.dylib", RTLD_NOW | RTLD_LOCAL) else { throw ArchiveError.toolUnavailable }
        func symbol<T>(_ name: String, as type: T.Type) throws -> T {
            guard let address = dlsym(library, name) else { throw ArchiveError.toolUnavailable }
            return unsafeBitCast(address, to: type)
        }
        // Keep the library loaded for the lifetime of these function pointers.
        create = try symbol("archive_read_new", as: type(of: create))
        filters = try symbol("archive_read_support_filter_all", as: type(of: filters))
        formats = try symbol("archive_read_support_format_all", as: type(of: formats))
        zip = try? symbol("archive_read_support_format_zip_seekable", as: type(of: formats))
        setFormatOption = try symbol("archive_read_set_format_option", as: type(of: setFormatOption))
        addPassphrase = try symbol("archive_read_add_passphrase", as: type(of: addPassphrase))
        open = try symbol("archive_read_open_filename", as: type(of: open))
        openMemory = try symbol("archive_read_open_memory", as: type(of: openMemory))
        format = try? symbol("archive_format", as: type(of: formats))
        formatName = try? symbol("archive_format_name", as: (@convention(c) (OpaquePointer) -> UnsafePointer<CChar>?).self)
        filterCount = try? symbol("archive_filter_count", as: type(of: formats))
        filterBytes = try? symbol("archive_filter_bytes", as: (@convention(c) (OpaquePointer, Int32) -> Int64).self)
        sparseCount = try? symbol("archive_entry_sparse_count", as: type(of: formats))
        next = try symbol("archive_read_next_header", as: type(of: next))
        pathname = try symbol("archive_entry_pathname_utf8", as: type(of: pathname))
        size = try symbol("archive_entry_size", as: type(of: size))
        encrypted = try symbol("archive_entry_is_encrypted", as: type(of: encrypted))
        filetype = try symbol("archive_entry_filetype", as: type(of: filetype))
        permissions = try symbol("archive_entry_perm", as: type(of: permissions))
        hardlink = try symbol("archive_entry_hardlink", as: type(of: hardlink))
        macMetadata = try symbol("archive_entry_mac_metadata", as: type(of: macMetadata))
        resetAttributes = try symbol("archive_entry_xattr_reset", as: type(of: resetAttributes))
        nextAttribute = try symbol("archive_entry_xattr_next", as: type(of: nextAttribute))
        mtimeIsSet = try symbol("archive_entry_mtime_is_set", as: type(of: mtimeIsSet))
        mtime = try symbol("archive_entry_mtime", as: type(of: mtime))
        mtimeNanoseconds = try symbol("archive_entry_mtime_nsec", as: type(of: mtimeNanoseconds))
        birthtimeIsSet = try symbol("archive_entry_birthtime_is_set", as: type(of: birthtimeIsSet))
        birthtime = try symbol("archive_entry_birthtime", as: type(of: birthtime))
        birthtimeNanoseconds = try symbol("archive_entry_birthtime_nsec", as: type(of: birthtimeNanoseconds))
        read = try symbol("archive_read_data", as: type(of: read))
        skip = try symbol("archive_read_data_skip", as: type(of: skip))
        error = try symbol("archive_error_string", as: type(of: error))
        free = try symbol("archive_read_free", as: type(of: free))
    }
}

enum ArchiveNameEncoding: String, CaseIterable, Sendable {
    case automatic = "Automatic"
    case gbk = "GBK"
    case gb18030 = "GB18030"
    case big5 = "BIG5"
    case shiftJIS = "CP932"
    case korean = "CP949"
    case western = "CP1252"
    case dos = "CP437"
    case utf8 = "UTF-8"

    var title: String {
        switch self {
        case .automatic: "自动"
        case .gbk: "GBK (CP936)"
        case .big5: "Big5 (CP950)"
        case .shiftJIS: "Shift JIS (CP932)"
        case .korean: "UHC (CP949)"
        case .western: "Windows-1252"
        case .dos: "DOS (CP437)"
        default: rawValue
        }
    }
}

enum SystemArchiveReader {
    private static func withReader<T>(url: URL, encoding: ArchiveNameEncoding, password: String? = nil,
                                      work: (SystemArchiveAPI, OpaquePointer) throws -> T) throws -> T {
        guard let api = SystemArchiveAPI.shared, let reader = api.create() else { throw ArchiveError.toolUnavailable }
        defer { _ = api.free(reader) }
        _ = api.filters(reader)
        _ = api.formats(reader)
        if encoding != .automatic, api.setFormatOption(reader, "zip", "hdrcharset", encoding.rawValue) != 0 {
            throw failure(api, reader)
        }
        if let password, api.addPassphrase(reader, password) != 0 { throw failure(api, reader) }
        guard api.open(reader, url.path, 32_768) == 0 else { throw failure(api, reader) }
        return try work(api, reader)
    }

    private static func failure(_ api: SystemArchiveAPI, _ reader: OpaquePointer) -> ArchiveError {
        let message = api.error(reader).map { String(cString: $0) } ?? "libarchive"
        if message.localizedCaseInsensitiveContains("passphrase") {
            return message.localizedCaseInsensitiveContains("incorrect") ? .incorrectPassword : .passwordRequired
        }
        return .failed(message)
    }

    // PAX attributes and AppleDouble metadata may both carry the same resource
    // fork. The returned memory belongs to this header, until the next read.
    private static func resourceFork(_ api: SystemArchiveAPI, _ entry: OpaquePointer) throws -> UnsafeRawBufferPointer? {
        let failure = ArchiveReadError.resourceForkUnavailable
        var fork: UnsafeRawBufferPointer?
        func accept(_ data: UnsafeRawPointer?, count: Int) throws {
            guard count != 0 else { return }
            guard let data, count > 0 else { throw failure }
            if let fork {
                guard fork.count == count, let previous = fork.baseAddress, memcmp(previous, data, count) == 0 else {
                    throw failure
                }
            } else {
                fork = UnsafeRawBufferPointer(start: data, count: count)
            }
        }

        let attributes = api.resetAttributes(entry)
        guard attributes >= 0 else { throw failure }
        for _ in 0..<attributes {
            var name: UnsafePointer<CChar>?
            var value: UnsafeRawPointer?
            var size = 0
            guard api.nextAttribute(entry, &name, &value, &size) == 0, let name else { throw failure }
            if strcmp(name, "com.apple.ResourceFork") == 0 { try accept(value, count: size) }
        }
        var size = 0
        guard let metadata = api.macMetadata(entry, &size) else {
            guard size == 0 else { throw failure }
            return fork
        }
        // AppleDouble uses a 26-byte header followed by big-endian triples
        // of (entry ID, offset, length). ID 2 contains the resource fork.
        guard size >= 26,
              metadata.loadUnaligned(as: UInt32.self).bigEndian == 0x00051607 else { throw failure }
        let count = Int(metadata.loadUnaligned(fromByteOffset: 24, as: UInt16.self).bigEndian)
        guard count <= (size - 26) / 12 else { throw failure }
        for index in 0..<count {
            let offset = 26 + 12 * index
            guard metadata.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian == 2 else { continue }
            let start = Int(metadata.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self).bigEndian)
            let length = Int(metadata.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self).bigEndian)
            guard length > 0 else { continue }
            guard start >= 26 + 12 * count, start <= size, length <= size - start else { throw failure }
            try accept(metadata.advanced(by: start), count: length)
        }
        return fork
    }

    private static func hasResourceFork(_ api: SystemArchiveAPI, _ entry: OpaquePointer) -> Bool {
        do { return try resourceFork(api, entry) != nil }
        catch { return true } // Never authorize deletion when metadata is uncertain.
    }

    static func hasEntries(_ url: URL) throws -> Bool {
        try withReader(url: url, encoding: .automatic) { api, reader in
            var entry: OpaquePointer?
            let status = api.next(reader, &entry)
            if status == 1 { return false }
            guard status == 0 else { throw failure(api, reader) }
            return true
        }
    }

    static func list(_ url: URL, encoding: ArchiveNameEncoding = .automatic) throws -> [ArchiveEntry] {
        try withReader(url: url, encoding: encoding) { api, reader in
            var entries: [ArchiveEntry] = []
            var pathBytes = 0
            var entry: OpaquePointer?
            while true {
                try Task.checkCancellation()
                let status = api.next(reader, &entry)
                if status == 1 { break } // ARCHIVE_EOF
                guard status == 0, let entry, let path = api.pathname(entry) else { throw failure(api, reader) }
                let name = String(cString: path)
                pathBytes += name.utf8.count
                guard entries.count < 100_000, pathBytes <= 32 * 1_024 * 1_024 else { throw ArchiveReadError.listingTooLarge }
                let type = api.filetype(entry)
                let modified = api.mtimeIsSet(entry) != 0
                    ? Date(timeIntervalSince1970: Double(api.mtime(entry)) + Double(api.mtimeNanoseconds(entry)) / 1_000_000_000) : nil
                let created = api.birthtimeIsSet(entry) != 0
                    ? Date(timeIntervalSince1970: Double(api.birthtime(entry)) + Double(api.birthtimeNanoseconds(entry)) / 1_000_000_000) : nil
                entries.append(ArchiveEntry(path: name, size: max(0, api.size(entry)),
                                            isDirectory: type == 0o040000,
                                            isLink: type != 0o040000 && type != 0o100000 || api.hardlink(entry) != nil,
                                            encrypted: api.encrypted(entry) > 0,
                                            hasResourceFork: hasResourceFork(api, entry),
                                            modifiedDate: modified, createdDate: created))
                guard api.skip(reader) >= 0 else { throw failure(api, reader) }
            }
            return entries
        }
    }

    static func read(_ url: URL, entry selected: ArchiveEntry, limit: Int,
                     encoding: ArchiveNameEncoding = .automatic, password: String? = nil,
                     preview: ArchiveByteStream.Preview? = nil) throws -> Data {
        try withSelectedEntry(url, selected, encoding: encoding, password: password) { api, reader, entry in
            guard preview != nil || api.size(entry) <= limit else { throw ArchiveReadError.previewTooLarge }
            if let preview, !preview.encrypted, api.encrypted(entry) > 0 { throw ArchiveReadError.entryUnavailable }
            return try readData(api, reader, size: selected.size, limit: limit, preview: preview)
        }
    }

    /// A single pass-through filter and contiguous stored bytes are required
    /// for the logical position after the header to be a physical file offset.
    static func storedOffset(_ url: URL, entry: ArchiveEntry, encoding: ArchiveNameEncoding) throws -> Int64? {
        try withSelectedEntry(url, entry, encoding: encoding, password: nil) { api, reader, header in
            guard api.encrypted(header) == 0, api.filterCount?(reader) == 1,
                  api.sparseCount?(header) == 0, let format = api.format?(reader) else { return nil }
            switch format & 0xff0000 {
            case 0x30000: // ARCHIVE_FORMAT_TAR
                guard url.pathExtension.lowercased() == "tar" else { return nil }
            case 0x50000: // ARCHIVE_FORMAT_ZIP
                guard url.pathExtension.lowercased() == "zip", let name = api.formatName?(reader),
                      String(cString: name).hasSuffix(" (uncompressed)") else { return nil }
            default: return nil
            }
            return api.filterBytes?(reader, 0)
        }
    }

    private static func withSelectedEntry<T>(_ url: URL, _ selected: ArchiveEntry, encoding: ArchiveNameEncoding,
                                              password: String?, work: (SystemArchiveAPI, OpaquePointer, OpaquePointer) throws -> T) throws -> T {
        try withReader(url: url, encoding: encoding, password: password) { api, reader in
            var entry: OpaquePointer?
            while true {
                try Task.checkCancellation()
                let status = api.next(reader, &entry)
                if status == 1 { throw ArchiveReadError.entryUnavailable }
                guard status == 0, let entry, let path = api.pathname(entry) else { throw failure(api, reader) }
                guard String(cString: path) == selected.path else {
                    guard api.skip(reader) >= 0 else { throw failure(api, reader) }
                    continue
                }
                guard api.filetype(entry) == 0o100000, api.hardlink(entry) == nil,
                      api.size(entry) == selected.size else { throw ArchiveReadError.entryUnavailable }
                return try work(api, reader, entry)
            }
        }
    }

    private static func readData(_ api: SystemArchiveAPI, _ reader: OpaquePointer, size: Int64, limit: Int,
                                 preview: ArchiveByteStream.Preview? = nil) throws -> Data {
        let result = try ArchiveByteStream.read(limit: limit, overflow: .previewTooLarge, preview: preview) { buffer, size in
            let count = api.read(reader, &buffer, size)
            guard count >= 0 else { throw failure(api, reader) }
            return count
        }
        guard result.stopped || result.consumed == size else { throw ArchiveReadError.entryUnavailable }
        return result.data
    }

    /// Office packages are ZIPs. Seek past embedded media and bound the combined
    /// decompressed size of the selected parts, including for inaccurate headers.
    static func readZIPParts(_ data: Data, names: Set<String>, limit: Int) throws -> [String: Data] {
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, let api = SystemArchiveAPI.shared, let zip = api.zip,
                  let reader = api.create() else {
                throw ArchiveError.toolUnavailable
            }
            defer { _ = api.free(reader) }
            // Don't inflate associated AppleDouble files while inspecting a header.
            guard zip(reader) == 0, api.setFormatOption(reader, "zip", "mac-ext", nil) == 0,
                  api.openMemory(reader, base, bytes.count) == 0 else { throw failure(api, reader) }
            var parts: [String: Data] = [:]
            var remaining = limit
            var entry: OpaquePointer?
            for _ in 0..<4_096 {
                try Task.checkCancellation()
                let status = api.next(reader, &entry)
                if status == 1 { return parts }
                guard status == 0, let entry, let path = api.pathname(entry) else { throw failure(api, reader) }
                let name = String(cString: path)
                guard names.contains(name) else {
                    guard api.skip(reader) >= 0 else { throw failure(api, reader) }
                    continue
                }
                guard parts[name] == nil, api.filetype(entry) == 0o100000, api.hardlink(entry) == nil,
                      api.encrypted(entry) == 0 else { throw ArchiveReadError.entryUnavailable }
                let size = api.size(entry)
                guard size >= 0, size <= remaining else { throw ArchiveReadError.previewTooLarge }
                let content = try readData(api, reader, size: size, limit: remaining)
                remaining -= content.count
                parts[name] = content
            }
            throw ArchiveReadError.listingTooLarge
        }
    }

    /// Read selected regular files in one pass, without buffering them in memory.
    /// Only validated application-created paths become filesystem destinations.
    static func extract(_ url: URL, entries: [ArchiveEntry], to directory: URL,
                        encoding: ArchiveNameEncoding = .automatic, password: String? = nil) throws {
        let fm = FileManager.default
        for entry in entries where entry.isDirectory {
            try Task.checkCancellation()
            guard !entry.hasResourceFork else { throw ArchiveReadError.resourceForkUnavailable }
            try fm.createDirectory(at: directory.appendingPathComponent(entry.normalizedPath), withIntermediateDirectories: true)
        }
        var remaining = Dictionary(uniqueKeysWithValues: entries.filter { !$0.isDirectory }.map { ($0.path, $0) })
        try withReader(url: url, encoding: encoding, password: password) { api, reader in
            var entry: OpaquePointer?
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                try Task.checkCancellation()
                let status = api.next(reader, &entry)
                if status == 1 { break }
                guard status == 0, let entry, let path = api.pathname(entry) else { throw failure(api, reader) }
                guard let selected = remaining.removeValue(forKey: String(cString: path)) else {
                    guard api.skip(reader) >= 0 else { throw failure(api, reader) }
                    continue
                }
                guard api.filetype(entry) == 0o100000, api.hardlink(entry) == nil,
                      api.size(entry) == selected.size else { throw ArchiveReadError.extractionUnavailable }
                let output = directory.appendingPathComponent(selected.normalizedPath)
                try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: output, options: .withoutOverwriting)
                let handle = try FileHandle(forWritingTo: output)
                defer { try? handle.close() }
                if let fork = try resourceFork(api, entry) {
                    let fd = handle.fileDescriptor
                    guard selected.hasResourceFork,
                          fsetxattr(fd, "com.apple.ResourceFork", fork.baseAddress, fork.count, 0, 0) == 0,
                          fgetxattr(fd, "com.apple.ResourceFork", nil, 0, 0, 0) == fork.count else {
                        throw ArchiveReadError.resourceForkUnavailable
                    }
                } else if selected.hasResourceFork {
                    throw ArchiveReadError.resourceForkUnavailable
                }
                while true {
                    try Task.checkCancellation()
                    let count = api.read(reader, &buffer, buffer.count)
                    if count == 0 { break }
                    guard count > 0 else { throw failure(api, reader) }
                    try handle.write(contentsOf: Data(buffer.prefix(count)))
                }
                // libarchive omits trailing sparse holes from archive_read_data.
                // Restore the logical length without allocating those holes.
                try handle.truncate(atOffset: UInt64(selected.size))
                var attributes: [FileAttributeKey: Any] = [.posixPermissions: Int(api.permissions(entry) & 0o777) | 0o600]
                if let modified = selected.modifiedDate { attributes[.modificationDate] = modified }
                try fm.setAttributes(attributes, ofItemAtPath: output.path)
            }
        }
        guard remaining.isEmpty else { throw ArchiveReadError.extractionUnavailable }
    }
}
