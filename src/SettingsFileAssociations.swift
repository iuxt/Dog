#if canImport(Sparkle)
import SwiftUI
import UniformTypeIdentifiers

struct AssociatedFormat: Identifiable, Sendable {
    let id: String
    let extensions: [String]

    static let archives = ["zip", "7z", "rar", "tar", "tgz"].map {
        Self(id: $0.uppercased(), extensions: [$0])
    }
    static let pgp = [Self(id: ".pgp、.gpg", extensions: ["pgp", "gpg"])]

    // Other installed applications can declare the same extension under a
    // different identifier. Ask for the type Finder uses for regular files.
    var contentTypes: Set<UTType> {
        var types = Set<UTType>()
        for ext in extensions {
            guard let type = UTType(filenameExtension: ext, conformingTo: .data),
                  !type.isDynamic, type != .data else { return [] }
            types.insert(type)
        }
        return types
    }

    static func associated(_ formats: [Self]) async -> Set<String> {
        guard let identifier = Bundle.main.bundleIdentifier else { return [] }
        return Set(formats.filter { format in
            let types = format.contentTypes
            return !types.isEmpty && types.allSatisfy {
                guard let app = NSWorkspace.shared.urlForApplication(toOpen: $0) else { return false }
                return Bundle(url: app)?.bundleIdentifier == identifier
            }
        }.map(\.id))
    }
}

/// Changes can outlive a settings page while macOS waits for consent.
@MainActor
final class FileAssociationModel: ObservableObject {
    let formats: [AssociatedFormat]
    @Published private(set) var associated: Set<String>?
    @Published var selected = Set<String>()
    @Published private(set) var saving = false
    @Published private(set) var failure: String?

    init(_ formats: [AssociatedFormat]) { self.formats = formats }

    func refresh() async {
        guard !saving else { return }
        let current = await AssociatedFormat.associated(formats)
        guard !Task.isCancelled, !saving else { return }
        update(current)
    }

    private func update(_ current: Set<String>) {
        if associated != current { failure = nil }
        associated = current
        selected.subtract(current)
    }

    func associate(_ selection: Set<String>) {
        guard !saving, !selection.isEmpty else { return }
        saving = true
        failure = nil
        Task {
            var errors: [String] = []
            for format in formats where selection.contains(format.id) {
                for type in format.contentTypes.sorted(by: { $0.identifier < $1.identifier }) {
                    do {
                        try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type)
                    } catch {
                        errors.append(format.id + "  " + error.localizedDescription)
                    }
                }
            }
            let current = await AssociatedFormat.associated(formats)
            update(current)
            let missing = selection.subtracting(current)
            if !missing.isEmpty {
                failure = (["未能关联 " + missing.sorted().joined(separator: "、")] + errors).joined(separator: "\n")
            }
            saving = false
        }
    }
}

struct FileAssociations: View {
    @ObservedObject var model: FileAssociationModel
    @Environment(\.controlActiveState) private var active

    var body: some View {
        Section {
            if let associated = model.associated {
                ForEach(model.formats) { format in
                    HStack {
                        Label(format.id, systemImage: model.formats.count == 1 ? "lock.doc" : "doc.zipper")
                        Spacer()
                        if associated.contains(format.id) {
                            Label("已关联", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        } else if model.formats.count == 1 {
                            Button("设为默认打开方式") { model.associate([format.id]) }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Toggle(format.id, isOn: Binding(
                                get: { model.selected.contains(format.id) },
                                set: { if $0 { model.selected.insert(format.id) } else { model.selected.remove(format.id) } }
                            )).labelsHidden().toggleStyle(.checkbox)
                        }
                    }
                }
            }
            if model.saving || model.associated == nil { ProgressView().controlSize(.small) }
            if let failure = model.failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
        } header: {
            Text("使用 Dog 打开")
        } footer: {
            Text("将 Dog 设为默认打开方式后，双击文件即可打开。要更换应用，在访达中选择文件，点按「显示简介 → 打开方式 → 全部更改」。")
        }
        .disabled(model.saving)
        .task(id: active) { await model.refresh() }
        if let associated = model.associated, model.formats.count > 1 && associated.count < model.formats.count {
            HStack {
                Spacer()
                Button("关联所选格式") { model.associate(model.selected) }
                    .buttonStyle(.borderedProminent).disabled(model.saving || model.selected.isEmpty)
            }
        }
    }
}
#endif
