import Darwin
import Foundation

struct PGPRecipient: Identifiable, Sendable {
    let fingerprint: String
    var userIDs: [String] = []

    var id: String { fingerprint }
    var displayName: String { userIDs.first ?? fingerprint }
}

enum PGPOutputFormat: String, CaseIterable, Sendable {
    case pgp, gpg, asc

    static let preferenceKey = "pgpOutputFormat"
    static let separateFilesKey = "pgpEncryptSeparately"
    static let defaultFormat = Self.pgp
    static let defaultSeparately = true

    var titleKey: String {
        switch self {
        case .pgp: "二进制（.pgp）"
        case .gpg: "二进制（.gpg）"
        case .asc: "ASCII 文本（.asc）"
        }
    }
}

/// Each open window takes a snapshot of the defaults and owns its destination.
struct PGPOutputOptions {
    var format: PGPOutputFormat {
        didSet { if oldValue != format { outputFile = nil } }
    }
    var separately: Bool
    var outputFile: URL?
    var outputDirectory: URL?

    init(defaults: UserDefaults = .standard) {
        format = defaults.string(forKey: PGPOutputFormat.preferenceKey).flatMap(PGPOutputFormat.init(rawValue:)) ?? .defaultFormat
        separately = defaults.object(forKey: PGPOutputFormat.separateFilesKey) as? Bool ?? PGPOutputFormat.defaultSeparately
    }

    func jobs(files: [URL], detachedSignature: Bool) -> [PGPEncryptionJob] {
        PGPEncryptionJob.make(files: files, separately: separately, format: format, detachedSignature: detachedSignature,
                              outputFile: outputFile, outputDirectory: outputDirectory)
    }
}

struct PGPEncryptionJob: Sendable {
    let files: [URL]
    let destination: URL
    let fileName: String
    let format: PGPOutputFormat

    static func make(files: [URL], separately: Bool, format: PGPOutputFormat = .defaultFormat,
                     detachedSignature: Bool = false, outputFile: URL? = nil, outputDirectory: URL? = nil) -> [Self] {
        let files = files.map(\.standardizedFileURL)
        var seen = Set<URL>()
        let uniqueFiles = files.filter { seen.insert($0).inserted }
        let groups = separately || detachedSignature ? uniqueFiles.map { [$0] } : [uniqueFiles]
        return groups.compactMap { group in
            guard let file = group.first else { return nil }
            let name = file.lastPathComponent + (group.count > 1 ? ".zip" : "")
            let suffix = detachedSignature && format != .asc ? "sig" : format.rawValue
            let directory = (groups.count > 1 ? outputDirectory : nil) ?? file.deletingLastPathComponent()
            let destination = (groups.count == 1 ? outputFile : nil) ?? directory.appendingPathComponent(name + "." + suffix)
            return Self(files: group, destination: destination, fileName: name, format: format)
        }
    }
}

struct PGPProtectionOptions: Sendable {
    var recipients: Set<String> = []
    var signingKey: String?
    var signingPassphrase: String?
    var password: String?
    var compressZIP = false

    var encrypts: Bool { !recipients.isEmpty || password != nil }
}

enum PGPError: LocalizedError, Equatable {
    case engineUnavailable, noOperation, noRecipients, signingKeyRequired, signingPassphraseRequired, invalidPassphrase
    case signingKeyUnlockFailed, zipCompressionUnsupported, keyNotFound, verificationUnavailable, identityStorage
    case duplicateNames, regularFilesOnly(String), failed(String)

    var errorDescription: String? {
        switch self {
        case .engineUnavailable:
            "缺少内置的 OpenPGP 引擎。请重新安装 Dog。"
        case .noOperation:
            "请选择签名或加密。"
        case .noRecipients:
            "请至少选择一位 PGP 收件人。"
        case .signingKeyRequired:
            "请刷新密钥并选择可用的签名密钥。"
        case .signingPassphraseRequired:
            "请输入签名私钥的口令"
        case .signingKeyUnlockFailed:
            "无法解锁签名私钥，请检查口令。"
        case .keyNotFound:
            "所选密钥已不在密钥环中，请刷新密钥后重新选择。"
        case .verificationUnavailable:
            "无法更改核实记录。请刷新密钥，重新检查密钥状态和身份。"
        case .identityStorage:
            "无法读写本地身份记录。请检查密钥环目录下的 identities.json 文件及其访问权限。"
        case .invalidPassphrase:
            "请输入单行密码（UTF-8 编码最多 511 字节）。"
        case .zipCompressionUnsupported:
            "使用 OpenPGP ZIP 压缩时，所选的每把收件人公钥都必须声明支持 ZIP。"
        case .duplicateNames:
            "同名文件需要单独加密。"
        case .regularFilesOnly(let name):
            String(format: "“%@”必须是普通文件才能使用 OpenPGP。", name)
        case .failed(let detail):
            ["PGP 操作失败。", detail].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }
}

enum PGPService {
    static let keyringHome = FinderLocation.current.keyring

    static func isFingerprint(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    static func encrypt(_ job: PGPEncryptionJob, recipients: Set<String>, home: URL = keyringHome) async throws -> URL {
        guard !recipients.isEmpty else { throw PGPError.noRecipients }
        return try await protect(job, options: PGPProtectionOptions(recipients: recipients), home: home)
    }

    static func protect(_ job: PGPEncryptionJob, options: PGPProtectionOptions, home: URL = keyringHome) async throws -> URL {
        try Task.checkCancellation()
        guard options.encrypts || options.signingKey != nil else { throw PGPError.noOperation }
        guard options.recipients.allSatisfy({ isFingerprint($0) }) else { throw PGPError.noRecipients }
        if let signingKey = options.signingKey, !isFingerprint(signingKey) { throw PGPError.signingKeyRequired }
        for passphrase in [options.password, options.signingPassphrase].compactMap({ $0 }) {
            guard acceptsDecryptionPassphrase(passphrase) else { throw PGPError.invalidPassphrase }
        }
        guard !job.files.isEmpty, options.encrypts || job.files.count == 1 else { throw PGPError.noOperation }
        for file in job.files {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw PGPError.regularFilesOnly(file.lastPathComponent)
            }
        }
        let isArchive = job.files.count > 1
        if isArchive {
            let names = job.files.map { $0.lastPathComponent.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping }
            guard Set(names).count == names.count else { throw PGPError.duplicateNames }
        }
        let scoped = job.destination.startAccessingSecurityScopedResource()
        defer { if scoped { job.destination.stopAccessingSecurityScopedResource() } }
        let parent = job.destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".dog-pgp-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let output = staging.appendingPathComponent("output")
        var request = PGPEngine.Request(operation: "protect", home: home.path)
        request.files = job.files.map(\.path)
        request.output = output.path
        request.fileName = job.fileName
        request.armor = job.format == .asc
        request.recipients = options.recipients.sorted()
        request.signingKey = options.signingKey
        request.signingPassphrase = options.signingPassphrase
        request.password = options.password
        request.compressZIP = options.encrypts && options.compressZIP
        _ = try await PGPEngine.run(request)

        let stem = job.destination.deletingPathExtension().lastPathComponent
        let suffix = job.destination.pathExtension.isEmpty ? "" : "." + job.destination.pathExtension
        return try publish(output, to: job.destination) { index in
            "\(stem) (\(index))\(suffix)"
        }
    }

    static func publish(_ output: URL, to destination: URL, collisionName: (Int) -> String) throws -> URL {
        let parent = destination.deletingLastPathComponent()
        for index in 1...10_000 {
            try Task.checkCancellation()
            let destination = index == 1 ? destination : parent.appendingPathComponent(collisionName(index))
            if renamex_np(output.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            let code = errno
            if code != EEXIST {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
