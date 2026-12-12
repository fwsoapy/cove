// For the audit: `presskey <keycode> ctrl opt cmd` presses a key with modifiers as a keyboard would, at the HID level,
// where global hot keys are matched. macOS drops these events unless this process may control the computer.
import ApplicationServices
import CoreGraphics
import Foundation

let args = CommandLine.arguments.dropFirst()
guard let code = args.first.flatMap({ CGKeyCode($0) }) else { exit(2) }
var flags: CGEventFlags = []
for m in args.dropFirst() {
    switch m {
    case "ctrl": flags.insert(.maskControl)
    case "opt": flags.insert(.maskAlternate)
    case "shift": flags.insert(.maskShift)
    case "cmd": flags.insert(.maskCommand)
    default: break
    }
}
let src = CGEventSource(stateID: .hidSystemState)
let at = DispatchTime.now().uptimeNanoseconds
for down in [true, false] {
    let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
    e?.flags = flags
    e?.post(tap: .cghidEventTap)
    usleep(20_000)
}
print(AXIsProcessTrusted() ? "trusted" : "not trusted", "at", at)
