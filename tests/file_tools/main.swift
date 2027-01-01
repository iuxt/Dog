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
    let omit = root.appendingPathComponent("a.log")
    try data.write(to: omit)
    try data.write(to: folder.appendingPathComponent("b.log"))
    try data.write(to: folder.appendingPathComponent("keep.log"))
    let settings = ArchiveCompressionSettings(excludeFiles: true, exclusionList: "[ab].log\n*.txt")
    for operation in [ArchiveOperation.zip, .sevenZip, .tarGzip] {
        let request = ArchiveRequest(operation: operation, urls: [omit, folder])
        let archive = try await ArchiveService.perform(request, settings: settings)
        let extracted = try await ArchiveService.perform(.init(operation: .extract, urls: [archive]))
        try checkData(extracted.appendingPathComponent("目录/keep.log"), data)
        for path in ["a.log", "目录/b.log", "目录/nested.txt"] {
            precondition(!FileManager.default.fileExists(atPath: extracted.appendingPathComponent(path).path), path)
        }
        do {
            _ = try await ArchiveService.perform(.init(operation: operation, urls: [omit]), settings: settings)
            fatalError("published empty archive")
        } catch ArchiveError.allExcluded {}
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
    try await pgpKeyManagement(root: root, publicKeyFile: key, fingerprint: id)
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

func independentOutputs(root: URL, source: URL) {
    let suite = "iuxt.dog.tests.\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("pgp", forKey: PGPOutputFormat.preferenceKey)
    var first = PGPOutputOptions(defaults: defaults)
    var second = PGPOutputOptions(defaults: defaults)
    let chosen = root.appendingPathComponent("custom.pgp")
    first.outputFile = chosen
    second.outputFile = chosen
    second.format = .asc
    defaults.set("gpg", forKey: PGPOutputFormat.preferenceKey)
    let job = first.jobs(files: [source], detachedSignature: false)[0]
    precondition(job.destination == chosen && job.format == .pgp)
    precondition(second.outputFile == nil && second.format == .asc)
    precondition(PGPOutputOptions(defaults: defaults).format == .gpg)
}

@MainActor
func terminateDuringDecryption(root: URL) async throws {
    let tasks = FileToolTasks.shared
    let home = root.appendingPathComponent("private")
    let source = root.appendingPathComponent("large.bin")
    try Data(count: 64 * 1024 * 1024).write(to: source)
    let job = PGPEncryptionJob.make(files: [source], separately: true)[0]
    let encrypted = try await PGPService.protect(job, options: .init(password: "temporary"), home: home)
    let fm = FileManager.default
    let decrypt = tasks.start {
        do {
            _ = try await PGPService.decrypt(encrypted, passphrase: "temporary", home: home)
            fatalError("quit did not cancel decryption")
        } catch is CancellationError {} catch { fatalError(error.localizedDescription) }
    }
    let model = ArchiveViewModel(requests: [.init(operation: .zip, urls: [source])],
                                 performArchive: { _, _, _, _ in
        try await Task.sleep(for: .seconds(20))
        fatalError("quit did not cancel archive")
    })
    model.start()
    let deadline = Date().addingTimeInterval(10)
    while true {
        let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        if files.contains(where: { $0.lastPathComponent.hasPrefix(".dog-pgp-") &&
            fm.fileExists(atPath: $0.appendingPathComponent("plaintext").path) }) { break }
        precondition(Date() < deadline)
        try await Task.sleep(for: .milliseconds(1))
    }
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        let waiting = tasks.cancelForTermination {
            let files = try! fm.contentsOfDirectory(atPath: root.path)
            precondition(!files.contains { $0.hasPrefix(".dog-") })
            precondition(!model.isRunning && decrypt.isCancelled)
            done.resume()
        }
        precondition(waiting)
    }
    precondition(!tasks.cancelForTermination { fatalError("duplicate termination reply") })
}

@main
struct FileToolTests {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let source = root.appendingPathComponent("-测试 [1] *.bin")
        let data = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: source)
        independentOutputs(root: root, source: source)
        try await archives(root: root, source: source, data: data)
        try await archiveSafetyTests(root)
        try await testArchiveBrowser(in: root)
        try await testArchiveMetadata(root)
        try await pgp(root: root, source: source, data: data)
        try await terminateDuringDecryption(root: root)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(!files.contains { $0.hasPrefix(".dog-") })
        print("File tools passed")
    }
}
