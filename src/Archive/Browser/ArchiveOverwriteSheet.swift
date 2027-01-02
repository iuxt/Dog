import SwiftUI
import UniformTypeIdentifiers

struct ArchiveOverwriteSheet: View {
    @ObservedObject var model: ArchiveBrowserModel
    let request: ArchiveOverwriteRequest
    @State private var backup = false

    private typealias Conflict = ArchiveOverwriteRequest.Conflict
    private var first: Conflict { request.conflicts[0] }
    private var multiple: Bool { request.conflicts.count > 1 }
    private var rename: String? {
        if case .rename(_, let name) = request.change { return name }
        return nil
    }

    private var title: String {
        if multiple {
            let files = request.conflicts.allSatisfy { !$0.original.isDirectory && !$0.incoming.isDirectory }
            return "要覆盖压缩包中的 \(request.conflicts.count) 个同名" + (files ? "文件吗？" : "项目吗？")
        }
        let item = first.original
        if item.isDirectory { return "要覆盖整个“\(item.name)”文件夹吗？" }
        if rename != nil { return "已有“\(item.name)”，要覆盖吗？" }
        return "要覆盖压缩包中的“\(item.name)”吗？"
    }

    private var warning: String {
        var lines = [String]()
        if request.addedCount > 0 { lines.append("另有 \(request.addedCount) 个新项目将一并添加。") }
        if request.conflicts.contains(where: { $0.original.isDirectory }) {
            let removed = request.conflicts.reduce(0) { $0 + $1.removedFiles }
            if !multiple && !first.incoming.isDirectory {
                lines.append("文件将替换整个文件夹，其中的 \(removed) 个文件会被删除。")
            } else if !multiple && removed > 0 && request.addedCount == 0 {
                return "覆盖会删除原文件夹独有的 \(removed) 个文件，且无法撤销。"
            } else {
                lines.append("同名文件夹将被整体替换。")
                if removed > 0 { lines.append("原文件夹独有的 \(removed) 个文件会被删除。") }
            }
        } else if !multiple && first.incoming.isDirectory {
            lines.append("文件夹将替换压缩包中的同名文件。")
        } else if rename != nil {
            lines.append("重命名后只保留新文件的内容。")
        } else if request.addedCount == 0 && !multiple {
            return "覆盖后无法撤销，已解压的副本不受影响。"
        }
        lines.append("覆盖无法撤销。")
        if multiple || request.addedCount > 0 { lines.append("\n点按“取消”将停止整批添加。") }
        return lines.joined()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor).font(.system(size: 21)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: title).font(.system(size: 17, weight: .semibold))
                        .lineLimit(3).truncationMode(.middle).help(title)
                    HStack(spacing: 6) {
                        Image(systemName: "doc.zipper").foregroundStyle(.orange)
                        Text(verbatim: model.url.lastPathComponent).help(model.url.path)
                        if !first.original.parent.isEmpty {
                            Image(systemName: "chevron.right").font(.system(size: 10))
                            Image(systemName: "folder.fill").foregroundStyle(.blue.gradient)
                            Text(verbatim: first.original.parent).help(first.original.parent)
                        }
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                if multiple {
                    batch
                } else {
                    comparison(first.original, files: first.originalFiles, incoming: false)
                    Divider()
                    comparison(first.incoming, files: first.incomingFiles, incoming: true)
                }
                Divider()
                Toggle("保留原始压缩包的备份", isOn: $backup).toggleStyle(.checkbox).padding(.vertical, 13)
            }
            .modifier(ToolGlassGroup())
            Text(verbatim: warning).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()
                Button(role: .cancel) { model.dialog = nil } label: {
                    Text("取消").frame(minWidth: 46, minHeight: 22)
                }
                .keyboardShortcut(.defaultAction).modifier(ToolGlassButton(prominent: true))
                Button(role: .destructive) {
                    model.confirmOverwrite(request, backup: backup)
                } label: {
                    Text(multiple ? "全部覆盖" : "覆盖").foregroundStyle(.red).frame(minWidth: 46, minHeight: 22)
                }
                .modifier(ToolGlassButton()).disabled(!model.canEdit)
            }
            .controlSize(.large)
        }
        .onExitCommand { model.dialog = nil }
    }

    private func icon(_ item: ArchiveEntry, size: CGFloat) -> some View {
        let ext = (item.name as NSString).pathExtension
        let type: UTType = item.isDirectory ? .folder : UTType(filenameExtension: ext) ?? .data
        return Image(nsImage: NSWorkspace.shared.icon(for: type))
            .resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }

    private func size(_ item: ArchiveEntry) -> String {
        ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
    }

    private func comparison(_ item: ArchiveEntry, files: Int, incoming: Bool) -> some View {
        let label = incoming ? "即将添加" : "压缩包内"
        let name = rename != nil ? item.name :
            (first.original.name == first.incoming.name ? label : label + " · " + item.name)
        var details = [String]()
        if let rename { details.append(incoming ? "将重命名为“\(rename)”" : "将被覆盖") }
        if item.isDirectory { details.append("\(files) 个文件") }
        else if rename == nil {
            if let date = item.modifiedDate { details.append("修改于 " + date.formatted(date: .abbreviated, time: .shortened)) }
            else { details.append("修改时间未知") }
        }
        let detail = details.joined(separator: " · ")
        return HStack(spacing: 12) {
            icon(item, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: name).font(.system(size: 14, weight: .medium))
                        .lineLimit(1).truncationMode(.middle).help(name)
                    Spacer(minLength: 4)
                    Text(size(item)).monospacedDigit().fixedSize()
                }
                Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).help(detail)
            }
        }
        .padding(.vertical, 12)
    }

    private var batch: some View {
        VStack(spacing: 0) {
            batchRow("文件名", old: "原大小", new: "新大小")
                .font(.system(size: 12)).foregroundStyle(.secondary).frame(height: 32)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(request.conflicts) { conflict in
                        let old = conflict.original, new = conflict.incoming
                        let mixed = old.isDirectory != new.isDirectory
                        let name = old.name == new.name ? old.name : old.name + " → " + new.name
                        let change = old.isDirectory ? "文件夹 → 文件" : "文件 → 文件夹"
                        HStack(spacing: 8) {
                            icon(old, size: 22)
                            batchRow(mixed ? name + "（" + change + "）" : name, old: size(old), new: size(new))
                        }
                        .frame(height: 39)
                        if conflict.id != request.conflicts.last?.id { Divider() }
                    }
                }
            }
            .frame(height: CGFloat(min(5, request.conflicts.count)) * 40)
        }
    }

    private func batchRow(_ name: String, old: String, new: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
            Spacer(minLength: 0)
            Text(old).frame(width: 74, alignment: .trailing)
            Text(new).frame(width: 74, alignment: .trailing)
        }
        .monospacedDigit()
    }
}
