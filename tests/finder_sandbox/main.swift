import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let location = FinderLocation(root: root)
#if FINDER_EXTENSION
let target = FinderTarget(selection: false, selected: [], container: root)!
try FinderChannel.submit(.init(operation: .manage, target: target),
                         location: location, host: FinderChannel.hostRequirement())
#else
try location.save(.init())
let plugin = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/Client.appex")
let received = DispatchSemaphore(value: 0)
let listener = try FinderListener(location: location, plugin: plugin) { request in
    if request.operation == .manage && request.target.urls == [root] { received.signal() }
}
try withExtendedLifetime(listener) {
    let client = Process()
    client.executableURL = plugin.appendingPathComponent("Contents/MacOS/Client")
    client.arguments = [root.path]
    try client.run()
    client.waitUntilExit()
    precondition(client.terminationStatus == 0)
    precondition(received.wait(timeout: .now() + 1) == .success)
}
#endif
