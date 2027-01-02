import Foundation
import UniformTypeIdentifiers

struct ArchivePreviewText: Sendable {
    let text: String
    let encoding: String?
    let truncated: Bool
    let lines: ArchiveTextLines

    init(_ text: String, encoding: String? = nil, truncated: Bool = false) {
        self.text = text
        self.encoding = encoding
        self.truncated = truncated
        lines = ArchiveTextLines(text)
    }

    static let limit = 2 * 1_024 * 1_024
    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    static func decode(_ data: Data, name: String, partial: Bool = false) -> Self? {
        let bytes: Data
        if data.starts(with: "bplist00".utf8) {
            guard !partial, let xml = propertyListXML(data) else { return nil }
            bytes = xml
        } else {
            bytes = data
        }
        let truncated = partial || bytes.count > limit
        let prefix = bytes.prefix(limit)
        func read(_ encoding: String.Encoding, skipping bom: Int = 0) -> String? {
            // The byte limit can split the last character, including a surrogate pair.
            let content = prefix.dropFirst(bom)
            for tail in 0...(truncated ? 3 : 0) {
                let part = content.dropLast(tail)
                if encoding == .utf16 && !part.count.isMultiple(of: 2) { continue }
                if encoding == .utf32 && !part.count.isMultiple(of: 4) { continue }
                if let text = String(data: part, encoding: encoding) { return text }
            }
            return nil
        }

        let text: String?
        let encoding: String
        if prefix.starts(with: [0xff, 0xfe, 0, 0]) || prefix.starts(with: [0, 0, 0xfe, 0xff]) {
            text = read(.utf32)
            encoding = "UTF-32"
        } else if prefix.starts(with: [0xff, 0xfe]) || prefix.starts(with: [0xfe, 0xff]) {
            text = read(.utf16)
            encoding = "UTF-16"
        } else if prefix.starts(with: [0xef, 0xbb, 0xbf]) {
            text = read(.utf8, skipping: 3)
            encoding = "UTF-8"
        } else if let utf8 = read(.utf8) {
            // Content detection also covers dotfiles, scripts and extensionless files.
            text = utf8
            encoding = data.starts(with: "bplist00".utf8) ? "二进制 plist → XML" : "UTF-8"
        } else {
            // Legacy encodings can mistake arbitrary binary data for valid characters.
            let ext = (name as NSString).pathExtension.lowercased()
            guard ext.isEmpty || ["log", "ini", "conf", "cfg", "csv", "tsv", "md", "srt"].contains(ext)
                    || UTType(filenameExtension: ext)?.conforms(to: .text) == true else { return nil }
            text = read(gb18030)
            encoding = "GB18030"
        }
        guard let text, !text.unicodeScalars.contains(where: {
            switch $0.value {
            case 9...13, 27: false // whitespace and terminal escapes in logs
            case 0...31, 127...159: true
            default: false
            }
        }) else { return nil }
        // UTF-16 and GB18030 input may expand when displayed as UTF-8.
        let utf8 = text.utf8
        guard utf8.count > limit else { return Self(text, encoding: encoding, truncated: truncated) }
        var end = utf8.index(utf8.startIndex, offsetBy: limit)
        while utf8[end] & 0xc0 == 0x80 { utf8.formIndex(before: &end) }
        return Self(String(decoding: utf8[..<end], as: UTF8.self), encoding: encoding, truncated: true)
    }

    private static func propertyListXML(_ data: Data) -> Data? {
        guard data.count <= limit,
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return nil }
        // Shared binary plist objects expand once per reference in XML. Bound the
        // expanded tree before letting Foundation serialize it.
        var budget = limit
        func fits(_ value: Any, depth: Int) -> Bool {
            budget -= 32 + depth
            guard budget > 0, depth < 64 else { return false }
            switch value {
            case let string as NSString: budget -= string.length
            case let data as NSData: budget -= data.length
            case let array as NSArray: return array.allSatisfy { fits($0, depth: depth + 1) }
            case let dictionary as NSDictionary:
                return dictionary.allSatisfy { fits($0.key, depth: depth + 1) && fits($0.value, depth: depth + 1) }
            default: break
            }
            return budget >= 0
        }
        guard fits(root, depth: 0) else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }
}
