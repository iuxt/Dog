import SwiftUI

struct PGPEncryptionSettings: View {
    @AppStorage(PGPOutputFormat.preferenceKey) private var format = PGPOutputFormat.defaultFormat
    @AppStorage(PGPOutputFormat.separateFilesKey) private var separately = PGPOutputFormat.defaultSeparately

    var body: some View {
        Section {
            Picker("默认输出格式", selection: $format) {
                ForEach(PGPOutputFormat.allCases, id: \.self) { Text($0.titleKey) }
            }
            Toggle(isOn: $separately) {
                Text("分别加密每个文件")
                Text("关闭后，多个文件将合并为 ZIP 再加密。")
            }.accessibilityLabel("分别加密每个文件")
        } header: {
            Text("加密输出")
        } footer: {
            Text("新打开的加密窗口会使用这里的默认值。")
        }
    }
}

struct PGPKeySettings: View {
    @ObservedObject var manager: PGPKeyManager
    @State private var generating = false
    @State private var details: PGPKey?
    @State private var verification: PGPKey?
    @State private var deleting: [PGPKey]?

    var body: some View {
        let selected = manager.rows.filter { manager.selection.contains($0.id) }
        Section {
            if !manager.keys.isEmpty {
                searchBar
                keyTable
                    .onDeleteCommand {
                        if !manager.busy && !selected.isEmpty { deleting = selected }
                    }
            } else if !manager.busy && manager.loadError == nil {
                Text("尚无密钥。可以直接使用密码加密文件。").foregroundStyle(.secondary)
            }
            toolbar(selected)
            if let feedback = manager.feedback {
                Label(feedback, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            if let problem = manager.problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled)
            }
            if let error = manager.loadError, error != manager.problem {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
        } header: {
            Text("密钥环")
        } footer: {
            Text("请单独备份私钥和口令，导出公钥无法恢复私钥。密钥有效不代表身份已核实。右键点按密钥可核实指纹。")
        }
        .onAppear { manager.refreshOnAppear() }
        .sheet(isPresented: $generating) {
            GenerateKeySheet(home: manager.home) { manager.refresh(selecting: $0) }
        }
        .sheet(item: $details) { KeyDetails(key: $0, manager: manager) }
        .sheet(item: $verification) { KeyVerification(key: $0, manager: manager) }
        .alert("删除所选密钥？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { keys in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { manager.delete(keys) }
        } message: { keys in
            let secretCount = keys.filter(\.hasSecret).count
            let target = keys.count == 1 ? "「\(keys[0].name)」（\(keys[0].keyID)）" : "\(keys.count) 把密钥"
            Text("将从 Dog 密钥环中移除\(target)，同时清除本地身份记录。" + (secretCount > 0
                 ? "其中包含 \(secretCount) 把私钥。若没有备份，删除后可能无法再解密已有文件。此操作无法撤销。" : ""))
        }
        Section("存储位置") {
            let exists = FileManager.default.fileExists(atPath: manager.home.path)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("密钥环目录")
                    Text(manager.home.path).font(.callout.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(manager.home.path)
                }
                Spacer()
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([manager.home]) }
                    .disabled(!exists).help(exists ? manager.home.path : "生成或导入密钥后创建目录。")
            }
        }
    }

    private func toolbar(_ selected: [PGPKey]) -> some View {
        HStack {
            Button("导入…") { FileTools.choose("导入公钥或私钥", perform: manager.importFiles) }
            Button("生成密钥对…") { generating = true }.buttonStyle(.borderedProminent)
            Spacer()
            if !manager.keys.isEmpty {
                Button("详情…") { details = selected.first }.disabled(selected.count != 1)
                Button { export(selected) } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(selected.isEmpty).help("导出公钥…").accessibilityLabel("导出公钥…")
                Button(role: .destructive) { deleting = selected } label: { Image(systemName: "trash") }
                    .disabled(selected.isEmpty).help("删除所选密钥").accessibilityLabel("删除所选密钥")
            }
            if manager.busy {
                ProgressView().controlSize(.small).frame(width: 36).accessibilityLabel("正在处理密钥")
            } else {
                Button { manager.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新密钥").accessibilityLabel("刷新密钥")
            }
        }.disabled(manager.busy)
    }

    private var searchBar: some View {
        HStack {
            TextField("搜索密钥", text: $manager.search, prompt: Text("搜索姓名、邮箱、密钥 ID 或指纹"))
                .labelsHidden().textFieldStyle(.roundedBorder)
            Picker("密钥类型", selection: $manager.filter) {
                ForEach(PGPKeyManager.Filter.allCases, id: \.self) { Text($0.rawValue) }
            }.labelsHidden().frame(width: 110)
        }
    }

    private var keyTable: some View {
        Table(manager.rows, selection: $manager.selection) {
            TableColumn("姓名与邮箱") { key in
                let title = key.primaryIdentity ?? key.keyID
                Label(title, systemImage: key.hasSecret ? "key.fill" : "key")
                    .lineLimit(1).help(title + (key.hasSecret ? "（含私钥）" : "（仅公钥）"))
            }.width(min: 85)
            TableColumn("有效性") { key in
                KeyValidity(key: key).font(.callout)
            }.width(50)
            TableColumn("身份信任") { key in
                PGPIdentityLabel(trust: key.identityTrust)
            }.width(70)
            TableColumn("到期日") { key in
                Text(key.expires?.formatted(date: .numeric, time: .omitted) ?? "永不过期")
                    .font(.caption).lineLimit(1)
            }.width(70)
            TableColumn("密钥 ID") { key in
                Text(key.keyID).font(.caption.monospaced()).lineLimit(1).help(key.fingerprint)
            }.width(108)
        }
        .frame(height: 190).border(.quaternary)
        .disabled(manager.busy)
        .overlay {
            if manager.rows.isEmpty { Text("没有匹配的密钥。").foregroundStyle(.secondary) }
        }
        .contextMenu(forSelectionType: PGPKey.ID.self) { ids in
            let keys = manager.rows.filter { ids.contains($0.id) }
            if !manager.busy, !keys.isEmpty {
                if keys.count == 1, let key = keys.first {
                    Button("密钥详情…") { details = key }
                    CopyFingerprintButton(key: key)
                    if key.canChangeVerification {
                        Button(key.verificationAction) { verification = key }
                    }
                    Divider()
                }
                Button("导出公钥…") { export(keys) }
                Button("删除密钥…", role: .destructive) { deleting = keys }
            }
        } primaryAction: { ids in
            if !manager.busy, ids.count == 1 { details = manager.rows.first { ids.contains($0.id) } }
        }
    }

    private func export(_ keys: [PGPKey]) {
        guard let first = keys.first else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = keys.count == 1 ? first.keyID + ".asc" : "public-keys.asc"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        manager.export(keys, to: url)
    }
}

private struct KeyValidity: View {
    let key: PGPKey

    var body: some View {
        Text(key.statusKey).foregroundStyle(color)
    }

    private var color: Color {
        switch key.validity {
        case "valid": .green
        case "expired": .orange
        case "revoked", "invalid": .red
        default: .secondary
        }
    }
}

private extension PGPKey {
    var verificationAction: String { identityTrust == .verified ? "取消核实…" : "核实指纹…" }
}

private struct CopyFingerprintButton: View {
    let key: PGPKey

    var body: some View {
        Button("复制指纹") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(key.fingerprint, forType: .string)
        }
    }
}

private struct KeySheet<Content: View, Actions: View>: View {
    let title: String
    let symbol: String
    let width: CGFloat
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Label(title, systemImage: symbol)
                .font(.system(size: 17, weight: .semibold))
                .padding(.vertical, 17)
            content.labeledContentStyle(ToolFormRow())
            HStack(spacing: 11) { actions }
                .modifier(ToolGlassButton())
                .controlSize(.large)
                .font(.system(size: 14, weight: .medium))
                .padding(.vertical, 17)
        }
        .padding(.horizontal, 18)
        .frame(width: width)
    }
}

private struct KeyDetails: View {
    let key: PGPKey
    let manager: PGPKeyManager
    @State private var reviewing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if reviewing {
            KeyVerification(key: key, manager: manager, goBack: { reviewing = false })
        } else {
            details
        }
    }

    private var details: some View {
        KeySheet(title: "密钥详情", symbol: key.hasSecret ? "key.fill" : "key", width: 600) {
            ScrollView {
                VStack(spacing: 11) {
                    VStack(spacing: 11) {
                        LabeledContent("指纹") { identifier(key.fingerprint) }
                        LabeledContent("密钥 ID") { identifier(key.keyID) }
                        Divider()
                        LabeledContent("密钥类型", value: key.hasSecret ? "公钥和私钥" : "仅公钥")
                        LabeledContent("有效性") {
                            KeyValidity(key: key)
                            if key.canEncrypt { Text("可加密") }
                            if key.canSign { Text("可签名") }
                        }
                        LabeledContent("身份信任") { PGPIdentityLabel(trust: key.identityTrust) }
                        LabeledContent("创建日期", value: key.created?.formatted(date: .numeric, time: .omitted) ?? "—")
                        LabeledContent("到期日", value: key.expires?.formatted(date: .numeric, time: .omitted) ?? "永不过期")
                    }
                    .padding(.vertical, 15)
                    .modifier(ToolGlassGroup())

                    if !key.identities.isEmpty || !key.subkeyIDs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            if !key.identities.isEmpty {
                                Label("用户 ID", systemImage: "person").font(.headline)
                                ForEach(key.identities.indices, id: \.self) { index in
                                    let identity = key.identities[index]
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(identity.value).fixedSize(horizontal: false, vertical: true)
                                        if !identity.usable { Text("不可用").foregroundStyle(.secondary).fixedSize() }
                                    }
                                }
                            }
                            if !key.subkeyIDs.isEmpty {
                                if !key.identities.isEmpty { Divider() }
                                LabeledContent("子密钥 ID") { identifier(key.subkeyIDs.joined(separator: "\n")) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 15)
                        .modifier(ToolGlassGroup())
                    }
                }
                .textSelection(.enabled)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
            }
            .padding(.horizontal, -18)
            .frame(height: 380)
        } actions: {
            CopyFingerprintButton(key: key)
            if key.canChangeVerification {
                Button(key.verificationAction) { reviewing = true }
            }
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .modifier(ToolGlassButton(prominent: true))
        }
    }

    private func identifier(_ value: String) -> some View {
        Text(value).font(.callout.monospaced()).foregroundStyle(.primary)
            .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
    }
}

private struct KeyVerification: View {
    let key: PGPKey
    let manager: PGPKeyManager
    var goBack: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var comparison = ""
    @State private var confirmed = false

    private var removing: Bool { key.identityTrust == .verified }
    private var matches: Bool { key.matchesFingerprint(comparison) }
    private var canSubmit: Bool { removing || (comparison.isEmpty ? confirmed : matches) }

    var body: some View {
        KeySheet(title: removing ? "取消核实" : "核实指纹", symbol: "person.badge.shield.checkmark", width: 510) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 10) {
                    let identity = Text(key.primaryIdentity ?? key.keyID).font(.headline)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .vertical) {
                        identity
                        ScrollView { identity }
                    }.frame(maxHeight: 90)
                    Text(key.fullFingerprint)
                        .font(.system(size: 16, weight: .medium, design: .monospaced))
                        .lineSpacing(5).fixedSize()
                }
                .textSelection(.enabled)
                .padding(.vertical, 16)
                .modifier(ToolGlassGroup())
                if removing {
                    Text("将清除这条本地核实记录，身份变为「未核实」。密钥仍会保留。")
                } else {
                    Text("请与对方当面核对身份和完整指纹，或拨打你已确认过的电话号码进行核对。仅凭密钥 ID 无法确认身份。")
                    TextField("粘贴对方提供的完整指纹进行比对（可选）", text: $comparison)
                        .modifier(ToolFieldStyle(invalid: !comparison.isEmpty && !matches))
                        .onChange(of: comparison) { _ in confirmed = false }
                    if comparison.isEmpty {
                        Toggle("我已核对身份和完整指纹，确认一致", isOn: $confirmed)
                            .toggleStyle(.checkbox)
                    } else if matches {
                        Label("完整指纹一致，请确认指纹来自对方。", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                    } else {
                        ToolFieldError("指纹不一致或不完整，请重新核对。")
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } actions: {
            Spacer()
            Button("取消") {
                if let goBack { goBack() } else { dismiss() }
            }.keyboardShortcut(.cancelAction)
            Button(removing ? "确认取消核实" : "标记为已核实") {
                manager.setVerification(!removing, for: key)
                dismiss()
            }
            .disabled(!canSubmit)
            .modifier(ToolGlassButton(prominent: true))
        }
    }
}

private struct GenerateKeySheet: View {
    let home: URL
    let generated: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var email = ""
    @State private var passphrase = ""
    @State private var confirmation = ""
    @State private var expires = PGPKeyExpiration.oneYear
    @State private var busy = false
    @State private var problem: String?

    private var identity: PGPKeyIdentity { PGPKeyIdentity(name: name, email: email) }
    private var matches: Bool { passphrase.utf8.elementsEqual(confirmation.utf8) }

    var body: some View {
        KeySheet(title: "生成 OpenPGP 密钥对", symbol: "key.fill", width: 492) {
            VStack(alignment: .leading, spacing: 11) {
                VStack(spacing: 10) {
                    LabeledContent("姓名") {
                        TextField("", text: $name).accessibilityLabel("姓名").modifier(ToolFieldStyle())
                    }
                    LabeledContent("邮箱") {
                        TextField("", text: $email).accessibilityLabel("邮箱").modifier(ToolFieldStyle())
                    }
                    Divider()
                    LabeledContent("有效期") {
                        Picker("有效期", selection: $expires) {
                            ForEach(PGPKeyExpiration.allCases, id: \.self) { Text($0.titleKey) }
                        }.labelsHidden().fixedSize()
                    }
                }
                .padding(.vertical, 14)
                .modifier(ToolGlassGroup())

                VStack(spacing: 10) {
                    LabeledContent("私钥口令") {
                        SecureField("", text: $passphrase).accessibilityLabel("私钥口令").modifier(ToolFieldStyle())
                    }
                    LabeledContent("确认口令") {
                        SecureField("", text: $confirmation).accessibilityLabel("确认口令").modifier(ToolFieldStyle())
                    }
                }
                .padding(.vertical, 14)
                .modifier(ToolGlassGroup())

                guidance
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .labeledContentStyle(ToolFormRow(labelWidth: 60))
            .disabled(busy)
        } actions: {
            Spacer()
            if busy { ProgressView().controlSize(.small).accessibilityLabel("正在生成密钥对") }
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            Button("生成") {
                let identity = self.identity
                let password = passphrase
                let expiration = expires
                passphrase = ""
                confirmation = ""
                problem = nil
                busy = true
                FileToolTasks.shared.start {
                    defer { busy = false }
                    do {
                        let fingerprint = try await PGPService.generateKey(
                            identity: identity, passphrase: password, expires: expiration, home: home)
                        generated(fingerprint)
                        dismiss()
                    } catch { problem = error.localizedDescription }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(busy || identity.userID == nil || !PGPKeyIdentity.supportsPassphrase(passphrase) || !matches)
            .modifier(ToolGlassButton(prominent: true))
        }
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private var guidance: some View {
        if !confirmation.isEmpty && !matches {
            Text("两次输入的口令不一致。").foregroundStyle(.red)
        } else if let problem {
            Text(problem).foregroundStyle(.red).textSelection(.enabled)
        } else if !passphrase.isEmpty && !PGPKeyIdentity.supportsPassphrase(passphrase) {
            Text("请输入非空的单行口令，UTF-8 编码最多 511 字节。").foregroundStyle(.red)
        } else if !name.isEmpty && !email.isEmpty && identity.userID == nil {
            Text("请检查姓名和邮箱格式。").foregroundStyle(.red)
        } else {
            Label("口令用于保护新私钥，忘记后无法找回。", systemImage: "info.circle")
                .foregroundStyle(.secondary)
        }
    }
}
