import SwiftUI

/// Show the same destinations the user will submit, including per-file folders.
private struct PGPOutputPreview: View {
    let jobs: [PGPEncryptionJob]

    var body: some View {
        if jobs.count == 1, let destination = jobs.first?.destination {
            row(destination)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(jobs, id: \.files) { job in
                        row(job.destination).frame(height: 28)
                    }
                }
            }
            .frame(height: CGFloat(28 * min(jobs.count, 3)))
        }
    }

    private func row(_ url: URL) -> some View {
        let parent = url.deletingLastPathComponent()
        return HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(for: .folder))
                .resizable().frame(width: 24, height: 24).accessibilityHidden(true)
            Text(parent.lastPathComponent.isEmpty ? "/" : parent.lastPathComponent)
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(url.lastPathComponent).fontWeight(.medium).layoutPriority(1)
        }
        .lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(url.path)
        .accessibilityElement(children: .combine).accessibilityLabel(url.path)
    }
}

struct PGPEncryptionView: View {
    static let title = "OpenPGP 签名与加密"

    private struct Result: Identifiable {
        let input: URL
        let output: URL?
        let error: String?
        var id: URL { input }
    }

    private enum Field { case signing, keys, output, compression }

    private struct FormError: Equatable {
        let field: Field
        let message: String

        init?(_ error: PGPError) {
            switch error {
            case .signingPassphraseRequired, .signingKeyUnlockFailed: field = .signing
            case .keyNotFound, .signingKeyRequired: field = .keys
            case .duplicateNames: field = .output
            case .zipCompressionUnsupported: field = .compression
            default: return nil
            }
            message = error.localizedDescription
        }
    }

    let files: [URL]
    let close: () -> Void
    @State private var output = PGPOutputOptions()

    @State private var keys: [PGPKey] = []
    @State private var sign = false
    @State private var encryptForSelf = false
    @State private var encryptForOthers = true
    @State private var passwordChoice: Bool?
    @State private var signerID: String?
    @State private var selfID: String?
    @State private var selected: Set<String> = []
    @State private var search = ""
    @State private var signingPassphrase = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var compressZIP = false
    @State private var refreshID = 0
    @State private var initializedKeyOptions = false
    @State private var loading = true
    @State private var keyError: String?
    @State private var formError: FormError?
    @FocusState private var signingFocused: Bool
    @State private var task: Task<Void, Never>?
    @State private var results: [Result] = []
    @State private var finished = false
    @State private var cancelled = false

    private var signingKeys: [PGPKey] { keys.filter(\.canSign) }
    private var signer: PGPKey? { signingKeys.first { $0.id == signerID } }
    private var ownKeys: [PGPKey] { keys.filter { $0.canEncrypt && $0.hasEncryptionSecret } }
    private var otherKeys: [PGPKey] { keys.filter { $0.canEncrypt && !$0.hasSecret } }
    private var encryptWithPassword: Bool { passwordChoice ?? false }
    private var encrypts: Bool { encryptForSelf || encryptForOthers || encryptWithPassword }
    private var signsOnly: Bool { sign && !encrypts }
    private var jobs: [PGPEncryptionJob] {
        output.jobs(files: files, detachedSignature: signsOnly)
    }
    private var outputs: [URL] { results.compactMap(\.output) }
    private var recipients: Set<String> {
        var ids = encryptForOthers ? selected : []
        if encryptForSelf, let selfID { ids.insert(selfID) }
        return ids
    }

    private var signingError: String? {
        if !signingPassphrase.isEmpty, !PGPService.acceptsDecryptionPassphrase(signingPassphrase) {
            return PGPError.invalidPassphrase.localizedDescription
        }
        return formError?.field == .signing ? formError?.message : nil
    }

    private var actionKey: String {
        if signsOnly { return "签名" }
        return sign ? "签名并加密" : "加密"
    }

    private var canStart: Bool {
        guard !files.isEmpty, sign || encrypts else { return false }
        if sign {
            guard !loading, signer != nil,
                  signingPassphrase.isEmpty || PGPService.acceptsDecryptionPassphrase(signingPassphrase) else { return false }
        }
        if encryptForSelf {
            guard !loading, ownKeys.contains(where: { $0.id == selfID }) else { return false }
        }
        if encryptForOthers {
            guard !loading, !selected.isEmpty else { return false }
        }
        return !encryptWithPassword || (PGPService.acceptsDecryptionPassphrase(password) && password.utf8.elementsEqual(confirmation.utf8))
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar.background(heightReader)
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if showingForm { form.disabled(task != nil) } else { resultsView }
                    }
                    .padding(.horizontal, 17)
                    .padding(.vertical, 5)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(heightReader)
                }
                .onChange(of: formError) { error in
                    if let error, error.field != .compression { proxy.scrollTo(error.field) }
                }
            }
            footer
                .padding([.horizontal, .bottom], 18)
                .padding(.top, 12)
                .background(heightReader)
        }
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: signsOnly) { _ in
            output.outputFile = nil
            if formError?.field == .output { formError = nil }
        }
        .onChange(of: signerID) { _ in resetSigning() }
        .onChange(of: sign) { _ in resetSigning() }
        .onChange(of: signingPassphrase) { value in
            if !value.isEmpty, formError?.field == .signing { formError = nil }
        }
        .onChange(of: recipients) { _ in
            if formError?.field == .compression || formError?.field == .keys { formError = nil }
        }
        .onChange(of: compressZIP) { _ in
            if formError?.field == .compression { formError = nil }
        }
        .onChange(of: output.separately) { _ in
            if formError?.field == .output { formError = nil }
        }
        .onChange(of: encryptWithPassword) { _ in
            if !encryptWithPassword {
                password = ""
                confirmation = ""
            }
        }
        .task(id: refreshID) { await loadKeys() }
        .onDisappear { task?.cancel() }
    }

    private var configuring: Bool { task == nil && !finished }
    // Keep the form mounted until the first result. The helper can reject a
    // passphrase or an option before producing any output.
    private var showingForm: Bool { results.isEmpty && !finished }

    // Keep the window still while results arrive, then fit the final list once.
    @ViewBuilder private var heightReader: some View {
        if configuring || finished { ToolFormHeightReader() }
    }

    private var titleBar: some View {
        Label(Self.title, systemImage: "lock.shield")
            .font(.system(size: 15, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .overlay(alignment: .trailing) {
                if configuring {
                    if loading {
                        ProgressView().controlSize(.small).frame(width: 30).accessibilityLabel("正在加载密钥")
                    } else {
                        Button { refreshID += 1 } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium))
                                .frame(width: 30, height: 30).contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .modifier(ToolGlassCapsule())
                        .help("刷新密钥").accessibilityLabel("刷新密钥")
                    }
                }
            }
            .padding(.horizontal, 16)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                ToolSourceSummary(files: files, multipleLabel: "文件")
                if encrypts { PGPFormatMenu(format: $output.format) }
            }
            .padding(.trailing, 5)
            if let keyError {
                Label(keyError, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
            if let formError, formError.field == .keys {
                ToolFieldError(formError.message).id(Field.keys)
            }
            recipientOptions
            protectionOptions
            outputOptions.id(Field.output)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recipientOptions: some View {
        let available = otherKeys
        let summary = selected.isEmpty ? "请选择收件人" : "已选 \(selected.count) 人"
        return VStack(alignment: .leading, spacing: 0) {
            option("为他人加密", icon: "person.2", isOn: $encryptForOthers,
                   detail: encryptForOthers && !available.isEmpty ? summary : nil)
            if encryptForOthers {
                if !available.isEmpty {
                    PGPRecipientPicker(keys: available, selected: $selected, search: $search)
                        .padding(.bottom, 7)
                } else if !loading && keyError == nil {
                    hint("请在设置 → 工具 → OpenPGP 中导入收件人公钥，然后刷新。")
                }
            }
        }
        .disabled(loading)
        .modifier(ToolGlassGroup())
    }

    private var protectionOptions: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                option("签名身份", icon: "signature", isOn: $sign)
                if sign {
                    if !signingKeys.isEmpty {
                        HStack(alignment: .top, spacing: 11) {
                            PGPKeyPicker(title: "签名密钥", keys: signingKeys, selection: $signerID)
                            if let signer {
                                PGPSecretField(title: signer.signingPassphraseRequired || signingError != nil ? "私钥口令" : "私钥口令（如有）",
                                               text: $signingPassphrase, error: signingError, reserveErrorSpace: true)
                                    .focused($signingFocused)
                                    .frame(minWidth: 185, maxWidth: 235)
                            }
                        }
                        .padding(.bottom, 9)
                        .id(Field.signing)
                    } else if !loading && keyError == nil {
                        hint("没有可用的签名密钥。")
                    }
                }
                Divider().padding(.leading, 32)
                option("为自己加密", icon: "person.crop.circle", isOn: $encryptForSelf)
                if encryptForSelf {
                    if !ownKeys.isEmpty {
                        PGPKeyPicker(title: "为自己加密", keys: ownKeys, selection: $selfID)
                            .padding(.bottom, 13)
                    } else if !loading && keyError == nil {
                        hint("没有可用的个人加密密钥。")
                    }
                }
            }
            .disabled(loading)
            Divider().padding(.leading, 32)
            option("使用密码加密", icon: "lock", isOn: Binding(get: { encryptWithPassword }, set: { passwordChoice = $0 }))
            if encryptWithPassword {
                hint("知道此密码的人都可以解密文件。")
                HStack(alignment: .top, spacing: 11) {
                    let invalid = !password.isEmpty && !PGPService.acceptsDecryptionPassphrase(password)
                    let mismatch = !invalid && !confirmation.isEmpty && !password.utf8.elementsEqual(confirmation.utf8)
                    PGPSecretField(title: "密码", text: $password,
                                   error: invalid ? PGPError.invalidPassphrase.localizedDescription : nil)
                    PGPSecretField(title: "确认密码", text: $confirmation,
                                   error: mismatch ? "两次输入的密码不一致。" : nil)
                }
                .padding(.bottom, 13)
            }
        }
        .modifier(ToolGlassGroup())
    }

    private func option(_ title: String, icon: String, isOn: Binding<Bool>, detail: String? = nil) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 18)).frame(width: 22)
                Text(title).font(.system(size: 15, weight: .medium))
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).font(.body).monospacedDigit().foregroundStyle(.primary.opacity(0.78))
                }
            }
            .frame(minHeight: 45).contentShape(Rectangle())
            .onTapGesture { isOn.wrappedValue.toggle() }
            .accessibilityHidden(true)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(title).accessibilityHint(detail ?? "")
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.primary.opacity(0.78))
            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 11)
    }

    private var outputOptions: some View {
        let jobs = self.jobs
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                PGPOutputPreview(jobs: jobs)
                if jobs.count == 1 ? output.outputFile != nil : output.outputDirectory != nil {
                    Button("重置") {
                        if jobs.count == 1 { output.outputFile = nil } else { output.outputDirectory = nil }
                    }
                    .modifier(ToolGlassButton())
                }
                Button("更改位置…") { chooseOutput(for: jobs) }
                    .modifier(ToolGlassButton())
                    .disabled(jobs.isEmpty)
                    .help("选择输出位置…")
            }
            .frame(minHeight: 35)
            .padding(.vertical, 9)
            if signsOnly {
                hint("为每个文件生成独立的签名文件。")
            } else if files.count > 1 {
                Divider()
                option("单独加密每个文件", icon: "doc.on.doc", isOn: $output.separately)
                if let formError, formError.field == .output {
                    ToolFieldError(formError.message).padding(.bottom, 11)
                } else if !output.separately, (jobs.first?.files.count ?? 0) > 1 {
                    hint("所选文件将打包成一个 ZIP 后加密。")
                }
            }
        }
        .modifier(ToolGlassGroup())
        .accessibilityElement(children: .contain).accessibilityLabel("输出文件")
    }

    private func chooseOutput(for jobs: [PGPEncryptionJob]) {
        guard let first = jobs.first?.destination else { return }
        if jobs.count == 1 {
            let panel = NSSavePanel()
            panel.directoryURL = first.deletingLastPathComponent()
            panel.nameFieldStringValue = first.lastPathComponent
            if panel.runModal() == .OK { output.outputFile = panel.url }
        } else {
            let panel = NSOpenPanel()
            panel.title = "选择输出文件夹"
            panel.directoryURL = first.deletingLastPathComponent()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            if panel.runModal() == .OK { output.outputDirectory = panel.url }
        }
    }

    private var resultsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if finished {
                Text(cancelled ? "已取消" : "PGP 处理结果").font(.headline)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(cancelled ? "正在取消…" : "正在处理 PGP 文件…").font(.headline)
                }
            }
            if !results.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(results) { result in
                        if let output = result.output {
                            Label(output.lastPathComponent, systemImage: "checkmark.circle.fill")
                                .help(output.path)
                        } else if let error = result.error {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(result.input.lastPathComponent, systemImage: "exclamationmark.circle")
                                    .fontWeight(.medium)
                                Text(error).font(.callout).foregroundStyle(.primary.opacity(0.8)).textSelection(.enabled)
                            }
                        }
                    }
                }
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(ToolGlassGroup())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 11) {
            if showingForm && encrypts {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("OpenPGP ZIP 压缩", isOn: $compressZIP)
                        .toggleStyle(.checkbox).controlSize(.regular).font(.body)
                        .disabled(task != nil)
                    if let formError, formError.field == .compression {
                        ToolFieldError(formError.message)
                    }
                }
            } else if configuring && !sign {
                Text("请选择签名或加密方式").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if finished {
                if !outputs.isEmpty {
                    ShowInFinderButton(urls: outputs)
                } else {
                    Button("修改选项") {
                        results = []
                        finished = false
                        cancelled = false
                    }
                }
                Button("完成", action: close)
                    .keyboardShortcut(.defaultAction)
                    .modifier(ToolGlassButton(prominent: true))
            } else {
                Button {
                    if task != nil { cancel() } else { close() }
                } label: {
                    Text("取消").frame(minWidth: 55, minHeight: 24)
                }
                .keyboardShortcut(.cancelAction)
                .disabled(cancelled)
                if showingForm {
                    Button(action: start) {
                        HStack(spacing: 6) {
                            if task != nil {
                                ProgressView().controlSize(.small)
                                Text(cancelled ? "正在取消…" : "正在处理…")
                            } else {
                                Label(actionKey, systemImage: signsOnly ? "signature" : "lock")
                            }
                        }
                        .frame(minWidth: 100, minHeight: 24)
                    }
                    .keyboardShortcut(.defaultAction)
                    .modifier(ToolGlassButton(prominent: true))
                    .disabled(task != nil || !canStart)
                }
            }
        }
        .modifier(ToolGlassButton())
        .controlSize(.large)
        .font(.system(size: 14, weight: .medium))
    }

    private func loadKeys() async {
        loading = true
        keyError = nil
        formError = nil
        do {
            let listing = try await PGPService.keys()
            guard !Task.isCancelled else { return }
            keys = listing
        } catch {
            guard !Task.isCancelled else { return }
            keyError = error.localizedDescription
            keys = []
        }
        selected.formIntersection(otherKeys.map(\.id))
        if !initializedKeyOptions, keyError == nil {
            signerID = signingKeys.first?.id
            selfID = ownKeys.first?.id
            encryptForSelf = selfID != nil
            encryptForOthers = !encryptForSelf && !otherKeys.isEmpty
            // The password toggle is usable while the first key listing is in flight.
            if passwordChoice == nil { passwordChoice = !encryptForSelf && !encryptForOthers }
            initializedKeyOptions = true
        } else {
            if !signingKeys.contains(where: { $0.id == signerID }) { signerID = nil }
            if !ownKeys.contains(where: { $0.id == selfID }) { selfID = nil }
        }
        loading = false
    }

    private func resetSigning() {
        signingPassphrase = ""
        if formError?.field == .signing || formError?.field == .keys { formError = nil }
    }

    private func start() {
        guard task == nil, canStart else { return }
        if sign, signer?.signingPassphraseRequired == true, signingPassphrase.isEmpty {
            formError = FormError(.signingPassphraseRequired)
            signingFocused = true
            return
        }
        formError = nil
        let jobs = self.jobs
        let options = PGPProtectionOptions(
            recipients: recipients,
            signingKey: sign ? signerID : nil,
            signingPassphrase: sign && !signingPassphrase.isEmpty ? signingPassphrase : nil,
            password: encryptWithPassword ? password : nil,
            compressZIP: encrypts && compressZIP
        )
        task = FileToolTasks.shared.start {
            defer { task = nil }
            for job in jobs {
                do {
                    let output = try await PGPService.protect(job, options: options)
                    results.append(Result(input: job.files[0], output: output, error: nil))
                } catch is CancellationError {
                    break
                } catch {
                    // Never replay a batch that has already published a file.
                    if results.isEmpty, !Task.isCancelled, let error = error as? PGPError, let issue = FormError(error) {
                        formError = issue
                        if issue.field == .signing {
                            signingPassphrase = ""
                            signingFocused = true
                        }
                        return
                    }
                    results.append(Result(input: job.files[0], output: nil, error: error.localizedDescription))
                }
                if Task.isCancelled { break }
            }
            signingPassphrase = ""
            password = ""
            confirmation = ""
            finished = true
        }
    }

    private func cancel() {
        guard let task else { return }
        cancelled = true
        task.cancel()
    }
}
