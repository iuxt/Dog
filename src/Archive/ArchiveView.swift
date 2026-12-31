import SwiftUI

struct ArchiveView: View {
    @ObservedObject var model: ArchiveViewModel
    let close: () -> Void
    @State private var form = ArchiveFormState()
    @State private var showsPassword = false
    @State private var preparation: Task<Void, Never>?
    private var outputs: [URL] { model.rows.compactMap(\.output) }

    var body: some View {
        VStack(spacing: 0) {
            if !model.isRunning, let row = model.pendingRow {
                Form {
                    Section {
                        summary(row.request)
                        if let error = row.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    }
                    if row.needsConfiguration { options(row.request) }
                    else {
                        Section {
                            passwordFields(confirm: row.request.operation.isEncryptedCompression, optional: false)
                            if row.request.operation.isEncryptedCompression {
                                if let error = form.passwordError { Text(error).foregroundStyle(.red) }
                                Text(row.request.operation == .encryptedZip
                                     ? "AES-256 保护文件内容，文件名仍可见。"
                                     : "AES-256 保护文件内容和文件名。").foregroundStyle(.secondary)
                            } else if !form.password.isEmpty && !ArchiveService.isValidPassword(form.password) {
                                Text(ArchiveError.invalidPassword.localizedDescription).foregroundStyle(.red)
                            }
                        }
                        if model.rows.count > 1 {
                            Section("其他项目") {
                                ForEach(model.rows) { other in
                                    if other.id != row.id { result(other) }
                                }
                            }
                        }
                    }
                }.formStyle(.grouped).disabled(model.preparingDeletion)
            } else {
                List(model.rows) { row in result(row) }
            }
            Divider()
            HStack {
                if model.isRunning {
                    ArchiveActivity(activity: model.activity)
                } else if model.preparingDeletion {
                    ProgressView().controlSize(.small)
                    Text("正在核对源文件…")
                } else if outputs.count > 1 {
                    ShowInFinderButton(urls: outputs)
                }
                Spacer()
                Button(model.isRunning || model.pendingRow != nil ? "取消" : "关闭", action: close)
                    .keyboardShortcut(.cancelAction)
                if !model.isRunning, let row = model.pendingRow {
                    Button(row.request.operation.isExtraction ? "解压" : "压缩") { submit(row) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.preparingDeletion || (row.needsConfiguration
                            ? !form.canCompress : !form.canSubmitPassword(for: row.request.operation)))
                }
            }.padding(16)
        }
        .onAppear {
            if let operation = model.pendingRow?.request.operation, operation.isEncryptedCompression {
                form.format = operation == .encryptedZip ? .zip : .sevenZip
            }
            model.start()
        }
        .onDisappear {
            preparation?.cancel()
            model.cancel()
            form.clearPassword()
        }
        .onChange(of: model.shouldCloseAutomatically) { done in if done { close() } }
    }

    private func summary(_ request: ArchiveRequest) -> some View {
        Label(request.urls.count == 1 ? request.urls[0].lastPathComponent : "\(request.urls.count) 个项目",
              systemImage: request.operation.isExtraction ? "arrow.up.bin" : "archivebox")
            .font(.headline).lineLimit(1).truncationMode(.middle)
            .help(request.urls.map(\.path).joined(separator: "\n"))
    }

    private func result(_ row: ArchiveViewModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                summary(row.request)
                Spacer()
                if let output = row.output { ShowInFinderButton(urls: [output]) }
            }
            if let error = row.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let output = row.output {
                if row.request.requiresVerification {
                    Label("压缩包校验通过", systemImage: "checkmark.shield").foregroundStyle(.secondary)
                }
                Text(output.path).foregroundStyle(.secondary).textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle).help(output.path)
            } else if row.error == nil {
                Text(row.isRunning ? "正在处理…" : "等待中").foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }

    @ViewBuilder private func options(_ request: ArchiveRequest) -> some View {
        Section {
            Picker("格式", selection: $form.format) {
                ForEach(ArchiveCompressionFormat.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .onChange(of: form.format) { format in
                if format != .sevenZip { form.windowsSelfExtracting = false }
                if format != .zip { form.zipUsesAES256 = true }
            }
            if form.format == .dmg {
                TextField("卷名", text: $form.volumeName, prompt: Text("使用默认名称"))
                if !ArchiveService.isValidVolumeName(form.volumeName) {
                    Text("卷名不能包含斜杠、冒号或换行，且不能超过 255 个 UTF-8 字节。").foregroundStyle(.red)
                }
                Picker("映像格式", selection: $form.diskImageFormat) {
                    ForEach(ArchiveDiskImageFormat.allCases, id: \.self) { Text($0.title) }
                }
            }
            if form.format != .dmg || form.diskImageFormat == .zlib {
                Picker("压缩级别", selection: $form.level) {
                    ForEach(form.format == .dmg ? ArchiveCompressionLevel.defaultCases : ArchiveCompressionLevel.allCases,
                            id: \.self) { Text($0.title) }
                }
            }
            if form.format.supportsVolumes && !form.windowsSelfExtracting {
                HStack {
                    TextField("分卷大小", text: $form.volumeSizeText, prompt: Text("例如 100 MB，留空不分卷"))
                    Menu("预设") {
                        Button("不分卷") { form.volumeSizeText = "" }
                        ForEach(ArchiveFormState.volumeSizePresets, id: \.self) { size in
                            Button(size) { form.volumeSizeText = size }
                        }
                    }.fixedSize()
                }
                if let error = form.volumeSizeError { Text(error).foregroundStyle(.red) }
            }
            if form.format == .sevenZip {
                Toggle("固实压缩", isOn: $form.solid)
                Toggle("创建 Windows 自解压文件", isOn: $form.windowsSelfExtracting)
            }
            if request.urls.count > 1 { Toggle("分别压缩每个项目", isOn: $form.separately) }
            if form.format != .dmg {
                Toggle("排除 Mac 资源文件", isOn: $form.excludeMacResourceFiles)
                    .help("排除 .DS_Store、__MACOSX 和 ._* 文件。TAR.GZ 还会省略资源分支和扩展属性。")
            }
            Toggle("压缩后校验", isOn: form.deletesSourcesAfterSuccess ? .constant(true) : $form.verifyAfterCompression)
                .disabled(form.deletesSourcesAfterSuccess)
        }
        if form.format.supportsPassword || form.encrypted {
            Section("密码保护") {
                passwordFields(confirm: true, optional: true)
                if !form.format.supportsPassword {
                    Text("TAR.GZ 不支持加密，请清空密码或切换格式。").foregroundStyle(.red)
                } else if let error = form.passwordError { Text(error).foregroundStyle(.red) }
                if form.format == .zip && form.encrypted {
                    Toggle("使用 AES-256 加密", isOn: $form.zipUsesAES256)
                    if !form.zipUsesAES256 {
                        Text("将使用兼容旧软件的 ZipCrypto，安全性较低。").foregroundStyle(.orange)
                    }
                }
                if form.format == .sevenZip && form.encrypted { Toggle("加密文件名", isOn: $form.encryptFileNames) }
            }
        }
        Section {
            Toggle("压缩并校验成功后删除源文件", isOn: $form.deletesSourcesAfterSuccess)
            if form.deletesSourcesAfterSuccess {
                Label("删除将跳过废纸篓，无法撤销。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private func passwordFields(confirm: Bool, optional: Bool) -> some View {
        HStack {
            let prompt = optional ? Text("留空不加密") : nil
            if showsPassword { TextField("密码", text: $form.password, prompt: prompt) }
            else { SecureField("密码", text: $form.password, prompt: prompt) }
            Button { showsPassword.toggle() } label: {
                Image(systemName: showsPassword ? "eye.slash" : "eye")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
        }
        if confirm {
            if showsPassword { TextField("确认密码", text: $form.confirmation) }
            else { SecureField("确认密码", text: $form.confirmation) }
        }
    }

    private func submit(_ row: ArchiveViewModel.Row) {
        guard !model.preparingDeletion else { return }
        if row.needsConfiguration && form.deletesSourcesAfterSuccess {
            preparation = FileToolTasks.shared.start {
                guard await model.prepareDeletion(for: row.id, separately: form.separately),
                      FileTools.confirmArchiveDeletion(urls: row.request.urls, extracting: false),
                      !Task.isCancelled else { return }
                commit(row)
            }
        } else {
            commit(row)
        }
    }

    private func commit(_ row: ArchiveViewModel.Row) {
        if row.needsConfiguration {
            model.submitCompression(for: row.id, format: form.format, level: form.level,
                                    password: form.encrypted ? form.password : nil, volumeSize: form.volumeSize,
                                    solid: form.format == .sevenZip ? form.solid : nil,
                                    verifyAfterCompression: form.verifyAfterCompression,
                                    excludeMacResourceFiles: form.excludeMacResourceFiles,
                                    deletesSourcesAfterSuccess: form.deletesSourcesAfterSuccess,
                                    separately: form.separately, zipUsesAES256: form.zipUsesAES256,
                                    encryptFileNames: form.encryptFileNames,
                                    windowsSelfExtracting: form.windowsSelfExtracting,
                                    diskImageFormat: form.diskImageFormat, volumeName: form.volumeName)
        } else {
            model.submitPassword(for: row.id, password: form.password)
        }
        showsPassword = false
        form.clearPassword()
    }
}

private struct ArchiveActivity: View {
    @ObservedObject var activity: ArchiveViewModel.Activity
    var body: some View {
        Text(activity.isVerifying ? "正在校验…" : "正在处理…")
        ProgressView(value: activity.state.overallFraction).progressViewStyle(.linear)
        if let fraction = activity.state.overallFraction {
            Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
        }
    }
}
