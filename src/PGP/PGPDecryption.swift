import Foundation

enum PGPEncryptedFile {
    static func matches(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let ext = url.pathExtension.lowercased()
        if ["pgp", "gpg"].contains(ext) { return true }
        // .asc also identifies public keys and detached signatures. Only route
        // the armor header for messages to the decryption window.
        guard ext == "asc" else { return false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 64) else { return false }
        return String(decoding: header, as: UTF8.self).split(whereSeparator: \.isNewline).first == "-----BEGIN PGP MESSAGE-----"
    }
}

struct PGPDecryptionResult: Sendable {
    let output: URL?
    let report: PGPDecryptionReport
    let recipientNames: [String: String]
    let diagnostics: String
}

struct PGPDecryptionReport: Decodable, Sendable {
    struct Signature: Decodable, Sendable {
        let keyID: String
        let identity: String?
        let identityTrust: PGPIdentityTrust?
        let status: String
        let fingerprint: String?
        let primaryFingerprint: String?

        var statusKey: String {
            switch status {
            case "valid": "签名与密钥匹配"
            case "validSHA1": "签名与密钥匹配，使用旧版 SHA-1"
            case "expiredSignature": "签名已过期"
            case "expiredKey": "签名密钥已过期"
            case "revokedKey": "签名密钥已吊销"
            case "unknownSigner": "缺少签名者的公钥，请导入后重试。"
            case "invalid": "签名无效"
            default: "无法验证签名"
            }
        }
    }

    let recipientIDs: Set<String>
    let signatures: [Signature]
    let fileName: String?
    let symmetric: Bool
    let needsPassphrase: Bool
    let missingSecretKey: Bool
    let integrityFailed: Bool
    let invalidData: Bool
    let hasEncryptedData: Bool
    let hasPlaintext: Bool
    let diagnostics: String

    var canAttemptDecryption: Bool { hasEncryptedData && !invalidData && !integrityFailed && !missingSecretKey }
}

extension PGPService {
    static func acceptsDecryptionPassphrase(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count < 512 && !value.contains { $0.isNewline || $0 == "\0" }
    }

    static func decryptedFileName(_ embedded: String?, for source: URL) -> String {
        guard let embedded, !embedded.trimmingCharacters(in: .whitespaces).isEmpty,
              embedded != ".", embedded != "..", embedded != "_CONSOLE",
              embedded.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
        else { return source.deletingPathExtension().lastPathComponent }
        return embedded
    }

    static func inspectEncryptedFile(_ source: URL, home: URL = keyringHome) async throws -> PGPDecryptionResult {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try validateEncryptedFile(source)
        var request = PGPEngine.Request(operation: "inspect", home: home.path)
        request.input = source.path
        let response = try await PGPEngine.run(request)
        guard let report = response.report else { throw PGPError.failed("") }
        // The save panel permits a custom extension, including .asc for binary data.
        if !report.hasEncryptedData, source.pathExtension.lowercased() == "asc" {
            throw PGPError.failed("请选择加密消息，公钥和分离签名也可能使用 .asc 扩展名。")
        }
        return try await decryptionResult(report: report, output: nil, home: home)
    }

    static func decrypt(_ source: URL, passphrase: String? = nil, home: URL = keyringHome) async throws -> PGPDecryptionResult {
        try Task.checkCancellation()
        if let passphrase, !acceptsDecryptionPassphrase(passphrase) {
            throw PGPError.failed("请输入单行密码（UTF-8 编码最多 511 字节）。")
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try validateEncryptedFile(source)

        let fm = FileManager.default
        let parent = source.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".dog-pgp-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }

        let plaintext = staging.appendingPathComponent("plaintext")
        var request = PGPEngine.Request(operation: "decrypt", home: home.path)
        request.input = source.path
        request.output = plaintext.path
        request.password = passphrase
        let response = try await PGPEngine.run(request)
        guard let report = response.report else { throw PGPError.failed("") }

        var output: URL?
        if report.hasPlaintext {
            let name = decryptedFileName(report.fileName, for: source)
            let destination = parent.appendingPathComponent(name)
            let stem = destination.deletingPathExtension().lastPathComponent
            let suffix = destination.pathExtension.isEmpty ? "" : "." + destination.pathExtension
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plaintext.path)
            output = try publish(plaintext, to: destination) { index in "\(stem) (\(index))\(suffix)" }
        }
        return try await decryptionResult(report: report, output: output, home: home)
    }

    private static func validateEncryptedFile(_ source: URL) throws {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw PGPError.failed("请选择一个普通的 OpenPGP 加密文件。")
        }
    }

    private static func decryptionResult(report: PGPDecryptionReport, output: URL?, home: URL) async throws -> PGPDecryptionResult {
        var recipientNames: [String: String] = [:]
        if output == nil, !report.recipientIDs.isEmpty, let listing = try? await keys(home: home) {
            for key in listing {
                guard let identity = key.primaryIdentity else { continue }
                for id in [key.keyID] + key.subkeyIDs where report.recipientIDs.contains(id) {
                    recipientNames[id] = identity
                }
            }
        }
        try Task.checkCancellation()
        return PGPDecryptionResult(output: output, report: report, recipientNames: recipientNames, diagnostics: report.diagnostics)
    }
}
