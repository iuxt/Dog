import SwiftUI

struct ArchiveView: View {
    @ObservedObject var model: ArchiveViewModel
    let close: () -> Void
    @State private var form = ArchiveFormState()
    @State private var preparation: Task<Void, Never>?
    private var outputs: [URL] { model.rows.compactMap(\.output) }

    var body: some View {
        VStack(spacing: 0) {
            if !model.isRunning, let row = model.pendingRow, row.needsConfiguration {
                ArchiveCompressionView(form: $form, urls: row.request.urls, error: row.error,
                                       preparingDeletion: model.preparingDeletion, cancel: close) {
                    submit(row)
                }
            } else {
                activityView
            }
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

    private var activityView: some View {
        let pending = model.isRunning ? nil : model.pendingRow
        let rows = pending.map { prompt in model.rows.filter { $0.id != prompt.id } } ?? model.rows
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if let pending {
                        ToolSourceSummary(files: pending.request.urls)
                        passwordPrompt(pending)
                        if !rows.isEmpty { Text("其他项目").font(.headline) }
                    }
                    if !rows.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 11) {
                            ForEach(rows, content: result)
                        }
                    }
                }
                .padding(.horizontal, 17)
                .padding(.vertical, 8)
                .background(heightReader)
            }
            // Return to the password field when a batch pauses for another archive.
            .id(pending?.id)
            footer(pending: pending)
                .padding([.horizontal, .bottom], 18)
                .padding(.top, 12)
                .background(heightReader)
        }
    }

    // Keep the window still while individual jobs finish. Fit only prompts and persistent results.
    @ViewBuilder private var heightReader: some View {
        if !model.isRunning && !model.shouldCloseAutomatically { ToolFormHeightReader() }
    }

    private func passwordPrompt(_ row: ArchiveViewModel.Row) -> some View {
        let request = row.request
        return VStack(alignment: .leading, spacing: 7) {
            if let error = row.error {
                Label(error, systemImage: "lock").textSelection(.enabled)
                    .foregroundStyle(error == ArchiveError.passwordRequired.localizedDescription ? Color.secondary : .red)
            }
            ArchivePasswordFields(form: $form, confirm: request.operation.isEncryptedCompression)
                .font(.system(size: 14))
            if request.operation.isEncryptedCompression {
                if let error = form.passwordError { Text(error).foregroundStyle(.red) }
                if request.operation == .encryptedZip && !request.zipUsesAES256 {
                    Text("将使用兼容旧软件的 ZipCrypto，安全性较低。").foregroundStyle(.orange)
                } else {
                    let filenamesVisible = request.operation == .encryptedZip ||
                        (request.operation == .encryptedSevenZip && !request.encryptFileNames)
                    Text(filenamesVisible ? "AES-256 保护文件内容，文件名仍可见。" : "AES-256 保护文件内容和文件名。")
                        .foregroundStyle(.secondary)
                }
            } else if !form.password.isEmpty && !ArchiveService.isValidPassword(form.password) {
                Text(ArchiveError.invalidPassword.localizedDescription).foregroundStyle(.red)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 12)
        .modifier(ToolGlassGroup())
    }

    private func result(_ row: ArchiveViewModel.Row) -> some View {
        let urls = row.request.urls
        return HStack(alignment: .top, spacing: 10) {
            Group {
                if row.error != nil {
                    Image(systemName: row.needsPassword ? "lock" : "exclamationmark.circle")
                        .foregroundStyle(row.needsPassword ? Color.secondary : .red)
                } else if row.output != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Image(systemName: row.request.operation.isExtraction ? "arrow.up.bin" : "archivebox")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 18)).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) 个项目")
                    .font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .help(urls.map(\.path).joined(separator: "\n"))
                if let error = row.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let output = row.output {
                    if row.request.requiresVerification {
                        Label("压缩包校验通过", systemImage: "checkmark.shield").foregroundStyle(.secondary)
                    }
                    Text(output.path).foregroundStyle(.secondary).textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle).help(output.path)
                } else if row.error == nil {
                    Text(row.isRunning ? "正在处理…" : "等待中").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let output = row.output {
                ShowInFinderButton(urls: [output]).modifier(ToolGlassButton()).fixedSize()
            }
        }
        .padding(.vertical, 13)
        .modifier(ToolGlassGroup())
    }

    private func footer(pending: ArchiveViewModel.Row?) -> some View {
        HStack(spacing: 11) {
            if model.isRunning {
                ArchiveActivity(activity: model.activity)
            } else if outputs.count > 1 {
                ShowInFinderButton(urls: outputs)
            }
            Spacer(minLength: 4)
            Button(action: close) {
                Text(model.isRunning || pending != nil ? "取消" : "关闭").frame(minWidth: 60, minHeight: 24)
            }
            .keyboardShortcut(.cancelAction)
            if let pending {
                Button { submit(pending) } label: {
                    Text(pending.request.operation.isExtraction ? "解压" : "压缩").frame(minWidth: 60, minHeight: 24)
                }
                .keyboardShortcut(.defaultAction)
                .modifier(ToolGlassButton(prominent: true))
                .disabled(!form.canSubmitPassword(for: pending.request.operation))
            }
        }
        .modifier(ToolGlassButton())
        .controlSize(.large)
        .font(.system(size: 14, weight: .medium))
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
                                    password: form.passwordProtection ? form.password : nil, volumeSize: form.volumeSize,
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
        form.clearPassword()
    }
}

private struct ArchiveActivity: View {
    @ObservedObject var activity: ArchiveViewModel.Activity
    var body: some View {
        Text(activity.isVerifying ? "正在校验…" : "正在处理…")
        ProgressView(value: activity.state.overallFraction).progressViewStyle(.linear).controlSize(.regular)
        Text(activity.state.overallFraction?.formatted(.percent.precision(.fractionLength(0))) ?? "")
            .monospacedDigit().frame(width: 48, alignment: .trailing)
    }
}
