import SwiftUI

struct ArchiveItemSummary: Sendable {
    var files = 0
    var folders = 0
    var size: Int64? = 0
    var packed: Int64? = 0
    var encrypted = false

    init(_ selection: [ArchiveEntry], in entries: [ArchiveEntry]) {
        let roots = Set(selection.map(\.normalizedPath))
        let hasFolder = selection.contains(where: \.isDirectory)
        let folder = hasFolder && roots.count == 1 ? roots.first : nil
        let prefix = folder.map { $0 + "/" }
        for item in hasFolder ? entries : selection {
            if let folder, let prefix {
                let path = item.normalizedPath
                guard path == folder || path.hasPrefix(prefix) else { continue }
            } else if hasFolder {
                var path = item.normalizedPath
                while !roots.contains(path), let slash = path.lastIndex(of: "/") { path.removeSubrange(slash...) }
                guard roots.contains(path) else { continue }
            }
            encrypted = encrypted || item.encrypted
            if item.isDirectory { folders += 1; continue }
            files += 1
            size = Self.add(size, item.size)
            packed = Self.add(packed, item.packedSize)
        }
    }

    static func calculate(_ selection: [ArchiveEntry], in entries: [ArchiveEntry]) async -> Self {
        Self(selection, in: entries)
    }

    private static func add(_ a: Int64?, _ b: Int64?) -> Int64? {
        guard let a, let b, b >= 0 else { return nil }
        let result = a.addingReportingOverflow(b)
        return result.overflow ? nil : result.partialValue
    }

    var ratio: String {
        guard let size, size > 0, let packed else { return "—" }
        return (Double(packed) / Double(size)).formatted(.percent.precision(.fractionLength(1)))
    }

    var counts: String {
        String(format: "%lld 个文件，%lld 个文件夹", Int64(files), Int64(folders))
    }
}

enum ArchiveItemDialog: Identifiable {
    case info([ArchiveEntry]), delete([ArchiveEntry]), rename(ArchiveEntry), replace(ArchiveEntry, URL)

    var id: String {
        switch self {
        case .info: "info"
        case .delete: "delete"
        case .rename: "rename"
        case .replace: "replace"
        }
    }
}

struct ArchiveItemSheet: View {
    @ObservedObject var model: ArchiveBrowserModel
    let dialog: ArchiveItemDialog
    @Environment(\.dismiss) private var dismiss
    @State private var summary: ArchiveItemSummary?
    @State private var name = ""
    @State private var renameError: String?
    @State private var backup = false
    @FocusState private var renameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch dialog {
            case .info(let items):
                info(items)
            case .delete(let items):
                let title = items.count == 1
                    ? String(format: "从压缩包中删除“%@”？", items[0].name)
                    : String(format: "从压缩包中删除 %lld 个项目？", Int64(items.count))
                let details = String(format: "压缩包：%@", model.url.lastPathComponent)
                    + "\n" + (summary?.counts ?? "…") + "\n" + items.prefix(4).map(\.normalizedPath).joined(separator: "\n")
                    + (items.count > 4 ? "\n…" : "")
                confirmation(title, details: details, button: "删除", change: .delete(items), ready: summary != nil)
            case .replace(let entry, let file):
                let title = String(format: "替换压缩包中的“%@”？", entry.name)
                let details = file.path + "\n→ " + model.url.lastPathComponent + "/" + entry.normalizedPath
                confirmation(title, details: details, button: "替换", change: .replace(entry, file))
            case .rename(let entry):
                Label("重命名", systemImage: "pencil").font(.title3.weight(.semibold))
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: entry.normalizedPath).foregroundStyle(.secondary)
                        .lineLimit(3).truncationMode(.middle).help(entry.normalizedPath)
                    TextField("名称", text: $name).focused($renameFocused)
                        .modifier(ToolFieldStyle(invalid: renameError != nil))
                        .accessibilityHint(renameError ?? "")
                        .onAppear { name = entry.name; renameFocused = true }
                        .onChange(of: name) { value in
                            renameError = ArchiveEditor.validName(value) ? nil : ArchiveEditor.Failure.invalidName.localizedDescription
                        }
                    if let renameError { ToolFieldError(renameError) }
                }
                .padding(.vertical, 14)
                .modifier(ToolGlassGroup())
                HStack(spacing: 10) {
                    Spacer()
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).modifier(ToolGlassButton())
                    Button("重命名") {
                        if model.hasRenameConflict(entry, name: name) {
                            renameError = ArchiveEditor.Failure.conflict.localizedDescription
                            renameFocused = true
                            return
                        }
                        model.edit(.rename(entry, name))
                        dismiss()
                    }
                    .disabled(!model.canEdit || renameError != nil || name == entry.name)
                    .keyboardShortcut(.defaultAction)
                    .modifier(ToolGlassButton(prominent: true))
                }
                .controlSize(.large)
            }
        }
        .padding(22)
        .frame(width: 430)
        .onChange(of: model.outline.id) { _ in dismiss() }
        .onChange(of: model.selectedIDs) { _ in dismiss() }
        .task(id: model.checkingEditability) {
            // A folder can cover the whole archive. Keep cancellation and the
            // pending summary tied to this particular sheet and selection.
            switch dialog {
            case .delete, .info:
                let result = await ArchiveItemSummary.calculate(model.selectedEntries, in: model.entries)
                if !Task.isCancelled { summary = result }
            default: break
            }
        }
    }

    @ViewBuilder private func info(_ items: [ArchiveEntry]) -> some View {
        if let summary {
            let entry = items.count == 1 ? items.first : nil
            Label(entry?.name ?? summary.counts, systemImage: "info.circle")
                .font(.title3.weight(.semibold)).lineLimit(3).truncationMode(.middle).help(entry?.name ?? summary.counts)
            if entry?.isDirectory == true { Text(summary.counts).foregroundStyle(.secondary) }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                if let entry {
                    row("包内路径", entry.normalizedPath)
                    if let date = entry.modifiedDate { row("修改时间", date.formatted()) }
                    if let date = entry.createdDate { row("创建时间", date.formatted()) }
                }
                row("大小", size(summary.size))
                row("压缩后大小", model.checkingEditability ? "…" : size(summary.packed))
                row("压缩率", model.checkingEditability ? "…" : summary.ratio)
                row("已加密", model.checkingEditability ? "…" : (summary.encrypted ? "是" : "否"))
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14)
            .modifier(ToolGlassGroup())
        } else {
            ProgressView().controlSize(.small)
        }
        HStack {
            Spacer()
            Button("关闭") { dismiss() }.keyboardShortcut(.defaultAction)
                .modifier(ToolGlassButton(prominent: true)).controlSize(.large)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).fixedSize().gridColumnAlignment(.trailing)
            Text(verbatim: value).lineLimit(4).truncationMode(.middle).help(value)
        }
    }

    private func size(_ value: Int64?) -> String {
        value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
    }

    @ViewBuilder private func confirmation(_ title: String, details: String, button: String,
                                           change: ArchiveEditor.Change, ready: Bool = true) -> some View {
        Label(title, systemImage: "exclamationmark.triangle.fill")
            .font(.title3.weight(.semibold)).lineLimit(4).truncationMode(.middle).help(title)
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: details).textSelection(.enabled).lineLimit(10).truncationMode(.middle).help(details)
            Text("此操作无法撤销，已解压的副本不受影响。").foregroundStyle(.secondary)
            Divider()
            Toggle("保留原始压缩包的备份", isOn: $backup).toggleStyle(.checkbox)
        }
        .padding(.vertical, 14)
        .modifier(ToolGlassGroup())
        HStack(spacing: 10) {
            Spacer()
            Button("取消") { dismiss() }.keyboardShortcut(.defaultAction).modifier(ToolGlassButton(prominent: true))
            Button(button, role: .destructive) {
                model.edit(change, backup: backup)
                dismiss()
            }
            .disabled(!model.canEdit || !ready)
            .modifier(ToolGlassButton())
        }
        .controlSize(.large)
    }
}
