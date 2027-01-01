import QuickLook
import SwiftUI

struct ArchiveBrowserWindow: View {
    @StateObject private var model: ArchiveBrowserModel
    let openArchive: (URL) -> Void
    let close: () -> Void
    @State private var dialog: ArchiveItemDialog?
    @State private var showsCreatedDate = false
    @State private var password = ""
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
                HSplitView {
                    contents.frame(minWidth: 450, idealWidth: 630)
                    if model.showsPreview {
                        preview.frame(minWidth: 280, idealWidth: 440)
                    }
                }
            }
            Divider()
            status
        }
        .frame(minWidth: 820, minHeight: 440)
        .onAppear { model.load() }
        .onDisappear { model.close() }
        .quickLookPreview($model.quickLookURL)
        .sheet(item: $dialog) { ArchiveItemSheet(model: model, dialog: $0) }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button(action: model.reload) { Image(systemName: "arrow.clockwise") }
                .help("刷新").keyboardShortcut("r").disabled(model.busy)
            TextField("搜索压缩包", text: $model.search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 130, maxWidth: 260)
                .focused($searchFocused)
                .disabled(model.error != nil)
                .overlay(alignment: .trailing) {
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).padding(.trailing, 6)
                            .help("清空搜索")
                    }
                }
            Button { searchFocused = true } label: { Image(systemName: "magnifyingglass") }
                .help("搜索").keyboardShortcut("f")
            Spacer()
            Button("添加文件…") { model.chooseFiles(to: "") }
                .disabled(!model.canEdit)
                .help(model.checkingEditability ? "正在检查能否编辑…" :
                    (model.canEdit ? "添加到根目录" : ArchiveEditor.Failure.readOnly.localizedDescription))
            Group {
                Button("校验") { model.verify() }
                Button("解压所选项目…", action: chooseDestination)
                    .disabled(model.selectedIDs.isEmpty || !model.selectedEntries.allSatisfy(\.canExtract))
                Button("全部解压", action: extractAll)
                    .buttonStyle(.borderedProminent)
                    .help("解压到 " + model.url.deletingLastPathComponent().path + " 下的同名文件夹")
            }
            .disabled(model.busy || model.error != nil)
            Button { model.showsPreview.toggle() } label: { Image(systemName: "sidebar.right") }
                .help(model.showsPreview ? "隐藏预览" : "显示预览")
                .keyboardShortcut("p", modifiers: [.command, .shift])
        }.padding(12)
    }

    private var encodingPicker: some View {
        Picker("文件名编码", selection: Binding(get: { model.encoding }, set: model.changeEncoding)) {
            ForEach(ArchiveNameEncoding.allCases, id: \.self) { Text($0.title) }
        }
        .fixedSize().disabled(model.busy)
    }

    private var contents: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("筛选", selection: $model.filter) {
                    ForEach(ArchiveEntryFilter.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if ArchiveFormat.suffix(for: model.url) == "zip" { encodingPicker }
                Menu {
                    Button("全部展开") { model.setAllExpanded(true) }.disabled(model.isFiltering)
                    Button("全部折叠") { model.setAllExpanded(false) }.disabled(model.isFiltering)
                    Divider()
                    Toggle("显示创建时间", isOn: $showsCreatedDate)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).fixedSize().help("显示选项")
            }.padding(10)
            Divider()
            ArchiveOutlineView(model: model, dialog: $dialog, showsCreatedDate: showsCreatedDate,
                               chooseDestination: chooseDestination, extractAll: extractAll)
                .overlay {
                    if model.outline.roots.isEmpty && !model.loading {
                        if model.isFiltering {
                            VStack {
                                Text("没有匹配的项目").foregroundStyle(.secondary)
                                Button("显示全部") { model.resetFilters() }
                            }
                        } else {
                            Text("压缩包为空").foregroundStyle(.secondary).allowsHitTesting(false)
                        }
                    }
                }
            Divider()
            HStack {
                if model.isFiltering { Text("匹配 \(model.outline.roots.count) / \(model.entries.count) 项") }
                else { Text("\(model.fileCount) 个文件，\(model.folderCount) 个文件夹") }
                if !model.selectedIDs.isEmpty { Text("已选 \(model.selectedIDs.count) 项") }
                Spacer()
                Text("压缩包大小 " + fileSize(model.archiveSize))
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(10)
        }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            HStack {
                Text("文件预览").font(.headline)
                Spacer()
                Button("快速查看", action: model.openQuickLook).disabled(!model.canQuickLook)
            }.padding(10)
            Divider()
            if let entry = model.selectedEntry {
                HStack {
                    Text(entry.normalizedPath).lineLimit(1).truncationMode(.middle).help(entry.normalizedPath)
                    Spacer()
                    if !entry.isDirectory { Text(fileSize(entry.size)).foregroundStyle(.secondary).fixedSize() }
                }.font(.callout).padding(10)
                Divider()
            }
            GeometryReader { geometry in
                previewContent.frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }
        }.background(.background)
    }

    @ViewBuilder private var previewContent: some View {
        if model.previewing {
            ProgressView().controlSize(.small)
        } else if let error = model.previewError {
            Text(error).foregroundStyle(.secondary).textSelection(.enabled).padding()
        } else if model.hasCurrentPreview, let text = model.previewText {
            ArchiveTextPreview(text: text).id(model.previewURL)
        } else if model.hasCurrentPreview, let image = model.previewImage {
            Image(image, scale: 1, label: Text(model.previewName ?? ""))
                .resizable().scaledToFit().padding(16)
        } else if model.hasCurrentPreview {
            Button("使用快速查看打开", action: model.openQuickLook)
        } else {
            Label("选择一个文件以预览", systemImage: "doc.text.magnifyingglass").foregroundStyle(.secondary)
        }
    }

    private func failed(_ error: String) -> some View {
        VStack(spacing: 14) {
            Spacer()
            Label(model.needsPassword ? "需要压缩包密码" : "无法打开压缩包",
                  systemImage: model.needsPassword ? "lock" : "exclamationmark.triangle").font(.headline)
            ScrollView { Text(error).textSelection(.enabled) }.frame(maxWidth: 540, maxHeight: 90)
            if ArchiveFormat.suffix(for: model.url) == "zip" { encodingPicker }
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
            Spacer()
        }.frame(maxWidth: .infinity)
    }

    private var activity: String? {
        if model.editing { return "正在更新压缩包…" }
        if model.loading { return "正在读取压缩包…" }
        if model.verifying { return "正在校验…" }
        if model.extracting || model.dragExtracting { return "正在解压…" }
        return nil
    }

    private var status: some View {
        HStack {
            if let activity {
                ProgressView().controlSize(.small)
                Text(activity)
            } else if let error = model.extractionError ?? model.verificationError {
                Text(error).lineLimit(3).help(error).foregroundStyle(.red).textSelection(.enabled)
                Button(action: model.clearActionResult) {
                    Image(systemName: "xmark.circle")
                }.buttonStyle(.plain).help("关闭提示")
            } else if !model.showsPreview, let error = model.previewError {
                Text(error).lineLimit(2).help(error).foregroundStyle(.red).textSelection(.enabled)
            } else if model.verificationPassed {
                Label("校验通过", systemImage: "checkmark.circle").foregroundStyle(.green)
            } else if let notice = model.actionNotice {
                Text(notice).foregroundStyle(.secondary)
            } else if model.checkingEditability && !model.needsPassword {
                Text("正在检查能否编辑…").foregroundStyle(.secondary)
            } else if !model.needsPassword {
                Text(model.url.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(model.url.path)
            }
            Spacer()
            if model.needsPassword && !model.busy {
                SecureField("压缩包密码", text: $password).frame(width: 210).focused($passwordFocused)
                    .onSubmit(unlock).onAppear { passwordFocused = true }
                    .onDisappear { password = "" }
                Button(model.unlockTitle, action: unlock).disabled(password.isEmpty).keyboardShortcut(.defaultAction)
            }
            Button(model.busy ? "取消" : "关闭", action: close)
        }.padding(12)
    }

    private func unlock() {
        guard !password.isEmpty, !model.busy else { return }
        model.load(password: password)
        password = ""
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
