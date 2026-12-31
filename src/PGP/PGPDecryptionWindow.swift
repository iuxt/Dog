import SwiftUI

struct PGPDecryptionView: View {
    private enum FileState {
        case details(PGPDecryptionResult, canDecrypt: Bool)
        case error(String)
    }

    let files: [URL]
    let close: () -> Void
    @State private var states: [URL: FileState] = [:]
    @State private var passphrases: [URL: String] = [:]
    @State private var workingOn: URL?
    @State private var decryptionTask: Task<Void, Never>?

    private var isInspecting: Bool { states.count < files.count }
    private var outputs: [URL] {
        files.compactMap { file in
            guard case .details(let result, _) = states[file] else { return nil }
            return result.output
        }
    }

    private var decryptableFiles: [(file: URL, needsPassphrase: Bool)] {
        files.compactMap { file in
            guard case .details(let result, canDecrypt: true) = states[file] else { return nil }
            return (file, result.report.needsPassphrase)
        }
    }

    private var decryptionInputs: [(file: URL, passphrase: String?)] {
        decryptableFiles.compactMap { file, needsPassphrase in
            if !needsPassphrase { return (file, nil) }
            guard let passphrase = passphrases[file], PGPService.acceptsDecryptionPassphrase(passphrase) else { return nil }
            return (file, passphrase)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(files, id: \.self) { file in
                            if file != files.first { Divider() }
                            fileResult(file)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
            }
            HStack {
                Spacer()
                Button("关闭", action: close)
                    .keyboardShortcut(.cancelAction)
                if !decryptableFiles.isEmpty {
                    Button("解密", action: decrypt)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isInspecting || decryptionTask != nil || decryptionInputs.isEmpty)
                } else if !outputs.isEmpty {
                    ShowInFinderButton(urls: outputs)
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(18)
        .task { await inspectFiles() }
        .onDisappear { decryptionTask?.cancel() }
    }

    private func fileResult(_ file: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(file.lastPathComponent, systemImage: "lock.doc")
                .font(.headline)
                .help(file.path)
            if workingOn == file {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在解密…")
                }
            } else {
                switch states[file] {
                case .details(let result, let canDecrypt):
                    PGPDecryptionFileDetails(result: result, canDecrypt: canDecrypt)
                    if canDecrypt, result.report.needsPassphrase {
                        SecureField("口令或密码", text: Binding(
                            get: { passphrases[file, default: ""] },
                            set: { passphrases[file] = $0 }
                        ))
                        .disabled(decryptionTask != nil)
                    }
                case .error(let error):
                    Text("无法解密此文件。").fontWeight(.medium)
                    Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                case nil:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在检查 OpenPGP 文件…")
                    }
                }
            }
        }
    }

    private func inspectFiles() async {
        for file in files where states[file] == nil {
            do {
                let result = try await PGPService.inspectEncryptedFile(file)
                states[file] = .details(result, canDecrypt: result.report.canAttemptDecryption)
            } catch is CancellationError {
                return
            } catch {
                states[file] = .error(error.localizedDescription)
            }
        }
    }

    private func decrypt() {
        let inputs = decryptionInputs
        guard !isInspecting, decryptionTask == nil, !inputs.isEmpty else { return }
        decryptionTask = FileToolTasks.shared.start {
            defer {
                workingOn = nil
                decryptionTask = nil
            }
            for (file, passphrase) in inputs {
                workingOn = file
                passphrases.removeValue(forKey: file)
                do {
                    let result = try await PGPService.decrypt(file, passphrase: passphrase)
                    let canRetry = result.output == nil && result.report.canAttemptDecryption && result.report.needsPassphrase
                    states[file] = .details(result, canDecrypt: canRetry)
                } catch is CancellationError {
                    break
                } catch {
                    states[file] = .error(error.localizedDescription)
                }
            }
        }
    }
}

private struct PGPDecryptionFileDetails: View {
    let result: PGPDecryptionResult
    let canDecrypt: Bool

    private var report: PGPDecryptionReport { result.report }
    private var failureMessage: String {
        if report.integrityFailed { return "加密数据未通过完整性检查。" }
        if report.invalidData || !report.hasEncryptedData { return "此文件没有可读取的 OpenPGP 加密数据。" }
        if report.needsPassphrase { return "解密此文件需要正确的密码。" }
        if report.missingSecretKey { return "Dog 密钥环中找不到对应的私钥。" }
        return "无法解密此文件。"
    }

    var body: some View {
        let signaturesVerified = result.output != nil && !report.signatures.isEmpty
            && report.signatures.allSatisfy { $0.status == "valid" }

        if signaturesVerified {
            signatureVerifiedNotice
        }

        if let output = result.output {
            Label(output.lastPathComponent, systemImage: "checkmark.circle")
                .help(output.path)
                .textSelection(.enabled)
        } else {
            if !canDecrypt || report.needsPassphrase {
                Text(failureMessage).fontWeight(.medium)
            }
            if !report.recipientIDs.isEmpty {
                recipientList
            }
            if !canDecrypt, report.signatures.isEmpty, report.hasEncryptedData, !report.invalidData {
                Text("无法识别发件人。OpenPGP 加密本身只记录收件信息。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }

        if !report.signatures.isEmpty {
            Text("签名").font(.subheadline.weight(.semibold))
            ForEach(Array(report.signatures.enumerated()), id: \.offset) { _, signature in
                VStack(alignment: .leading, spacing: 3) {
                    if let identity = signature.identity { Text(identity).textSelection(.enabled) }
                    Text(signature.fingerprint ?? signature.keyID)
                        .font(.caption.monospaced()).textSelection(.enabled)
                    if !signaturesVerified {
                        if signature.status == "valid" {
                            Label("签名验证通过", systemImage: "checkmark.circle.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.green)
                        } else {
                            Text(signature.statusKey).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }

        if result.output == nil, !result.diagnostics.isEmpty {
            DisclosureGroup("OpenPGP 详情") {
                Text(result.diagnostics)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 4)
            }
        }
    }

    private var signatureVerifiedNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("签名验证通过")
                .font(.headline)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.green.opacity(0.28))
                .allowsHitTesting(false)
        }
    }

    private var recipientList: some View {
        GroupBox {
            VStack(spacing: 0) {
                recipientColumns(
                    Text("收件密钥").accessibilityAddTraits(.isHeader),
                    keyID: Text("密钥 ID").foregroundStyle(.secondary)
                )
                .font(.caption.weight(.semibold))
                .background(Color.primary.opacity(0.05))

                ForEach(report.recipientIDs.sorted(), id: \.self) { id in
                    Divider()
                    recipientRow(id)
                }
            }
        }
    }

    private func recipientRow(_ id: String) -> some View {
        let isHidden = id.allSatisfy { $0 == "0" }
        let name = isHidden ? nil : result.recipientNames[id]
        let placeholder = isHidden ? "隐藏的收件人" : "未知收件人"

        return recipientColumns(
            Text(name ?? (placeholder))
                .foregroundStyle(name == nil ? .secondary : .primary)
                .textSelection(.enabled)
                .help(name ?? ""),
            keyID: Text(isHidden ? "—" : id)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        )
        .font(.callout)
    }

    private func recipientColumns(_ recipient: some View, keyID: some View) -> some View {
        HStack(spacing: 12) {
            recipient
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            keyID
                .frame(width: 132, alignment: .leading)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
    }
}
