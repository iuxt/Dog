import CryptoKit
import Darwin
import Foundation

extension FinderLocation {
    func save(_ config: FinderConfiguration) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(config).write(to: settings, options: .atomic)
    }

    func contentURL(_ id: UUID) -> URL { templates.appendingPathComponent(id.uuidString) }

    func templateText(_ template: FinderTemplate) throws -> String {
        guard template.content == .text else { return "" }
        return try String(contentsOf: contentURL(template.id), encoding: .utf8)
    }

    func saveTemplate(_ template: FinderTemplate, replacing oldID: UUID?, text: String, source: URL?,
                      in config: FinderConfiguration) throws -> FinderConfiguration {
        guard template.valid else { throw FinderError("请填写模板名称和有效的文件名。") }
        var updated = config
        var item = template
        // Commit a new file first, then publish its ID. An interrupted update
        // cannot leave an existing menu entry pointing at half-written data.
        item.id = UUID()
        if !item.imported { item.content = text.isEmpty ? .empty : .text }
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let destination = contentURL(item.id)
        do {
            if item.imported {
                let values = try source?.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard let source, values?.isRegularFile == true, values?.isSymbolicLink != true else {
                    throw FinderError("请选择普通文件作为模板。")
                }
                try FileManager.default.copyItem(at: source, to: destination)
            } else if item.content == .text {
                try Data(text.utf8).write(to: destination, options: .withoutOverwriting)
            }
            if let oldID, let index = updated.templates.firstIndex(where: { $0.id == oldID }) {
                updated.templates[index] = item
            } else {
                updated.templates.append(item)
            }
            try save(updated)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        if let oldID { try? FileManager.default.removeItem(at: contentURL(oldID)) }
        return updated
    }
}

enum FinderFiles {
    static func create(_ item: FinderTemplate, in folder: URL, location: FinderLocation) throws -> URL {
        guard item.valid else { throw FinderError("模板文件名无效。") }
        let source = location.contentURL(item.id)
        let name = item.filename as NSString
        let ext = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
        let stem = name.deletingPathExtension
        for number in 1...10000 {
            let candidate = number == 1 ? item.filename : "\(stem) \(number)\(ext)"
            let output = folder.appendingPathComponent(candidate, isDirectory: false)
            do {
                if item.content == .empty {
                    try Data().write(to: output, options: .withoutOverwriting)
                } else {
                    try FileManager.default.copyItem(at: source, to: output)
                }
                return output
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw FinderError("同名文件太多，请更换模板文件名。")
    }

    static func rename(_ url: URL, to name: String) throws -> URL {
        guard FinderTemplate.validName(name) else { throw FinderError("文件名无效。") }
        if name == url.lastPathComponent { return url }
        let output = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
        guard renamex_np(url.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return output
    }

    static func setHidden(_ hidden: Bool, at url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let flag = UInt32(UF_HIDDEN)
        let flags = hidden ? info.st_flags | flag : info.st_flags & ~flag
        guard lchflags(url.path, flags) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func digest(_ algorithm: FinderDigest, of url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw FinderError("只支持普通文件。")
        }
        func compute<H: HashFunction>(_ type: H.Type) throws -> String {
            var hasher = H()
            // Release FileHandle's temporary objects on every chunk, even within a multi-file task.
            while let block = try autoreleasepool(invoking: { try handle.read(upToCount: 1024 * 1024) }),
                  !block.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: block)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        switch algorithm {
        case .sha256: return try compute(SHA256.self)
        case .sha512: return try compute(SHA512.self)
        case .sha1: return try compute(Insecure.SHA1.self)
        case .md5: return try compute(Insecure.MD5.self)
        }
    }
}
