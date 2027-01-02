import QuickLook
import SwiftUI

struct ArchiveBrowserWindow: View {
    @StateObject private var model: ArchiveBrowserModel
    let openArchive: (URL) -> Void
    let close: () -> Void
    @State private var fields: Set<ArchiveEntrySortComparator.Field> = [.name, .modified, .kind, .size]
    @State private var expanded = false
    @State private var listFraction: CGFloat?
    @GestureState private var dragWidth: CGFloat = 0
    @State private var mediaDetails: (id: UUID, text: String)?
    @State private var password: String?
    @FocusState private var passwordFocused: Bool
    @FocusState private var searchFocused: Bool

    init(url: URL, openArchive: @escaping (URL) -> Void, close: @escaping () -> Void) {
        _model = StateObject(wrappedValue: ArchiveBrowserModel(url: url))
        self.openArchive = openArchive
        self.close = close
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if let error = model.error {
                failed(error)
            } else {
                split
            }
            Divider()
            status
        }
        .frame(minWidth: 820, minHeight: 440)
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: model.preview?.id) { _ in expanded = false }
        .onAppear { model.load() }
        // Quick Look can move the same password request between the status bar and preview.
        .onChange(of: passwordLocation == nil ? nil : model.selectedIDs) { _ in password = nil }
        .onDisappear {
            password = nil
            model.close()
        }
        .quickLookPreview(Binding(get: { model.quickLookURL }, set: { if $0 == nil { model.dismissQuickLook() } }))
        .sheet(isPresented: Binding(get: { model.dialog != nil }, set: { if !$0 { model.dialog = nil } })) {
            ArchiveItemSheet(model: model)
        }
    }

    // Keep the divider position independent of panel visibility. In particular, enlarging a
    // video must leave the player mounted and preserve the file list's selection and scroll.
    private var split: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let clamp: (CGFloat) -> CGFloat = { min(max(0, width - 311), max(280, $0)).rounded() }
            // Leave room for the preview controls on a small window until
            // the user explicitly chooses a different split.
            let initialWidth = clamp(listFraction.map { width * $0 } ?? min(width * 0.58, width - 440))
            let listWidth = clamp(initialWidth + dragWidth)
            let divided = model.showsPreview && !expanded
            HStack(spacing: 0) {
                contents
                    .frame(width: expanded ? 0 : (divided ? listWidth : width))
                    .clipped().accessibilityHidden(expanded)
                if model.showsPreview {
                    if divided { Divider() }
                    preview
                }
            }
            .overlay(alignment: .leading) {
                if divided {
                    Color.clear.frame(width: 10).contentShape(Rectangle())
                        .onHover { over in
                            if over { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                        }
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .updating($dragWidth) { drag, delta, _ in delta = drag.translation.width }
                            .onEnded { drag in
                                listFraction = clamp(initialWidth + drag.translation.width) / width
                            })
                        .accessibilityElement().accessibilityLabel("文件列表宽度")
                        .accessibilityValue("\(Int(listWidth)) 点")
                        .accessibilityAdjustableAction { direction in
                            listFraction = clamp(listWidth + (direction == .increment ? 20 : -20)) / width
                        }
                        .offset(x: listWidth - 5)
                }
            }
        }
    }

    private var chrome: some View {
        Color(nsColor: .textBackgroundColor).overlay(.primary.opacity(0.032))
    }

    private var controls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(.orange.gradient)
                    .frame(width: 24, height: 24).accessibilityHidden(true)
                Text(verbatim: model.url.lastPathComponent)
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            }
            .help(model.url.path)
            Spacer(minLength: 8)
            Button(action: model.reload) {
                Label("刷新", systemImage: "arrow.clockwise").font(.system(size: 15))
                    .frame(width: 30, height: 30).contentShape(Circle())
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).modifier(ToolGlassCapsule())
            .help("刷新").keyboardShortcut("r").disabled(model.busy)
            options
            Menu {
                Button("解压所选项目…", action: chooseDestination)
                    .disabled(model.selectedIDs.isEmpty || !model.selectedEntries.allSatisfy(\.canExtract))
                Button("全部解压到同名文件夹", action: extractAll)
            } label: {
                HStack(spacing: 8) {
                    Label("解压…", systemImage: "tray.and.arrow.down")
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).accessibilityHidden(true)
                }
                .padding(.horizontal, 12).frame(height: 30).contentShape(Capsule())
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
            .modifier(ToolGlassCapsule())
            .fixedSize().disabled(model.busy || model.error != nil)
            search.frame(width: 200).disabled(model.error != nil)
            Button {
                if expanded { expanded = false }
                else { model.showsPreview.toggle() }
            } label: {
                Label(expanded ? "显示文件列表" : (model.showsPreview ? "隐藏预览" : "显示预览"), systemImage: "sidebar.right")
                    .font(.system(size: 17))
                    .foregroundStyle(model.showsPreview ? Color.accentColor : Color.primary)
                    .frame(width: 30, height: 30).contentShape(Circle())
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).modifier(ToolGlassCapsule())
            .help(expanded ? "显示文件列表" : (model.showsPreview ? "隐藏预览" : "显示预览"))
            .keyboardShortcut("p", modifiers: [.command, .shift])
        }
        .padding(.leading, 88).padding(.trailing, 15).frame(height: 48)
        .background(chrome)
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
        .padding(.horizontal, 10).frame(height: 30)
        .background(.primary.opacity(0.06), in: Capsule())
    }

    private var options: some View {
        Menu {
            Button("添加文件…") { model.chooseFiles(to: "") }.disabled(!model.canEdit)
            Button("校验") { model.verify() }.disabled(model.busy)
            Divider()
            Button("全部展开") { model.setAllExpanded(true) }.disabled(model.isFiltering)
            Button("全部折叠") { model.setAllExpanded(false) }.disabled(model.isFiltering)
            Picker("筛选", selection: $model.filter) {
                ForEach(ArchiveEntryFilter.allCases, id: \.self) { Text($0.rawValue) }
            }
            if ArchiveFormat.suffix(for: model.url) == "zip" { encodingPicker }
            Divider()
            Section("显示字段") {
                ForEach(ArchiveEntrySortComparator.Field.allCases, id: \.self) { field in
                    Toggle(field.title, isOn: Binding(get: { fields.contains(field) }, set: { visible in
                        if visible {
                            fields.insert(field)
                        } else {
                            fields.remove(field)
                            if model.sortOrder.first?.field == field { model.sortOrder = [.init()] }
                        }
                    }))
                    .disabled(field == .name)
                }
            }
        } label: {
            Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                .font(.system(size: 16)).frame(width: 30, height: 30).contentShape(Circle())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        .modifier(ToolGlassCapsule()).help("更多操作与显示选项")
        .disabled(model.error != nil)
    }

    private var encodingPicker: some View {
        Picker("文件名编码", selection: Binding(get: { model.encoding }, set: model.changeEncoding)) {
            ForEach(ArchiveNameEncoding.allCases, id: \.self) { Text($0.title) }
        }
        .fixedSize().disabled(model.busy).help("文件名编码")
    }

    private var contents: some View {
        ArchiveOutlineView(model: model, fields: fields,
                           chooseDestination: chooseDestination, extractAll: extractAll, isCollapsed: expanded)
            .background(chrome)
            .overlay {
                if model.outline.roots.isEmpty && !model.loading {
                    if model.isFiltering {
                        VStack(spacing: 12) {
                            Label("没有匹配的项目", systemImage: "magnifyingglass").foregroundStyle(.secondary)
                            Button("显示全部") { model.resetFilters() }
                        }
                    } else {
                        Label("压缩包为空", systemImage: "archivebox").foregroundStyle(.secondary).allowsHitTesting(false)
                    }
                }
            }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            if let entry = model.selectedEntry {
                ArchivePreviewHeader(entry: entry, preview: model.preview,
                    mediaDetails: mediaDetails?.id == model.preview?.id ? mediaDetails?.text : nil,
                    canQuickLook: model.canQuickLook, quickLook: model.openQuickLook)
            }
            GeometryReader { geometry in
                previewContent.frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder private var previewContent: some View {
        if let preview = model.preview {
            ArchiveInlinePreview(preview: preview, name: model.selectedEntry?.name ?? "",
                onMetadata: { [id = preview.id] text in mediaDetails = (id, text) }, expanded: $expanded)
                .id(preview.id)
        } else if model.previewing {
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
        } else {
            VStack(spacing: 10) {
                if model.selectedIDs.count > 1 {
                    Label("已选 \(model.selectedIDs.count) 项", systemImage: "doc.on.doc")
                    Button("显示简介") { model.dialog = .info(model.selectedEntries) }
                } else if model.selectedEntry?.isDirectory == true {
                    Image(systemName: "folder.fill").font(.system(size: 52)).foregroundStyle(.blue.gradient)
                    Button("显示简介") { model.dialog = .info(model.selectedEntries) }
                } else {
                    Image(systemName: "doc.text.magnifyingglass").font(.system(size: 36)).accessibilityHidden(true)
                    Text("选择一个文件以预览")
                }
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
        if model.editPhase == .checking { return "正在检查同名项目…" }
        if model.editPhase == .writing { return "正在更新压缩包…" }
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
            if model.isFiltering {
                Text("匹配 \(model.outline.roots.count) / \(model.entries.count) 项")
                Button("显示全部") { model.resetFilters() }.buttonStyle(.link)
            } else {
                Text("\(model.fileCount) 个文件，\(model.folderCount) 个文件夹  ·  \(fileSize(model.archiveSize))")
                    .help("压缩包大小 " + fileSize(model.archiveSize))
            }
            if model.selectedIDs.count > 1 { Text("已选 \(model.selectedIDs.count) 项") }
        }
    }

    private var status: some View {
        HStack(spacing: 10) {
            statusMessage
            if passwordLocation == .status { passwordPrompt.fixedSize(horizontal: true, vertical: false) }
            Spacer(minLength: 0)
            if model.busy {
                Button("取消", action: close).fixedSize()
            } else if passwordLocation != .status, let entry = model.selectedEntry {
                HStack(spacing: 7) {
                    Image(systemName: "folder.fill").foregroundStyle(.blue.gradient)
                    Text(verbatim: entry.parent.isEmpty ? model.url.lastPathComponent : entry.parent)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.right").font(.system(size: 10))
                    Text(verbatim: entry.name).truncationMode(.middle)
                }
                .lineLimit(1).help(entry.normalizedPath)
            }
        }
        .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
        .padding(.horizontal, 18).padding(.vertical, 5).frame(minHeight: 34)
        .background(chrome)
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
