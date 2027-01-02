import SwiftUI

extension PGPKey {
    var shortFingerprint: String { grouped(fingerprint.suffix(16)) }

    var fullFingerprint: String {
        let half = fingerprint.count / 2
        return grouped(fingerprint.prefix(half)) + "\n" + grouped(fingerprint.dropFirst(half))
    }

    private func grouped(_ digits: Substring) -> String {
        let chars = Array(digits)
        return stride(from: 0, to: chars.count, by: 4)
            .map { String(chars[$0...].prefix(4)) }
            .joined(separator: " ")
    }
}

struct PGPIdentityLabel: View {
    let trust: PGPIdentityTrust

    var body: some View {
        Text(trust.title).font(.callout)
            .foregroundStyle(trust == .unverified ? Color.secondary : Color.accentColor)
            .fixedSize()
    }
}

struct PGPSecretField: View {
    let title: String
    @Binding var text: String
    var error: String?
    var reserveErrorSpace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "lock").foregroundStyle(.secondary).accessibilityHidden(true)
                SecureField(title, text: $text).labelsHidden().accessibilityLabel(title)
                    .accessibilityHint(error ?? "")
            }
            .modifier(ToolFieldStyle(invalid: error != nil))
            if let error {
                ToolFieldError(error)
            } else if reserveErrorSpace {
                Text(" ").font(.callout).hidden()
            }
        }
    }
}

struct PGPKeyPicker: View {
    let title: String
    let keys: [PGPKey]
    @Binding var selection: String?

    var body: some View {
        let current = keys.first { $0.id == selection }
        Menu {
            ForEach(keys) { key in
                Toggle("\(key.primaryIdentity ?? key.fingerprint) · \(key.shortFingerprint)", isOn: Binding(
                    get: { key.id == selection },
                    set: { _ in selection = key.id }
                ))
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "key").accessibilityHidden(true)
                if let current {
                    Text(current.name).fontWeight(.medium).truncationMode(.middle)
                    Text(current.shortFingerprint)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.78)).layoutPriority(1)
                } else {
                    Text("选择密钥…")
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .contentShape(Capsule())
            .accessibilityElement(children: .combine)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        .modifier(ToolGlassCapsule())
        .accessibilityLabel(title)
        .accessibilityValue(current?.primaryIdentity ?? current?.fingerprint ?? "未选择")
        .help([current?.primaryIdentity, current?.fingerprint].compactMap { $0 }.joined(separator: "\n"))
    }
}

struct PGPFormatMenu: View {
    @Binding var format: PGPOutputFormat

    var body: some View {
        Menu {
            ForEach(PGPOutputFormat.allCases, id: \.self) { item in
                Toggle(item.titleKey, isOn: Binding(get: { item == format }, set: { _ in format = item }))
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                Text(format.titleKey)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
            }
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .contentShape(Capsule())
            .accessibilityElement(children: .combine)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        .modifier(ToolGlassCapsule())
        .fixedSize()
        .accessibilityLabel("输出格式")
        .accessibilityValue(format.titleKey)
        .help("输出格式")
    }
}
