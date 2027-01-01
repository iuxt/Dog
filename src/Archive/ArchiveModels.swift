import Foundation

enum ArchiveCompressionFormat: String, CaseIterable, Sendable {
    case zip = "ZIP"
    case sevenZip = "7Z"
    case tarGzip = "TAR.GZ"
    case dmg = "DMG"

    var supportsVolumes: Bool { self == .zip || self == .sevenZip }
    var supportsPassword: Bool { self != .tarGzip }

    func operation(encrypted: Bool) -> ArchiveOperation {
        switch self {
        case .zip: encrypted ? .encryptedZip : .zip
        case .sevenZip: encrypted ? .encryptedSevenZip : .sevenZip
        case .tarGzip: .tarGzip
        case .dmg: encrypted ? .encryptedDmg : .dmg
        }
    }
}

enum ArchiveDiskImageFormat: String, CaseIterable, Sendable {
    case lzfse = "ULFO", zlib = "UDZO", lzma = "ULMO", readOnly = "UDRO"

    var title: String {
        switch self {
        case .lzfse: "ULFO (LZFSE)"
        case .zlib: "UDZO (Zlib)"
        case .lzma: "ULMO (LZMA)"
        case .readOnly: "UDRO（不压缩）"
        }
    }
}

enum ArchiveCompressionLevel: Int, CaseIterable, Sendable {
    case store = 0, fastest = 1, fast = 3, normal = 5, maximum = 9

    /// Store mode is deliberately available only from the configurable
    /// compression window. Direct Finder actions keep using a real compression
    /// level so their existing size/speed behaviour does not change.
    static let defaultCases: [Self] = [.fastest, .fast, .normal, .maximum]

    static func loadDefault(from defaults: UserDefaults) -> Self {
        guard defaults.object(forKey: "archiveCompressionLevel") != nil,
              let level = Self(rawValue: defaults.integer(forKey: "archiveCompressionLevel")),
              defaultCases.contains(level) else { return .normal }
        return level
    }

    var title: String {
        switch self {
        case .store: "仅打包"
        case .fastest: "最快"
        case .fast: "快速"
        case .normal: "标准"
        case .maximum: "最高"
        }
    }
}

struct ArchiveCompressionSettings: Sendable {
    static let defaultExclusionList = ".DS_Store\n__MACOSX"
    static var maximumThreadCount: Int { max(1, ProcessInfo.processInfo.activeProcessorCount) }

    var excludeFiles = false
    var exclusionList = defaultExclusionList
    /// Zero selects the available logical CPU count.
    var threadCount = 0
    var excludeMacResourceFiles = false

    var effectiveThreadCount: Int {
        threadCount <= 0 ? Self.maximumThreadCount : min(threadCount, Self.maximumThreadCount)
    }

    var parallelZIPThreadCount: Int {
        threadCount <= 0 ? min(4, Self.maximumThreadCount) : effectiveThreadCount
    }

    var exclusionPatterns: [String] {
        let list = (excludeFiles ? exclusionList : "")
            + (excludeMacResourceFiles ? "\n.DS_Store\n__MACOSX\n._*" : "")
        var seen = Set<String>()
        return list.components(separatedBy: .newlines).compactMap { line in
            let pattern = line.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
            guard !pattern.isEmpty, !pattern.contains("\0"), seen.insert(pattern).inserted else { return nil }
            return pattern
        }
    }

    static func load(from defaults: UserDefaults) -> Self {
        Self(excludeFiles: defaults.bool(forKey: "archiveExcludeFiles"),
             exclusionList: defaults.string(forKey: "archiveExclusionList") ?? defaultExclusionList,
             threadCount: defaults.integer(forKey: "archiveCompressionThreads"))
    }
}

struct ArchiveRequest: Sendable {
    let operation: ArchiveOperation
    let urls: [URL]
    var error: String? = nil
    var compressionLevel: ArchiveCompressionLevel? = nil
    var volumeSize: UInt64? = nil
    /// nil retains the tool's default for direct compression shortcuts.
    var solid: Bool? = nil
    var verifyAfterCompression = false
    var deletesSourcesAfterSuccess = false
    var excludeMacResourceFiles: Bool? = nil
    var zipUsesAES256 = true
    var encryptFileNames = true
    var windowsSelfExtracting = false
    var diskImageFormat = ArchiveDiskImageFormat.lzfse
    var volumeName = ""
    var deletionPlan = ArchiveDeletionPlan()

    var deletesOriginals: Bool { operation == .extractAndDelete || deletesSourcesAfterSuccess }
    var requiresVerification: Bool { !operation.isExtraction && (verifyAfterCompression || deletesSourcesAfterSuccess) }
}

extension ArchiveShortcut {
    func requests(for urls: [URL], level: ArchiveCompressionLevel) -> [ArchiveRequest] {
        guard let operation, !urls.isEmpty else { return [] }
        let groups = operation.isExtraction || separately ? urls.map { [$0] } : [urls]
        return groups.map {
            ArchiveRequest(operation: operation, urls: $0, compressionLevel: level,
                           deletesSourcesAfterSuccess: deletesSources && !operation.isExtraction)
        }
    }
}

enum ArchiveError: LocalizedError, Equatable {
    case sourceDeletionFailed(output: URL, detail: String)
    case protectedDirectory(String)
    case verificationFailed(String)
    case allExcluded
    case invalidSelection, notArchive, configurationRequired, passwordRequired, incorrectPassword, invalidPassword, invalidZIPPassword, encryptionNotSupported, invalidVolumeSize, splittingNotSupported, solidNotSupported, toolUnavailable, failed(String)

    var errorDescription: String? {
        switch self {
        case .protectedDirectory(let path):
            "不能删除受保护的文件夹或其上级目录。\n" + path
        case .sourceDeletionFailed(_, let detail):
            "已生成结果，但未能删除全部源文件。\n" + detail
        case .verificationFailed(let detail):
            "压缩包校验失败，未保存压缩包。" + "\n" + detail
        case .allExcluded:
            "所选项目均被排除，未保存压缩包。"
        case .configurationRequired:
            "请先选择压缩选项，再创建压缩包。"
        case .invalidSelection:
            "请选择同一目录下的文件或文件夹进行压缩。"
        case .notArchive:
            "请选择支持的压缩文件进行解压。"
        case .passwordRequired:
            "此压缩包需要密码。"
        case .incorrectPassword:
            "密码错误，请重试。"
        case .invalidPassword:
            "请输入非空密码，长度不超过 1,024 个 UTF-8 字节，且不含换行或空字符。"
        case .invalidZIPPassword:
            "ZIP 密码须为 1–99 个可打印的 ASCII 字符。需要中文等其他字符时，请使用加密 7Z。"
        case .encryptionNotSupported:
            "需要密码保护时，请选择 ZIP、7Z 或 DMG 格式。"
        case .invalidVolumeSize:
            "请输入支持范围内的正整数作为分卷大小。"
        case .splittingNotSupported:
            "仅 ZIP 和 7Z 支持分卷压缩。"
        case .solidNotSupported:
            "仅 7Z 支持固实压缩。"
        case .toolUnavailable:
            "缺少内置压缩工具，请重新安装 Dog。"
        case .failed(let detail):
            "操作失败。压缩文件可能已损坏或格式不受支持。" + "\n" + detail
        }
    }
}
