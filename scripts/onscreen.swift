// For the panic test: `onscreen <pid>...` prints "ready <n>" with the number of windows those processes show on
// screen, waits for a line on stdin (the moment the panic key is pressed), then prints how many milliseconds passed
// until none of them showed a window, whether any window came back in the 3 seconds after, and the uptime in
// nanoseconds when they went, so the test can time from the key press itself.
// Owner and alpha need no Screen Recording permission.
import CoreGraphics
import Foundation

let pids = Set(CommandLine.arguments.dropFirst().compactMap { Int32($0) })

func shown() -> Int {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter {
        pids.contains(($0[kCGWindowOwnerPID as String] as? Int32) ?? -1) && (($0[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01
    }.count
}

func ms(since t: DispatchTime) -> Int { Int((DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1_000_000) }

print("ready \(shown())")
fflush(stdout)
_ = readLine()
let start = DispatchTime.now()
while shown() > 0, ms(since: start) < 10_000 { usleep(1000) }
let gone = ms(since: start)
let goneAt = DispatchTime.now().uptimeNanoseconds
var back = 0
let after = DispatchTime.now()
while ms(since: after) < 3000 { back = max(back, shown()); usleep(5000) }
print("gone \(gone) back \(back) at \(goneAt)")
