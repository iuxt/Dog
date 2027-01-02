import AppKit

extension ArchiveEntrySortComparator.Field {
    var title: String {
        switch self {
        case .name: "名称"
        case .modified: "修改时间"
        case .kind: "种类"
        case .size: "大小"
        case .packed: "压缩后大小"
        case .created: "创建时间"
        }
    }

    var initialWidth: CGFloat {
        switch self {
        case .name: 166
        case .modified, .created: 140
        case .kind: 102
        case .size: 82
        case .packed: 102
        }
    }

    private static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()

    enum Format { case standard, short, full }

    func value(for entry: ArchiveEntry, format: Format = .standard) -> String {
        switch self {
        case .name: return format == .full ? entry.normalizedPath : entry.name
        case .kind: return entry.kindDescription
        case .modified, .created:
            guard let date = (self == .modified ? entry.modifiedDate : entry.createdDate) else { return "—" }
            return format == .full ? date.formatted(date: .complete, time: .complete) : Self.timestamp.string(from: date)
        case .size, .packed:
            guard !entry.isDirectory, let bytes = (self == .size ? entry.size : entry.packedSize) else { return "—" }
            if format == .short && bytes < 1000 { return "\(bytes) B" }
            return format == .full ? "\(bytes) 字节" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }
}

/// The outline supplies the indentation. Keep the two trailing labels aligned
/// across levels and truncate the name before taking space from the timestamp.
final class ArchiveNameCell: NSTableCellView {
    typealias Field = ArchiveEntrySortComparator.Field
    private let title = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let lock = NSImageView()
    private let kind = NSTextField(labelWithString: "")
    private let sizes = NSTextField(labelWithString: "")
    private let dates = NSTextField(labelWithString: "")
    private let compact: Bool

    init(compact: Bool) {
        self.compact = compact
        super.init(frame: .zero)
        addSubview(icon)
        imageView = icon
        addSubview(title)
        textField = title
        title.lineBreakMode = .byTruncatingMiddle
        lock.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "已加密")
        lock.contentTintColor = .secondaryLabelColor
        addSubview(lock)
        if compact {
            for label in [sizes, kind, dates] {
                label.font = .monospacedDigitSystemFont(ofSize: label === sizes ? 12 : 11, weight: .regular)
                label.textColor = .secondaryLabelColor
                label.lineBreakMode = .byTruncatingTail
                if label !== kind { label.alignment = .right }
                addSubview(label)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ entry: ArchiveEntry, fields: Set<Field>, image: NSImage?) {
        title.stringValue = entry.name
        icon.image = image
        lock.isHidden = !entry.encrypted
        var tip = [entry.normalizedPath]
        if entry.encrypted { tip.append("已加密") }
        if compact {
            kind.stringValue = fields.contains(.kind) ? entry.kindDescription : ""
            if fields.contains(.size) && fields.contains(.packed) {
                // Make both values fit beside the name, even for byte-sized entries.
                sizes.stringValue = entry.isDirectory ? "—" : [Field.size, .packed]
                    .map { $0.value(for: entry, format: .short) }.joined(separator: " → ")
                sizes.setAccessibilityLabel("大小、压缩后大小")
            } else if fields.contains(.packed) {
                sizes.stringValue = "压缩后 " + Field.packed.value(for: entry)
                sizes.setAccessibilityLabel("压缩后大小")
            } else {
                sizes.stringValue = fields.contains(.size) ? Field.size.value(for: entry) : ""
                sizes.setAccessibilityLabel("大小")
            }
            var dateParts: [String] = []
            if fields.contains(.modified) { dateParts.append(Field.modified.value(for: entry)) }
            if fields.contains(.created) { dateParts.append("创建 " + Field.created.value(for: entry)) }
            dates.stringValue = dateParts.joined(separator: " · ")
            dates.setAccessibilityLabel([Field.modified, .created].filter(fields.contains).map(\.title).joined(separator: "、"))
            for field in Field.allCases where field != .name && fields.contains(field) {
                tip.append(field.title + "  " + field.value(for: entry, format: .full))
            }
        }
        toolTip = tip.joined(separator: "\n")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let side: CGFloat = compact ? 26 : 23
        let leading = side + 8
        let available = max(0, bounds.width - leading)
        let center = bounds.midY.rounded()
        let top = center + (compact ? (isFlipped ? -9 : 9) : 0)
        let bottom = 2 * center - top
        icon.frame = NSRect(x: 0, y: center - floor(side / 2), width: side, height: side)
        func labelWidth(_ label: NSTextField) -> CGFloat {
            // NSTextField's intrinsic alignment rect excludes its text cell padding.
            ceil(label.frame(forAlignmentRect: NSRect(origin: .zero, size: label.intrinsicContentSize)).width)
        }
        func place(_ label: NSTextField, x: CGFloat, y: CGFloat, width: CGFloat) {
            let height = ceil(label.intrinsicContentSize.height)
            label.frame = NSRect(x: x, y: y - floor(height / 2), width: max(0, width), height: height)
        }
        let lockWidth: CGFloat = lock.isHidden ? 0 : 16
        var nameSpace = available - lockWidth
        if compact {
            let sizeWidth = min(max(0, available - 70), labelWidth(sizes))
            let dateWidth = min(max(0, available - (kind.stringValue.isEmpty ? 0 : 44)), labelWidth(dates))
            place(sizes, x: bounds.width - sizeWidth, y: top, width: sizeWidth)
            place(dates, x: bounds.width - dateWidth, y: bottom, width: dateWidth)
            place(kind, x: leading, y: bottom, width: available - dateWidth - 6)
            nameSpace -= sizeWidth + 6
        }
        place(title, x: leading, y: top, width: lock.isHidden ? nameSpace : min(nameSpace, labelWidth(title)))
        lock.frame = NSRect(x: title.frame.maxX + 4, y: top - 6, width: 12, height: 12)
    }
}
