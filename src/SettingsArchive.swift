#if canImport(Sparkle)
import SwiftUI

struct ArchiveSettings: View {
    @ObservedObject var service: FinderService
    @AppStorage("archiveCompressionFormat") private var format = ArchiveCompressionFormat.zip
    @AppStorage("archiveCompressionLevel") private var level = ArchiveCompressionLevel.normal
    @AppStorage("archiveCompressionThreads") private var threads = 0
    @AppStorage("archiveExcludeFiles") private var exclude = false
    @AppStorage("archiveExclusionList") private var patterns = ArchiveCompressionSettings.defaultExclusionList
    @State private var resetDefaults = false
    @State private var editingMenu = false

    var body: some View {
        Section {
            HStack {
                Button("打开压缩包…") { FileTools.chooseArchive(.browse) }
                Button("压缩文件或文件夹…") { FileTools.chooseArchive(.compress) }
            }
            HStack {
                Button("自动解压…") { FileTools.chooseArchive(.autoExtract) }
                Button("解压到同名文件夹…") { FileTools.chooseArchive(.extract) }
            }
        } header: {
            Text("文件操作")
        } footer: {
            Text("打开压缩包可预览或选择部分文件解压。自动解压会将单个文件或文件夹直接放在原目录，多个项目则放入同名文件夹。重名时自动编号。")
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
            .onAppear { threads = min(max(0, threads), ArchiveCompressionSettings.maximumThreadCount) }
            Toggle("压缩时排除指定文件", isOn: $exclude)
            if exclude {
                TextEditor(text: $patterns).font(.body.monospaced()).frame(height: 90)
                    .accessibilityLabel("排除规则")
                Text("每行一个文件或文件夹名称，支持 *.log 等通配符。规则应用于每层目录。")
                    .font(.callout).foregroundStyle(.secondary)
            }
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
        Section("访达右键菜单") {
            FinderActionToggle(service: service, action: .compress)
            FinderActionToggle(service: service, action: .extract)
            Button("管理压缩与解压菜单…") { editingMenu = true }
                .sheet(isPresented: $editingMenu) { ArchiveMenuSettings(service: service) }
        }.disabled(!service.configurationLoaded)
    }
}

private struct ArchiveMenuSettings: View {
    @ObservedObject var service: FinderService
    @Environment(\.dismiss) private var dismiss
    @State private var reset = false
    private var options: ArchiveMenu { service.config.archiveMenu }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("压缩与解压菜单").font(.title2.bold())
            Toggle("分别收纳到「压缩」和「解压」子菜单", isOn: Binding(
                get: { options.grouped }, set: { value in service.change { $0.archiveMenu.grouped = value } }
            ))
            Text("拖动项目调整顺序。删除原件的操作需要再次确认，删除后无法撤销。")
                .font(.callout).foregroundStyle(.secondary)
            List {
                shortcuts(for: .compress)
                shortcuts(for: .extract)
            }.listStyle(.inset).border(.quaternary)
            HStack {
                Button("恢复菜单默认值…") { reset = true }
                    .alert("恢复压缩与解压菜单？", isPresented: $reset) {
                        Button("取消", role: .cancel) {}
                        Button("恢复默认值", role: .destructive) { service.change { $0.archiveMenu = ArchiveMenu() } }
                    } message: {
                        Text("将恢复默认顺序和子菜单，关闭所有删除原件的快捷操作。")
                    }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 480, height: 550)
    }

    private func shortcuts(for action: FinderAction) -> some View {
        let items = options.order.filter { $0.action == action }
        return Section(action.label.title) {
            ForEach(items) { shortcut in
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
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
                    )).labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityLabel(shortcut.title)
                }.padding(.vertical, 2)
            }
            .onMove { offsets, destination in
                var reordered = items
                reordered.move(fromOffsets: offsets, toOffset: destination)
                let others = options.order.filter { $0.action != action }
                service.change { $0.archiveMenu.order = action == .compress ? reordered + others : others + reordered }
            }
        }
    }
}
#endif
