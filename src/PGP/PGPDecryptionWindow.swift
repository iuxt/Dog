import SwiftUI

struct PGPDecryptionView: View {
    private enum FileState {
        case details(PGPDecryptionResult, attempted: Bool)
        case error(String)

        var canDecrypt: Bool {
            guard case .details(let result, let attempted) = self else { return false }
            return result.output == nil && result.report.canAttemptDecryption
                && (!attempted || result.report.needsPassphrase)
        }
    }

    let files: [URL]
    let close: () -> Void
    @State private var states: [URL: FileState] = [:]
    @State private var passphrases: [URL: String] = [:]
    @State private var workingOn: URL?
    @State private var decryptionTask: Task<Void, Never>?
    @FocusState private var focusedFile: URL?

    private var isInspecting: Bool { states.count < files.count }
    private var outputs: [URL] {
        files.compactMap { file in
            guard case .details(let result, _) = states[file] else { return nil }
            return result.output
        }
    }

    private var decryptableFiles: [(file: URL, needsPassphrase: Bool)] {
        files.compactMap { file in
            guard let state = states[file], state.canDecrypt, case .details(let result, _) = state else { return nil }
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
        let busy = isInspecting || decryptionTask != nil
        let pending = decryptableFiles.count
        let ready = decryptionInputs.count
        let completed = outputs
        PGPResultForm(files: files, busy: busy) {
            ForEach(files, id: \.self) { file in
                fileResult(file)
            }
        } actions: {
            if files.count > 1 {
                if busy {
                    Text(isInspecting ? "正在检查…" : "正在解密…")
                } else if pending > 0 && completed.isEmpty {
                    Text("可解密 \(ready)/\(files.count) 项").monospacedDigit()
                } else {
                    Text("已解密 \(completed.count)/\(files.count) 项").monospacedDigit()
                }
            }
            Spacer(minLength: 4)
            Button("关闭", action: close).keyboardShortcut(.cancelAction)
            if !completed.isEmpty {
                ShowInFinderButton(urls: completed)
                    .modifier(ToolGlassButton(prominent: pending == 0))
            }
            if pending > 0 {
                Button(action: decrypt) {
                    Label("解密", systemImage: "lock.open").frame(minWidth: 72, minHeight: 24)
                }
                .keyboardShortcut(.defaultAction)
                .modifier(ToolGlassButton(prominent: true))
                .disabled(busy || ready == 0)
            }
        }
        .task { await inspectFiles() }
        .onDisappear { decryptionTask?.cancel() }
    }

    private func fileResult(_ file: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if files.count > 1 {
                Label(file.lastPathComponent, systemImage: "lock.doc")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).help(file.path)
            }
            if let state = states[file] {
                switch state {
                case .details(let result, let attempted):
                    PGPDecryptionFileDetails(result: result, canDecrypt: state.canDecrypt)
                    if state.canDecrypt, result.report.needsPassphrase {
                        let password = passphrases[file, default: ""]
                        let invalid = !password.isEmpty && !PGPService.acceptsDecryptionPassphrase(password)
                        let error = invalid ? PGPError.invalidPassphrase.localizedDescription
                            : (attempted && passphrases[file] == nil ? "未能解密，请核对私钥口令或文件密码。" : nil)
                        PGPSecretField(title: "口令或密码", text: $passphrases[file].passwordText, error: error)
                            .focused($focusedFile, equals: file)
                            .disabled(decryptionTask != nil)
                    }
                case .error(let error):
                    Label("无法解密此文件。", systemImage: "exclamationmark.triangle.fill")
                        .fontWeight(.medium).foregroundStyle(.red)
                    Text(error).textSelection(.enabled)
                }
            }
            if states[file] == nil || workingOn == file {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(workingOn == file ? "正在解密…" : "正在检查 OpenPGP 文件…")
                }
            }
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ToolGlassGroup())
    }

    private func inspectFiles() async {
        for file in files where states[file] == nil {
            do {
                let result = try await PGPService.inspectEncryptedFile(file)
                states[file] = .details(result, attempted: false)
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
            var retry: URL?
            defer {
                workingOn = nil
                decryptionTask = nil
                focusedFile = retry
            }
            for (file, passphrase) in inputs {
                workingOn = file
                defer { passphrases.removeValue(forKey: file) }
                do {
                    let result = try await PGPService.decrypt(file, passphrase: passphrase)
                    states[file] = .details(result, attempted: true)
                    if retry == nil, result.report.needsPassphrase, states[file]?.canDecrypt == true { retry = file }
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
        if report.missingSecretKey { return "Dog 密钥环中找不到对应的私钥。" }
        return "无法解密此文件。"
    }

    var body: some View {
        if let output = result.output {
            HStack {
                Label { Text("已解密").fontWeight(.medium) } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }.fixedSize()
                Text(output.lastPathComponent)
                    .lineLimit(1).truncationMode(.middle)
                    .help(output.path).textSelection(.enabled)
            }
        } else {
            if !canDecrypt {
                Label(failureMessage, systemImage: "exclamationmark.triangle.fill")
                    .fontWeight(.medium).foregroundStyle(.red)
            } else if report.needsPassphrase {
                Text("请输入私钥口令或文件密码。").foregroundStyle(.secondary)
            } else if report.recipientIDs.isEmpty {
                Label("无需输入口令或密码。", systemImage: "key")
            }
            if !report.recipientIDs.isEmpty { recipientList }
            if !canDecrypt, report.signatures.isEmpty, report.hasEncryptedData, !report.invalidData {
                Text("无法识别发件人。OpenPGP 加密本身只记录收件信息。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }

        if !report.signatures.isEmpty {
            Divider()
            PGPSignatureResults(signatures: report.signatures)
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

    private var recipientList: some View {
        VStack(spacing: 0) {
            recipientColumns(
                Text("收件密钥").accessibilityAddTraits(.isHeader),
                keyID: Text("密钥 ID").foregroundStyle(.secondary)
            )
            .font(.system(size: 14, weight: .semibold))
            ForEach(report.recipientIDs.sorted(), id: \.self) { id in
                Divider()
                recipientRow(id)
            }
        }
    }

    private func recipientRow(_ id: String) -> some View {
        let isHidden = id.allSatisfy { $0 == "0" }
        let name = isHidden ? nil : result.recipientNames[id]
        let placeholder = isHidden ? "隐藏的收件人" : "未知收件人"

        return recipientColumns(
            Text(name ?? placeholder)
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
        .frame(minHeight: 32)
    }
}
