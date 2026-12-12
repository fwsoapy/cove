// Holds a global shortcut the way another app would, so the tests can see Cove notice it is taken.
// Usage: hotkeyhog <carbon key code> <carbon modifiers>
import AppKit
import Carbon.HIToolbox

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let args = CommandLine.arguments
let key = UInt32(args.count > 1 ? Int(args[1]) ?? 37 : 37)
let mods = UInt32(args.count > 2 ? Int(args[2]) ?? (controlKey | optionKey | cmdKey) : (controlKey | optionKey | cmdKey))
var ref: EventHotKeyRef?
let status = RegisterEventHotKey(key, mods, EventHotKeyID(signature: 0x484F4748, id: 1), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
print("registered \(status)")
fflush(stdout)
app.run()
