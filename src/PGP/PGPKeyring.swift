import Foundation

enum PGPIdentityTrust: String, Decodable, Sendable {
    case own, verified, unverified

    var title: String {
        switch self {
        case .own: "自己的密钥"
        case .verified: "已核实"
        case .unverified: "未核实"
        }
    }
}

struct PGPKey: Decodable, Identifiable, Sendable {
    struct Identity: Decodable, Sendable {
        let value: String
        let usable: Bool
    }

    let fingerprint: String
    let keyID: String
    let subkeyIDs: [String]
    let created: Date?
    let expires: Date?
    let validity: String
    let identityTrust: PGPIdentityTrust
    let canEncrypt: Bool
    let canSign: Bool
    let signingPassphraseRequired: Bool
    let hasSecret: Bool
    let hasEncryptionSecret: Bool
    let identities: [Identity]

    var id: String { fingerprint }

    var primaryIdentity: String? {
        (identities.first(where: \.usable) ?? identities.first)?.value
    }

    var email: String {
        guard let identity = primaryIdentity else { return "" }
        if identity.hasSuffix(">"), let start = identity.lastIndex(of: "<") {
            return String(identity[identity.index(after: start)..<identity.index(before: identity.endIndex)])
        }
        return !identity.contains(where: \.isWhitespace) && identity.contains("@") ? identity : ""
    }

    var name: String {
        guard let identity = primaryIdentity else { return keyID }
        guard !email.isEmpty, let start = identity.lastIndex(of: "<") else { return identity }
        let name = identity[..<start].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? email : name
    }

    var statusKey: String {
        switch validity {
        case "valid": "有效"
        case "expired": "已过期"
        case "revoked": "已吊销"
        case "invalid": "无效"
        default: "未知"
        }
    }

    var canChangeVerification: Bool {
        switch identityTrust {
        case .own: false
        case .verified: true
        case .unverified: validity == "valid" && identities.contains(where: \.usable)
        }
    }

    func matchesFingerprint(_ value: String) -> Bool {
        let hex = value.filter { !$0.isWhitespace }
        return PGPService.isFingerprint(hex) && hex.uppercased() == fingerprint.uppercased()
    }

    var recipient: PGPRecipient? {
        guard canEncrypt else { return nil }
        return PGPRecipient(fingerprint: fingerprint, userIDs: identities.filter(\.usable).map(\.value))
    }
}

enum PGPKeyExpiration: String, CaseIterable, Sendable {
    case oneYear = "1y"
    case twoYears = "2y"
    case never = "never"

    var years: Int {
        switch self {
        case .oneYear: 1
        case .twoYears: 2
        case .never: 0
        }
    }

    var titleKey: String {
        switch self {
        case .oneYear: "1 年"
        case .twoYears: "2 年"
        case .never: "永不过期"
        }
    }
}

struct PGPKeyIdentity: Sendable {
    let name: String
    let email: String

    var userID: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard !name.isEmpty, parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
              !email.contains(where: \.isWhitespace),
              !name.contains(where: { $0.isNewline || "()<>\0".contains($0) }),
              !email.contains(where: { "()<>\0".contains($0) }) else { return nil }
        let userID = "\(name) <\(email)>"
        return userID.utf8.count <= 512 ? userID : nil
    }

    static func supportsPassphrase(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count < 512
            && !value.contains { $0.isNewline || $0 == "\0" }
    }
}

extension PGPService {
    static func keys(home: URL = keyringHome) async throws -> [PGPKey] {
        try await keyListing(home: home).keys
    }

    static func keyListing(home: URL) async throws -> (keys: [PGPKey], identityStorageUnavailable: Bool) {
        let response = try await PGPEngine.run(.init(operation: "list", home: home.path))
        let keys = (response.keys ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (keys, response.identityStorageUnavailable == true)
    }

    static func generateKey(identity: PGPKeyIdentity, passphrase: String, expires: PGPKeyExpiration,
                            home: URL = keyringHome) async throws -> String {
        guard identity.userID != nil, PGPKeyIdentity.supportsPassphrase(passphrase) else {
            throw PGPError.failed("请输入有效的姓名、电子邮件地址和密码短语。")
        }
        var request = PGPEngine.Request(operation: "generate", home: home.path)
        request.name = identity.name.trimmingCharacters(in: .whitespacesAndNewlines)
        request.email = identity.email.trimmingCharacters(in: .whitespacesAndNewlines)
        request.password = passphrase
        request.years = expires.years
        let response = try await PGPEngine.run(request)
        guard let fingerprint = response.fingerprint, isFingerprint(fingerprint) else { throw PGPError.failed("") }
        return fingerprint
    }

    static func importKeys(from file: URL, home: URL = keyringHome) async throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        var request = PGPEngine.Request(operation: "import", home: home.path)
        request.input = file.resolvingSymlinksInPath().path
        _ = try await PGPEngine.run(request)
    }

    static func deleteKeys(_ fingerprints: [String], home: URL = keyringHome) async throws {
        guard !fingerprints.isEmpty, fingerprints.allSatisfy(isFingerprint) else { throw PGPError.failed("") }
        var request = PGPEngine.Request(operation: "delete", home: home.path)
        request.fingerprints = fingerprints
        _ = try await PGPEngine.run(request)
    }

    static func setVerification(_ verified: Bool, for key: PGPKey, home: URL = keyringHome) async throws {
        guard key.canChangeVerification, verified == (key.identityTrust == .unverified),
              isFingerprint(key.fingerprint) else { throw PGPError.verificationUnavailable }
        var request = PGPEngine.Request(operation: "setVerification", home: home.path)
        request.fingerprints = [key.fingerprint]
        request.identity = key.identities.first(where: \.usable)?.value ?? ""
        request.verified = verified
        _ = try await PGPEngine.run(request)
    }

    static func exportPublicKeys(_ fingerprints: [String], to destination: URL, home: URL = keyringHome) async throws {
        let data = try await publicKeyData(fingerprints, home: home)
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        try data.write(to: destination, options: .atomic)
    }

    static func publicKeyData(_ fingerprints: [String], home: URL = keyringHome) async throws -> Data {
        guard !fingerprints.isEmpty, fingerprints.allSatisfy(isFingerprint) else { throw PGPError.failed("") }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("dog-public-key-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("public.asc")
        var request = PGPEngine.Request(operation: "export", home: home.path)
        request.fingerprints = fingerprints
        request.output = file.path
        _ = try await PGPEngine.run(request)
        return try Data(contentsOf: file)
    }
}
