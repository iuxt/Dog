import Foundation

/// Credentials remain in view state and are cleared whenever an attempt is submitted.
struct ArchiveFormState {
    static let volumeSizePresets = ["5 MB", "100 MB", "700 MiB", "4.7 GB", "4095 MiB"]

    var format = ArchiveCompressionFormat(rawValue: UserDefaults.standard.string(forKey: "archiveCompressionFormat") ?? "") ?? .zip {
        didSet {
            if format != .sevenZip { windowsSelfExtracting = false }
            if format != .zip { zipUsesAES256 = true }
        }
    }
    private var archiveLevel = ArchiveCompressionLevel.loadDefault(from: UserDefaults.standard)
    private var zlibLevel = ArchiveCompressionLevel.normal
    var level: ArchiveCompressionLevel {
        get {
            guard format == .dmg else { return archiveLevel }
            switch diskImageFormat {
            case .readOnly: return .store
            case .zlib: return zlibLevel
            default: return .normal
            }
        }
        set {
            if format != .dmg { archiveLevel = newValue }
            else if diskImageFormat == .zlib && newValue != .store { zlibLevel = newValue }
        }
    }
    // Don't allow an empty protected archive or silently discard a password after a format change.
    private var requestsPassword = false
    var passwordProtection: Bool {
        get { requestsPassword || !password.isEmpty || !confirmation.isEmpty }
        set {
            if newValue {
                requestsPassword = true
            } else {
                clearPassword()
                zipUsesAES256 = true
                encryptFileNames = true
            }
        }
    }
    // nil means no edits since the last submission. Deleting text is still an edit.
    var passwordDraft: String?
    var password: String { passwordDraft ?? "" }
    var confirmation = ""
    var solid = true
    var verifyAfterCompression = false
    var excludeMacResourceFiles = true
    var deletesSourcesAfterSuccess = false
    var separately = false
    var zipUsesAES256 = true
    var encryptFileNames = true
    var windowsSelfExtracting = false
    var diskImageFormat = ArchiveDiskImageFormat.lzfse
    var volumeName = ""
    var volumeSizeText = ""

    private var hasVolumeSizeInput: Bool {
        format.supportsVolumes && !windowsSelfExtracting && !volumeSizeText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var volumeSize: UInt64? {
        hasVolumeSizeInput ? Self.parseVolumeSize(volumeSizeText) : nil
    }

    var volumeSizeError: String? {
        hasVolumeSizeInput && volumeSize == nil ? ArchiveError.invalidVolumeSize.localizedDescription : nil
    }

    static func parseVolumeSize(_ text: String) -> UInt64? {
        let value = text.trimmingCharacters(in: .whitespaces).uppercased()
        let units: [(String, Double)] = [("GIB", 1_073_741_824), ("MIB", 1_048_576), ("KIB", 1_024),
                                         ("GB", 1_000_000_000), ("MB", 1_000_000), ("KB", 1_000), ("B", 1)]
        for (suffix, multiplier) in units where value.hasSuffix(suffix) {
            let number = value.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard !number.isEmpty, number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
                  let amount = Double(number), amount.isFinite else { return nil }
            let bytes = amount * multiplier
            guard bytes >= 1, bytes < Double(Int64.max), bytes.rounded(.down) == bytes else { return nil }
            return UInt64(bytes)
        }
        // Parse bare byte counts as integers to preserve precision through Int64.max.
        guard value.utf8.allSatisfy({ (48...57).contains($0) }),
              let bytes = UInt64(value), bytes > 0, bytes <= Int64.max else { return nil }
        return bytes
    }

    var passwordsMatch: Bool { password.utf8.elementsEqual(confirmation.utf8) }

    var passwordError: String? {
        guard !password.isEmpty || !confirmation.isEmpty else { return nil }
        if password.isEmpty { return "请先填写密码。" }
        if !ArchiveService.isValidPassword(password) {
            return ArchiveError.invalidPassword.localizedDescription
        }
        if format == .zip && !ArchiveService.isValidZIPPassword(password) {
            return ArchiveError.invalidZIPPassword.localizedDescription
        }
        return nil
    }

    var confirmationError: String? {
        passwordError == nil && !confirmation.isEmpty && !passwordsMatch ? "两次输入的密码不一致。" : nil
    }

    var canCompress: Bool {
        volumeSizeError == nil && (format != .dmg || ArchiveService.isValidVolumeName(volumeName))
            && (!passwordProtection || (format.supportsPassword && canSubmitPassword(for: format.operation(encrypted: true))))
    }

    func canSubmitPassword(for operation: ArchiveOperation) -> Bool {
        ArchiveService.isValidPassword(password) && (!operation.isEncryptedCompression || passwordsMatch)
            && (operation != .encryptedZip || ArchiveService.isValidZIPPassword(password))
    }

    mutating func clearPassword() {
        requestsPassword = false
        passwordDraft = nil
        confirmation = ""
    }
}
