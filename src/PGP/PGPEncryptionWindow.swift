import SwiftUI
import UniformTypeIdentifiers

/// Rows share the same immutable plan as the output controls.
struct PGPOutputPreview: View {
    let jobs: [PGPEncryptionJob]
    let signsOnly: Bool

    var body: some View {
        GroupBox {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(jobs, id: \.files) { job in
                        Label(job.destination.path, systemImage: signsOnly ? "signature" : "lock.doc")
                            .lineLimit(1).truncationMode(.middle)
                            .help(job.destination.path)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: CGFloat(12 + 20 * min(jobs.count, 3)))
        }
    }
}

struct PGPEncryptionView: View {
    private struct Result: Identifiable {
        let input: URL
        let output: URL?
        let error: String?
        var id: URL { input }
    }

    let files: [URL]
    let close: () -> Void
    @AppStorage(PGPOutputFormat.preferenceKey) private var format: PGPOutputFormat = .defaultFormat
    @AppStorage(PGPOutputFormat.separateFilesKey) private var defaultSeparately = PGPOutputFormat.defaultSeparately

    @State private var keys: [PGPKey] = []
    @State private var sign = false
    @State private var encryptForSelf = false
    @State private var encryptForOthers = true
    @State private var encryptWithPassword = false
    @State private var signerID: String?
    @State private var selfID: String?
    @State private var selected: Set<String> = []
    @State private var search = ""
    @State private var signingPassphrase = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var separately = true
    @State private var compressZIP = false
    @State private var outputFile: URL?
    @State private var outputDirectory: URL?
    @State private var choosingDirectory = false
    @State private var refreshID = 0
    @State private var initializedKeyOptions = false
    @State private var loading = true
    @State private var keyError: String?
    @State private var task: Task<Void, Never>?
    @State private var results: [Result] = []
    @State private var finished = false
    @State private var cancelled = false

    private var signingKeys: [PGPKey] { keys.filter(\.canSign) }
    private var ownKeys: [PGPKey] { keys.filter { $0.hasEncryptionSecret && $0.recipient != nil } }
    private var recipients: [PGPRecipient] { keys.compactMap(\.recipient) }
    private var encrypts: Bool { encryptForSelf || encryptForOthers || encryptWithPassword }
    private var signsOnly: Bool { sign && !encrypts }
    private var jobs: [PGPEncryptionJob] {
        PGPEncryptionJob.make(files: files, separately: separately, format: format, detachedSignature: signsOnly,
                              outputFile: outputFile, outputDirectory: outputDirectory)
    }
    private var outputs: [URL] { results.compactMap(\.output) }

    private func filterRecipients(_ recipients: [PGPRecipient], query: String) -> [PGPRecipient] {
        guard !query.isEmpty else { return recipients }
        let fingerprintQuery = query.filter { !$0.isWhitespace }
        return recipients.filter { recipient in
            recipient.fingerprint.localizedCaseInsensitiveContains(fingerprintQuery)
                || recipient.userIDs.contains { $0.localizedStandardContains(query) }
        }
    }

    private var actionKey: String {
        if signsOnly { return "签名" }
        return sign ? "签名并加密" : "加密"
    }

    private var canStart: Bool {
        guard !files.isEmpty, sign || encrypts else { return false }
        if sign {
            guard !loading, signingKeys.contains(where: { $0.id == signerID }),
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
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if task != nil || finished {
                        resultsView
                    } else {
                        protectionOptions
                        Divider()
                        outputOptions
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                Divider()
                footer.padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .fileImporter(isPresented: $choosingDirectory, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { outputDirectory = url }
        }
        .onAppear { separately = defaultSeparately }
        .onChange(of: signsOnly) { _ in outputFile = nil }
        .onChange(of: format) { _ in outputFile = nil }
        .task(id: refreshID) { await loadKeys() }
        .onDisappear { task?.cancel() }
    }

    private var protectionOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if files.count == 1, let file = files.first {
                    Label(file.lastPathComponent, systemImage: "doc")
                        .lineLimit(1).truncationMode(.middle).help(file.path)
                        .font(.headline)
                } else {
                    Label(String(format: "已选择 %lld 个文件", Int64(files.count)), systemImage: "doc.on.doc")
                        .font(.headline)
                }
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { refreshID += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新")
                    .accessibilityLabel("刷新")
                    .disabled(loading)
            }
            if let keyError {
                Label(keyError, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
            option("为他人加密", isOn: $encryptForOthers) {
                recipientPicker
            }
            .disabled(loading)
            option("签名身份", isOn: $sign) {
                keyPicker("签名密钥", keys: signingKeys, selection: $signerID, emptyKey: "没有可用的签名密钥。")
                if signerID != nil {
                    SecureField("签名密钥口令（如有）", text: $signingPassphrase)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("签名密钥口令（如有）")
                    if !signingPassphrase.isEmpty, !PGPService.acceptsDecryptionPassphrase(signingPassphrase) {
                        Text("请输入单行密码（UTF-8 编码最多 511 字节）。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(loading)
            .onChange(of: signerID) { _ in signingPassphrase = "" }
            .onChange(of: sign) { _ in if !sign { signingPassphrase = "" } }
            option("为自己加密", isOn: $encryptForSelf) {
                keyPicker("为自己加密", keys: ownKeys, selection: $selfID, emptyKey: "没有可用的个人加密密钥。")
            }
            .disabled(loading)
            option("使用密码加密", isOn: $encryptWithPassword) {
                Text("知道此密码的人都可以解密文件。")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    SecureField("密码", text: $password)
                    SecureField("确认密码", text: $confirmation)
                }
                .textFieldStyle(.roundedBorder)
                if !password.isEmpty, !PGPService.acceptsDecryptionPassphrase(password) {
                    Text("请输入单行密码（UTF-8 编码最多 511 字节）。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !confirmation.isEmpty, !password.utf8.elementsEqual(confirmation.utf8) {
                    Text("两次输入的密码不一致。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: encryptWithPassword) { _ in
                if !encryptWithPassword {
                    password = ""
                    confirmation = ""
                }
            }
        }
    }

    private func option<Content: View>(_ title: String, isOn: Binding<Bool>, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: isOn) { Text(title).fontWeight(.medium) }
                .toggleStyle(.checkbox)
            if isOn.wrappedValue {
                VStack(alignment: .leading, spacing: 6, content: content)
                    .padding(.leading, 20)
            }
        }
    }

    @ViewBuilder
    private func keyPicker(_ title: String, keys: [PGPKey], selection: Binding<String?>, emptyKey: String) -> some View {
        if !keys.isEmpty {
            Picker(title, selection: selection) {
                if selection.wrappedValue == nil {
                    Text("选择密钥…").tag(nil as String?)
                }
                ForEach(keys) { key in
                    Text("\(key.primaryIdentity ?? key.fingerprint) · \(key.fingerprint.suffix(16))")
                        .tag(Optional(key.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(title)
            .help(selection.wrappedValue ?? "")
            .disabled(loading)
        } else if !loading && keyError == nil {
            Text(emptyKey).font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var recipientPicker: some View {
        let recipients = self.recipients
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = filterRecipients(recipients, query: query)
        let matchingIDs = Set(matches.map(\.id))
        let rowHeight: CGFloat = 44

        if !recipients.isEmpty {
            GroupBox {
                VStack(spacing: 0) {
                    VStack(spacing: 8) {
                        recipientSearchBar
                        recipientSelectionActions(matchingIDs: matchingIDs, searching: !query.isEmpty)
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.035))

                    Divider()

                    Group {
                        if matches.isEmpty {
                            Text("没有匹配的 PGP 收件人。")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(matches) { recipient in
                                        recipientRow(recipient)
                                            .frame(height: rowHeight)
                                            .overlay(alignment: .top) {
                                                if recipient.id != matches.first?.id {
                                                    Divider().padding(.leading, 36)
                                                        .allowsHitTesting(false)
                                                }
                                            }
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: rowHeight * CGFloat(min(recipients.count, 5)))
                }
            }
        } else if !loading && keyError == nil {
            Text("请在设置 → OpenPGP 中导入收件人公钥，然后刷新。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var recipientSearchBar: some View {
        TextField("按姓名、邮箱或指纹搜索", text: $search)
    }

    private func recipientSelectionActions(matchingIDs: Set<String>, searching: Bool) -> some View {
        HStack(spacing: 8) {
            Button(searching ? "全选结果" : "全选") {
                selected.formUnion(matchingIDs)
            }
            .disabled(matchingIDs.isSubset(of: selected))

            Button(searching ? "反选结果" : "反选") {
                selected.formSymmetricDifference(matchingIDs)
            }
            .disabled(matchingIDs.isEmpty)

            Button("清除选择") { selected.removeAll() }
                .disabled(selected.isEmpty)

            Spacer(minLength: 0)
            Text(String(format: "已选择 %lld 项", Int64(selected.count)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .controlSize(.small)
        .font(.callout)
    }

    private func recipientRow(_ recipient: PGPRecipient) -> some View {
        let selection = Binding(
            get: { selected.contains(recipient.id) },
            set: { checked in
                if checked { selected.insert(recipient.id) } else { selected.remove(recipient.id) }
            }
        )
        let isSelected = selection.wrappedValue
        return Button {
            selection.wrappedValue.toggle()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(recipient.displayName)
                    if !recipient.userIDs.isEmpty {
                        Text(recipient.fingerprint)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.10) : .clear)
        }
        .buttonStyle(.plain)
        .help((recipient.userIDs + [recipient.fingerprint]).joined(separator: "\n"))
        .accessibilityRepresentation {
            Toggle(recipient.displayName, isOn: selection)
                .toggleStyle(.checkbox)
        }
    }

    private var outputOptions: some View {
        let jobs = self.jobs
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("输出文件").font(.headline)
                Spacer()
                if jobs.count == 1 ? outputFile != nil : outputDirectory != nil {
                    Button("重置") {
                        if jobs.count == 1 { outputFile = nil } else { outputDirectory = nil }
                    }
                }
                Button("选择输出位置…") { chooseOutput(for: jobs) }
                    .disabled(jobs.isEmpty)
            }
            if encrypts {
                Picker("输出格式", selection: $format) {
                    ForEach(PGPOutputFormat.allCases, id: \.self) { Text($0.titleKey) }
                }
            }
            PGPOutputPreview(jobs: jobs, signsOnly: signsOnly)
            if signsOnly {
                Text("为每个文件生成独立的签名文件。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if files.count > 1 {
                Toggle("单独加密每个文件", isOn: $separately)
                    .toggleStyle(.checkbox)
                if !separately, (jobs.first?.files.count ?? 0) > 1 {
                    Text("所选文件将打包成一个 ZIP 后加密。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if encrypts {
                Toggle("OpenPGP ZIP 压缩", isOn: $compressZIP)
                    .toggleStyle(.checkbox)
            }
        }
    }

    private func chooseOutput(for jobs: [PGPEncryptionJob]) {
        guard let first = jobs.first?.destination else { return }
        if jobs.count == 1 {
            let panel = NSSavePanel()
            panel.directoryURL = first.deletingLastPathComponent()
            panel.nameFieldStringValue = first.lastPathComponent
            if panel.runModal() == .OK { outputFile = panel.url }
        } else {
            choosingDirectory = true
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
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(results) { result in
                            if let output = result.output {
                                Label(output.lastPathComponent, systemImage: "checkmark.circle")
                                    .help(output.path)
                            } else if let error = result.error {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(result.input.lastPathComponent, systemImage: "exclamationmark.circle")
                                        .fontWeight(.medium)
                                    Text(error).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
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
                Button("完成", action: close).keyboardShortcut(.defaultAction)
            } else {
                Button("取消") {
                    if task != nil { cancel() } else { close() }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(cancelled)
                if task == nil {
                    Button(actionKey, action: start)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStart)
                }
            }
        }
        .buttonStyle(.bordered)
    }

    private func loadKeys() async {
        loading = true
        keyError = nil
        do {
            let listing = try await PGPService.keys()
            guard !Task.isCancelled else { return }
            keys = listing
        } catch {
            guard !Task.isCancelled else { return }
            keyError = error.localizedDescription
            keys = []
        }
        selected.formIntersection(recipients.map(\.id))
        if !initializedKeyOptions, keyError == nil {
            signerID = signingKeys.first?.id
            selfID = ownKeys.first?.id
            encryptForSelf = selfID != nil
            encryptForOthers = !recipients.isEmpty && !encryptForSelf
            encryptWithPassword = recipients.isEmpty
            initializedKeyOptions = true
        } else {
            if !signingKeys.contains(where: { $0.id == signerID }) { signerID = nil }
            if !ownKeys.contains(where: { $0.id == selfID }) { selfID = nil }
        }
        loading = false
    }

    private func start() {
        guard task == nil, canStart else { return }
        let jobs = self.jobs
        var recipients = encryptForOthers ? selected : []
        if encryptForSelf, let selfID { recipients.insert(selfID) }
        let options = PGPProtectionOptions(
            recipients: recipients,
            signingKey: sign ? signerID : nil,
            signingPassphrase: sign && !signingPassphrase.isEmpty ? signingPassphrase : nil,
            password: encryptWithPassword ? password : nil,
            compressZIP: encrypts && compressZIP
        )
        signingPassphrase = ""
        password = ""
        confirmation = ""
        task = Task {
            for job in jobs {
                do {
                    let output = try await PGPService.protect(job, options: options)
                    results.append(Result(input: job.files[0], output: output, error: nil))
                } catch is CancellationError {
                    break
                } catch {
                    results.append(Result(input: job.files[0], output: nil, error: error.localizedDescription))
                }
                if Task.isCancelled { break }
            }
            finished = true
            task = nil
        }
    }

    private func cancel() {
        guard let task else { return }
        cancelled = true
        task.cancel()
    }
}
