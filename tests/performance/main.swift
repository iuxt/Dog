import Foundation

func nanos() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
    let start = nanos()
    let result = try body()
    print(name, Double(nanos() - start) / 1e6)
    return result
}

func measure<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
    let start = nanos()
    let result = try await body()
    print(name, Double(nanos() - start) / 1e6)
    return result
}

private func finderMenu(count: Int) {
    let config = FinderConfiguration()
    for ext in ["txt", "zip"] {
        let urls = (0..<count).map { URL(fileURLWithPath: "/tmp/样本-\($0).\(ext)", isDirectory: false) }
        func actions() -> [FinderAction] {
            let target = FinderTarget(selection: true, selected: urls, container: nil)!
            return config.actions(for: target)
        }
        // Warm up Foundation and the default configuration outside the samples.
        precondition(actions().contains(.extract) == (ext == "zip"))
        for _ in 0..<30 {
            let result = measure("menu_" + ext, actions)
            precondition(result.contains(.extract) == (ext == "zip"))
        }
    }
}

private func zipFolder(_ folder: URL) async throws {
    let archive = try await measure("zip") {
        try await ArchiveService.perform(.init(operation: .zip, urls: [folder]))
    }
    let output = try await measure("unzip") {
        try await ArchiveService.perform(.init(operation: .extract, urls: [archive]))
    }
    let restored = output.appendingPathComponent(folder.lastPathComponent)
    let fm = FileManager.default
    let files = try fm.contentsOfDirectory(atPath: folder.path)
    let copies = try fm.contentsOfDirectory(atPath: restored.path)
    precondition(!files.isEmpty && Set(files) == Set(copies))
    for file in files {
        let original = try Data(contentsOf: folder.appendingPathComponent(file))
        let copy = try Data(contentsOf: restored.appendingPathComponent(file))
        precondition(original == copy)
    }
    try fm.removeItem(at: output)
    try fm.removeItem(at: archive)
}

@main
struct Performance {
    static func main() async throws {
        let args = CommandLine.arguments
        switch args[1] {
        case "socket": try benchmarkSocket(burst: Int(args[2])!, producers: Int(args[3])!)
        case "finder": finderMenu(count: Int(args[2])!)
        case "archive": try await benchmarkArchive(entries: Int(args[2])!)
        case "sha256":
            // Like FinderService, process the entire selection in one detached task.
            let urls = args.dropFirst(3).map { URL(fileURLWithPath: $0) }
            let digests = try await Task.detached(priority: .userInitiated) {
                try measure("sha256") { try urls.map { try FinderFiles.digest(.sha256, of: $0) } }
            }.value
            precondition(digests.joined(separator: ",") == args[2])
        case "zip": try await zipFolder(URL(fileURLWithPath: args[2], isDirectory: true))
        default: fatalError("Unknown scenario")
        }
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        print("peak_rss_mib", Double(usage.ru_maxrss) / 1_048_576)
    }
}
