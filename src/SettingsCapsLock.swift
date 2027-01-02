#if canImport(Sparkle)
import SwiftUI
import UniformTypeIdentifiers

struct CapsLockSettings: View {
    @ObservedObject var model: CapsLockController
    let tab: CapsLockTab

    private func key(_ action: String) -> String {
        keyName(model.profile?.settings.keys[action] ?? action)
    }

    var body: some View {
        switch tab {
        case .shortcuts:
            if model.profile != nil {
                CapsLockShortcuts(model: model).disabled(model.busy)
            } else if !model.busy {
                Section("Karabiner-Elements") {
                    Text("快捷键需要 Karabiner-Elements 16 或更新版本。窗口和亮度偏好可单独设置。")
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.pqrs.Karabiner-Elements.Settings") {
                        Button("打开 Karabiner-Elements") { NSWorkspace.shared.open(url) }
                    } else {
                        Link("获取 Karabiner-Elements", destination: URL(string: "https://karabiner-elements.pqrs.org/")!)
                    }
                }
            }
        case .window:
            Section {
                HStack {
                    Label(model.trusted ? "已允许 Dog 控制窗口" : "需要窗口控制权限",
                          systemImage: model.trusted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(model.trusted ? Color.green : Color.secondary)
                    Spacer()
                    Button("打开系统设置…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
            }
            CapsLockWindowSettings(resizeKey: key("r"), tileKey: key("g"))
        case .brightness:
            CapsLockBrightnessSettings(downKey: key("f1"), upKey: key("f2"))
        }
    }
}

// Keep the active profile and write action visible even while editing the last group.
struct CapsLockRuleBar: View {
    @ObservedObject var model: CapsLockController
    @State private var confirmReload = false
    @State private var confirmReplace = false

    private var status: String {
        if model.busy { return "正在处理规则…" }
        if model.error != nil { return model.changed ? "已保留草稿，请检查同步结果" : "请重新载入配置" }
        if model.changed { return "有未应用的更改" }
        switch model.profile?.status {
        case .missing: return "尚未安装 Dog 规则"
        case .outdated: return "Dog 规则需要更新"
        case .current: return "Dog 规则已同步"
        case nil: return "未载入配置"
        }
    }

    private func apply() {
        if model.profile?.status == .outdated { confirmReplace = true }
        else { model.apply() }
    }

    var body: some View {
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.profile.map { "Karabiner · " + $0.profile } ?? "Karabiner-Elements")
                        .lineLimit(1).truncationMode(.middle).help(model.profile?.profile ?? "")
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if model.busy { ProgressView().controlSize(.small) }
                Button {
                    if model.changed { confirmReload = true } else { model.refresh() }
                } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("重新载入配置").help("重新载入当前 Karabiner 配置")
                    .alert("重新载入当前配置？", isPresented: $confirmReload) {
                        Button("取消", role: .cancel) {}
                        Button("放弃更改并重新载入", role: .destructive) { model.refresh(discard: true) }
                    } message: { Text("尚未应用的快捷键更改将被丢弃。") }
                if model.profile != nil {
                    if model.changed {
                        Button("撤销更改", action: model.discardChanges)
                        Button("应用到当前配置", action: apply).buttonStyle(.borderedProminent)
                    } else {
                        Button("同步规则", action: apply)
                    }
                }
            }.fixedSize(horizontal: false, vertical: true).disabled(model.busy)
        }.padding(.horizontal, 20).padding(.vertical, 12)
        .alert("更新当前配置中的 Dog 规则？", isPresented: $confirmReplace) {
            Button("取消", role: .cancel) {}
            Button("更新规则", action: model.apply)
        } message: {
            Text("手动添加到 Dog 规则中的其他条件可能会被覆盖。写入前会备份原配置，其他应用的规则保持不变。")
        }
    }
}

private struct CapsLockShortcuts: View {
    @ObservedObject var model: CapsLockController
    @State private var editing: ShortcutAction?
    @State private var reset = false

    var body: some View {
        Section {
            Toggle("启用 CapsLock 组合键", isOn: $model.draft.enabled)
            Picker("单按 CapsLock", selection: $model.draft.alone) {
                Text("无操作").tag("none")
                Text("发送 Esc").tag("escape")
                Text("切换大写锁定").tag("caps_lock")
            }.disabled(!model.draft.enabled)
        } footer: {
            Text(model.draft.enabled
                 ? "按住 CapsLock 搭配下列按键使用。点按键名可修改绑定，应用后仅更新当前 Karabiner 配置。"
                 : "应用后 Dog 将停止接管 CapsLock，并保留下方的快捷键设置。")
        }
        .sheet(item: $editing) { action in
            KeyChoice(action: action, current: model.draft.keys[action.id] ?? action.id, model: model)
        }

        Section("输入与导航") {
            row("切换大写锁定", ["escape"])
            row("移动光标", ["h", "j", "k", "l"], detail: "左、下、上、右")
            row("行首与行尾", ["u", "i"], group: "home")
            row("在下方换行", ["o"], group: "line")
        }.disabled(!model.draft.enabled)

        Section("窗口与显示器") {
            row("切换全屏", ["f"], group: "full")
            row("居中缩放", ["r"], group: "resize")
            row("平铺与恢复", ["g"], group: "tile")
            row("跨屏移动", ["n", "p", "1", "2", "3"], group: "move", detail: "下一屏、上一屏、第 1–3 屏")
            row("外接屏亮度", ["f1", "f2"], group: "display", detail: "降低、提高")
        }.disabled(!model.draft.enabled)

        ExcludedApplications(identifiers: $model.draft.excluded)
        Section {
            Toggle("记录大写锁定切换请求", isOn: $model.draft.log)
        } footer: {
            Text("仅记录切换请求的时间和触发方式，不记录输入内容。关闭后保留已有日志。")
        }
        HStack {
            Spacer()
            Button("恢复快捷键默认值…") { reset = true }
                .alert("恢复快捷键默认值？", isPresented: $reset) {
                    Button("取消", role: .cancel) {}
                    Button("恢复默认值", role: .destructive) { model.draft.reset() }
                } message: {
                    Text("恢复默认按键、开关和单按行为，清空排除列表。点「应用到当前配置」后生效。")
                }
        }
    }

    private func row(_ title: String, _ actions: [String], group: String? = nil, detail: String? = nil) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            ForEach(actions, id: \.self) { id in
                let action = ShortcutAction(id: id)
                let label = keyName(model.draft.keys[id] ?? id)
                Button { editing = action } label: {
                    Text(label).font(.callout.monospaced()).lineLimit(1).frame(minWidth: 12)
                }
                .fixedSize().accessibilityLabel("修改键位：" + action.title)
                .accessibilityValue(label).help(action.title + " · CapsLock + " + label)
            }
            if let group {
                Toggle(title, isOn: Binding(get: { model.draft.groups[group] ?? true },
                                            set: { model.draft.groups[group] = $0 }))
                    .labelsHidden().accessibilityLabel(title).padding(.leading, 6)
            } else {
                Text("随总开关").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ShortcutAction: Identifiable {
    let id: String
    var title: String {
        switch id {
        case "escape": return "切换大写锁定"
        case "h": return "向左移动光标"
        case "j": return "向下移动光标"
        case "k": return "向上移动光标"
        case "l": return "向右移动光标"
        case "u": return "跳到行首"
        case "i": return "跳到行尾"
        case "o": return "在下方换行"
        case "f": return "切换全屏"
        case "r": return "居中缩放"
        case "g": return "平铺与恢复"
        case "n": return "移到下一个屏幕"
        case "p": return "移到上一个屏幕"
        case "f1": return "降低亮度"
        case "f2": return "提高亮度"
        default: return "移到第 \(id) 个屏幕"
        }
    }
}

private let keySymbols = [
    "escape": "Esc", "tab": "Tab", "spacebar": "空格", "return_or_enter": "↩",
    "delete_or_backspace": "⌫", "delete_forward": "⌦", "left_arrow": "←", "down_arrow": "↓",
    "right_arrow": "→", "up_arrow": "↑", "home": "Home", "end": "End", "page_up": "PgUp",
    "page_down": "PgDn", "hyphen": "-", "equal_sign": "=", "open_bracket": "[", "close_bracket": "]",
    "backslash": "\\", "semicolon": ";", "quote": "'", "grave_accent_and_tilde": "`",
    "comma": ",", "period": ".", "slash": "/", "asterisk": "*", "plus": "+", "enter": "↩"
]

private func keyName(_ code: String) -> String {
    if code.hasPrefix("keypad_") { return "⌨" + keyName(String(code.dropFirst(7))) }
    return keySymbols[code] ?? code.uppercased()
}

private struct KeyChoice: View {
    let action: ShortcutAction
    @State var current: String
    @ObservedObject var model: CapsLockController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let previous = model.draft.keys[action.id] ?? action.id
        let other = model.draft.keys.first { $0.key != action.id && $0.value == current }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(action.title).font(.headline)
                Spacer()
                Text("CapsLock + " + keyName(current)).monospaced()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 12), spacing: 5) {
                ForEach(model.profile?.supportedKeys ?? [], id: \.self) { code in
                    let used = model.draft.keys.first { $0.value == code }
                    Button { current = code } label: {
                        Text(keyName(code)).lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 26)
                            .foregroundStyle(current == code ? Color.white : Color.primary)
                            .background(current == code ? Color.accentColor : Color(nsColor: .controlBackgroundColor),
                                        in: RoundedRectangle(cornerRadius: 5))
                            .overlay(alignment: .bottom) {
                                if used != nil && current != code {
                                    Circle().fill(.secondary).frame(width: 3, height: 3).padding(.bottom, 2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(used.map { ShortcutAction(id: $0.key).title } ?? code)
                    .accessibilityAddTraits(current == code ? .isSelected : [])
                }
            }
            if let other {
                Text("已分配给「\(ShortcutAction(id: other.key).title)」，交换后该操作改用 \(keyName(previous))。")
            } else {
                Text("圆点表示已有绑定，⌨ 表示数字小键盘。").foregroundStyle(.secondary)
            }
            HStack {
                Button("默认键位") { current = action.id }.disabled(current == action.id)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(other == nil ? "确定" : "交换键位") {
                    model.draft.assign(current, to: action.id)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(current == previous)
            }
        }.padding(20).frame(width: 576)
    }
}

private struct ExcludedApplications: View {
    @Binding var identifiers: [String]
    @State private var issue: String?

    var body: some View {
        Section {
            ForEach(identifiers, id: \.self) { id in
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                HStack {
                    if let url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24)
                    }
                    VStack(alignment: .leading) {
                        if let url { Text(url.deletingPathExtension().lastPathComponent) }
                        Text(id).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button {
                        identifiers.removeAll { $0 == id }
                        issue = nil
                    } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel("移除 " + id)
                }
            }
            if let issue { Text(issue).foregroundStyle(.red) }
            Button("添加应用…", action: choose)
        } header: {
            Text("排除的应用")
        } footer: {
            Text("在这些应用中，CapsLock 保持原有行为。")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        issue = nil
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, id.utf8.count <= 255,
                  id.range(of: #"^[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)*$"#, options: .regularExpression) != nil else {
                issue = "无法识别应用标识符：" + url.lastPathComponent
                continue
            }
            if identifiers.contains(id) { continue }
            guard identifiers.count < 100 else { issue = "最多可排除 100 个应用。"; break }
            identifiers.append(id)
        }
    }
}
#endif
