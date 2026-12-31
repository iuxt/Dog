import SwiftUI

struct PGPSettings: View {
    let home: URL
    @AppStorage(PGPOutputFormat.preferenceKey) private var format = PGPOutputFormat.defaultFormat
    @AppStorage(PGPOutputFormat.separateFilesKey) private var separately = PGPOutputFormat.defaultSeparately
    @State private var keys: [PGPKey] = []
    @State private var selected = Set<String>()
    @State private var generating = false
    @State private var deleting = false
    @State private var busy = false
    @State private var problem: String?

    private var selection: [PGPKey] { keys.filter { selected.contains($0.id) } }

    var body: some View {
        Section("文件操作") {
            HStack {
                ForEach(PGPAction.allCases, id: \.self) { action in
                    Button(action.title) {
                        FileTools.choose(action.title, multiple: action != .verify) { FileTools.pgp(action, urls: $0) }
                    }
                }
            }
            Picker("输出格式", selection: $format) {
                ForEach(PGPOutputFormat.allCases, id: \.self) { Text($0.titleKey) }
            }
            Toggle("默认单独加密每个文件", isOn: $separately)
        }
        Section {
            HStack {
                Button("生成密钥对…") { generating = true }
                Button("导入…") {
                    FileTools.choose("导入公钥或私钥") { urls in
                        update {
                            for url in urls { try await PGPService.importKeys(from: url, home: home) }
                        }
                    }
                }
                Button("导出公钥…", action: export).disabled(selected.isEmpty)
                Button(role: .destructive) { deleting = true } label: { Image(systemName: "trash") }
                    .disabled(selected.isEmpty).help("删除所选密钥")
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button { update() } label: { Image(systemName: "arrow.clockwise") }.help("刷新密钥")
            }
            if let problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
            if keys.isEmpty && !busy {
                Text("尚无密钥。可以直接使用密码加密文件。").foregroundStyle(.secondary)
            }
            ForEach(keys) { key in
                HStack {
                    Toggle("选择", isOn: Binding(
                        get: { selected.contains(key.id) },
                        set: { if $0 { selected.insert(key.id) } else { selected.remove(key.id) } }
                    )).labelsHidden().toggleStyle(.checkbox)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(key.primaryIdentity ?? key.keyID).fontWeight(.medium)
                        Text(key.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                        HStack {
                            Text(key.hasSecret ? "含私钥" : "仅公钥")
                            if key.canEncrypt { Text("可加密") }
                            if key.canSign { Text("可签名") }
                            if let expires = key.expires { Text("到期于 \(expires.formatted(date: .numeric, time: .omitted))") }
                            if ["expired", "invalid", "revoked"].contains(key.validity) { Text(key.statusKey).foregroundStyle(.red) }
                        }.font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("密钥管理")
        } footer: {
            Text("密钥仅保存在 Dog 的 OpenPGP 目录。请单独备份私钥和口令，导出公钥无法恢复私钥。使用收件人公钥前请核对指纹。")
        }
        .disabled(busy)
        .onAppear { update() }
        .sheet(isPresented: $generating) { GenerateKeySheet(home: home) { update() } }
        .alert("删除所选的 \(selected.count) 把密钥？", isPresented: $deleting) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                let ids = Array(selected)
                update { try await PGPService.deleteKeys(ids, home: home) }
            }
        } message: {
            Text(selection.contains(where: \.hasSecret)
                 ? "包含私钥。若没有备份，删除后可能无法再解密已有文件。此操作无法撤销。"
                 : "将从 Dog 密钥环中移除所选公钥。")
        }
    }

    private func export() {
        let ids = selection.map(\.id)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ids.count == 1 ? selection[0].keyID + ".asc" : "public-keys.asc"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        update { try await PGPService.exportPublicKeys(ids, to: url, home: home) }
    }

    private func update(_ operation: @escaping () async throws -> Void = {}) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do { try await operation() } catch { problem = error.localizedDescription }
            do {
                keys = try await PGPService.keys(home: home)
                selected.formIntersection(keys.map(\.id))
            } catch { problem = error.localizedDescription }
        }
    }
}

private struct GenerateKeySheet: View {
    let home: URL
    let generated: () -> Void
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
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            _ = try await PGPService.generateKey(identity: identity, passphrase: passphrase,
                                                                 expires: expires, home: home)
                            generated()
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
