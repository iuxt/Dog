import Foundation

// Use the production listener and wire format, but never dispatch real AX/DDC work.
// One serial writer permits FIFO latency pairing. Flood tests count only, so that
// timing arrays and their allocations do not throttle the listener.
func benchmarkSocket(burst: Int, producers: Int) throws {
    let path = FileManager.default.currentDirectoryPath + "/\(UUID().uuidString).sock"
    let socketServer = try CommandSocket(path: path, server: true)
    let queue = DispatchQueue(label: "benchmark.socket", qos: .userInteractive)
    let paced = burst > 0
    var received = 0
    var arrivals: [UInt64] = []
    arrivals.reserveCapacity(burst * 1000)
    let source = socketServer.listen(queue: queue) { shortcut in
        if shortcut == .status { return String(received) }
        if paced { arrivals.append(nanos()) }
        received += 1
        return nil
    }
    defer { source.cancel() }
    let ready = try CommandSocket.status(path: path)
    precondition(ready == "0")
    if producers == 0 {
        for _ in 0..<2000 {
            let count = try measure("status") { try CommandSocket.status(path: path) }
            precondition(count == "0")
        }
        return
    }

    let payloads = try String(contentsOfFile: "payloads", encoding: .utf8)
        .split(separator: "\n").map { Data($0.utf8) }
    precondition(!payloads.isEmpty && payloads.allSatisfy { Shortcut($0) != nil && Shortcut($0) != .status })
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
    let destination = address
    let attempts = paced ? burst * 1000 : 500_000
    let senders = (0..<producers).map { _ in socket(AF_UNIX, SOCK_DGRAM, 0) }
    precondition(senders.allSatisfy { $0 >= 0 })
    defer { for fd in senders { close(fd) } }

    var sent = 0
    var departures: [UInt64] = []
    let lock = NSLock()
    let start = nanos()
    DispatchQueue.concurrentPerform(iterations: producers) { id in
        var times: [UInt64] = []
        if paced { times.reserveCapacity(attempts) }
        var accepted = 0
        withUnsafePointer(to: destination) { raw in
            raw.withMemoryRebound(to: sockaddr.self, capacity: 1) { peer in
                for i in stride(from: id, to: attempts, by: producers) {
                    if paced && i % burst == 0 {
                        let deadline = start + UInt64(i / burst) * 1_000_000
                        let now = nanos()
                        if deadline > now { usleep(useconds_t((deadline - now) / 1000)) }
                    }
                    let data = payloads[i % payloads.count]
                    let before = paced ? nanos() : 0
                    let n = data.withUnsafeBytes {
                        sendto(senders[id], $0.baseAddress, $0.count, MSG_DONTWAIT, peer, socklen_t(destination.sun_len))
                    }
                    if n < 0 && (errno == ENOBUFS || errno == EAGAIN) { continue }
                    precondition(n == data.count, "sendto failed: \(errno)")
                    accepted += 1
                    if paced { times.append(before) }
                }
            }
        }
        lock.withLock {
            sent += accepted
            if paced { departures = times }
        }
    }
    // Drain the bounded receive queue before comparing successful sends and callbacks.
    let deadline = nanos() + 1_000_000_000
    while queue.sync(execute: { received }) < sent && nanos() < deadline { usleep(50) }
    let elapsed = Double(nanos() - start) / 1e9
    let count = try CommandSocket.status(path: path)
    precondition(sent > 0 && Int(count) == sent, "sent \(sent), handled \(count)")
    print("attempted", attempts)
    print("received", sent)
    print("rejected", attempts - sent)
    print("received_per_s", Double(sent) / elapsed)
    if paced {
        precondition(producers == 1)
        for (before, after) in zip(departures, queue.sync(execute: { arrivals })) {
            print("dispatch", Double(after - before) / 1e6)
        }
    }
}
