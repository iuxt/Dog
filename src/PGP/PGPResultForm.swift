import SwiftUI

struct PGPResultForm<Content: View, Actions: View>: View {
    let files: [URL]
    let busy: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    ToolSourceSummary(files: files, multipleLabel: "文件")
                    content
                }
                .padding(.horizontal, 17)
                .padding(.top, 12)
                .padding(.bottom, 5)
                .fixedSize(horizontal: false, vertical: true)
                .background(heightReader)
            }
            HStack(spacing: 11) { actions }
                .modifier(ToolGlassButton())
                .controlSize(.large)
                .font(.system(size: 14, weight: .medium))
                .padding([.horizontal, .bottom], 18)
                .padding(.top, 12)
                .background(heightReader)
        }
    }

    // Resize once after the batch settles, not between progress updates.
    @ViewBuilder private var heightReader: some View {
        if !busy { ToolFormHeightReader() }
    }
}

struct PGPSignatureResults: View {
    let signatures: [PGPDecryptionReport.Signature]

    var body: some View {
        ForEach(signatures.indices, id: \.self) { index in
            let signature = signatures[index]
            let valid = signature.status == "valid"
            if index != 0 { Divider() }
            VStack(alignment: .leading, spacing: 5) {
                Label {
                    Text(signature.statusKey).font(.system(size: 14, weight: .semibold))
                } icon: {
                    Image(systemName: valid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(valid ? Color.green : signature.status == "invalid" ? Color.red : Color.orange)
                }
                HStack {
                    if let identity = signature.identity { Text(identity) }
                    if let trust = signature.identityTrust { PGPIdentityLabel(trust: trust) }
                }
                Group {
                    if let primary = signature.primaryFingerprint, let signer = signature.fingerprint, primary != signer {
                        Text("主密钥指纹  \(primary)")
                        Text("签名子密钥指纹  \(signer)")
                    } else {
                        Text(signature.fingerprint.flatMap { $0.isEmpty ? nil : $0 } ?? signature.keyID)
                    }
                }
                .font(.callout.monospaced()).foregroundStyle(.primary.opacity(0.78))
            }
            .textSelection(.enabled)
        }
    }
}
