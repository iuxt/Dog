import Foundation
import Darwin

/// A stored entry is a contiguous region in an already-open archive. Pin the
/// file identity, and never let a player request reach the next entry.
struct ArchiveMediaRegion: Sendable {
    private let file: FileHandle
    private let offset: Int64
    private let stamp: FileDeletionSnapshot.Fingerprint
    let count: Int

    init?(_ url: URL, entry: ArchiveEntry, encoding: ArchiveNameEncoding) throws {
        guard entry.canPreview, !entry.encrypted, entry.size > 0,
              ["zip", "tar"].contains(ArchiveFormat.suffix(for: url)) else { return nil }
        if let packed = entry.packedSize, packed != entry.size { return nil }
        try ArchiveReader.validate(url, password: nil)
        let stamp = try FileDeletionSnapshot.Fingerprint(url)
        guard let offset = try SystemArchiveReader.storedOffset(url, entry: entry, encoding: encoding),
              offset >= 0, offset <= stamp.size, entry.size <= stamp.size - offset else { return nil }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw ArchiveReadError.entryUnavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if url.pathExtension.lowercased() == "zip" {
            let range = Int(offset)..<Int(offset + entry.size)
            guard try ArchiveStoredZIP.contains(range, in: file.fileDescriptor, fileSize: Int(stamp.size)) else {
                return nil
            }
        }
        self.file = file
        self.stamp = stamp
        self.offset = offset
        self.count = Int(entry.size)
        guard try FileDeletionSnapshot.Fingerprint(url) == stamp else { throw ArchiveReadError.archiveChanged }
    }

    static let chunkSize = 128 * 1_024

    func read(start: Int, length: Int) throws -> Data {
        guard start >= 0, start <= count, length > 0, length <= Self.chunkSize,
              length <= count - start else { throw ArchiveReadError.entryUnavailable }
        var info = stat()
        let fd = file.fileDescriptor
        guard fstat(fd, &info) == 0, info.st_dev == stamp.id.device, info.st_ino == stamp.id.inode,
              info.st_size == stamp.size, info.st_mtimespec.tv_sec == stamp.modifiedSeconds,
              info.st_mtimespec.tv_nsec == stamp.modifiedNanoseconds,
              info.st_ctimespec.tv_sec == stamp.changedSeconds,
              info.st_ctimespec.tv_nsec == stamp.changedNanoseconds else { throw ArchiveReadError.archiveChanged }
        var data = Data(count: length)
        let received = data.withUnsafeMutableBytes { buffer in
            pread(fd, buffer.baseAddress, length, offset + Int64(start))
        }
        guard received == length else { throw ArchiveReadError.entryUnavailable }
        return data
    }
}
