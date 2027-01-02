import Darwin
import Foundation

/// libarchive gives us the decoded name and data offset, but not the stored
/// length. Check the physical extent independently before handing it to pread.
/// Unsupported ZIP layouts stay on the normal, bounded archive reader.
enum ArchiveStoredZIP {
    static func contains(_ bytes: Range<Int>, in fd: Int32, fileSize: Int) throws -> Bool {
        guard let directory = directory(in: fd, fileSize: fileSize),
              bytes.upperBound <= directory.offset else { return false }

        // Keep a sliding window plus the candidate record. A large directory
        // must not require loading all member names and comments into memory.
        var window = Data(), base = 0, position = 0
        func ensure(_ count: Int) -> Bool {
            guard count <= directory.size - position else { return false }
            if position + count > base + window.count {
                let size = min(directory.size - position, max(128 * 1_024, count))
                guard let data = read(fd, at: directory.offset + position, count: size) else { return false }
                window = data
                base = position
            }
            return true
        }

        // Central directory records need not be in physical order. The nearest
        // local header before the data must own it, with no intervening header.
        var candidate: (record: Data, lengths: Lengths)?
        for _ in 0..<directory.count {
            try Task.checkCancellation()
            guard ensure(46) else { return false }
            let index = position - base
            guard window.u32(index) == 0x02014b50, window.u16(index + 34) == 0 else { return false }
            let extraStart = 46 + window.u16(index + 28)
            let extraEnd = extraStart + window.u16(index + 30)
            let length = extraEnd + window.u16(index + 32)
            guard length <= directory.size - position, ensure(extraEnd) else { return false }
            let record = window[(position - base)...].prefix(extraEnd)
            guard let lengths = Lengths(record, at: 20, extra: extraStart..<extraEnd, header: record.u32(42)),
                  lengths.header < directory.offset, !bytes.contains(lengths.header) else { return false }
            if lengths.header < bytes.lowerBound {
                if lengths.header == candidate?.lengths.header { return false }
                if lengths.header > (candidate?.lengths.header ?? -1) { candidate = (record, lengths) }
            }
            position += length
        }
        guard position == directory.size, let (record, lengths) = candidate,
              lengths.packed == bytes.count, lengths.size == bytes.count,
              record.u16(10) == 0, record.u16(8) & 1 == 0,
              (30...131_100).contains(bytes.lowerBound - lengths.header),
              let local = read(fd, at: lengths.header, count: bytes.lowerBound - lengths.header),
              local.u32(0) == 0x04034b50, local.u16(8) == 0,
              local.u16(6) == record.u16(8), local.u16(26) == record.u16(28),
              30 + local.u16(26) + local.u16(28) == local.count else { return false }
        let nameEnd = 30 + local.u16(26)
        guard local[30..<nameEnd].elementsEqual(record.dropFirst(46).prefix(local.u16(26))),
              let localLengths = Lengths(local, at: 18, extra: nameEnd..<local.count) else { return false }
        // A data descriptor permits placeholders in the local header.
        let descriptor = local.u16(6) & 8 != 0
        return (localLengths.size == bytes.count || (descriptor && localLengths.size == 0))
            && (localLengths.packed == bytes.count || (descriptor && localLengths.packed == 0))
    }

    private static func directory(in fd: Int32, fileSize: Int) -> (offset: Int, size: Int, count: Int)? {
        // End of central directory, followed by at most 65535 comment bytes.
        guard fileSize >= 22, let footer = read(fd, at: fileSize - 22, count: 22) else { return nil }
        let noComment = footer.u32(0) == 0x06054b50 && footer.u16(20) == 0
        let start = max(0, fileSize - 22 - (noComment ? 0 : 65_535))
        guard let tail = noComment ? footer : read(fd, at: start, count: fileSize - start),
              let end = tail.range(of: Data([0x50, 0x4b, 0x05, 0x06]), options: .backwards)?.lowerBound,
              end + 22 <= tail.count, end + 22 + tail.u16(end + 20) == tail.count,
              tail.u32(end + 4) == 0, tail.u16(end + 8) == tail.u16(end + 10) else { return nil }
        var boundary = start + end
        var count = tail.u16(end + 10), size = tail.u32(end + 12), offset = tail.u32(end + 16)
        // Some writers emit ZIP64 records while still filling in all the
        // ordinary fields whose values fit in a 32-bit directory.
        if count == 0xffff || size == 0xffffffff || offset == 0xffffffff || offset != boundary - size {
            guard boundary >= 20, let locator = read(fd, at: boundary - 20, count: 20),
                  locator.u32(0) == 0x07064b50, locator.u32(4) == 0, locator.u32(16) == 1,
                  let index = locator.u64(8), index <= boundary - 76,
                  let record = read(fd, at: index, count: 56), record.u32(0) == 0x06064b50,
                  record.u64(4) == boundary - 20 - index - 12, record.u64(16) == 0,
                  let n = record.u64(32), n == record.u64(24),
                  let length = record.u64(40), let base = record.u64(48) else { return nil }
            (count, size, offset, boundary) = (n, length, base, index)
        }
        guard count <= 100_000, size <= 32 * 1_024 * 1_024, offset == boundary - size else { return nil }
        return (offset, size, count)
    }

    /// ZIP64 places only the overflowing fields in extra record 0x0001, in
    /// uncompressed-size, compressed-size, local-header-offset order.
    private struct Lengths {
        let packed, size, header: Int

        init?(_ data: Data, at start: Int, extra: Range<Int>, header: Int = 0) {
            var packed = data.u32(start), size = data.u32(start + 4), offset = header
            if packed == 0xffffffff || size == 0xffffffff || offset == 0xffffffff {
                var cursor = extra.lowerBound
                while cursor + 4 <= extra.upperBound, data.u16(cursor) != 1 {
                    cursor += 4 + data.u16(cursor + 2)
                }
                guard cursor + 4 <= extra.upperBound else { return nil }
                let end = cursor + 4 + data.u16(cursor + 2)
                guard end <= extra.upperBound else { return nil }
                cursor += 4
                func extend(_ field: inout Int) -> Bool {
                    guard field == 0xffffffff else { return true }
                    guard cursor + 8 <= end, let value = data.u64(cursor) else { return false }
                    field = value
                    cursor += 8
                    return true
                }
                guard extend(&size), extend(&packed), extend(&offset) else { return nil }
            }
            (self.packed, self.size, self.header) = (packed, size, offset)
        }
    }

    private static func read(_ fd: Int32, at offset: Int, count: Int) -> Data? {
        var data = Data(count: count)
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(offset)) }
        return n == count ? data : nil
    }
}

private extension Data {
    func u16(_ index: Int) -> Int {
        withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: index, as: UInt16.self).littleEndian) }
    }

    func u32(_ index: Int) -> Int {
        withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: index, as: UInt32.self).littleEndian) }
    }

    func u64(_ index: Int) -> Int? {
        withUnsafeBytes { Int(exactly: $0.loadUnaligned(fromByteOffset: index, as: UInt64.self).littleEndian) }
    }
}
