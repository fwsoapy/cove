import Foundation
import CoveProbe

/// Remote Watch Guard: notices someone watching or controlling this Mac through Screen Sharing or Remote Management.
/// Once a second while Cove is open: one system call reads every TCP connection and one lists the processes.
/// Nothing is started, nothing is written and nothing is logged.
@MainActor
final class WatchGuard {
    /// Screen Sharing and Remote Management both take control sessions on 5900; Remote Management also uses 3283.
    nonisolated static let ports: [UInt16] = [5900, 3283]
    /// launchd starts it only when someone connects, and it ends with the session.
    nonisolated static let sessionProcesses = ["screensharingd"]

    var seen: () -> Void = {}
    var extraNames: () -> [String] = { [] }
    private var timer: DispatchSourceTimer?

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, Self.sessionActive(extra: self.extraNames()) else { return }
                self.seen()
            }
        }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    nonisolated static func sessionActive(extra: [String]) -> Bool {
        let ports = Self.ports
        if ports.withUnsafeBufferPointer({ cove_inbound_session($0.baseAddress, Int32($0.count)) }) == 1 { return true }
        return running(sessionProcesses + extra) == true
    }

    /// Nil when the process list could not be read.
    nonisolated static func running(_ names: [String]) -> Bool? {
        let copies = names.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        let pointers = copies.map { UnsafePointer($0) }
        let r = pointers.withUnsafeBufferPointer { cove_running($0.baseAddress, Int32(names.count)) }
        return r < 0 ? nil : r == 1
    }

    /// Remote Management on this Mac: "on", "off" or "unknown". ARDAgent runs whenever it is on, idle or not.
    nonisolated static var remoteManagement: String {
        if running(["ARDAgent"]) == true { return "on" }
        let file = "/Library/Application Support/Apple/Remote Desktop/RemoteManagement.launchd"
        guard FileManager.default.fileExists(atPath: file) else { return running(["launchd"]) == nil ? "unknown" : "off" }
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return "unknown" }
        return text.contains("enabled") ? "on" : "off"
    }
}
