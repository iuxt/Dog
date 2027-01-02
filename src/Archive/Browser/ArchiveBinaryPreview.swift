import SwiftUI

struct ArchiveBinaryPreview: View {
    let bytes: Data

    var body: some View {
        GeometryReader { geometry in
            let margin: CGFloat = geometry.size.width < 380 ? 8 : 20
            // Keep the heading and rows at the same origin even when macOS
            // reserves part of the scroll view for a permanent scrollbar.
            let scrollbar = NSScroller.preferredScrollerStyle == .legacy
                ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            let width = geometry.size.width - 2 * margin - scrollbar
            let dump = ArchiveHexDump(width: width - 20)
            let inset = max(0, floor((width - dump.lineWidth) / 2))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text("偏移").font(.callout).frame(width: dump.offsetWidth, alignment: .leading)
                    Text(verbatim: dump.headings)
                }
                .foregroundStyle(.secondary)
                .padding(.leading, inset).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.035))
                Divider()
                ScrollView {
                    Text(dump.format(bytes)).lineSpacing(4)
                        .textSelection(.enabled).fixedSize()
                        .padding(.leading, inset).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(Font(dump.font))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator))
            .padding(.horizontal, margin)
        }
        .padding(.top, 2)
    }
}

struct ArchiveHexDump {
    private static let hex = (0...255).map { String(format: "%02X", $0) }
    let columns: Int
    let font: NSFont
    let offsetWidth: CGFloat
    let lineWidth: CGFloat

    init(width: CGFloat) {
        // Each four-byte group adds 11 hex characters, a two-space gap and
        // four ASCII characters. The offset and its gap take six more.
        let base = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let cell = "0".size(withAttributes: [.font: base]).width
        let groups = min(16, max(2, (Int(width / cell) - 6) / 17))
        columns = groups * 4
        let characters = CGFloat(6 + groups * 17)
        let size = min(14, max(11, floor(12 * width / (cell * characters))))
        font = .monospacedSystemFont(ofSize: size, weight: .regular)
        let advance = "0".size(withAttributes: [.font: font]).width
        offsetWidth = advance * 6
        lineWidth = ceil(advance * characters)
    }

    var headings: String { hexadecimal(Data(0..<UInt8(columns))) + "  ASCII" }

    private func hexadecimal(_ bytes: Data) -> String {
        var result = ""
        for (index, byte) in bytes.enumerated() {
            if index > 0 { result += index.isMultiple(of: 4) ? "  " : " " }
            result += Self.hex[Int(byte)]
        }
        return result
    }

    func format(_ bytes: Data) -> AttributedString {
        var result = AttributedString()
        let fieldWidth = columns * 3 - 1 + (columns / 4 - 1)
        for offset in stride(from: 0, to: bytes.count, by: columns) {
            let row = bytes.dropFirst(offset).prefix(columns)
            let hex = hexadecimal(row).padding(toLength: fieldWidth, withPad: " ", startingAt: 0)
            let ascii = row.map { (32...126).contains($0) ? $0 : UInt8(ascii: ".") }
            if offset > 0 { result += "\n" }
            var address = AttributedString(String(format: "%04X  ", offset))
            address.foregroundColor = .secondary
            result += address
            result += AttributedString(hex + "  ")
            var characters = AttributedString(String(decoding: ascii, as: UTF8.self))
            characters.foregroundColor = .secondary
            result += characters
        }
        return result
    }
}
