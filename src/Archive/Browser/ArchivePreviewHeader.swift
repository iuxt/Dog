import SwiftUI
import UniformTypeIdentifiers

struct ArchivePreviewHeader: View {
    let entry: ArchiveEntry
    let preview: ArchivePreparedPreview?
    let mediaDetails: String?
    let canQuickLook: Bool
    let quickLook: () -> Void
    @State private var showingInfo = false

    private var details: [String] {
        let ext = (entry.name as NSString).pathExtension.split(whereSeparator: \.isNewline).joined(separator: " ").uppercased()
        if entry.isDirectory { return ["文件夹"] }
        if entry.isLink { return ["链接"] }
        switch preview?.content {
        case .image(let image):
            return [image.format.isEmpty ? "图像" : image.format + " 图像", "\(image.width) × \(image.height)"]
        case .text(let source, _):
            let kind = ext.isEmpty || ext == "TXT" ? "纯文本" : ext
            let rows = "\(source.lines.count) 行"
            return [kind, source.encoding, source.truncated ? "已读 \(rows)" : rows].compactMap { $0 }
        case .table(_, let source):
            // A quoted field can span several physical lines in the source.
            let label = source.truncated ? "原文已读" : "原文"
            return [ext, source.encoding, "\(label) \(source.lines.count) 行"].compactMap { $0 }
        case .media:
            let audio = UTType(filenameExtension: ext)?.conforms(to: .audio) == true
            return [ext + (audio ? " 音频" : " 视频"), mediaDetails].compactMap { $0 }.filter { !$0.isEmpty }
        case .pdf(let document):
            return ["PDF", "\(document.pageCount) 页"]
        default:
            return [ext.isEmpty ? "文件" : ext]
        }
    }

    var body: some View {
        let size = entry.isDirectory ? [] : [ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)]
        let parts = details
        let full = (parts + size).joined(separator: "  ·  ")
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: entry.name).font(.system(size: 16, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).help(entry.normalizedPath)
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: full).fixedSize()
                    Text(verbatim: parts.joined(separator: "  ·  ")).fixedSize()
                    Text(verbatim: (parts.prefix(1) + size).joined(separator: "  ·  "))
                }
                .lineLimit(1)
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).help(full)
            }
            Spacer(minLength: 0)
            if !entry.isDirectory {
                Button(action: quickLook) {
                    Label("快速查看", systemImage: "eye").frame(minHeight: 18)
                }
                .modifier(ToolGlassButton()).controlSize(.large)
                .disabled(!canQuickLook).fixedSize()
                .help(entry.size > ArchiveBrowserService.previewLimit
                     ? "系统快速查看仅支持不超过 64 MiB 的文件"
                     : "快速查看（空格）会写入临时明文副本，关闭后删除")
            }
            Button { showingInfo.toggle() } label: {
                Label("显示简介", systemImage: "info.circle").font(.system(size: 17))
                    .frame(width: 30, height: 30).contentShape(Circle())
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).modifier(ToolGlassCapsule()).help("显示简介")
            .popover(isPresented: $showingInfo) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: entry.name).font(.headline).lineLimit(2).truncationMode(.middle)
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        row("包内路径", entry.normalizedPath)
                        row("文件信息", full)
                        if let date = entry.modifiedDate { row("修改时间", date.formatted()) }
                        if let date = entry.createdDate { row("创建时间", date.formatted()) }
                        if let packed = entry.packedSize {
                            row("压缩后", ByteCountFormatter.string(fromByteCount: packed, countStyle: .file))
                        }
                        if entry.encrypted { row("加密", "是") }
                    }
                }
                .font(.callout).textSelection(.enabled).padding(18).frame(width: 310, alignment: .leading)
            }
        }
        .padding(.horizontal, 20).frame(height: 74)
        .onChange(of: entry.id) { _ in showingInfo = false }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).fixedSize().foregroundStyle(.secondary)
            Text(verbatim: value).lineLimit(4).truncationMode(.middle).help(value)
        }
    }
}
