import Foundation

/// Both libarchive and 7zz feed the same bounded collector. Ordinary reads
/// still require EOF. Only an inline preview can opt into stopping early.
enum ArchiveByteStream {
    struct Preview: Sendable {
        static let sampleSize = 512
        let size: Int64
        let encrypted: Bool
        let bytesToKeep: @Sendable (Data) throws -> Int
    }

    static func read(limit: Int, overflow: ArchiveReadError, preview: Preview? = nil,
                     next: (inout [UInt8], Int) throws -> Int) throws -> (data: Data, stopped: Bool, consumed: Int) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        var sampling = preview != nil
        var keep = sampling ? Preview.sampleSize : limit
        var consumed = 0
        while true {
            try Task.checkCancellation()
            if let preview, sampling, data.count == Preview.sampleSize {
                sampling = false
                keep = try preview.bytesToKeep(data)
                guard keep >= data.count, keep <= limit else { throw overflow }
            }
            // Encrypted entries need the reader's final password and integrity
            // checks, even when most of the output can be discarded.
            if let preview, !preview.encrypted, data.count == keep, keep < preview.size {
                return (data, true, consumed)
            }
            let request = data.count < keep ? min(buffer.count, keep - data.count) : buffer.count
            let count = try next(&buffer, request)
            if count == 0 { return (data, false, consumed) }
            guard count > 0, count <= request, count <= limit - consumed else { throw overflow }
            consumed += count
            if data.count < keep { data.append(contentsOf: buffer.prefix(count)) }
        }
    }
}
