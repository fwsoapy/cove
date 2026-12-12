import Foundation
import CoveCore

// Started by the engine. Copies bytes between the companion extension (stdin and stdout) and the launcher.
// It is also the safety net: if the launcher disappears while Cove is open, it closes the browser and
// detaches the volume so that nothing stays readable.

signal(SIGPIPE, SIG_IGN)

// The second life of this program, see launcherIsGone.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--close", let engine = pid_t(CommandLine.arguments[2]), engine > 1 {
    setsid()
    kill(engine, SIGTERM)
    for _ in 0..<40 where kill(engine, 0) == 0 { usleep(100_000) }
    kill(engine, SIGKILL)
    usleep(500_000)
    exit(DiskImages.detachAll() ? 0 : 1)
}

guard let launcher = LocalSocket.connectToLauncher() else { exit(1) }

func launcherIsGone() -> Never {
    let p = Process()
    // A separate process, because the engine ends this one when it quits.
    p.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    p.arguments = ["--close", String(getppid())]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.currentDirectoryURL = URL(fileURLWithPath: "/")
    try? p.run()
    exit(0)
}

var buffer = [UInt8](repeating: 0, count: 65536)
var fds = [pollfd(fd: 0, events: Int16(POLLIN), revents: 0), pollfd(fd: launcher, events: Int16(POLLIN), revents: 0)]
while true {
    if poll(&fds, 2, -1) < 0 {
        if errno == EINTR { continue }
        exit(1)
    }
    if fds[0].revents != 0 {
        let n = read(0, &buffer, buffer.count)
        if n <= 0 { exit(0) }
        if !LocalSocket.writeAll(launcher, Data(buffer[0..<n])) { launcherIsGone() }
    }
    if fds[1].revents != 0 {
        let n = read(launcher, &buffer, buffer.count)
        if n <= 0 { launcherIsGone() }
        if !LocalSocket.writeAll(1, Data(buffer[0..<n])) { exit(0) }
    }
}
