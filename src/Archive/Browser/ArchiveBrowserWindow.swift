import QuickLook
import SwiftUI

struct ArchiveBrowserWindow: View {
    @StateObject private var model: ArchiveBrowserModel
    let openArchive: (URL) -> Void
    let close: () -> Void
    @State private var dialog: ArchiveItemDialog?
    @State private var showsCreatedDate = false
    @State private var password: String?
    @FocusState private var passwordFocused: Bool
    @FocusState private var searchFocused: Bool

    init(url: URL, openArchive: @escaping (URL) -> Void, close: @escaping () -> Void) {
        _model = StateObject(wrappedValue: ArchiveBrowserModel(url: url))
        self.openArchive = openArchive
        self.close = close
    }

    var body: some View {
        VStack(spacing: 12) {
            controls
            if let error = model.error {
                failed(error)
            } else {
                HSplitView {
                    contents.frame(minWidth: 450, idealWidth: 630)
                    if model.showsPreview {
                        preview.frame(minWidth: 280, idealWidth: 440)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: ToolGlassGroup.radius))
                .modifier(ToolGlassGroup(horizontalPadding: 0))
            }
            status
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minWidth: 820, minHeight: 440)
        .onAppear { model.load() }
        // Quick Look can move the same password request between the status bar and preview.
        .onChange(of: passwordLocation == nil ? nil : model.selectedIDs) { _ in password = nil }
        .onDisappear {
            password = nil
            model.close()
        }
        .quickLookPreview($model.quickLookURL)
        .sheet(item: $dialog) { ArchiveItemSheet(model: model, dialog: $0) }
    }

    private var controls: some View {
        HStack(spacing: 9) {
            Button(action: model.reload) { Label("刷新", systemImage: "arrow.clockwise") }
                .labelStyle(.iconOnly).modifier(ToolGlassButton())
                .help("刷新").keyboardShortcut("r").disabled(model.busy)
            search
                .frame(minWidth: 160, maxWidth: 320)
                .disabled(model.error != nil)
            Spacer(minLength: 0)
            actions
            Button(action: extractAll) { Label("全部解压", systemImage: "archivebox") }
                .modifier(ToolGlassButton(prominent: true))
                .disabled(model.busy || model.error != nil)
                .help("解压到 " + model.url.deletingLastPathComponent().path + " 下的同名文件夹")
            Button { model.showsPreview.toggle() } label: {
                Label(model.showsPreview ? "隐藏预览" : "显示预览", systemImage: "sidebar.right")
                    .foregroundStyle(model.showsPreview ? Color.accentColor : Color.primary)
            }
            .labelStyle(.iconOnly).modifier(ToolGlassButton())
            .help(model.showsPreview ? "隐藏预览" : "显示预览")
            .keyboardShortcut("p", modifiers: [.command, .shift])
        }
        .controlSize(.large)
    }

    private var search: some View {
        HStack(spacing: 7) {
            Button { searchFocused = true } label: { Label("搜索", systemImage: "magnifyingglass") }
                .help("搜索").keyboardShortcut("f")
            TextField("搜索压缩包", text: $model.search)
                .textFieldStyle(.plain).focused($searchFocused)
            if !model.search.isEmpty {
                Button { model.search = ""; searchFocused = true } label: {
                    Label("清空搜索", systemImage: "xmark.circle.fill")
                }
                .help("清空搜索")
            }
        }
        .labelStyle(.iconOnly).buttonStyle(.plain)
        .padding(.horizontal, 11).frame(minHeight: 32)
        .modifier(ToolGlassCapsule())
    }

    private var actions: some View {
        let buttons = HStack(spacing: 9) {
            Button { model.chooseFiles(to: "") } label: { Label("添加文件…", systemImage: "doc.badge.plus") }
                .disabled(!model.canEdit)
                .help(model.checkingEditability ? "正在检查能否编辑…" :
                    (model.canEdit ? "添加到根目录" : ArchiveEditor.Failure.readOnly.localizedDescription))
            Button { model.verify() } label: { Label("校验", systemImage: "checkmark.shield") }
                .help("校验")
            Button(action: chooseDestination) { Label("解压所选项目…", systemImage: "folder.badge.plus") }
                .disabled(model.selectedIDs.isEmpty || !model.selectedEntries.allSatisfy(\.canExtract))
                .help("解压所选项目…")
        }
        .modifier(ToolGlassButton())
        .disabled(model.busy || model.error != nil)
        .fixedSize()
        return ViewThatFits(in: .horizontal) {
            buttons.labelStyle(.titleAndIcon)
            buttons.labelStyle(.titleOnly)
            buttons.labelStyle(.iconOnly)
        }
    }

    private var encodingPicker: some View {
        Picker("文件名编码", selection: Binding(get: { model.encoding }, set: model.changeEncoding)) {
            ForEach(ArchiveNameEncoding.allCases, id: \.self) { Text($0.title) }
        }
        .fixedSize().disabled(model.busy).help("文件名编码")
    }

    private var contents: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("筛选", selection: $model.filter) {
                    ForEach(ArchiveEntryFilter.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
                if ArchiveFormat.suffix(for: model.url) == "zip" {
                    ViewThatFits(in: .horizontal) {
                        encodingPicker
                        encodingPicker.labelsHidden()
                    }
                }
                Menu {
                    Button("全部展开") { model.setAllExpanded(true) }.disabled(model.isFiltering)
                    Button("全部折叠") { model.setAllExpanded(false) }.disabled(model.isFiltering)
                    Divider()
                    Toggle("显示创建时间", isOn: $showsCreatedDate)
                } label: {
                    Label("显示选项", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                        .font(.title3).frame(width: 28, height: 28).contentShape(Circle())
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).help("显示选项")
            }
            .padding(.horizontal, 12).frame(minHeight: 46)
            Divider()
            ArchiveOutlineView(model: model, dialog: $dialog, showsCreatedDate: showsCreatedDate,
                               chooseDestination: chooseDestination, extractAll: extractAll)
                .overlay {
                    if model.outline.roots.isEmpty && !model.loading {
                        if model.isFiltering {
                            VStack(spacing: 12) {
                                Label("没有匹配的项目", systemImage: "magnifyingglass").foregroundStyle(.secondary)
                                Button("显示全部") { model.resetFilters() }.modifier(ToolGlassButton())
                            }
                        } else {
                            Label("压缩包为空", systemImage: "archivebox").foregroundStyle(.secondary).allowsHitTesting(false)
                        }
                    }
                }
            Divider()
            HStack {
                if model.isFiltering { Text("匹配 \(model.outline.roots.count) / \(model.entries.count) 项") }
                else { Text("\(model.fileCount) 个文件，\(model.folderCount) 个文件夹") }
                if !model.selectedIDs.isEmpty { Text("已选 \(model.selectedIDs.count) 项").fontWeight(.medium) }
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    Text("压缩包大小 " + fileSize(model.archiveSize))
                    Text(fileSize(model.archiveSize))
                }
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            .padding(.horizontal, 14).frame(minHeight: 32)
        }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            HStack {
                Label("文件预览", systemImage: "doc.text.magnifyingglass").font(.headline)
                Spacer()
                Button(action: model.openQuickLook) { Label("快速查看", systemImage: "eye") }
                    .modifier(ToolGlassButton()).disabled(!model.canQuickLook)
            }
            .padding(.horizontal, 14).frame(minHeight: 46)
            Divider()
            if let entry = model.selectedEntry {
                HStack {
                    Text(entry.normalizedPath).lineLimit(1).truncationMode(.middle).help(entry.normalizedPath)
                    Spacer(minLength: 0)
                    if !entry.isDirectory { Text(fileSize(entry.size)).foregroundStyle(.secondary).fixedSize() }
                }
                .font(.callout).padding(.horizontal, 14).frame(minHeight: 32)
                Divider()
            }
            GeometryReader { geometry in
                previewContent.frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }
            .background(.background)
        }
    }

    @ViewBuilder private var previewContent: some View {
        if model.previewing {
            ProgressView().controlSize(.small)
        } else if let error = model.previewError {
            VStack(spacing: 12) {
                if model.previewPasswordError != nil {
                    errorMessage(ArchiveError.passwordRequired.localizedDescription)
                    if passwordLocation == .preview { passwordPrompt }
                } else {
                    errorMessage(error)
                }
            }
            .padding(14)
        } else if model.hasCurrentPreview, let text = model.previewText {
            ArchiveTextPreview(text: text).id(model.previewURL)
        } else if model.hasCurrentPreview, let image = model.previewImage {
            Image(image, scale: 1, label: Text(model.previewName ?? ""))
                .resizable().scaledToFit().padding(16)
        } else if model.hasCurrentPreview {
            Button("使用快速查看打开", action: model.openQuickLook).modifier(ToolGlassButton())
        } else {
            VStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 36)).accessibilityHidden(true)
                Text("选择一个文件以预览")
            }
            .foregroundStyle(.secondary)
        }
    }

    private func errorMessage(_ error: String) -> some View {
        let message = Text(verbatim: error).textSelection(.enabled).multilineTextAlignment(.center)
        return ViewThatFits(in: .vertical) {
            message.fixedSize(horizontal: false, vertical: true)
            ScrollView { message }
        }
        .foregroundStyle(.secondary)
    }

    private func failed(_ error: String) -> some View {
        VStack(spacing: 14) {
            Label(model.needsPassword ? "需要压缩包密码" : "无法打开压缩包",
                  systemImage: model.needsPassword ? "lock" : "exclamationmark.triangle")
                .font(.title3.weight(.semibold))
            if passwordLocation == .opening { passwordPrompt }
            else { errorMessage(error).frame(maxHeight: 90) }
            if ArchiveFormat.suffix(for: model.url) == "zip" { encodingPicker }
            Divider()
            HStack {
                Button("重试") { model.reload() }
                Button("打开其他压缩包…") {
                    let panel = NSOpenPanel()
                    panel.title = "打开压缩包"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    if url.standardizedFileURL == model.url.standardizedFileURL { model.reload() }
                    else { openArchive(url); close() }
                }
            }
            .modifier(ToolGlassButton())
        }
        .padding(.vertical, 20)
        .modifier(ToolGlassGroup())
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Show just one secure field, beside the message for the operation being retried.
    private enum PasswordLocation { case opening, preview, status }

    private var passwordLocation: PasswordLocation? {
        guard model.needsPassword, !model.busy else { return nil }
        if model.error != nil { return .opening }
        if model.showsPreview, model.previewError != nil, model.extractionError == nil,
           model.verificationError == nil { return .preview }
        return .status
    }

    private var passwordPrompt: some View {
        let problem = model.passwordFieldError(for: password)?.localizedDescription
        return HStack(alignment: .top, spacing: 9) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: "lock").foregroundStyle(.secondary).accessibilityHidden(true)
                    SecureField("压缩包密码", text: $password.passwordText)
                        .focused($passwordFocused).onSubmit(unlock)
                        .accessibilityHint(problem ?? "")
                        .onAppear { passwordFocused = true }
                }
                .modifier(ToolFieldStyle(invalid: problem != nil))
                if let problem { ToolFieldError(problem) }
            }
            .frame(minWidth: 130, idealWidth: 210, maxWidth: 240)
            Button(model.unlockTitle, action: unlock)
                .modifier(ToolGlassButton(prominent: true))
                .disabled(password?.isEmpty != false || problem != nil).keyboardShortcut(.defaultAction)
                .controlSize(.large).fixedSize()
        }
    }

    private var activity: String? {
        if model.editing { return "正在更新压缩包…" }
        if model.loading { return "正在读取压缩包…" }
        if model.verifying { return "正在校验…" }
        if model.extracting || model.dragExtracting { return "正在解压…" }
        return nil
    }

    @ViewBuilder private var statusMessage: some View {
        if let activity {
            ProgressView().controlSize(.small)
            Text(activity)
        } else if let error = model.extractionError ?? model.verificationError {
            if model.archivePasswordError != nil {
                Label("需要压缩包密码", systemImage: "lock").foregroundStyle(.secondary)
            } else {
                Label(error, systemImage: "exclamationmark.circle")
                    .lineLimit(3).help(error).foregroundStyle(.red).textSelection(.enabled)
            }
            Button {
                password = nil
                model.clearActionResult()
            } label: {
                Label("关闭提示", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("关闭提示")
        } else if !model.showsPreview, let error = model.previewError, passwordLocation != .status {
            Text(error).lineLimit(2).help(error).foregroundStyle(.red).textSelection(.enabled)
        } else if model.verificationPassed {
            Label("校验通过", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else if let notice = model.actionNotice {
            Text(notice).foregroundStyle(.secondary).lineLimit(2).help(notice)
        } else if model.checkingEditability && !model.needsPassword {
            Text("正在检查能否编辑…").foregroundStyle(.secondary)
        } else {
            Label(model.url.path, systemImage: "archivebox")
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(model.url.path)
        }
    }

    private var status: some View {
        HStack(spacing: 10) {
            statusMessage
            if passwordLocation == .status { passwordPrompt.fixedSize(horizontal: true, vertical: false) }
            Spacer(minLength: 0)
            Button(model.busy ? "取消" : "关闭", action: close)
                .modifier(ToolGlassButton()).controlSize(.large).fixedSize()
        }
    }

    private func unlock() {
        guard let password, ArchiveService.isValidPassword(password), !model.busy else { return }
        model.load(password: password)
        self.password = nil
    }

    private func extractAll() { model.extract(closeWindow: close) }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "解压所选项目"
        panel.prompt = "解压"
        panel.directoryURL = model.url.deletingLastPathComponent()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let folder = panel.url { model.extractSelected(into: folder) }
    }

    private func fileSize(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

/// Use AppKit's lazy layout for large text previews instead of measuring the whole string.
private struct ArchiveTextPreview: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.layoutManager?.allowsNonContiguousLayout = true
            view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            view.textContainerInset = NSSize(width: 8, height: 8)
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
