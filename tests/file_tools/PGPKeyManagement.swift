import Foundation

@MainActor
func pgpKeyManagement(root: URL, publicKeyFile: URL, fingerprint: String) async throws {
    let home = root.appendingPathComponent("management")
    let manager = PGPKeyManager(home: home)
    let document = root.appendingPathComponent("not-a-key.txt")
    let contents = Data("ordinary document".utf8)
    try contents.write(to: document)
    manager.importFiles([document, publicKeyFile])
    precondition(manager.busy)
    await manager.task?.value
    precondition(!manager.busy && manager.feedback != nil && manager.loadError == nil)
    precondition(manager.problem?.contains(document.lastPathComponent) == true)
    precondition(manager.rows.map(\.id) == [fingerprint])

    // Returning to the keys tab must show changes on disk and the last import result.
    let feedback = manager.feedback
    let failures = manager.problem
    try await PGPService.deleteKeys([fingerprint], home: home)
    manager.refreshOnAppear()
    await manager.task?.value
    precondition(manager.rows.isEmpty && manager.loadError == nil)
    precondition(manager.feedback == feedback && manager.problem == failures)

    try await PGPService.importKeys(from: publicKeyFile, home: home)
    manager.refresh()
    await manager.task?.value
    precondition(manager.problem == nil && manager.loadError == nil && manager.feedback == nil)
    precondition(manager.rows.map(\.id) == [fingerprint])
    let imported = manager.rows[0]
    precondition(imported.statusKey == "有效" && imported.identityTrust == .unverified)
    precondition(imported.matchesFingerprint(imported.fullFingerprint.lowercased()))
    precondition(!imported.matchesFingerprint(imported.keyID))
    let different = (fingerprint.first == "0" ? "1" : "0") + fingerprint.dropFirst()
    precondition(!imported.matchesFingerprint(different))
    precondition(!imported.matchesFingerprint("!" + fingerprint))
    for query in ["  dOg tEst ", "TEST@example", imported.keyID, imported.subkeyIDs[0],
                  "\(fingerprint.prefix(8)) \(fingerprint.dropFirst(8))".lowercased()] {
        manager.search = query
        precondition(manager.rows.map(\.id) == [fingerprint])
    }
    manager.selection = [fingerprint]
    manager.setVerification(true, for: imported)
    await manager.task?.value
    precondition(manager.problem == nil && manager.selection == [fingerprint])
    precondition(manager.rows[0].identityTrust == .verified && manager.rows[0].statusKey == "有效")
    manager.setVerification(false, for: manager.rows[0])
    await manager.task?.value
    precondition(manager.rows[0].identityTrust == .unverified && manager.rows[0].statusKey == "有效")

    // A repeated import preserves the verification recorded outside the manager.
    try await PGPService.setVerification(true, for: imported, home: home)
    manager.importFiles([publicKeyFile])
    await manager.task?.value
    precondition(manager.problem == nil && manager.rows[0].identityTrust == .verified)
    manager.filter = .secret
    precondition(manager.rows.isEmpty && manager.selection.isEmpty)
    manager.search = "no match"
    manager.filter = .publicOnly
    precondition(manager.rows.isEmpty)

    let passphrase = "temporary test passphrase"
    let signer = try await PGPService.generateKey(identity: .init(name: "New Signer", email: "new@example.invalid"),
                                                  passphrase: passphrase, expires: .never, home: home)
    manager.refresh(selecting: signer)
    await manager.task?.value
    precondition(manager.search.isEmpty && manager.filter == .all && manager.selection == [signer])
    precondition(manager.rows.count == 2 && manager.problem == nil)
    let ownKey = manager.rows.first { $0.id == signer }!
    precondition(ownKey.signingPassphraseRequired && ownKey.identityTrust == .own && ownKey.statusKey == "有效")
    precondition(!imported.signingPassphraseRequired)
    let exported = root.appendingPathComponent("batch.asc")
    manager.export(manager.rows, to: exported)
    await manager.task?.value
    let other = root.appendingPathComponent("batch-public")
    try await PGPService.importKeys(from: exported, home: other)
    let publicKeys = try await PGPService.keys(home: other)
    precondition(Set(publicKeys.map(\.id)) == [fingerprint, signer] && !publicKeys.contains(where: \.hasSecret))
    precondition(publicKeys.allSatisfy { $0.identityTrust == .unverified })

    let job = PGPEncryptionJob.make(files: [document], separately: true, format: .gpg,
                                    outputFile: root.appendingPathComponent("custom.bin"))[0]
    for (value, expected) in [(nil, PGPError.signingPassphraseRequired), ("wrong", .signingKeyUnlockFailed)] {
        do {
            _ = try await PGPService.protect(job, options: .init(recipients: [fingerprint], signingKey: signer,
                                                                signingPassphrase: value), home: home)
            fatalError("signed without unlocking the private key")
        } catch let error as PGPError {
            precondition(error == expected)
        }
        precondition(!FileManager.default.fileExists(atPath: job.destination.path))
    }
    let options = PGPProtectionOptions(recipients: [fingerprint, signer], signingKey: signer,
                                       signingPassphrase: passphrase, password: "temporary", compressZIP: true)
    let encrypted = try await PGPService.protect(job, options: options, home: home)
    precondition(encrypted == job.destination)
    let inspected = try await PGPService.inspectEncryptedFile(encrypted, home: other)
    precondition(inspected.output == nil && inspected.report.recipientIDs.count == 2)
    precondition(inspected.report.symmetric && inspected.report.needsPassphrase)
    let renamed = root.appendingPathComponent("binary.asc")
    try FileManager.default.copyItem(at: encrypted, to: renamed)
    let binary = try await PGPService.inspectEncryptedFile(renamed, home: other)
    precondition(binary.report.canAttemptDecryption)
    do {
        _ = try await PGPService.inspectEncryptedFile(publicKeyFile, home: other)
        fatalError("accepted a public key as an encrypted message")
    } catch PGPError.failed {}
    let decrypted = try await PGPService.decrypt(encrypted, passphrase: passphrase, home: home)
    precondition(decrypted.report.signatures.first?.status == "valid",
                 "Unexpected signature status \(decrypted.report.signatures.map(\.status)) — \(decrypted.diagnostics)")
    precondition(decrypted.report.signatures.first?.identityTrust == .own)
    try checkData(decrypted.output!, contents)
    let unknown = try await PGPService.decrypt(encrypted, passphrase: "temporary", home: root.appendingPathComponent("empty"))
    precondition(unknown.report.signatures.first?.status == "unknownSigner")
    precondition(unknown.report.signatures.first?.identityTrust == nil)
    try checkData(unknown.output!, contents)

    let detached = PGPEncryptionJob.make(files: [document], separately: true, format: .asc, detachedSignature: true)[0]
    let signature = try await PGPService.protect(detached, options: .init(signingKey: signer, signingPassphrase: passphrase),
                                                 home: home)
    precondition(!PGPEncryptedFile.matches(signature))
    let verified = try await PGPService.verify(signature: signature, original: document, home: other)
    precondition(verified.first?.status == "valid" && verified.first?.identityTrust == .unverified)
    try await PGPService.setVerification(true, for: publicKeys.first { $0.id == signer }!, home: other)
    let customSignature = root.appendingPathComponent("without-extension")
    try FileManager.default.copyItem(at: signature, to: customSignature)
    let customResult = try await PGPService.verify(signature: customSignature, original: document, home: other)
    precondition(customResult.first?.status == "valid" && customResult.first?.identityTrust == .verified)
    let mismatch = try await PGPService.verify(signature: signature, original: exported, home: other)
    precondition(mismatch.first?.status == "invalid" && mismatch.first?.identityTrust == nil)

    manager.selection = [fingerprint, signer]
    manager.filter = .publicOnly
    precondition(manager.rows.map(\.id) == [fingerprint] && manager.selection == [fingerprint])
    manager.delete(manager.rows)
    await manager.task?.value
    precondition(manager.selection.isEmpty && manager.rows.isEmpty && manager.keys.map(\.id) == [signer])
    manager.filter = .secret
    precondition(manager.rows[0].hasSecret && manager.rows[0].expires == nil)
    precondition(manager.rows[0].identityTrust == .own)
    manager.delete(manager.rows)
    await manager.task?.value
    precondition(manager.keys.isEmpty && manager.problem == nil && manager.loadError == nil)
    try await PGPService.importKeys(from: exported, home: home)
    let reimported = try await PGPService.keys(home: home)
    precondition(reimported.count == 2 && reimported.allSatisfy { $0.identityTrust == .unverified })

    try Data("broken".utf8).write(to: home.appendingPathComponent("identities.json"))
    manager.refresh()
    await manager.task?.value
    precondition(manager.loadError == PGPError.identityStorage.localizedDescription)
    precondition(manager.keys.count == 2 && manager.keys.allSatisfy { $0.identityTrust == .unverified })
}
