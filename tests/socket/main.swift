// Exercise the production socket without AppKit, AX or DDC side effects.
import Foundation

let socketServer = try CommandSocket(path: CommandSocket.defaultPath, server: true)
var seen: [String] = []
let listener = socketServer.listen(queue: .main) { shortcut in
    switch shortcut {
    case .window(let action): seen.append("window/" + action)
    case .brightness(let action): seen.append("brightness/" + action)
    case .status: return String(decoding: try! JSONEncoder().encode(seen), as: UTF8.self)
    }
    return nil
}
print("ready")
fflush(stdout)
dispatchMain()
