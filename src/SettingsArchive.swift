#if canImport(Sparkle)
import SwiftUI

struct ArchivePreferences: View {
    @AppStorage("archiveCompressionFormat") private var format = ArchiveCompressionFormat.zip
    @AppStorage("archiveCompressionLevel") private var level = ArchiveCompressionLevel.normal
    @AppStorage("archiveCompressionThreads") private var threads = 0
    @AppStorage("archiveExcludeFiles") private var exclude = false
    @AppStorage("archiveExclusionList") private var patterns = ArchiveCompressionSettings.defaultExclusionList
    @State private var resetDefaults = false

    var body: some View {
        Section {
            Picker(selection: $format) {
                ForEach(ArchiveCompressionFormat.allCases, id: \.self) { Text($0.rawValue) }
            } label: { Label("压缩格式", systemImage: "archivebox") }
            Picker(selection: $level) {
                ForEach(ArchiveCompressionLevel.defaultCases, id: \.self) { Text($0.title) }
            } label: { Label("压缩级别", systemImage: "speedometer") }
            Picker(selection: $threads) {
                Text("自动").tag(0)
                ForEach(1...ArchiveCompressionSettings.maximumThreadCount, id: \.self) { Text(String($0)) }
            } label: { Label("压缩线程", systemImage: "cpu") }
            .onAppear { threads = min(max(0, threads), ArchiveCompressionSettings.maximumThreadCount) }
        } header: {
            Text("默认压缩参数")
        } footer: {
            Text("在「自定义压缩」中可以单独调整本次压缩的格式和级别。")
        }

        Section {
            Toggle("跳过指定文件和文件夹", isOn: $exclude)
            if exclude { ExclusionRules(patterns: $patterns) }
        } header: {
            Text("排除规则")
        } footer: {
            Text("规则匹配每层目录中的名称，支持 *.log 等通配符。含 / 的规则按相对路径匹配。")
        }

        HStack {
            Spacer()
            Button("恢复压缩默认值…") { resetDefaults = true }
                .alert("恢复压缩默认值？", isPresented: $resetDefaults) {
                    Button("取消", role: .cancel) {}
                    Button("恢复默认值", role: .destructive) {
                        format = .zip
                        level = .normal
                        threads = 0
                        exclude = false
                        patterns = ArchiveCompressionSettings.defaultExclusionList
                    }
                } message: {
                    Text("将重置压缩选项和排除规则。右键菜单和文件关联保持不变。")
                }
        }
    }
}

private struct ExclusionRules: View {
    @Binding var patterns: String
    @State private var original: String?
    @State private var draft = ""
    @State private var editing = false

    private func rules(in text: String) -> [String] {
        ArchiveCompressionSettings(excludeFiles: true, exclusionList: text).exclusionPatterns
    }

    private func edit(_ pattern: String? = nil) {
        original = pattern
        draft = pattern ?? ""
        editing = true
    }

    var body: some View {
        let rules = rules(in: patterns)
        HStack {
            if rules.isEmpty {
                Text("暂无规则").foregroundStyle(.secondary)
                Spacer()
            } else {
                RuleFlow {
                    ForEach(rules, id: \.self) { pattern in
                        HStack(spacing: 6) {
                            Button { edit(pattern) } label: {
                                Text(pattern).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                            }.help("编辑 " + pattern).accessibilityLabel("编辑 " + pattern)
                            Button {
                                patterns = rules.filter { $0 != pattern }.joined(separator: "\n")
                            } label: {
                                Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary)
                            }.accessibilityLabel("移除 " + pattern)
                        }
                        .buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { edit() } label: { Label("添加规则", systemImage: "plus") }
                .labelStyle(.titleAndIcon).fixedSize()
        }
        .sheet(isPresented: $editing) { editor }
    }

    private var editor: some View {
        let current = rules(in: patterns)
        var entries = current
        if let original, let index = current.firstIndex(of: original) {
            entries[index] = draft
        } else {
            entries.append(draft)
        }
        let updated = rules(in: entries.joined(separator: "\n"))
        return VStack(alignment: .leading, spacing: 12) {
            Text(original == nil ? "添加排除规则" : "编辑排除规则").font(.headline)
            Text(verbatim: "每行一条规则，可粘贴多行。例如 *.log 或 draft/*.txt。").foregroundStyle(.secondary)
            TextEditor(text: $draft).font(.body.monospaced()).frame(height: 90)
                .border(.quaternary).accessibilityLabel("排除规则")
            HStack {
                Spacer()
                Button("取消") { editing = false }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "添加" : "保存") {
                    patterns = updated.joined(separator: "\n")
                    editing = false
                }.keyboardShortcut(.defaultAction).disabled(rules(in: draft).isEmpty || updated == current)
            }
        }.padding(20).frame(width: 400)
    }
}

private struct RuleFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(subviews, width: bounds.width, origin: bounds.origin)
    }

    private func arrange(_ subviews: Subviews, width: CGFloat, origin: CGPoint? = nil) -> CGSize {
        let gap: CGFloat = 6
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, used: CGFloat = 0
        for item in subviews {
            var size = item.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + gap
                rowHeight = 0
            }
            if let origin {
                item.place(at: CGPoint(x: origin.x + x, y: origin.y + y), proposal: ProposedViewSize(size))
            }
            used = max(used, x + size.width)
            x += size.width + gap
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: used, height: y + rowHeight)
    }
}

struct ArchiveShortcuts: View {
    @ObservedObject var service: FinderService
    let manageMenu: () -> Void
    @State private var reset = false
    private var options: ArchiveMenu { service.config.archiveMenu }

    var body: some View {
        Section {
            Toggle("分别收纳到「压缩」和「解压」子菜单", isOn: Binding(
                get: { options.grouped }, set: { value in service.change { $0.archiveMenu.grouped = value } }
            )).disabled(!service.configurationLoaded)
            LabeledContent("右键菜单中的压缩与解压开关") {
                Button("管理菜单项目…", action: manageMenu)
            }
        } header: {
            Text("菜单显示")
        } footer: {
            Text("在各组内调整快捷操作的顺序。删除原件的操作需要再次确认，删除后无法撤销。")
        }
        shortcuts(for: .compress)
        shortcuts(for: .extract)
        HStack {
            Spacer()
            Button("恢复菜单默认值…") { reset = true }
                .disabled(!service.configurationLoaded)
                .alert("恢复压缩与解压菜单？", isPresented: $reset) {
                    Button("取消", role: .cancel) {}
                    Button("恢复默认值", role: .destructive) { service.change { $0.archiveMenu = ArchiveMenu() } }
                } message: {
                    Text("将恢复默认顺序和子菜单，关闭所有删除原件的快捷操作。")
                }
        }
    }

    private func shortcuts(for action: FinderAction) -> some View {
        let items = options.order.filter { $0.action == action }
        let title = action.label.title + (service.config.disabled.contains(action) ? "（右键菜单已关闭）" : "")
        return Section(title) {
            ForEach(items) { shortcut in
                SettingsOrderRow(items: items, item: shortcut, onMove: { reordered in
                    let others = options.order.filter { $0.action != action }
                    service.change { $0.archiveMenu.order = action == .compress ? reordered + others : others + reordered }
                }) {
                    Text(shortcut.title)
                    if shortcut.deletesSources {
                        Image(systemName: "trash").foregroundStyle(.red).accessibilityHidden(true)
                    }
                    Spacer()
                    Toggle(shortcut.title, isOn: Binding(
                        get: { !options.disabled.contains(shortcut) },
                        set: { enabled in
                            service.change {
                                if enabled { $0.archiveMenu.disabled.remove(shortcut) }
                                else { $0.archiveMenu.disabled.insert(shortcut) }
                            }
                        }
                    )).labelsHidden().accessibilityLabel(shortcut.title)
                }
            }
        }.disabled(!service.configurationLoaded)
    }
}
#endif
