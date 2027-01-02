import Foundation

/// A text-only preview. Never follow package relationships, open attachments or evaluate formulas.
enum ArchiveOfficePreview {
    fileprivate static let xmlLimit = 8 * 1_024 * 1_024

    static func text(_ data: Data, extension ext: String) throws -> String? {
        try Task.checkCancellation()
        let names: [String], kind: OfficeText.Part, heading: String?
        switch ext.lowercased() {
        case "docx", "docm":
            names = ["word/document.xml"]; kind = .body; heading = nil
        case "odt":
            names = ["content.xml"]; kind = .openDocument; heading = nil
        case "pptx", "pptm":
            names = (1...128).map { "ppt/slides/slide\($0).xml" }
            kind = .body; heading = "幻灯片"
        case "xlsx", "xlsm":
            names = (1...128).map { "xl/worksheets/sheet\($0).xml" }
            kind = .sheet; heading = "工作表"
        default: return nil
        }
        var wanted = Set(names)
        let strings = "xl/sharedStrings.xml"
        if kind == .sheet { wanted.insert(strings) }
        do {
            let parts = try SystemArchiveReader.readZIPParts(data, names: wanted, limit: xmlLimit)
            let reader = OfficeText()
            if let shared = parts[strings] { try reader.parse(shared, as: .strings) }
            for (index, name) in names.enumerated() {
                guard let part = parts[name] else { continue }
                try reader.parse(part, as: kind, heading: heading.map { "\($0) \(index + 1)" })
                if reader.truncated { break }
            }
            let text = reader.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        } catch is CancellationError { throw CancellationError() }
        catch { return nil }
    }
}

private final class OfficeText: NSObject, XMLParserDelegate {
    enum Part { case body, openDocument, strings, sheet }
    private static let outputLimit = 512 * 1_024
    private var part = Part.body
    // One UTF-8 buffer and a four-byte end offset per <si/>. Both are bounded
    // by the XML budget, even for large tables of empty shared strings.
    private var stringBytes: [UInt8] = []
    private var stringOffsets: [UInt32] = [0]
    private var field = ""
    private var inText = false
    private var inPhoneticRun = false
    private var shared = false
    private var column = 0
    private(set) var output = ""
    private(set) var truncated = false

    func parse(_ data: Data, as part: Part, heading: String? = nil) throws {
        try Task.checkCancellation()
        // Reject DTDs before the parser can expand entities. Exclude UTF-16/32
        // because a byte search can't recognize their declarations.
        guard !data.contains(0), data.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw ArchiveReadError.invalidListing }
        self.part = part
        if let heading { output += "\n\(heading)\n" }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        let success = parser.parse()
        try Task.checkCancellation()
        guard truncated || (success && parser.parserError == nil) else { throw ArchiveReadError.invalidListing }
    }

    // A small string table can be referenced many times, so the XML byte limit alone is insufficient.
    private func append(_ text: String, _ parser: XMLParser) {
        let remaining = Self.outputLimit - output.utf8.count
        guard text.utf8.count <= remaining else {
            output += String(decoding: text.utf8.prefix(max(0, remaining)), as: UTF8.self).dropLast()
            output += "\n…（仅显示部分内容）"
            truncated = true
            parser.abortParsing()
            return
        }
        output += text
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if Task.isCancelled { parser.abortParsing(); return }
        switch (part, name) {
        case (.body, "t"), (.strings, "t"), (.sheet, "v"), (.sheet, "t"), (.openDocument, "p"), (.openDocument, "h"):
            inText = true
        case (.strings, "rPh"), (.sheet, "rPh"): inPhoneticRun = true
        case (.openDocument, "s") where inText:
            let count = attributes.first { $0.key == "c" || $0.key.hasSuffix(":c") }.flatMap { Int($0.value) } ?? 1
            // text:c is untrusted. One extra space is enough to signal truncation.
            append(String(repeating: " ", count: min(max(1, count), Self.outputLimit + 1)), parser)
        case (.body, "tab"), (.openDocument, "tab"): append("\t", parser)
        case (.body, "br"), (.body, "cr"), (.openDocument, "line-break"): append("\n", parser)
        case (.sheet, "c"):
            shared = attributes["t"] == "s"
            // Keep gaps in sparse rows without allocating a grid based on untrusted cell coordinates.
            var target = 0
            for byte in (attributes["r"] ?? "").utf8.prefix(3) {
                guard (65...90).contains(byte) else { break }
                target = target * 26 + Int(byte - 64)
            }
            let next = max(target, column + 1)
            let tabs = min(16, next - max(column, 1))
            append(String(repeating: "\t", count: tabs), parser)
            column = next
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inText, !inPhoneticRun else { return }
        if part == .strings {
            guard string.utf8.count <= ArchiveOfficePreview.xmlLimit - stringBytes.count else {
                parser.abortParsing()
                return
            }
            stringBytes.append(contentsOf: string.utf8)
        } else if shared { field += string }
        else { append(string, parser) }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch (part, name) {
        case (.body, "t"), (.sheet, "v"), (.sheet, "t"), (.strings, "t"): inText = false
        case (.strings, "rPh"), (.sheet, "rPh"): inPhoneticRun = false
        case (.body, "p"), (.openDocument, "p"), (.openDocument, "h"), (.sheet, "row"):
            inText = false
            column = 0
            append("\n", parser)
        case (.strings, "si"):
            stringOffsets.append(UInt32(stringBytes.count))
        case (.sheet, "c"):
            if shared, let index = Int(field), index >= 0, index < stringOffsets.count - 1 {
                let start = Int(stringOffsets[index]), end = Int(stringOffsets[index + 1])
                append(String(decoding: stringBytes[start..<end], as: UTF8.self), parser)
            }
            field = ""
            shared = false
        default: break
        }
    }
}
