import SwiftUI

struct ArchiveCompressionView: View {
    @Binding var form: ArchiveFormState
    let urls: [URL]
    let error: String?
    let preparingDeletion: Bool
    let cancel: () -> Void
    let submit: () -> Void

    @State private var customVolume = false
    @FocusState private var editingVolume: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        source
                        if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                        options
                        protection
                    }
                    .labeledContentStyle(ToolFormRow())
                    .font(.system(size: 14))
                    .padding(.horizontal, 17)
                    .padding(.vertical, 8)
                    .id("form")
                    .background(ToolFormHeightReader())
                }
                .disabled(preparingDeletion)
                .onChange(of: form.passwordProtection) { enabled in
                    if enabled { reveal(.bottom, using: scroll) }
                }
                .onChange(of: form.deletesSourcesAfterSuccess) { enabled in
                    if enabled { reveal(.bottom, using: scroll) }
                }
                .onChange(of: error) { message in
                    if message != nil { reveal(.top, using: scroll) }
                }
            }
            HStack(spacing: 12) {
                if preparingDeletion {
                    ProgressView().controlSize(.small)
                    Text("正在核对源文件…")
                }
                Spacer()
                Button(action: cancel) { Text("取消").frame(minWidth: 60, minHeight: 24) }
                    .keyboardShortcut(.cancelAction)
                    .modifier(ToolGlassButton())
                Button(action: submit) { Text("压缩").frame(minWidth: 60, minHeight: 24) }
                    .keyboardShortcut(.defaultAction)
                    .modifier(ToolGlassButton(prominent: true))
                    .disabled(preparingDeletion || !form.canCompress)
            }
            .controlSize(.large)
            .font(.system(size: 14, weight: .medium))
            .padding([.horizontal, .bottom], 18)
            .padding(.top, 12)
            .background(ToolFormHeightReader())
        }
    }

    private func reveal(_ edge: UnitPoint, using scroll: ScrollViewProxy) {
        // After resizing, scroll to the padded form edge only if it still overflows.
        DispatchQueue.main.async { scroll.scrollTo("form", anchor: edge) }
    }

    private var source: some View {
        HStack(spacing: 12) {
            ToolSourceSummary(files: urls)
            Menu {
                choices(ArchiveCompressionFormat.allCases, selected: $form.format, title: \.rawValue)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "archivebox")
                    Text(form.format.rawValue)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                }
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 14)
                .frame(minHeight: 38)
                .contentShape(Capsule())
                .accessibilityElement(children: .combine)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .modifier(ToolGlassCapsule())
            .fixedSize()
            .accessibilityLabel("压缩格式")
            .accessibilityValue(form.format.rawValue)
            .help("选择压缩格式")
        }
        .padding(.trailing, 5)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 0) {
            if form.format == .dmg {
                LabeledContent("卷名") {
                    TextField("卷名", text: $form.volumeName, prompt: Text("使用默认名称"))
                        .labelsHidden().frame(maxWidth: 260)
                }.frame(minHeight: 44)
                if !ArchiveService.isValidVolumeName(form.volumeName) {
                    message("卷名不能包含斜杠、冒号或换行，且不能超过 255 个 UTF-8 字节。")
                }
                Divider()
                selection("映像格式", value: $form.diskImageFormat, choices: ArchiveDiskImageFormat.allCases, title: \.title)
                Divider()
            }
            if form.format != .dmg || form.diskImageFormat == .zlib {
                selection("压缩级别", value: $form.level,
                          choices: form.format == .dmg ? ArchiveCompressionLevel.defaultCases : ArchiveCompressionLevel.allCases,
                          title: \.title)
                Divider()
            }
            if form.format.supportsVolumes && !form.windowsSelfExtracting {
                volumes
                Divider()
            }
            if form.format == .sevenZip {
                option("固实压缩", isOn: $form.solid)
                Divider()
                option("创建 Windows 自解压文件", isOn: $form.windowsSelfExtracting)
                Divider()
            }
            if urls.count > 1 {
                option("分别压缩每个项目", isOn: $form.separately)
                Divider()
            }
            if form.format != .dmg {
                option("排除 Mac 资源文件", isOn: $form.excludeMacResourceFiles)
                    .help("排除 .DS_Store、__MACOSX 和 ._* 文件。TAR.GZ 还会省略资源分支和扩展属性。")
                Divider()
            }
            option("压缩后校验", isOn: form.deletesSourcesAfterSuccess ? .constant(true) : $form.verifyAfterCompression)
                .disabled(form.deletesSourcesAfterSuccess)
        }
        .modifier(ToolGlassGroup())
    }

    @ViewBuilder private var volumes: some View {
        LabeledContent("分卷大小") {
            if customVolume {
                TextField("自定义分卷大小", text: $form.volumeSizeText, prompt: Text("例如 1.5 GiB，留空不分卷"))
                    .labelsHidden().frame(maxWidth: 210)
                    .focused($editingVolume)
                    .onAppear { editingVolume = true }
            }
            Menu(customVolume ? "自定义" : (form.volumeSizeText.isEmpty ? "不分卷" : form.volumeSizeText)) {
                Button("不分卷") { setVolumeSize("") }
                ForEach(ArchiveFormState.volumeSizePresets, id: \.self) { size in
                    Button(size) { setVolumeSize(size) }
                }
                Divider()
                Button("自定义…") { customVolume = true }
            }.menuStyle(.borderlessButton).fixedSize()
        }.frame(minHeight: 44)
        if let error = form.volumeSizeError { message(error) }
    }

    private func setVolumeSize(_ size: String) {
        form.volumeSizeText = size
        customVolume = false
    }

    private var protection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if form.format.supportsPassword || form.passwordProtection {
                HStack {
                    Image(systemName: "lock").font(.title3).accessibilityHidden(true)
                    option("密码保护", isOn: $form.passwordProtection)
                }
                if form.passwordProtection {
                    if !form.format.supportsPassword {
                        message("TAR.GZ 不支持加密，请关闭密码保护或切换格式。")
                    } else {
                        ArchivePasswordFields(form: $form, confirm: true)
                            .padding(.bottom, 10)
                        if form.format == .zip {
                            option("使用 AES-256 加密", isOn: $form.zipUsesAES256)
                            if !form.zipUsesAES256 {
                                message("将使用兼容旧软件的 ZipCrypto，安全性较低。", color: .orange)
                            }
                        } else if form.format == .sevenZip {
                            option("加密文件名", isOn: $form.encryptFileNames)
                        }
                    }
                }
                Divider()
            }
            option("压缩并校验成功后删除源文件", isOn: $form.deletesSourcesAfterSuccess)
            if form.deletesSourcesAfterSuccess {
                Label("删除将跳过废纸篓，无法撤销。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).padding(.bottom, 12)
            }
        }
        .modifier(ToolGlassGroup())
    }

    private func option(_ title: String, isOn: Binding<Bool>) -> some View {
        LabeledContent(title) {
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }.frame(minHeight: 44)
    }

    private func selection<Value: Hashable>(_ label: String, value: Binding<Value>, choices values: [Value],
                                            title: KeyPath<Value, String>) -> some View {
        LabeledContent(label) {
            Menu(value.wrappedValue[keyPath: title]) {
                choices(values, selected: value, title: title)
            }.menuStyle(.borderlessButton).fixedSize()
        }.frame(minHeight: 44)
    }

    // A native menu toggle gives each choice a checkmark without a nested picker submenu.
    private func choices<Value: Hashable>(_ values: [Value], selected: Binding<Value>,
                                          title: KeyPath<Value, String>) -> some View {
        ForEach(values, id: \.self) { value in
            Toggle(value[keyPath: title], isOn: Binding(
                get: { selected.wrappedValue == value },
                set: { _ in selected.wrappedValue = value }
            ))
        }
    }

    private func message(_ text: String, color: Color = .red) -> some View {
        Text(text).foregroundStyle(color).fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
    }
}

struct ArchivePasswordFields: View {
    @Binding var form: ArchiveFormState
    let confirm: Bool
    var prompt: ArchiveError?
    @State private var showsPassword = false
    @FocusState private var passwordFocused: Bool

    private var passwordError: String? {
        if form.passwordDraft == nil, let prompt, prompt != .passwordRequired { return prompt.localizedDescription }
        if confirm { return form.passwordError }
        guard !form.password.isEmpty, !ArchiveService.isValidPassword(form.password) else { return nil }
        return ArchiveError.invalidPassword.localizedDescription
    }

    var body: some View {
        VStack(spacing: 0) {
            field("密码", text: $form.passwordDraft.passwordText, error: passwordError, revealButton: true)
                .focused($passwordFocused)
                .onAppear { if prompt != nil { passwordFocused = true } }
            if confirm { field("确认密码", text: $form.confirmation, error: form.confirmationError) }
        }
        .labeledContentStyle(ToolFormRow())
    }

    @ViewBuilder
    private func field(_ label: String, text: Binding<String>, error: String?, revealButton: Bool = false) -> some View {
        LabeledContent(label) {
            HStack(spacing: 7) {
                Group {
                    if showsPassword { TextField("", text: text) }
                    else { SecureField("", text: text) }
                }
                .labelsHidden()
                .accessibilityLabel(label)
                .accessibilityHint(error ?? "")
                if revealButton {
                    Button { showsPassword.toggle() } label: {
                        Image(systemName: showsPassword ? "eye.slash" : "eye")
                            .frame(width: 20, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
                    .help(showsPassword ? "隐藏密码" : "显示密码")
                }
            }
            .modifier(ToolFieldStyle(invalid: error != nil))
            .frame(maxWidth: 300)
        }
        .frame(minHeight: 44)
        if let error {
            ToolFieldError(error)
                .frame(maxWidth: 300, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.bottom, 5)
        }
    }
}
