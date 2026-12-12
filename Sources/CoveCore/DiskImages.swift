import Foundation

/// Secrets go in through `input` (stdin), never through `args`.
@discardableResult
public func run(_ tool: String, _ args: [String], input: Data? = nil) -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let out = Pipe(), stdin = Pipe()
    p.standardOutput = out
    p.standardError = out
    p.standardInput = stdin
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    if let input { try? stdin.fileHandleForWriting.write(contentsOf: input) }
    try? stdin.fileHandleForWriting.close()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// An image that is unmounted but still attached stays decrypted, and macOS mounts it again without asking for
/// the password. So a profile only counts as closed when its image is detached.
public enum DiskImages {
    public static let hdiutil = "/usr/bin/hdiutil"
    private static let folder = "/Library/Application Support/Cove/"

    /// Whole-disk devices of Cove's attached images, from `hdiutil info -plist`. Nil when the list is unreadable.
    public static func devices(info: String) -> [String]? {
        // Warnings can surround the list, because stderr comes along.
        guard let from = info.range(of: "<?xml"), let to = info.range(of: "</plist>", options: .backwards), from.lowerBound < to.upperBound,
              let root = (try? PropertyListSerialization.propertyList(from: Data(info[from.lowerBound..<to.upperBound].utf8), format: nil)) as? [String: Any],
              let images = root["images"] as? [[String: Any]] else { return nil }
        var found: [String] = []
        for image in images where (image["image-path"] as? String ?? "").contains(folder) {
            let disks = (image["system-entities"] as? [[String: Any]] ?? []).compactMap { $0["dev-entry"] as? String }
                .filter { $0.range(of: "^/dev/disk[0-9]+$", options: .regularExpression) != nil }
            // Attached without a device to detach: must not pass for closed.
            if disks.isEmpty { return nil }
            found += disks.sorted()
        }
        return found
    }

    public static func attached() -> [String]? { devices(info: run(hdiutil, ["info", "-plist"]).output) }

    /// True once no Cove image is attached. An unreadable list counts as still open.
    public static func detachAll() -> Bool {
        for attempt in 0..<10 {
            if let devices = attached() {
                if devices.isEmpty { return true }
                for d in devices { run(hdiutil, ["detach", d] + (attempt > 0 ? ["-force"] : [])) }
            }
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
        }
        return attached()?.isEmpty == true
    }
}
