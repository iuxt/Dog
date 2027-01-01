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
            if let error = manager.loadError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
        } header: {
            Text("密钥环")
        } footer: {
            Text("请单独备份私钥和口令，导出公钥无法恢复私钥。使用收件人公钥前请核对指纹。")
        }
        .onAppear { manager.refreshOnAppear() }
        .sheet(isPresented: $generating) {
            GenerateKeySheet(home: manager.home) { manager.refresh(selecting: $0) }
        }
        .sheet(item: $details) { KeyDetails(key: $0) }
        .alert("删除所选密钥？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { keys in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { manager.delete(keys) }
        } message: { keys in
            let secretCount = keys.filter(\.hasSecret).count
            let target = keys.count == 1 ? "「\(keys[0].name)」（\(keys[0].keyID)）" : "\(keys.count) 把密钥"
            Text("将从 Dog 密钥环中移除\(target)。" + (secretCount > 0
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
            TableColumn("状态") { key in
                Text(key.statusKey).font(.callout)
                    .foregroundStyle(key.validity == "valid" ? Color.secondary : .red)
            }.width(64)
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

private struct CopyFingerprintButton: View {
    let key: PGPKey

    var body: some View {
        Button("复制指纹") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(key.fingerprint, forType: .string)
        }
    }
}

private struct KeyDetails: View {
    let key: PGPKey
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("密钥详情").font(.title2.bold())
            Form {
                Section {
                    LabeledContent("指纹") { Text(key.fingerprint).font(.callout.monospaced()) }
                    LabeledContent("密钥 ID") { Text(key.keyID).font(.callout.monospaced()) }
                    LabeledContent("密钥类型", value: key.hasSecret ? "公钥和私钥" : "仅公钥")
                    LabeledContent("状态") {
                        Text(key.statusKey)
                        if key.canEncrypt { Text("可加密") }
                        if key.canSign { Text("可签名") }
                    }
                    LabeledContent("创建日期", value: key.created?.formatted(date: .numeric, time: .omitted) ?? "—")
                    LabeledContent("到期日", value: key.expires?.formatted(date: .numeric, time: .omitted) ?? "永不过期")
                }
                if !key.identities.isEmpty {
                    Section("用户 ID") {
                        ForEach(key.identities.indices, id: \.self) { index in
                            let identity = key.identities[index]
                            HStack {
                                Text(identity.value)
                                if !identity.usable { Text("不可用").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                if !key.subkeyIDs.isEmpty {
                    LabeledContent("子密钥 ID") {
                        Text(key.subkeyIDs.joined(separator: "\n")).font(.callout.monospaced())
                    }
                }
            }.formStyle(.grouped).textSelection(.enabled)
            HStack {
                CopyFingerprintButton(key: key)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 600, height: 450)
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
        VStack(alignment: .leading, spacing: 16) {
            Text("生成 OpenPGP 密钥对").font(.title2.bold())
            Form {
                TextField("姓名", text: $name)
                TextField("邮箱", text: $email)
                Picker("有效期", selection: $expires) {
                    ForEach(PGPKeyExpiration.allCases, id: \.self) { Text($0.titleKey) }
                }
                SecureField("私钥口令", text: $passphrase)
                SecureField("确认口令", text: $confirmation)
            }.disabled(busy)
            if !confirmation.isEmpty && !matches {
                Text("两次输入的口令不一致。").foregroundStyle(.red)
            } else if let problem { Text(problem).foregroundStyle(.red) }
            else { Text("口令用于保护新私钥，忘记后无法找回。").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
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
            }
        }.padding(22).frame(width: 430).interactiveDismissDisabled(busy)
    }
}
