#if canImport(Sparkle)
import ServiceManagement
import SwiftUI

// Add tool pages as cases with a symbol and a detail view. Only the three
// app-wide pages belong in the first group.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "常规", updates = "软件更新", about = "关于 Dog"
    case finder = "右键菜单", archive = "压缩与解压", pgp = "OpenPGP"

    static let primary: [Self] = [.general, .updates, .about]
    static let tools = allCases.filter { !primary.contains($0) }
    var id: Self { self }
    var icon: (String, Color) {
        switch self {
        case .finder: return ("cursorarrow.click.2", .teal)
        case .archive: return ("archivebox.fill", .orange)
        case .pgp: return ("lock.shield.fill", .purple)
        case .general: return ("gearshape.fill", .gray)
        case .updates: return ("arrow.triangle.2.circlepath", .blue)
        case .about: return ("info.circle", .indigo)
        }
    }

    var row: some View {
        HStack(spacing: 9) {
            Image(systemName: icon.0).font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white).frame(width: 23, height: 23).accessibilityHidden(true)
                .background(icon.1.gradient, in: RoundedRectangle(cornerRadius: 6))
            Text(rawValue)
        }.padding(.vertical, 3).tag(self)
    }
}

enum SettingsArtwork {
    static let menuIcon = image("DogMenuTemplate")
    static let lake = image("Lake")

    private static func image(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "svg").flatMap(NSImage.init(contentsOf:))
    }
}

struct SettingsView: View {
    @ObservedObject var settings: SettingsController
    @ObservedObject var updates: DogUpdates
    private enum NotesLoad {
        case loading, loaded(ReleaseNotes.Summary), failed
    }
    @State private var currentNotes = NotesLoad.loading
    @State private var showingNotices = false
    @State private var columns: NavigationSplitViewVisibility = .all

    private func logo(_ size: CGFloat) -> some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: size, height: size)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    logo(58)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dog").font(.title2.bold())
                        Text("版本 " + dogVersion).font(.callout).foregroundStyle(.secondary)
                    }
                }.padding(.leading, 13).padding(.top, 6)
                List(selection: $settings.page) {
                    ForEach(SettingsPage.primary) { $0.row }
                    if !SettingsPage.tools.isEmpty {
                        Section("工具") { ForEach(SettingsPage.tools) { $0.row } }
                    }
                }.listStyle(.sidebar)
            }.navigationSplitViewColumnWidth(min: 190, ideal: 212, max: 265)
        } detail: {
            Group {
                switch settings.page {
                case .finder:
                    toolPage($settings.finderTab) {
                        switch settings.finderTab {
                        case .display: FinderDisplaySettings(service: settings.finder)
                        case .menu:
                            FinderMenuSettings(service: settings.finder) { settings.finderTab = .templates }
                        case .templates: FinderTemplateSettings(service: settings.finder)
                        }
                    }
                case .archive:
                    toolPage($settings.archiveTab) {
                        switch settings.archiveTab {
                        case .preferences: ArchivePreferences()
                        case .shortcuts:
                            ArchiveShortcuts(service: settings.finder) { settings.showFinder(.menu) }
                        case .associations: FileAssociations(model: settings.archiveAssociations)
                        }
                    }
                case .pgp:
                    toolPage($settings.pgpTab) {
                        switch settings.pgpTab {
                        case .keys: PGPKeySettings(manager: settings.pgpKeys)
                        case .encryption:
                            PGPEncryptionSettings()
                            PGPFinderSetting(service: settings.finder) { settings.showFinder(.menu) }
                        case .associations: FileAssociations(model: settings.pgpAssociations)
                        }
                    }
                case .general: Form { general }
                case .updates: Form { softwareUpdates }
                case .about: Form { about }
                }
            }
            .formStyle(.grouped).toggleStyle(.switch)
            .navigationTitle(settings.page.rawValue)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button {
                        columns = columns == .detailOnly ? .all : .detailOnly
                    } label: {
                        Label("切换侧边栏", systemImage: "sidebar.left")
                    }.help("切换侧边栏")
                }
                if settings.page == .archive || settings.page == .pgp {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            if settings.page == .archive {
                                Button("打开压缩包…") { FileTools.chooseArchive(.browse) }
                                Button("压缩文件或文件夹…") { FileTools.chooseArchive(.compress) }
                                Button("自动解压…") { FileTools.chooseArchive(.autoExtract) }
                                Button("解压到同名文件夹…") { FileTools.chooseArchive(.extract) }
                            } else {
                                ForEach(PGPAction.allCases, id: \.self) { action in
                                    Button(action.title) { FileTools.choosePGP(action) }
                                }
                            }
                        } label: {
                            Label("文件操作", systemImage: "folder").labelStyle(.titleAndIcon)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 740, minHeight: 565)
    }

    // Keep the picker outside the scrolling form. Each tab starts at its own top.
    private func toolPage<T: CaseIterable & RawRepresentable & Hashable>(
        _ selection: Binding<T>, @ViewBuilder content: () -> some View
    ) -> some View where T.RawValue == String, T.AllCases: RandomAccessCollection {
        VStack(spacing: 0) {
            Picker(settings.page.rawValue, selection: selection) {
                ForEach(T.allCases, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .frame(maxWidth: 330).padding(.horizontal).padding(.top, 12)
            Form { content() }.id(selection.wrappedValue)
        }
    }

    @ViewBuilder private var general: some View {
        MenuPreview(settings: settings, updates: updates)
            .clipShape(RoundedRectangle(cornerRadius: 15)).listRowInsets(EdgeInsets())
        Section("启动与显示") {
            if settings.loginStatus == .requiresApproval {
                LabeledContent("登录时启动 Dog") {
                    Text("待批准，当前不会自动启动").foregroundStyle(.secondary)
                    Button("取消注册") { settings.setLoginEnabled(false) }
                }
            } else {
                Toggle(isOn: Binding(get: { settings.loginEnabled }, set: settings.setLoginEnabled)) {
                    Text("登录时启动 Dog")
                    Text("登录 Mac 后自动在后台运行。")
                }.accessibilityLabel("登录时启动 Dog")
            }
            if let error = settings.loginError {
                Text(error).foregroundStyle(.red)
            }
            if settings.loginStatus == .requiresApproval || settings.loginError != nil {
                Button("在系统设置中管理登录项…") { SMAppService.openSystemSettingsLoginItems() }
            }
            Toggle(isOn: $settings.showMenuBarIcon) {
                Text("在菜单栏显示 Dog")
                Text(settings.showMenuBarIcon ? "隐藏后，重新打开 Dog 即可进入设置。"
                     : "Dog 仍在后台运行。从「应用程序」打开 Dog 可返回设置。")
            }.accessibilityLabel("在菜单栏显示 Dog")
        }
    }

    private var status: some View {
        HStack(spacing: 12) {
            if case .checking = updates.state {
                ProgressView().controlSize(.small)
            } else {
                logo(48)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(updates.started ? updates.state.title : "更新服务不可用").fontWeight(.medium)
                if case .failed(let message) = updates.state {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let schedule = updates.automatic ? updates.frequency.title + "自动检查" : "仅手动检查"
                Text("版本 " + dogVersion + " · " + schedule).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("检查更新…", action: updates.check).disabled(!updates.canCheck)
        }.padding(.vertical, 4)
    }

    @ViewBuilder private var softwareUpdates: some View {
        status
        if let release = updates.state.release {
            Section("Dog \(release.version) 更新日志") {
                notes(release.summary)
            }
        }
        Section("自动更新") {
            Toggle("自动检查更新", isOn: $updates.automatic)
            Picker("检查频率", selection: $updates.frequency) {
                ForEach(UpdateFrequency.allCases, id: \.self) { Text($0.title).tag($0) }
            }.disabled(!updates.automatic)
            Toggle(isOn: $updates.downloads) {
                Text("自动下载并安装")
                Text("下载完成后，在退出 Dog 时安装。")
            }.accessibilityLabel("自动下载并安装").disabled(!updates.automatic)
        }.disabled(!updates.started)
        installedReleaseNotes
    }

    @ViewBuilder private func notes(_ summary: ReleaseNotes.Summary) -> some View {
        Text(summary.content).lineSpacing(4).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        if let url = summary.history { Link("完整提交记录", destination: url) }
    }

    @ViewBuilder private var about: some View {
        VStack(spacing: 6) {
            logo(94)
            Text("Dog").font(.title.bold())
            Text("版本 " + dogVersion).foregroundStyle(.secondary)
            Text("macOS 轻量工具集").foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 8)
        LabeledContent {
            Button("查看更新日志") { settings.page = .updates }
        } label: {
            Label("软件更新", systemImage: "arrow.triangle.2.circlepath")
        }
        LabeledContent {
            Button("查看声明") { showingNotices = true }
        } label: {
            Label("开源许可", systemImage: "book")
        }
        .sheet(isPresented: $showingNotices) {
            VStack(alignment: .leading, spacing: 16) {
                Text("第三方软件声明").font(.headline)
                ScrollView {
                    if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
                       let text = try? String(contentsOf: url, encoding: .utf8) {
                        Text(verbatim: text).textSelection(.enabled)
                    } else {
                        Text("无法读取第三方软件声明。")
                    }
                }
                HStack {
                    Spacer()
                    Button("完成") { showingNotices = false }.keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 530, height: 420)
        }
    }

    private var installedReleaseNotes: some View {
        Section(dogVersion + " 更新日志") {
            switch currentNotes {
            case .loaded(let summary):
                notes(summary)
            case .failed:
                HStack {
                    Text("暂时无法载入更新日志。").foregroundStyle(.secondary)
                    Spacer()
                    Button("重试") { currentNotes = .loading }
                }
            case .loading:
                ProgressView("正在载入更新日志…").controlSize(.small)
                    .task {
                        let tag = "v" + dogVersion
                        let body = await ReleaseNotes.fetch(tag: tag)
                        guard !Task.isCancelled else { return }
                        currentNotes = body.map { .loaded(ReleaseNotes.Summary($0, tag: tag)) } ?? .failed
                    }
            }
            if let url = URL(string: "\(repository)/releases/tag/v\(dogVersion)") {
                Link("在 GitHub 上查看完整发布说明", destination: url)
            }
        }
    }
}

private struct PGPFinderSetting: View {
    @ObservedObject var service: FinderService
    let manageMenu: () -> Void

    var body: some View {
        Section("访达右键菜单") {
            LabeledContent {
                Button("管理菜单项目…", action: manageMenu)
            } label: {
                Text("OpenPGP")
                if service.configurationLoaded {
                    Text(service.config.disabled.contains(.pgp) ? "已关闭" : "已启用")
                } else {
                    Text("菜单配置未载入")
                }
            }
        }
    }
}

private struct MenuPreview: View {
    @ObservedObject var settings: SettingsController
    @ObservedObject var updates: DogUpdates
    @State private var expanded = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let lake = SettingsArtwork.lake {
                Image(nsImage: lake).resizable().accessibilityHidden(true)
            } else {
                Rectangle().fill(Color.blue.gradient)
            }
            HStack(spacing: 12) {
                Image(systemName: "apple.logo")
                Text("访达").fontWeight(.semibold)
                Text("文件")
                Text("编辑")
                Spacer()
                if settings.showMenuBarIcon {
                    Button { expanded.toggle() } label: {
                        Image(nsImage: SettingsArtwork.menuIcon ?? NSApp.applicationIconImage).renderingMode(.template).resizable().frame(width: 17, height: 17)
                            .foregroundStyle(expanded ? Color.white : Color.primary)
                            .frame(width: 34, height: 23)
                            .background(expanded ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).accessibilityLabel("Dog 菜单")
                }
                Image(systemName: "battery.100percent")
                Image(systemName: "wifi")
                Text(Date(), style: .time)
            }.font(.callout).padding(.horizontal, 14).frame(height: 28).background(.thinMaterial)
            if settings.showMenuBarIcon && expanded {
                VStack(alignment: .leading, spacing: 9) {
                    Button { FileTools.chooseArchive(.browse) } label: { Label("打开压缩包…", systemImage: "doc.zipper") }
                    Button { FileTools.choosePGP(.decrypt) } label: { Label("OpenPGP 解密…", systemImage: "lock.open") }
                    Divider()
                    Button { expanded = false } label: { Label("设置…", systemImage: "gearshape") }
                    Button(action: updates.check) { Label("检查更新…", systemImage: "arrow.triangle.2.circlepath") }
                        .disabled(!updates.canCheck)
                }.buttonStyle(.plain).font(.callout).padding(11).frame(width: 158)
                    .modifier(MenuMaterial()).padding(.trailing, 88).padding(.top, 32)
            }
        }
        .frame(height: 172)
        .onChange(of: settings.showMenuBarIcon) { expanded = $0 }
    }
}

private struct MenuMaterial: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 15))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
        }
    }
}
#endif
