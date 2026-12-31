import SwiftUI

struct ArchiveSettings: View {
    @AppStorage("archiveCompressionFormat") private var format = ArchiveCompressionFormat.zip
    @AppStorage("archiveCompressionLevel") private var level = ArchiveCompressionLevel.normal
    @AppStorage("archiveCompressionThreads") private var threads = 0
    @AppStorage("archiveExcludeFiles") private var exclude = false
    @AppStorage("archiveExclusionList") private var patterns = ArchiveCompressionSettings.defaultExclusionList

    var body: some View {
        Section {
            HStack {
                Button("压缩文件或文件夹…") {
                    FileTools.choose("选择要压缩的项目", folders: true) { FileTools.archive(.compress, urls: $0) }
                }
                Button("自动解压…") {
                    FileTools.choose("选择压缩包") { FileTools.archive(.autoExtract, urls: $0) }
                }
                Button("解压到同名文件夹…") {
                    FileTools.choose("选择压缩包") { FileTools.archive(.extract, urls: $0) }
                }
            }
        } footer: {
            Text("结果保存在原目录，重名时自动编号。自动解压会将单个文件或文件夹直接放在原目录，多个项目则放入同名文件夹。")
        }
        Section("压缩默认值") {
            Picker("自定义压缩格式", selection: $format) {
                ForEach(ArchiveCompressionFormat.allCases, id: \.self) { Text($0.rawValue) }
            }
            Picker("压缩级别", selection: $level) {
                ForEach(ArchiveCompressionLevel.defaultCases, id: \.self) { Text($0.title) }
            }
            Picker("压缩线程", selection: $threads) {
                Text("自动").tag(0)
                ForEach(1...ArchiveCompressionSettings.maximumThreadCount, id: \.self) { Text(String($0)) }
            }
        }
        Section {
            Toggle("压缩时排除指定文件", isOn: $exclude)
            if exclude {
                TextEditor(text: $patterns).font(.body.monospaced()).frame(height: 90)
                Text("每行一个名称或通配符，例如 *.log。").foregroundStyle(.secondary)
            }
        }
    }
}

struct ArchiveView: View {
    @ObservedObject var model: ArchiveViewModel
    let close: () -> Void
    @State private var form = ArchiveFormState()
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
                            SecureField("密码", text: $form.password)
                            if row.request.operation.isEncryptedCompression {
                                SecureField("确认密码", text: $form.confirmation)
                                if let error = form.passwordError { Text(error).foregroundStyle(.red) }
                            }
                        }
                    }
                }.formStyle(.grouped)
            } else {
                List(model.rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        summary(row.request)
                        if let error = row.error {
                            Text(error).foregroundStyle(.red).textSelection(.enabled)
                        } else if let output = row.output {
                            Label(output.path, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(output.path)
                        } else {
                            Text(row.isRunning ? "正在处理…" : "等待中").foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                }
            }
            Divider()
            HStack {
                if model.isRunning { ArchiveActivity(activity: model.activity) }
                else if !outputs.isEmpty { ShowInFinderButton(urls: outputs) }
                Spacer()
                Button(model.isRunning || model.pendingRow != nil ? "取消" : "关闭", action: close)
                    .keyboardShortcut(.cancelAction)
                if !model.isRunning, let row = model.pendingRow {
                    Button(row.request.operation.isExtraction ? "解压" : "压缩") { submit(row) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(row.needsConfiguration ? !form.canCompress : !form.canSubmitPassword(for: row.request.operation))
                }
            }.padding(16)
        }
        .onAppear {
            if let operation = model.pendingRow?.request.operation, operation.isEncryptedCompression {
                form.format = operation == .encryptedZip ? .zip : .sevenZip
            }
            model.start()
        }
        .onDisappear { model.cancel() }
        .onChange(of: model.shouldCloseAutomatically) { done in if done { close() } }
    }

    private func summary(_ request: ArchiveRequest) -> some View {
        Label(request.urls.count == 1 ? request.urls[0].lastPathComponent : "\(request.urls.count) 个项目",
              systemImage: request.operation.isExtraction ? "arrow.up.bin" : "archivebox")
            .font(.headline).lineLimit(1).truncationMode(.middle)
            .help(request.urls.map(\.path).joined(separator: "\n"))
    }

    @ViewBuilder private func options(_ request: ArchiveRequest) -> some View {
        Section {
            Picker("格式", selection: $form.format) {
                ForEach(ArchiveCompressionFormat.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .onChange(of: form.format) { format in
                if format != .sevenZip { form.windowsSelfExtracting = false }
            }
            if form.format == .dmg {
                TextField("卷名", text: $form.volumeName, prompt: Text("使用默认名称"))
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
                TextField("分卷大小", text: $form.volumeSizeText, prompt: Text("例如 100 MB，留空不分卷"))
                if let error = form.volumeSizeError { Text(error).foregroundStyle(.red) }
            }
            if form.format == .sevenZip {
                Toggle("固实压缩", isOn: $form.solid)
                Toggle("创建 Windows 自解压文件", isOn: $form.windowsSelfExtracting)
            }
            if request.urls.count > 1 { Toggle("分别压缩每个项目", isOn: $form.separately) }
            if form.format != .dmg { Toggle("排除 Mac 资源文件", isOn: $form.excludeMacResourceFiles) }
            Toggle("压缩后校验", isOn: $form.verifyAfterCompression)
        }
        if form.format.supportsPassword || form.encrypted {
            Section("密码保护") {
                SecureField("密码", text: $form.password, prompt: Text("留空不加密"))
                SecureField("确认密码", text: $form.confirmation)
                if !form.format.supportsPassword {
                    Text("TAR.GZ 不支持加密，请清空密码或切换格式。").foregroundStyle(.red)
                } else if let error = form.passwordError { Text(error).foregroundStyle(.red) }
                if form.format == .sevenZip && form.encrypted { Toggle("加密文件名", isOn: $form.encryptFileNames) }
            }
        }
    }

    private func submit(_ row: ArchiveViewModel.Row) {
        if row.needsConfiguration {
            model.submitCompression(for: row.id, format: form.format, level: form.level,
                                    password: form.encrypted ? form.password : nil, volumeSize: form.volumeSize,
                                    solid: form.format == .sevenZip ? form.solid : nil,
                                    verifyAfterCompression: form.verifyAfterCompression,
                                    excludeMacResourceFiles: form.excludeMacResourceFiles,
                                    separately: form.separately, encryptFileNames: form.encryptFileNames,
                                    windowsSelfExtracting: form.windowsSelfExtracting,
                                    diskImageFormat: form.diskImageFormat, volumeName: form.volumeName)
        } else {
            model.submitPassword(for: row.id, password: form.password)
        }
        form.clearPassword()
    }
}

private struct ArchiveActivity: View {
    @ObservedObject var activity: ArchiveViewModel.Activity
    var body: some View {
        Text(activity.isVerifying ? "正在校验…" : "正在处理…")
        ProgressView(value: activity.state.overallFraction).progressViewStyle(.linear)
    }
}
