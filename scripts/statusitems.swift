// Prints, as JSON, every menu bar extra on screen: windows at the status item level and their owners.
// The tests use it to prove Cove puts nothing in the menu bar, while running and while locked.
import CoreGraphics
import Foundation

let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let status = Int(CGWindowLevelForKey(.statusWindow))
let items = list.filter { ($0[kCGWindowLayer as String] as? Int) == status }.map { w -> [String: Any] in
    ["owner": w[kCGWindowOwnerName as String] as? String ?? "", "pid": w[kCGWindowOwnerPID as String] as? Int ?? 0,
     "bounds": w[kCGWindowBounds as String] as? [String: Double] ?? [:]]
}
let data = try JSONSerialization.data(withJSONObject: items)
print(String(data: data, encoding: .utf8) ?? "[]")
