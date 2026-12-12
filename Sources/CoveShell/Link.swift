import AppKit
import CoveCore

/// The shell's line to the Cove launcher. Messages for the companion extension pass through it.
/// Page addresses travel here but stay in memory: nothing on this line is ever written to disk or logged.
final class Link {
    var onMessage: ([String: Any]) -> Void = { _ in }
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var frames = FrameReader()

    func connect() {
        guard fd < 0, let s = LocalSocket.connectToLauncher() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
            return
        }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        fd = s
        frames = FrameReader()
        // Read off the main thread, which the engine keeps busy; messages still run on main, in order.
        let r = DispatchSource.makeReadSource(fileDescriptor: s, queue: DispatchQueue(label: "cove.link", qos: .userInteractive))
        r.setEventHandler { [weak self] in
            guard let self else { return }
            var buf = [UInt8](repeating: 0, count: 1 << 16)
            let n = read(s, &buf, buf.count)
            guard n > 0, let messages = self.frames.feed(Data(buf[0..<n])) else { return DispatchQueue.main.async { self.drop() } }
            for m in messages {
                if m["type"] as? String == "panic" {
                    // Panic goes ahead of the engine's queued work: the next turn of the main run loop, in any mode.
                    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { self.onMessage(m) }
                    CFRunLoopWakeUp(CFRunLoopGetMain())
                } else {
                    DispatchQueue.main.async { self.onMessage(m) }
                }
            }
        }
        r.setCancelHandler { close(s) }
        r.resume()
        source = r
        send(["type": "role", "role": "shell", "pid": Int(getpid())])
    }

    private func drop() {
        source?.cancel()
        source = nil
        fd = -1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.connect() }
    }

    func send(_ m: [String: Any]) {
        if fd >= 0, !LocalSocket.writeAll(fd, frame(m)) { drop() }
    }

    /// An action for the companion extension.
    func act(_ what: String, _ args: [String: Any] = [:]) {
        send(args.merging(["type": "act", "do": what, "to": "companion"]) { a, _ in a })
    }
}
