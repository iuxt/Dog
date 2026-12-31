import Foundation

func checkData(_ file: URL, _ data: Data) throws {
    let actual = try Data(contentsOf: file)
    precondition(actual == data, file.lastPathComponent)
}

func archives(root: URL, source: URL, data: Data) async throws {
    let folder = root.appendingPathComponent("目录", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try data.write(to: folder.appendingPathComponent("nested.txt"))
    try data.write(to: folder.appendingPathComponent(".DS_Store"))
    for operation in [ArchiveOperation.zip, .sevenZip, .tarGzip, .encryptedZip, .encryptedSevenZip] {
        let password = operation.isEncryptedCompression ? "temp password" : nil
        let request = ArchiveRequest(operation: operation, urls: [source, folder], verifyAfterCompression: true,
                                     excludeMacResourceFiles: true)
        let file = try await ArchiveService.perform(request, password: password)
        let extract = ArchiveRequest(operation: .extract, urls: [file])
        if password != nil {
            do {
                _ = try await ArchiveService.perform(extract)
                fatalError("missing password accepted")
            } catch ArchiveError.passwordRequired {}
            do {
                _ = try await ArchiveService.perform(extract, password: "wrong")
                fatalError("wrong password accepted")
            } catch ArchiveError.incorrectPassword {}
        }
        let output = try await ArchiveService.perform(extract, password: password)
        try checkData(output.appendingPathComponent(source.lastPathComponent), data)
        try checkData(output.appendingPathComponent("目录/nested.txt"), data)
        precondition(!FileManager.default.fileExists(atPath: output.appendingPathComponent("目录/.DS_Store").path))
    }
    for (name, fixture) in EncryptedRARFixtures.archives {
        let rar = root.appendingPathComponent(name)
        try fixture.write(to: rar)
        let extract = ArchiveRequest(operation: .extract, urls: [rar])
        do {
            _ = try await ArchiveService.perform(extract)
            fatalError("encrypted RAR did not prompt")
        } catch ArchiveError.passwordRequired {}
        let directory = try await ArchiveService.perform(extract, password: "password")
        for file in ["a.txt", "b.txt", "c.txt", "d.txt"] {
            try checkData(directory.appendingPathComponent(file), Data(("This is from " + file).utf8))
        }
    }
    let split = ArchiveRequest(operation: .zip, urls: [source], compressionLevel: .store,
                               volumeSize: 1024, verifyAfterCompression: true)
    let first = try await ArchiveService.perform(split)
    precondition(first.lastPathComponent.hasSuffix(".zip.001"))
    let output = try await ArchiveService.perform(.init(operation: .autoExtract, urls: [first]))
    precondition(output != source)
    try checkData(output, data)
    try checkData(source, data)
    let cancelled = ArchiveProgress()
    cancelled.cancel()
    do {
        _ = try await ArchiveService.perform(.init(operation: .zip, urls: [source]), progress: cancelled)
        fatalError("cancelled archive succeeded")
    } catch is CancellationError {}
    precondition(ArchiveFormState.parseVolumeSize("1.5 MiB") == 1_572_864)
    precondition(ArchiveFormState.parseVolumeSize("-1") == nil)
}

func pgp(root: URL, source: URL, data: Data) async throws {
    let home = root.appendingPathComponent("private")
    let other = root.appendingPathComponent("public")
    let password = "temporary passphrase"
    let identity = PGPKeyIdentity(name: "Dog Test", email: "test@example.invalid")
    let id = try await PGPService.generateKey(identity: identity, passphrase: password, expires: .oneYear, home: home)
    let key = root.appendingPathComponent("test.asc")
    try await PGPService.exportPublicKeys([id], to: key, home: home)
    try await PGPService.importKeys(from: key, home: other)
    let publicKeys = try await PGPService.keys(home: other)
    precondition(publicKeys.count == 1 && !publicKeys[0].hasSecret && publicKeys[0].canEncrypt)
    let job = PGPEncryptionJob.make(files: [source], separately: true, format: .asc)[0]
    let message = try await PGPService.encrypt(job, recipients: [id], home: other)
    precondition(PGPEncryptedFile.matches(message) && !PGPEncryptedFile.matches(key))
    let inspected = try await PGPService.inspectEncryptedFile(message, home: home)
    precondition(inspected.report.needsPassphrase && inspected.report.canAttemptDecryption)
    let plaintext = try await PGPService.decrypt(message, passphrase: password, home: home)
    precondition(plaintext.output != source)
    try checkData(plaintext.output!, data)
    let encrypted = try await PGPService.protect(job, options: .init(password: password), home: other)
    precondition(encrypted != message)
    let wrong = try await PGPService.decrypt(encrypted, passphrase: "wrong", home: other)
    precondition(wrong.output == nil)
    let result = try await PGPService.decrypt(encrypted, passphrase: password, home: other)
    try checkData(result.output!, data)
    let combined = PGPEncryptionJob.make(files: [source, key], separately: false)[0]
    let signed = try await PGPService.protect(combined, options: .init(
        recipients: [id], signingKey: id, signingPassphrase: password, password: "another password"
    ), home: home)
    let recovered = try await PGPService.decrypt(signed, passphrase: "another password", home: other)
    precondition(recovered.report.signatures.first?.status == "valid")
    let unzipped = try await ArchiveService.perform(.init(operation: .extract, urls: [recovered.output!]))
    try checkData(unzipped.appendingPathComponent(source.lastPathComponent), data)
    try checkData(unzipped.appendingPathComponent(key.lastPathComponent), Data(contentsOf: key))
    let signing = PGPEncryptionJob.make(files: [source], separately: true, detachedSignature: true)[0]
    let sig = try await PGPService.protect(signing, options: .init(signingKey: id, signingPassphrase: password), home: home)
    let signatures = try await PGPService.verify(signature: sig, original: source, home: other)
    precondition(signatures.first?.status == "valid")
    try await PGPService.deleteKeys([id], home: other)
    let remaining = try await PGPService.keys(home: other)
    precondition(remaining.isEmpty)
    try checkData(source, data)
}

@main
struct FileToolTests {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let source = root.appendingPathComponent("-测试 [1] *.bin")
        let data = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: source)
        try await archives(root: root, source: source, data: data)
        try await pgp(root: root, source: source, data: data)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(!files.contains { $0.hasPrefix(".dog-") })
        print("File tools passed")
    }
}
