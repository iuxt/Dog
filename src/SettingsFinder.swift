#if canImport(Sparkle)
import FinderSync
import SwiftUI
import UniformTypeIdentifiers

struct FinderActionToggle: View {
    @ObservedObject var service: FinderService
    let action: FinderAction

    var body: some View {
        Toggle(action.label.title, isOn: Binding(
            get: { !service.config.disabled.contains(action) },
            set: { on in
                service.change {
                    if on { $0.disabled.remove(action) } else { $0.disabled.insert(action) }
                }
            }
        )).accessibilityLabel(action.label.title).disabled(!service.configurationLoaded)
    }
}

struct FinderSettings: View {
    @ObservedObject var service: FinderService
    @State private var confirmReset = false

    private func binding<Value>(_ key: WritableKeyPath<FinderConfiguration, Value>) -> Binding<Value> {
        Binding(get: { service.config[keyPath: key] },
                set: { value in service.change { $0[keyPath: key] = value } })
    }

    var body: some View {
        Section {
            HStack {
                Label(service.enabled ? "访达扩展已启用" : "访达扩展未启用",
                      systemImage: service.enabled ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(service.enabled ? Color.green : Color.secondary)
                Spacer()
                Button("管理扩展…") { FIFinderSyncController.showExtensionManagementInterface() }
            }
            if let issue = service.issue {
                Text(issue).foregroundStyle(.red)
                HStack {
                    Button("重新载入") { service.reload() }
                    if !service.configurationLoaded {
                        Button("备份并重置…") { confirmReset = true }
                    }
                }
                .alert("备份并重置右键菜单？", isPresented: $confirmReset) {
                    Button("取消", role: .cancel) {}
                    Button("备份并重置", role: .destructive) {
                        do { try service.resetAfterBackup() } catch { service.report(error) }
                    }
                } message: {
                    Text("原配置将备份到 Finder 目录下的 menu-*.json.bak。菜单会恢复默认设置，已保存的模板文件会保留。")
                }
            } else if !service.enabled {
                Text("请在系统设置中启用 Dog 的访达扩展，然后在访达或桌面点按右键。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("显示方式", selection: binding(\.grouped)) {
                Text("独立菜单项").tag(false)
                Text("收纳到 Dog 子菜单").tag(true)
            }
            .disabled(!service.configurationLoaded)
            Toggle("显示菜单图标", isOn: binding(\.icons)).disabled(!service.configurationLoaded)
        }
        .onAppear { service.refresh() }
        .sheet(isPresented: $service.showTemplates) { TemplateList(service: service) }

        Section {
            ForEach(service.config.order) { action in
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        .draggable("dog.action." + action.rawValue).help("拖动以排序")
                    Image(systemName: action.label.icon).frame(width: 18).foregroundStyle(.secondary)
                    Text(action.label.title)
                    Spacer()
                    switch action {
                    case .newFile:
                        Button("管理模板…") { service.showTemplates = true }
                    case .terminal:
                        AppChoice(service: service, selection: binding(\.terminal), options: FinderApp.terminals)
                    case .editor:
                        AppChoice(service: service, selection: binding(\.editor), options: FinderApp.editors)
                    default: EmptyView()
                    }
                    FinderActionToggle(service: service, action: action).labelsHidden()
                }
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { values, _ in
                    guard let from = service.config.order.firstIndex(where: { "dog.action." + $0.rawValue == values.first }),
                          let to = service.config.order.firstIndex(of: action) else { return false }
                    move(from, to)
                    return true
                }
                .contextMenu {
                    if let index = service.config.order.firstIndex(of: action) {
                        Button("上移") { move(index, index - 1) }.disabled(index == 0)
                        Button("下移") { move(index, index + 1) }.disabled(index + 1 == service.config.order.count)
                    }
                }
            }
        } header: {
            Text("菜单项目")
        } footer: {
            Text("拖动左侧手柄调整顺序。访达只显示适用于当前选择的操作。按 ⇧⌘. 可在访达中显示隐藏项目。")
        }
        .disabled(!service.configurationLoaded)
    }

    private func move(_ from: Int, _ to: Int) {
        service.change { config in
            let item = config.order.remove(at: from)
            config.order.insert(item, at: to)
        }
    }
}

private struct AppChoice: View {
    @ObservedObject var service: FinderService
    @Binding var selection: FinderApp
    let options: [FinderApp]

    var body: some View {
        Menu {
            ForEach(options, id: \.identifier) { app in
                let installed = app.url != nil
                Button { selection = app } label: {
                    Text(app.name + (installed ? "" : "（未安装）"))
                    if app == selection { Image(systemName: "checkmark") }
                }.disabled(!installed)
            }
            Divider()
            Button("选择其他应用…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.applicationBundle]
                panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
                guard panel.runModal() == .OK, let url = panel.url else { return }
                guard let identifier = Bundle(url: url)?.bundleIdentifier else {
                    service.report(FinderError("无法识别此应用。"))
                    return
                }
                selection = FinderApp(name: url.deletingPathExtension().lastPathComponent,
                                      identifier: identifier, path: url.path)
            }
        } label: {
            Text(selection.name).lineLimit(1)
        }.frame(width: 148, alignment: .trailing)
    }
}

private struct TemplateList: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var service: FinderService
    @State private var editing: FinderTemplate?
    @State private var removing: FinderTemplate?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建文件模板").font(.title2.bold())
            Text("拖动模板调整顺序。导入时会单独保存文件副本。").foregroundStyle(.secondary)
            List {
                ForEach(service.config.templates) { template in
                    HStack {
                        Image(systemName: template.imported ? "doc.fill" : "doc.text")
                            .foregroundStyle(.secondary)
                        Text(template.title).lineLimit(1)
                        Spacer()
                        Text(template.filename).foregroundStyle(.secondary).lineLimit(1)
                        Button("编辑") { editing = template }
                        Button { removing = template } label: { Image(systemName: "trash") }
                            .accessibilityLabel("删除" + template.title)
                    }.padding(.vertical, 4)
                }
                .onMove { offsets, target in
                    service.change { $0.templates.move(fromOffsets: offsets, toOffset: target) }
                }
            }.listStyle(.inset).border(.quaternary)
            HStack {
                Button("添加模板…") { editing = FinderTemplate(title: "", filename: "未命名.txt") }
                Button("导入文件…") {
                    let panel = NSOpenPanel()
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    let template = FinderTemplate(title: url.deletingPathExtension().lastPathComponent,
                                                  filename: url.lastPathComponent, content: .imported)
                    do { try service.store(template, replacing: nil, text: "", source: url) }
                    catch { service.report(error) }
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 530, height: 420)
        .sheet(item: $editing) { TemplateEditor(service: service, template: $0) }
        .alert("删除模板「\(removing?.title ?? "")」？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { template in
            Button("删除", role: .destructive) { service.delete(template.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("不会删除导入的原始文件或已创建的文件。") }
    }
}

private struct TemplateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var service: FinderService
    @State var template: FinderTemplate
    @State private var text: String?
    @State private var problem: String?
    private var existing: Bool { service.config.templates.contains { $0.id == template.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing ? "编辑模板" : "添加模板").font(.title2.bold())
            Grid(alignment: .leading) {
                GridRow { Text("模板名称"); TextField("例如 Python 脚本", text: $template.title) }
                GridRow { Text("默认文件名"); TextField("例如 main.py", text: $template.filename) }
            }
            if template.imported {
                Text("创建文件时将原样复制已导入的内容。").foregroundStyle(.secondary)
            } else {
                Text("文件内容").foregroundStyle(.secondary)
                TextEditor(text: Binding(get: { text ?? "" }, set: { text = $0 }))
                    .disabled(text == nil).font(.system(.body, design: .monospaced))
                    .frame(height: 180).border(.quaternary)
            }
            if let problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try service.store(template, replacing: existing ? template.id : nil, text: text,
                                          source: template.imported ? service.location.contentURL(template.id) : nil)
                        dismiss()
                    } catch { problem = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(!template.valid || text == nil)
            }
        }.padding(22).frame(width: 470)
        .onAppear {
            guard text == nil else { return }
            do { text = try service.location.templateText(template) }
            catch { problem = error.localizedDescription }
        }
    }
}
#endif
