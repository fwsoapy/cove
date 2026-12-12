import AppKit
import CoveCore

/// Test control for CI: `Cove --drive` reads one JSON command per line on stdin and answers on stdout.
/// It gives no extra access, since opening a profile still needs its password.
@MainActor
final class Driver {
    private unowned let c: Controller
    private var stateWaiter: CheckedContinuation<Any, Never>?
    private var asked = 0
    /// The test's number for the command being handled, echoed in its answer so a late answer is never taken for the next one.
    private var id: Any = NSNull()

    init(_ c: Controller) {
        self.c = c
        Thread.detachNewThread { [weak self] in
            while let line = readLine() {
                let done = DispatchSemaphore(value: 0)
                Task { @MainActor in
                    await self?.handle(line)
                    done.signal()
                }
                done.wait()
            }
        }
    }

    func gotState(_ s: Any) {
        stateWaiter?.resume(returning: s)
        stateWaiter = nil
    }

    private func reply(_ o: [String: Any]) {
        var o = o
        o["id"] = id
        let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        FileHandle.standardOutput.write(d + Data("\n".utf8))
    }

    private func handle(_ line: String) async {
        id = NSNull()
        guard let m = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return reply(["error": "bad command"]) }
        id = m["id"] ?? NSNull()
        let s = { (k: String) in m[k] as? String ?? "" }
        do {
            switch s("cmd") {
            case "setup": try await c.setUp(password: s("password")) { _, _ in }
            case "open":
                try await c.open(password: s("password"))
                try await c.waitForCompanion()
            case "lock": c.lock("driver", overlay: true)
            // Answers first: Cove is gone a moment later. The timings are in cove.log.
            case "panic":
                // "at" lets the test time from this moment, on the clock every process shares.
                reply(["ok": true, "status": c.status, "at": DispatchTime.now().uptimeNanoseconds])
                c.panic()
                return
            case "change": try await c.change(old: s("password"), new: s("new"))
            case "battery": c.toggleBattery()
            case "send": c.send(m["message"] as? [String: Any] ?? [:])
            case "shell": c.sendShell(m["message"] as? [String: Any] ?? [:])
            case "set":
                if let error = c.apply(s("key"), m["value"] ?? NSNull()) { return reply(["error": error, "status": c.status]) }
            case "probe", "audit", "ask":
                // probe: the shell describes its windows. audit: the shell checks its own layout.
                // ask: a companion action, then wait for the reply of the given type.
                let type = s("cmd") == "ask" ? s("reply") : s("cmd")
                let answer = await withCheckedContinuation { (k: CheckedContinuation<Any, Never>) in
                    c.wait(for: type, seconds: m["seconds"] as? Double ?? 10) { k.resume(returning: $0) }
                    if type == "probe" || type == "audit" { c.sendShell(["type": type]) } else { c.send(m["message"] as? [String: Any] ?? [:]) }
                }
                return reply(["answer": answer, "status": c.status])
            case "removeSchool": try Vault.removeOldSchool()
            // For the visual audit's pictures of the lock screen and of notices.
            case "lockScreen": c.showLockState(password: s("password"), message: s("message"), wrong: m["wrong"] as? Bool ?? false)
            case "notice": c.showNotice(s("text"))
            // Tests read and change the profile's files while Cove is locked, the way an upgrade would find them.
            case "mount":
                guard !Vault.isMounted else { throw CoveError("Lock Cove first") }
                try Vault.mount(password: s("password"))
                return reply(["mount": Paths.mount.path, "status": c.status])
            case "close":
                guard c.isLocked else { throw CoveError("Cove is open") }
                return reply(["closed": Vault.close(), "status": c.status])
            case "cycle":
                // Opens and closes the volume with the code a lock and an unlock use, without the browser.
                guard !Vault.isMounted else { throw CoveError("Lock Cove first") }
                var stuck = 0
                for _ in 0..<(m["times"] as? Int ?? 50) {
                    try Vault.mount(password: s("password"))
                    if !Vault.close() { stuck += 1 }
                }
                return reply(["stuck": stuck, "mounted": Vault.isMounted, "status": c.status])
            case "diagnostics": return reply(["text": c.diagnostics()])
            // What Remote Watch Guard sees right now, timed, for the tests of its signals and its cost.
            case "guard":
                let t = DispatchTime.now()
                let active = WatchGuard.sessionActive(extra: m["extra"] as? [String] ?? [])
                let us = (DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1000
                return reply(["active": active, "micros": us, "remoteManagement": WatchGuard.remoteManagement, "status": c.status])
            case "state":
                let state = await withCheckedContinuation { (k: CheckedContinuation<Any, Never>) in
                    stateWaiter = k
                    asked += 1
                    let this = asked
                    c.send(["type": "state"])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                        if self?.asked == this { self?.gotState(["error": "no answer from the extension"]) }
                    }
                }
                return reply(["state": state, "status": c.status])
            default: break
            }
            reply(["ok": true, "status": c.status])
        } catch {
            reply(["error": error is Vault.WrongPassword ? "wrong password" : error.localizedDescription, "status": c.status])
        }
    }
}
