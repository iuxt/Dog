import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct ArchivePreviewImage {
    let thumbnail: CGImage
    let format: String
    let width: Int
    let height: Int
}

/// Only complete, reusable bytes can be passed to system Quick Look.
/// A clipped prefix is released once it has been converted to display content.
struct ArchivePreparedPreview: Identifiable {
    enum Content {
        case empty
        case text(ArchivePreviewText, note: String? = nil)
        case table(ArchivePreviewTable, source: ArchivePreviewText)
        case binary(String, note: String)
        case image(ArchivePreviewImage)
        case pdf(PDFDocument)
        case media(String, Data, ArchiveMediaRegion?)
        case unavailable(String)
    }

    let id = UUID()
    let data: Data?
    let content: Content

    static func prepare(_ url: URL, entry: ArchiveEntry, password: String?,
                        encoding: ArchiveNameEncoding = .automatic, verifiedZIP: ArchiveEditor? = nil) async throws -> sending Self {
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if entry.size > ArchivePreviewText.limit, ArchiveMediaPreview.supports(ext),
           let region = try ArchiveMediaRegion(url, entry: entry, encoding: encoding) {
            let header = try region.read(start: 0, length: ArchiveByteStream.Preview.sampleSize)
            return Self(data: nil, content: .media(ext, header, region))
        }
        let data = try await ArchiveBrowserService.preview(url, entry: entry, password: password,
            encoding: encoding, verifiedZIP: verifiedZIP) { sample in
                try bytesToKeep(sample, entry: entry)
            }
        try Task.checkCancellation()
        if data.count == entry.size { return try await complete(data, name: entry.name) }
        let content = try textOrBinary(data, name: entry.name, partial: true)
        try Task.checkCancellation()
        return Self(data: nil, content: content)
    }

    // A Quick Look request can also supply a visible pane without reading twice.
    static func complete(_ data: Data, name: String) async throws -> sending Self {
        try Task.checkCancellation()
        let content = try render(data, name: name)
        try Task.checkCancellation()
        if case .media = content { return Self(data: data, content: content) }
        return Self(data: data.count <= ArchivePreviewText.limit ? data : nil, content: content)
    }

    // Inspect a short prefix before committing to a decoder. Only formats
    // needing random access / the entire file may use the full 64 MiB budget.
    private static func bytesToKeep(_ sample: Data, entry: ArchiveEntry) throws -> Int {
        let ext = (entry.name as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let image = type?.conforms(to: .image) == true && type?.conforms(to: .svg) != true
        if ext == "pdf" || sample.starts(with: "%PDF-".utf8) || ArchiveMediaPreview.supports(ext)
            || ["docx", "docm", "xlsx", "xlsm", "pptx", "pptm", "odt"].contains(ext)
            || image || hasImageHeader(sample) {
            guard entry.size <= ArchiveBrowserService.previewLimit else { throw ArchiveReadError.previewTooLarge }
            return Int(entry.size)
        }
        if sample.starts(with: "bplist00".utf8) {
            return entry.size <= ArchivePreviewText.limit ? Int(entry.size) : sample.count
        }
        guard ArchivePreviewText.decode(sample, name: entry.name, partial: true) != nil else { return sample.count }
        return min(Int(entry.size), ArchivePreviewText.limit)
    }

    private static func hasImageHeader(_ sample: Data) -> Bool {
        let source = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(source, sample as CFData, false)
        guard let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .svg)
    }

    static func render(_ data: Data, name: String) throws -> Content {
        guard !data.isEmpty else { return .empty }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "pdf" || data.starts(with: "%PDF-".utf8) {
            guard let document = PDFDocument(data: data) else { return .unavailable("无法读取此 PDF。") }
            guard !document.isLocked else { return .unavailable("此 PDF 需要单独的密码。") }
            guard document.pageCount > 0 else { return .empty }
            return .pdf(document)
        }
        if ArchiveMediaPreview.supports(ext) { return .media(ext, data, nil) }
        if let text = try ArchiveOfficePreview.text(data, extension: ext) {
            return .text(ArchivePreviewText(text), note: "仅显示文档文字")
        }
        if let image = thumbnail(data) { return .image(image) }
        return try textOrBinary(data, name: name, partial: false)
    }

    private static func textOrBinary(_ data: Data, name: String, partial: Bool) throws -> Content {
        try Task.checkCancellation()
        if let source = ArchivePreviewText.decode(data, name: name, partial: partial) {
            let ext = (name as NSString).pathExtension.lowercased()
            if ["csv", "tsv"].contains(ext),
               let table = try ArchivePreviewTable(source.text, separator: ext == "csv" ? "," : "\t", truncated: source.truncated) {
                return .table(table, source: source)
            }
            return .text(source, note: source.truncated ? "仅显示开头部分（最多 2 MiB）" : nil)
        }
        return binaryPreview(data, partial: partial)
    }

    private static func binaryPreview(_ data: Data, partial: Bool) -> Content {
        let prefix = data.prefix(ArchiveByteStream.Preview.sampleSize)
        let lines = stride(from: 0, to: prefix.count, by: 8).map { offset in
            let bytes = prefix.dropFirst(offset).prefix(8)
            let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            let ascii = bytes.map { (32...126).contains($0) ? $0 : UInt8(ascii: ".") }
            return String(format: "%04X  ", offset) + hex.padding(toLength: 23, withPad: " ", startingAt: 0)
                + "  " + String(decoding: ascii, as: UTF8.self)
        }
        let note = partial || data.count > prefix.count ? "十六进制 · 前 \(prefix.count) 字节" : "十六进制"
        return .binary(lines.joined(separator: "\n"), note: note)
    }

    private static func thumbnail(_ data: Data) -> ArchivePreviewImage? {
        // Use the detected type so images without an extension work too. Keep
        // vector markup as source text and let PDFKit handle PDF documents.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              type.conforms(to: .image), !type.conforms(to: .svg) else { return nil }
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_600,
        ] as CFDictionary) else { return nil }
        // The thumbnail is already oriented. Report the original pixel dimensions in that orientation.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rotated = (5...8).contains(properties?[kCGImagePropertyOrientation] as? Int ?? 1)
        let width = properties?[rotated ? kCGImagePropertyPixelHeight : kCGImagePropertyPixelWidth] as? Int
        let height = properties?[rotated ? kCGImagePropertyPixelWidth : kCGImagePropertyPixelHeight] as? Int
        let format = type == .jpeg ? "JPEG" : type.preferredFilenameExtension?.uppercased() ?? ""
        return ArchivePreviewImage(thumbnail: thumbnail, format: format,
            width: width ?? thumbnail.width, height: height ?? thumbnail.height)
    }
}
