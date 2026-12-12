import Foundation
import CoveCore

/// Launcher end of the local socket. Two programs connect: the companion extension (through cove-host) and
/// Cove's shell inside the engine, which says so in its first message. Callbacks arrive on the main queue.
final class Bridge {
    enum Role { case companion, shell }
    var onConnect: (Role) -> Void = { _ in }
    var onMessage: (Role, [String: Any]) -> Void = { _, _ in }
    var onDisconnect: (Role) -> Void = { _ in }

    private final class Client {
        let fd: Int32
        var role: Role?
        var reader: DispatchSourceRead?
        var frames = FrameReader()
        init(_ fd: Int32) { self.fd = fd }
    }

    private var listener: DispatchSourceRead?
    private var clients: [Client] = []

    func start() {
        guard let fd = LocalSocket.listen() else { return log("bridge did not start") }
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { [weak self] in self?.accept(fd) }
        s.resume()
        listener = s
    }

    private func accept(_ listenFD: Int32) {
        let fd = Darwin.accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { close(fd); return }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let c = Client(fd)
        clients.append(c)
        let r = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        r.setEventHandler { [weak self, weak c] in
            guard let self, let c else { return }
            var buf = [UInt8](repeating: 0, count: 1 << 16)
            let n = read(fd, &buf, buf.count)
            guard n > 0, let messages = c.frames.feed(Data(buf[0..<n])) else { return self.drop(c) }
            for m in messages {
                if c.role == nil { self.identify(c, m) }
                if let role = c.role, m["type"] as? String != "role" { self.onMessage(role, m) }
            }
        }
        r.setCancelHandler { close(fd) }
        r.resume()
        c.reader = r
    }

    /// The first message says who is talking. A newer connection with the same role replaces the older one.
    private func identify(_ c: Client, _ m: [String: Any]) {
        let role: Role = m["type"] as? String == "role" && m["role"] as? String == "shell" ? .shell : .companion
        for old in clients where old !== c && old.role == role { drop(old) }
        c.role = role
        onConnect(role)
    }

    private func drop(_ c: Client) {
        guard let i = clients.firstIndex(where: { $0 === c }) else { return }
        clients.remove(at: i)
        c.reader?.cancel()
        c.reader = nil
        if let role = c.role { onDisconnect(role) }
    }

    func send(_ message: [String: Any], to role: Role) {
        let data = frame(message)
        for c in clients where c.role == role {
            if !LocalSocket.writeAll(c.fd, data) { drop(c) }
        }
    }

    func isConnected(_ role: Role) -> Bool { clients.contains { $0.role == role } }
}
