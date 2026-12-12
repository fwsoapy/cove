#if os(macOS)
import Foundation

/// Local socket between the launcher and the native messaging host.
public enum LocalSocket {
    public static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Cove/ipc.sock").path

    private static func open(_ call: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let result = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(fd); return nil }
        return fd
    }

    public static func connectToLauncher() -> Int32? { open { connect($0, $1, $2) } }

    public static func listen() -> Int32? {
        unlink(path)
        return open { fd, a, n in
            guard bind(fd, a, n) == 0, chmod(path, 0o600) == 0 else { return -1 }
            return Darwin.listen(fd, 4)
        }
    }

    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var at = 0
            while at < raw.count {
                let n = write(fd, raw.baseAddress! + at, raw.count - at)
                if n <= 0 { if n < 0 && errno == EINTR { continue }; return false }
                at += n
            }
            return true
        }
    }
}
#endif
