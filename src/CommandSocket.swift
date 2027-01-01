import Foundation
import Darwin

// Karabiner sends only the serialized payload, one JSON value per Unix datagram.
enum Shortcut: Equatable {
    case window(String), brightness(String), status

    init?(_ data: Data) {
        guard let fields = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        if fields == ["command": "status"] { self = .status; return }
        guard fields.count == 2, let action = fields["action"] else { return nil }
        switch fields["command"] {
        case "window" where ["resize", "fullscreen", "tile-select", "next", "prev", "1", "2", "3"].contains(action):
            self = .window(action)
        case "brightness" where action == "up" || action == "down":
            self = .brightness(action)
        default: return nil
        }
    }
}

struct ServiceError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
    static func system(_ operation: String) -> Self {
        Self("\(operation) 失败，\(String(cString: strerror(errno)))")
    }
}

private func withAddress<T>(_ path: String,
                            _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
    var address = sockaddr_un()
    let bytes = Array(path.utf8) + [0]
    guard path.hasPrefix("/"), bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
        throw ServiceError("套接字需要绝对路径且不超过 103 字节")
    }
    address.sun_family = sa_family_t(AF_UNIX)
    let size = MemoryLayout<sockaddr_un>.size
    address.sun_len = UInt8(size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return try withUnsafePointer(to: &address) {
        try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(size)) }
    }
}

final class CommandSocket {
    // Sparkle replaces the entire bundle. Keep a source install's custom path across upgrades.
    private static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Dog")
    static let defaultPath = ProcessInfo.processInfo.environment["DOG_SOCKET"] ??
        (Bundle.main.object(forInfoDictionaryKey: "DogSocket") as? String) ??
        (try? String(contentsOf: support.appendingPathComponent("socket-path"), encoding: .utf8)) ??
        support.appendingPathComponent("run/commands.sock").path

    private static let replyPrefix = "/q-"
    private static let replyIDLength = 8

    private static func statusDirectory(for path: String) throws -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let limit = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1 - replyPrefix.utf8.count - replyIDLength
        guard parent.utf8.count <= limit else {
            throw ServiceError("套接字父目录不能超过 \(limit) 个 UTF-8 字节，请为状态查询预留空间")
        }
        return parent
    }

    private let fd: Int32
    private let lock: Int32
    private let path: String

    // The server owns the lock for its entire lifetime. Only remove a stale socket
    // after acquiring it, never a regular file or symlink at the configured path.
    init(path: String, server: Bool) throws {
        try withAddress(path) { _, _ in () }
        let directory = (path as NSString).deletingLastPathComponent
        if server {
            _ = try Self.statusDirectory(for: path)
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var info = stat()
        guard lstat(directory, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw ServiceError("套接字目录须属于当前用户且仅本人可访问：\(directory)")
        }
        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw ServiceError.system("socket") }
        var lock: Int32 = -1
        do {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            if server {
                // Absorb short scheduling stalls without changing the per-wakeup work limit.
                var capacity: Int32 = 64 * 1024
                _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &capacity, socklen_t(MemoryLayout<Int32>.size))
                lock = open(path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
                    throw ServiceError("无法取得服务锁，可能已有实例在运行")
                }
                if lstat(path, &info) == 0 {
                    guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid(), unlink(path) == 0 else {
                        throw ServiceError("套接字路径已被占用：\(path)")
                    }
                }
            }
            guard try withAddress(path, { Darwin.bind(fd, $0, $1) }) == 0 else {
                throw ServiceError.system("bind")
            }
        } catch {
            if lock >= 0 { close(lock) }
            close(fd)
            throw error
        }
        self.fd = fd
        self.lock = lock
        self.path = path
    }

    deinit {
        unlink(path)
        close(fd)
        if lock >= 0 { close(lock) }
    }

    func listen(queue: DispatchQueue, handle: @escaping (Shortcut) -> String?) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        // Karabiner repeats the same few payloads. Cache only validated, byte-identical
        // requests on this source's serial handler, never their effects or replies.
        var decoded: [Data: Shortcut] = [:]
        var buffer = [UInt8](repeating: 0, count: 1025)
        source.setEventHandler { [self] in
            // Bound work per wakeup. One malformed datagram must not block later commands.
            for _ in 0..<64 {
                var sender = sockaddr_un()
                var length = socklen_t(MemoryLayout<sockaddr_un>.size)
                let n = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, &buffer, buffer.count, MSG_DONTWAIT, $0, &length)
                    }
                }
                if n < 0 { break }
                guard n > 0, n < buffer.count else { continue }
                let data = Data(buffer.prefix(n))
                let request: Shortcut
                if let cached = decoded[data] {
                    request = cached
                } else {
                    guard let parsed = Shortcut(data) else { continue }
                    if decoded.count < 16 { decoded[data] = parsed }
                    request = parsed
                }
                guard let reply = handle(request), length > 2, length <= MemoryLayout<sockaddr_un>.size else { continue }
                // Only the local status client binds a return address. Karabiner does not.
                let peer = withUnsafeBytes(of: sender.sun_path) {
                    String(decoding: $0.prefix(Int(length) - 2).prefix { $0 != 0 }, as: UTF8.self)
                }
                guard (peer as NSString).deletingLastPathComponent == (path as NSString).deletingLastPathComponent,
                      (peer as NSString).lastPathComponent.hasPrefix("q-") else { continue }
                try? send(Data(reply.utf8), to: peer)
            }
        }
        source.resume()
        return source
    }

    private func send(_ data: Data, to destination: String) throws {
        let sent = try withAddress(destination) { address, length in
            data.withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, MSG_DONTWAIT, address, length) }
        }
        guard sent == data.count else { throw ServiceError.system("sendto") }
    }

    static func status(path: String) throws -> String {
        let parent = try statusDirectory(for: path)
        let client = try CommandSocket(path: parent + replyPrefix + UUID().uuidString.prefix(replyIDLength), server: false)
        try client.send(Data(#"{"command":"status"}"#.utf8), to: path)
        var item = pollfd(fd: client.fd, events: Int16(POLLIN), revents: 0)
        guard poll(&item, 1, 1000) > 0 else { throw ServiceError("服务响应超时") }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let n = recv(client.fd, &buffer, buffer.count, MSG_DONTWAIT)
        guard n > 0 else { throw ServiceError.system("recv") }
        return String(decoding: buffer.prefix(n), as: UTF8.self)
    }
}
