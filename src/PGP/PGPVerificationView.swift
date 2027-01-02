import SwiftUI

extension PGPService {
    static func verify(signature: URL, original: URL, home: URL = keyringHome) async throws -> [PGPDecryptionReport.Signature] {
        var request = PGPEngine.Request(operation: "verify", home: home.path)
        request.input = original.path
        request.signature = signature.path
        let response = try await PGPEngine.run(request)
        guard let signatures = response.report?.signatures, !signatures.isEmpty else {
            throw PGPError.failed("无法验证签名")
        }
        return signatures
    }
}

struct PGPVerificationView: View {
    let signature: URL
    let close: () -> Void
    @State private var original: URL?
    @State private var results: [PGPDecryptionReport.Signature] = []
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    private var sameFile: Bool { original?.standardizedFileURL == signature.standardizedFileURL }

    var body: some View {
        PGPResultForm(files: [signature], busy: task != nil) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Label("分离签名", systemImage: "signature").fontWeight(.medium).fixedSize()
                    path(signature)
                }
                Divider()
                GridRow {
                    Label("原文件", systemImage: "doc").fontWeight(.medium)
                    HStack(spacing: 12) {
                        if let original {
                            path(original)
                        } else {
                            Text("尚未选择").foregroundStyle(.secondary)
                            Spacer()
                        }
                        Button("选择文件…", action: chooseOriginal)
                            .modifier(ToolGlassButton()).fixedSize().disabled(task != nil)
                    }
                }
            }
            .font(.system(size: 14))
            .padding(.vertical, 13)
            .modifier(ToolGlassGroup())

            if !results.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    PGPSignatureResults(signatures: results)
                }
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(ToolGlassGroup())
            } else {
                guidance.padding(.horizontal, 8)
            }
        } actions: {
            Spacer()
            Button("关闭", action: close).keyboardShortcut(.cancelAction)
            Button(action: verify) {
                Label("验证签名", systemImage: "checkmark.shield").frame(minWidth: 100, minHeight: 24)
            }
            .disabled(original == nil || sameFile || task != nil)
            .keyboardShortcut(.defaultAction)
            .modifier(ToolGlassButton(prominent: true))
        }
        .onAppear {
            let candidate = signature.deletingPathExtension()
            if candidate != signature, (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                original = candidate
            }
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private var guidance: some View {
        if task != nil {
            HStack {
                ProgressView().controlSize(.small)
                Text("正在验证签名…")
            }
        } else if let error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red).textSelection(.enabled)
        } else if sameFile {
            Label("请选择原文件，不能选择分离签名本身。", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        } else {
            Label(original == nil ? "请选择这份签名对应的原文件。" : "请确认原文件与这份签名对应，再点按「验证签名」。",
                  systemImage: "info.circle")
                .foregroundStyle(.primary.opacity(0.78))
        }
    }

    private func chooseOriginal() {
        let panel = NSOpenPanel()
        panel.title = "选择签名对应的原文件"
        panel.directoryURL = signature.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        original = url
        results = []
        error = nil
    }

    private func verify() {
        guard task == nil, let original, !sameFile else { return }
        results = []
        error = nil
        task = FileToolTasks.shared.start {
            defer { task = nil }
            do { results = try await PGPService.verify(signature: signature, original: original) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func path(_ url: URL) -> some View {
        Text(url.path).font(.body).lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(url.path).textSelection(.enabled)
    }
}
