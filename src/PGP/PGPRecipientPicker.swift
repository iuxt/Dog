import SwiftUI

struct PGPRecipientPicker: View {
    let keys: [PGPKey]
    @Binding var selected: Set<String>
    @Binding var search: String
    @FocusState private var searchFocused: Bool

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = query.filter { !$0.isWhitespace }
        let matches = keys.filter { key in
            query.isEmpty || key.fingerprint.localizedCaseInsensitiveContains(hex)
                || key.identities.contains { $0.usable && $0.value.localizedStandardContains(query) }
        }
        VStack(spacing: 6) {
            HStack(spacing: 13) {
                searchField
                actions(ids: Set(matches.map(\.id)), searching: !query.isEmpty)
            }
            .font(.system(size: 13))

            Group {
                if matches.isEmpty {
                    Text("没有匹配的收件人").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(matches) { key in
                                RecipientRow(key: key, selected: $selected)
                                    .overlay(alignment: .top) {
                                        if key.id != matches.first?.id {
                                            Divider().padding(.leading, 44).allowsHitTesting(false)
                                        }
                                    }
                            }
                        }
                    }
                }
            }
            .frame(height: RecipientRow.height * CGFloat(min(keys.count, 5)))
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Button { searchFocused = true } label: { Image(systemName: "magnifyingglass") }
                .foregroundStyle(.secondary).keyboardShortcut("f")
                .help("搜索").accessibilityLabel("搜索")
            TextField("按姓名、邮箱或指纹搜索", text: $search)
                .labelsHidden().focused($searchFocused).accessibilityLabel("按姓名、邮箱或指纹搜索")
            if !search.isEmpty {
                Button { search = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(.secondary).help("清空搜索").accessibilityLabel("清空搜索")
            }
        }
        .buttonStyle(.plain)
        .modifier(ToolFieldStyle())
    }

    private func actions(ids: Set<String>, searching: Bool) -> some View {
        HStack(spacing: 9) {
            Button(searching ? "全选结果" : "全选") { selected.formUnion(ids) }
                .disabled(ids.isSubset(of: selected))
            Divider().frame(height: 12)
            Button(searching ? "反选结果" : "反选") { selected.formSymmetricDifference(ids) }
                .disabled(ids.isEmpty)
            Divider().frame(height: 12)
            Button("清除") { selected.removeAll() }
                .accessibilityLabel("清除选择").disabled(selected.isEmpty)
        }
        .buttonStyle(.link).fixedSize()
    }
}

private struct RecipientRow: View {
    static let height: CGFloat = 48
    let key: PGPKey
    @Binding var selected: Set<String>
    @State private var showingFingerprint = false
    @State private var hovered = false

    var body: some View {
        // Key management can display invalid identities. Recipient selection must omit them.
        let identities = key.recipient?.userIDs ?? []
        let name = identities.isEmpty ? key.keyID : key.name
        let email = identities.isEmpty ? "" : key.email
        let selection = Binding(
            get: { selected.contains(key.id) },
            set: { if $0 { selected.insert(key.id) } else { selected.remove(key.id) } }
        )
        let fingerprint = Text(key.shortFingerprint)
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(.primary.opacity(0.78)).fixedSize().padding(4)

        Button { selection.wrappedValue.toggle() } label: {
            HStack(spacing: 11) {
                avatar(name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 14, weight: .medium))
                    if !email.isEmpty, email != name {
                        Text(email).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.78))
                    }
                }
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                PGPIdentityLabel(trust: key.identityTrust)
                fingerprint.hidden()
                Group {
                    if selection.wrappedValue {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Color.accentColor)
                    } else {
                        Image(systemName: "circle").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 18)).frame(width: 31)
            }
            .frame(height: Self.height).contentShape(Rectangle())
        }
        .help((identities + [key.fingerprint]).joined(separator: "\n"))
        .accessibilityRepresentation {
            Toggle(identities.first ?? key.fingerprint, isOn: selection).toggleStyle(.checkbox)
                .accessibilityHint(key.identityTrust.title)
        }
        .overlay(alignment: .trailing) {
            Button { showingFingerprint = true } label: { fingerprint.contentShape(Rectangle()) }
                .help("查看完整指纹").accessibilityLabel("查看\(name)的完整密钥指纹")
                .popover(isPresented: $showingFingerprint) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(identities.first ?? "密钥指纹").font(.headline)
                        PGPIdentityLabel(trust: key.identityTrust)
                        Text(key.fullFingerprint).font(.body.monospaced()).textSelection(.enabled)
                        if key.identityTrust == .unverified {
                            Text("请与收件人核对完整指纹，在「密钥管理」中标记为已核实。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(nil).frame(width: 340, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true).padding(16)
                }
                .padding(.trailing, 42)
        }
        .buttonStyle(.plain)
        .background(.primary.opacity(hovered ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 12))
        .onHover { hovered = $0 }
    }

    private func avatar(_ name: String) -> some View {
        let colors: [Color] = [.blue, .teal, .purple]
        let index = Int(key.fingerprint.utf8.first ?? 0) % colors.count
        return Text(String(name.prefix(1)).uppercased())
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 33, height: 33).background(colors[index].gradient, in: Circle())
    }
}
