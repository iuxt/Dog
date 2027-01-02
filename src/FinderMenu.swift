import Foundation

enum FinderIcon: String, CaseIterable {
    case newFile, terminal, editor, path, name, stem, checksum, hide, compress, extract, pgp
    case template, manage, reveal, browse, autoExtract, lock, separate, trash, sign, unlock, verify
    case dog = "DogMenuTemplate"
}

enum FinderAction: String, Codable, CaseIterable, Identifiable {
    case newFile, terminal, editor, path, name, stem, checksum, visibility, compress, extract, pgp

    var id: Self { self }

    var label: (title: String, icon: FinderIcon) {
        switch self {
        case .newFile: return ("新建文件", .newFile)
        case .terminal: return ("在终端中打开", .terminal)
        case .editor: return ("在编辑器中打开", .editor)
        case .path: return ("复制路径", .path)
        case .name: return ("复制文件名", .name)
        case .stem: return ("复制文件名（不含扩展名）", .stem)
        case .checksum: return ("计算哈希值", .checksum)
        case .compress: return ("压缩", .compress)
        case .extract: return ("解压", .extract)
        case .pgp: return ("OpenPGP", .pgp)
        case .visibility: return ("隐藏与取消隐藏", .hide)
        }
    }

    func supports(_ target: FinderTarget) -> Bool {
        switch self {
        case .newFile: return target.singleFolder
        case .terminal: return target.urls.count == 1
        case .editor, .path: return true
        case .name, .visibility: return target.selection
        case .compress:
            return target.selection && target.urls.allSatisfy { $0.path != "/" }
        case .extract:
            return target.selection && target.urls.allSatisfy { !$0.hasDirectoryPath && ArchiveFormat.suffix(for: $0) != nil }
        case .stem, .checksum, .pgp: return target.selection && !target.urls.contains(where: \.hasDirectoryPath)
        }
    }

    func clipboard(_ urls: [URL]) -> String? {
        switch self {
        case .path: return urls.map(\.path).joined(separator: "\n")
        case .name: return urls.map(\.lastPathComponent).joined(separator: "\n")
        case .stem: return urls.map { $0.deletingPathExtension().lastPathComponent }.joined(separator: "\n")
        default: return nil
        }
    }
}

struct FinderTarget: Codable {
    let urls: [URL]
    let selection: Bool
    var singleFolder: Bool { urls.count == 1 && urls[0].hasDirectoryPath }

    init?(selection: Bool, selected: [URL], container: URL?) {
        self.selection = selection
        if selection {
            urls = selected
        } else if let container, container.isFileURL {
            urls = [URL(fileURLWithPath: container.path, isDirectory: true)]
        } else { return nil }
        guard valid else { return nil }
    }

    var valid: Bool {
        !urls.isEmpty && (selection || singleFolder) && urls.allSatisfy {
            $0.isFileURL && $0.path.hasPrefix("/") && !$0.path.contains("\0")
        }
    }
}

enum FinderDigest: String, Codable, CaseIterable {
    case sha256 = "SHA-256", sha512 = "SHA-512", sha1 = "SHA-1", md5 = "MD5"
}

enum FinderOperation: Codable, Hashable {
    case create(UUID), manage, terminal, editor, digest(FinderDigest), hidden(Bool)

    case archive(ArchiveShortcut), pgp(PGPAction)

    var action: FinderAction {
        switch self {
        case .create, .manage: return .newFile
        case .terminal: return .terminal
        case .editor: return .editor
        case .digest: return .checksum
        case .hidden: return .visibility
        case .archive(let shortcut): return shortcut.action
        case .pgp: return .pgp
        }
    }
}

struct FinderRequest: Codable {
    let operation: FinderOperation
    let target: FinderTarget
}

struct FinderTemplate: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var filename: String
    enum Content: String, Codable { case empty, text, imported }
    var content: Content = .empty
    var imported: Bool { content == .imported }

    var menuTitle: String {
        let ext = (filename as NSString).pathExtension
        return title + (ext.isEmpty ? "" : "  (.\(ext))")
    }

    var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.validName(filename)
    }

    static func validName(_ filename: String) -> Bool {
        !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        filename != "." && filename != ".." && !filename.contains("/") && !filename.contains("\0")
    }

    static let defaults = [("纯文本", "txt"), ("Markdown", "md"), ("Shell 脚本", "sh"),
                           ("Python", "py"), ("JSON", "json"), ("YAML", "yaml")].map {
        FinderTemplate(title: $0.0, filename: "未命名." + $0.1)
    }
}

struct FinderApp: Codable, Equatable {
    let name: String
    let identifier: String
    var path: String? = nil

    static let terminals = [
        FinderApp(name: "终端", identifier: "com.apple.Terminal"),
        FinderApp(name: "iTerm2", identifier: "com.googlecode.iterm2"),
        FinderApp(name: "Ghostty", identifier: "com.mitchellh.ghostty"),
        FinderApp(name: "Warp", identifier: "dev.warp.Warp-Stable"),
        FinderApp(name: "WezTerm", identifier: "com.github.wez.wezterm")
    ]
    static let editors = [
        FinderApp(name: "VS Code", identifier: "com.microsoft.VSCode"),
        FinderApp(name: "Cursor", identifier: "com.todesktop.230313mzl4w4u92"),
        FinderApp(name: "Zed", identifier: "dev.zed.Zed"),
        FinderApp(name: "Sublime Text", identifier: "com.sublimetext.4"),
        FinderApp(name: "文本编辑", identifier: "com.apple.TextEdit")
    ]
}

struct FinderConfiguration: Codable {
    var order = FinderAction.allCases
    var disabled: Set<FinderAction> = [.checksum, .visibility]
    var grouped = false
    var icons = true
    var terminal = FinderApp.terminals[0]
    var editor = FinderApp.editors[0]
    var templates = FinderTemplate.defaults

    // Keep the default menu implicit until a shortcut has been customized.
    private var archiveOverrides: ArchiveMenu?
    var archiveMenu: ArchiveMenu {
        get { archiveOverrides ?? ArchiveMenu() }
        set { archiveOverrides = newValue }
    }

    private func enabled(_ action: FinderAction) -> Bool {
        guard !disabled.contains(action) else { return false }
        if action == .compress || action == .extract { return !archiveMenu.shortcuts(for: action).isEmpty }
        return true
    }

    func actions(for target: FinderTarget) -> [FinderAction] {
        order.filter { $0.supports(target) && enabled($0) }
    }

    func accepts(_ request: FinderRequest) -> Bool {
        guard request.target.valid, actions(for: request.target).contains(request.operation.action) else { return false }
        if case .create(let id) = request.operation { return templates.contains { $0.id == id && $0.valid } }
        if case .pgp(let action) = request.operation { return action.supports(request.target.urls) }
        if case .archive(let shortcut) = request.operation {
            return archiveMenu.shortcuts(for: shortcut.action).contains(shortcut)
        }
        return true
    }
}

extension FinderConfiguration {
    static let group = (title: "Dog", icon: FinderIcon.dog)
    static let manage = (title: "管理模板…", icon: FinderIcon.manage)
    static let hide = (title: "隐藏所选项目", icon: FinderIcon.hide)
    static let reveal = (title: "取消隐藏", icon: FinderIcon.reveal)

    enum Context: CaseIterable { case file, folder, background }

    func menuTitle(for action: FinderAction, in context: Context) -> String {
        switch action {
        case .terminal: context == .file ? "在\(terminal.name)中打开所在目录" : "在\(terminal.name)中打开"
        case .editor: "用 \(editor.name) 打开"
        case .path where context == .background: "复制当前目录路径"
        case .name where context == .folder: "复制文件夹名称"
        default: action.label.title
        }
    }

    // Finder exposes the highlighted title and its immediate parent, not the original target.
    func highlightIcon(for title: String, parent: String?) -> FinderIcon? {
        guard icons else { return nil }
        if grouped && parent == nil && title == Self.group.title {
            return order.contains(where: enabled) ? Self.group.icon : nil
        }
        let root = grouped ? Self.group.title : nil
        for action in order where enabled(action) {
            let label = action.label
            if action == .compress || action == .extract {
                let options = archiveMenu
                if parent == (options.grouped ? label.title : root),
                   let match = options.shortcuts(for: action).first(where: { $0.title == title }) {
                    return match.icon(grouped: options.grouped)
                }
                if !options.grouped { continue }
            }
            if parent == root && Context.allCases.contains(where: { menuTitle(for: action, in: $0) == title }) {
                return label.icon
            }
            guard parent == label.title else { continue }
            switch action {
            case .newFile:
                let matchesTemplate = templates.contains { $0.menuTitle == title }
                if title == Self.manage.title { return matchesTemplate ? nil : Self.manage.icon }
                return matchesTemplate ? .template : nil
            case .pgp: return PGPAction.allCases.first { $0.title == title }?.icon
            case .visibility: return [Self.hide, Self.reveal].first { $0.title == title }?.icon
            default: return nil
            }
        }
        return nil
    }
}

struct FinderError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum PGPAction: String, Codable, CaseIterable {
    case protect, decrypt, verify

    var title: String {
        switch self {
        case .protect: "签名或加密…"
        case .decrypt: "解密…"
        case .verify: "验证分离签名…"
        }
    }

    var icon: FinderIcon {
        switch self {
        case .protect: .sign
        case .decrypt: .unlock
        case .verify: .verify
        }
    }

    func supports(_ urls: [URL]) -> Bool {
        switch self {
        case .protect: return true
        case .decrypt: return urls.allSatisfy { ["pgp", "gpg", "asc"].contains($0.pathExtension.lowercased()) }
        case .verify: return urls.count == 1 && ["sig", "asc"].contains(urls[0].pathExtension.lowercased())
        }
    }
}

enum ArchiveOperation: String, Sendable, Codable {
    case compress = "compress"
    case zip = "compress-zip"
    case sevenZip = "compress-7z"
    case tarGzip = "compress-targz"
    case encryptedZip = "compress-zip-encrypted"
    case encryptedSevenZip = "compress-7z-encrypted"
    case dmg = "compress-dmg"
    case encryptedDmg = "compress-dmg-encrypted"
    case extract = "extract"
    case autoExtract = "auto-extract"
    case extractAndDelete = "extract-and-delete"

    var title: String {
        switch self {
        case .compress: "自定义压缩…"
        case .zip: "压缩为 ZIP"
        case .sevenZip: "压缩为 7Z"
        case .tarGzip: "压缩为 TAR.GZ"
        case .encryptedZip: "压缩为加密 ZIP…"
        case .encryptedSevenZip: "压缩为加密 7Z…"
        case .dmg, .encryptedDmg: "创建磁盘映像"
        case .extract: "解压到同名文件夹"
        case .autoExtract: "自动解压"
        case .extractAndDelete: "解压后删除压缩包…"
        }
    }

    var fileExtension: String {
        switch self {
        case .tarGzip: "tar.gz"
        case .sevenZip, .encryptedSevenZip: "7z"
        case .dmg, .encryptedDmg: "dmg"
        default: "zip"
        }
    }

    var isEncryptedCompression: Bool { self == .encryptedZip || self == .encryptedSevenZip || self == .encryptedDmg }
    var isDiskImage: Bool { self == .dmg || self == .encryptedDmg }
    var isExtraction: Bool { self == .extract || self == .autoExtract || self == .extractAndDelete }
}

/// Finder exposes only complete workflows. Disk images and additional options
/// are chosen in the compression window, never supplied in a Finder request.
enum ArchiveShortcut: String, Codable, CaseIterable, Identifiable {
    case compress, zip, sevenZip, tarGzip, encryptedZip, encryptedSevenZip
    case separateZip, separateSevenZip
    case zipAndDelete, sevenZipAndDelete, separateZipAndDelete, separateSevenZipAndDelete
    case browse, autoExtract, extract, extractAndDelete

    var id: Self { self }
    var operation: ArchiveOperation? {
        switch self {
        case .compress: .compress
        case .zip, .separateZip, .zipAndDelete, .separateZipAndDelete: .zip
        case .sevenZip, .separateSevenZip, .sevenZipAndDelete, .separateSevenZipAndDelete: .sevenZip
        case .tarGzip: .tarGzip
        case .encryptedZip: .encryptedZip
        case .encryptedSevenZip: .encryptedSevenZip
        case .browse: nil
        case .autoExtract: .autoExtract
        case .extract: .extract
        case .extractAndDelete: .extractAndDelete
        }
    }

    var action: FinderAction { operation?.isExtraction == false ? .compress : .extract }
    var separately: Bool {
        [.separateZip, .separateSevenZip, .separateZipAndDelete, .separateSevenZipAndDelete].contains(self)
    }
    var deletesSources: Bool {
        [.zipAndDelete, .sevenZipAndDelete, .separateZipAndDelete, .separateSevenZipAndDelete, .extractAndDelete].contains(self)
    }

    var title: String {
        switch self {
        case .separateZip: "分别压缩为 ZIP"
        case .separateSevenZip: "分别压缩为 7Z"
        case .zipAndDelete: "压缩为 ZIP 后删除原件…"
        case .sevenZipAndDelete: "压缩为 7Z 后删除原件…"
        case .separateZipAndDelete: "分别压缩为 ZIP 后删除原件…"
        case .separateSevenZipAndDelete: "分别压缩为 7Z 后删除原件…"
        default: operation?.title ?? "打开压缩包…"
        }
    }

    func icon(grouped: Bool) -> FinderIcon? {
        if deletesSources { return .trash }
        if self == .browse { return .browse }
        if self == .autoExtract { return .autoExtract }
        if separately { return .separate }
        if operation?.isEncryptedCompression == true { return .lock }
        return grouped ? nil : action.label.icon
    }
}

struct ArchiveMenu: Codable, Equatable {
    var order = ArchiveShortcut.allCases
    var disabled = Set(ArchiveShortcut.allCases.filter(\.deletesSources))
    var grouped = true

    func shortcuts(for action: FinderAction) -> [ArchiveShortcut] {
        order.filter { $0.action == action && !disabled.contains($0) }
    }
}

/// Shared with Finder so extraction is offered only for recognized archives.
enum ArchiveFormat {
    static let suffixes = [
        "tar.gz", "tar.bz2", "tar.xz", "tar.lzma", "tar.Z", "tar",
        "tgz", "tbz2", "tbz", "txz", "zip.001", "7z.001", "zip", "zipx", "7z", "rar",
        "jar", "war", "apk", "ipa", "xpi", "cab", "iso", "cpio", "cpgz",
    ]

    static func suffix(for url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        return suffixes.first { name.hasSuffix("." + $0.lowercased()) }
    }

    static func isCompressedTar(_ url: URL) -> Bool {
        guard let suffix = suffix(for: url) else { return false }
        return suffix.hasPrefix("tar.") || ["tgz", "tbz2", "tbz", "txz"].contains(suffix)
    }

    static func extractionName(for url: URL) -> String {
        guard let suffix = suffix(for: url) else { return url.deletingPathExtension().lastPathComponent }
        let name = String(url.lastPathComponent.dropLast(suffix.count + 1))
        return name.isEmpty || name == "." || name == ".." ? "归档" : name
    }
}
