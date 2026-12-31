import Darwin
import Foundation
import Security

// The sandboxed extension has read access to this directory and may connect
// only to menu.sock. Templates and the Karabiner socket live outside it.
struct FinderLocation {
    let root: URL
    var directory: URL { root.appendingPathComponent("Finder", isDirectory: true) }
    var settings: URL { directory.appendingPathComponent("menu.json") }
    var socketPath: String { directory.appendingPathComponent("menu.sock").path }
    var keyring: URL { root.appendingPathComponent("OpenPGP", isDirectory: true) }
    var templates: URL { root.appendingPathComponent("Templates", isDirectory: true) }

    static let current: FinderLocation = {
        // The extension's NSHomeDirectory is its sandbox container.
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return FinderLocation(root: URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/Dog", isDirectory: true))
    }()

    func load() throws -> FinderConfiguration {
        var config = try JSONDecoder().decode(FinderConfiguration.self, from: Data(contentsOf: settings))
        // Ordering never determines visibility. Every tool must be configurable.
        let missing = FinderAction.allCases.filter { !config.order.contains($0) }
        config.order += missing
        return config
    }
}

// One framed request and a receipt per click. Only the signed counterpart
// gets to send requests or receive Finder paths. No network listener.
enum FinderChannel {
    static let limit = 4 * 1024 * 1024

    static func endpoint(_ path: String, server: Bool) throws -> Int32 {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            throw FinderError("右键菜单通信路径过长。")
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                let length = socklen_t(MemoryLayout<sockaddr_un>.size)
                return server ? bind(fd, $0, length) : connect(fd, $0, length)
            }
        }
        guard result == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(fd)
            throw error
        }
        return fd
    }

    static func prepare(_ fd: Int32) {
        var on: Int32 = 1
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(fd, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        }
    }

    // The signed extension carries the same requirement used to verify Dog at build time.
    // Its sandbox can read its own Info.plist, but not the enclosing app bundle.
    static func hostRequirement() throws -> SecRequirement {
        var rule: SecRequirement?
        guard let expression = Bundle.main.infoDictionary?["DogHostRequirement"] as? String,
              SecRequirementCreateWithString(expression as CFString, [], &rule) == errSecSuccess,
              let rule else { throw FinderError("访达扩展缺少有效的 Dog 签名要求，请重新安装 Dog。") }
        return rule
    }

    #if !FINDER_EXTENSION
    static func designatedRequirement(at url: URL) throws -> SecRequirement {
        var code: SecStaticCode?
        var rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &rule) == errSecSuccess, let rule else {
            throw FinderError("无法读取访达扩展的签名要求。")
        }
        return rule
    }
    #endif

    static func authenticated(_ fd: Int32, expected: SecRequirement) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        var audit = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: audit))
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &audit, &size) == 0,
              size == MemoryLayout.size(ofValue: audit) else { return false }
        // Verify the process identified by the kernel without reopening its executable.
        let attributes: [String: Any] = [
            kSecGuestAttributeAudit as String: withUnsafeBytes(of: audit) { Data($0) },
            kSecGuestAttributeDynamicCode as String: true
        ]
        var peer: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &peer) == errSecSuccess,
              let peer else { return false }
        return SecCodeCheckValidity(peer, [], expected) == errSecSuccess
    }

    static func send(_ bytes: Data, to fd: Int32) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.send(fd, buffer.baseAddress! + offset, buffer.count - offset, 0)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw FinderError("无法发送右键菜单请求。") }
                offset += written
            }
        }
    }

    static func receive(_ count: Int, from fd: Int32) throws -> Data {
        var bytes = Data(count: count)
        let length = bytes.withUnsafeMutableBytes { recv(fd, $0.baseAddress, count, MSG_WAITALL) }
        guard length == count else { throw FinderError("Dog 未确认操作，请检查应用是否正在运行。") }
        return bytes
    }

    static func submit(_ request: FinderRequest, location: FinderLocation, host: SecRequirement) throws {
        let body = try JSONEncoder().encode(request)
        guard body.count <= limit else { throw FinderError("选择的项目太多，请分批操作。") }
        let fd = try endpoint(location.socketPath, server: false)
        defer { close(fd) }
        prepare(fd)
        guard authenticated(fd, expected: host) else { throw FinderError("无法验证 Dog 的签名，未发送文件路径。请确认运行的 Dog 与访达扩展来自同一安装包。") }
        try send(withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body, to: fd)
        _ = try receive(1, from: fd)
    }
}

#if !FINDER_EXTENSION
final class FinderListener {
    private let source: DispatchSourceRead

    init(location: FinderLocation, plugin: URL, handle: @escaping (FinderRequest) -> Void) throws {
        let path = location.socketPath
        var st = stat()
        guard lstat(location.directory.path, &st) == 0, st.st_uid == geteuid(),
              st.st_mode & S_IFMT == S_IFDIR, st.st_mode & 0o077 == 0 else {
            throw FinderError("右键菜单目录必须仅当前用户可访问。")
        }
        if lstat(path, &st) == 0 {
            guard st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == geteuid() else {
                throw FinderError("右键菜单通信路径已被占用。")
            }
            do {
                let active = try FinderChannel.endpoint(path, server: false)
                close(active)
                throw FinderError("另一个 Dog 正在提供右键菜单。")
            } catch POSIXError.ECONNREFUSED {
                guard unlink(path) == 0 else { throw FinderError("无法清理旧连接。") }
            }
        }
        let fd = try FinderChannel.endpoint(path, server: true)
        guard listen(fd, 8) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            close(fd)
            throw FinderError("无法启动右键菜单服务。")
        }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "iuxt.dog.finder"))
        source.setCancelHandler { close(fd) }
        source.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            _ = fcntl(client, F_SETFL, 0)
            FinderChannel.prepare(client)
            do {
                let rule = try FinderChannel.designatedRequirement(at: plugin)
                guard FinderChannel.authenticated(client, expected: rule) else {
                    throw FinderError("无法验证访达扩展的签名。")
                }
                let header = try FinderChannel.receive(4, from: client)
                let count = header.reduce(0) { $0 * 256 + Int($1) }
                guard (1...FinderChannel.limit).contains(count) else { return }
                let body = try FinderChannel.receive(count, from: client)
                let request = try JSONDecoder().decode(FinderRequest.self, from: body)
                guard request.target.valid else { return }
                handle(request)
                try FinderChannel.send(Data([1]), to: client)
            } catch { NSLog("Dog Finder: %@", error.localizedDescription) }
        }
        source.resume()
    }

    deinit { source.cancel() }
}
#endif
