import AppKit
import Carbon.HIToolbox
import LocalAuthentication
import CoveCore

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private enum Phase: String { case setup, locked, unlocking, open, locking }

    private var phase = Phase.locked
    private var settings = Settings(try? Data(contentsOf: Paths.settings))
    private var lockout = loadJSON(Lockout.self, Paths.lockout) ?? Lockout()
    private let lockScreen = LockScreen()
    private let bridge = Bridge()
    private let triggers = Triggers()
    private let watchGuard = WatchGuard()
    /// When the guard last saw a session, for the hide reaction.
    private var guardSeenAt = Date.distantPast
    /// Global shortcuts another app or macOS already uses, with a free one to suggest.
    private var hotkeyConflicts: [String: String] = [:]
    private var form: NSWindow?

    private var engine: NSRunningApplication?
    private var engineVersion = ""
    /// What the running engine was started with; the companion handles per-site exceptions from there.
    private var engineDark = true
    private var historyDatabases: [String] = []
    var isLocked: Bool { phase == .locked }
    private var audible = false
    private var firstRun = false
    /// The companion has loaded and put Cove's new tab page in place.
    private var companionReady = false
    /// How long each step of the last unlock took, from Enter (or Touch ID) on. Names only, never pages.
    private(set) var startup: [(name: String, start: Double, end: Double)] = []
    private var unlockBegan = Date()
    private var phaseStart = 0.0, launchedAt = 0.0
    private func mark(_ name: String) {
        let t = Date().timeIntervalSince(unlockBegan)
        startup.append((name, phaseStart, t))
        phaseStart = t
    }
    /// Steps that run beside the others once the engine is up; each is noted once per unlock.
    private func markAfterLaunch(_ name: String) {
        guard phase == .unlocking || phase == .open, launchedAt > 0, !startup.contains(where: { $0.name == name }) else { return }
        startup.append((name, launchedAt, Date().timeIntervalSince(unlockBegan)))
        if phase == .open { sendSettings() }
    }
    private var notice = ""
    private var updating = false
    /// A lock trigger that arrived while a profile was still opening.
    private var lockWhenOpen = false
    private var touchContext: LAContext?
    private var touchWait: Timer?
    private var driver: Driver?
    private var waiters: [String: (Any) -> Void] = [:]
    /// True while the profile setup's hidden engine run approves the extensions Cove comes with.
    private var approving = false
    private var waitCount = 0
    /// Cove has no window while browsing, so macOS would otherwise stretch the timer that notices an idle Mac.
    private let noNap = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Idle lock")

    // MARK: Start and quit

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if stopIfNotInstalled() { return }
        do { try Paths.prepare() } catch { return fail("Cove could not create its folder in Library/Application Support.") }
        // Keeps a second copy from touching the first one's volume.
        let me = NSRunningApplication.current
        if let other = NSRunningApplication.runningApplications(withBundleIdentifier: me.bundleIdentifier ?? "").first(where: { $0 != me }) {
            other.activate(options: [])
            exit(0)
        }
        cleanUpAfterCrash()
        saveSettings()
        log("start \(appVersion)")

        buildMenus()
        bridge.onConnect = { [weak self] role in self?.connected(role) }
        bridge.onMessage = { [weak self] role, m in self?.received(role, m) }
        bridge.onDisconnect = { [weak self] role in
            if role == .companion { self?.audible = false }
            log("\(role) disconnected")
        }
        bridge.start()
        triggers.lock = { [weak self] why in MainActor.assumeIsolated { self?.lock(why) } }
        triggers.start()
        watchGuard.seen = { [weak self] in self?.guardSeen() }
        watchGuard.extraNames = { [weak self] in self?.settings.guardNames ?? [] }
        registerHotKeys()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let ended = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.engineEnded(ended) }
        }

        lockScreen.model.submit = { [weak self] in self?.submitPassword() }
        lockScreen.onEscape = { [weak self] in self?.leaveLockScreen() }
        lockMotion = { [weak self] t in
            motionTime(t, level: self?.settings.text("animation") ?? "full", batterySaver: self?.settings.flag("batterySaver") ?? false,
                       reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }

        if CommandLine.arguments.contains("--drive") { driver = Driver(self) }
        // An existing personal volume from Cove 1.0 is used as it is; the old school one stays on disk until removed in settings.
        if Vault.exists { showLock() } else { showSetup() }
    }

    /// From the disk image or a quarantine copy the paths would break at the next launch.
    private func stopIfNotInstalled() -> Bool {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") else { return false }
        fail("Drag Cove to the Applications folder, then open it from there.")
        return true
    }

    private func fail(_ text: String) {
        let a = NSAlert()
        a.messageText = "Cove cannot start"
        a.informativeText = text
        a.runModal()
        exit(1)
    }

    private func cleanUpAfterCrash() {
        for old in NSRunningApplication.runningApplications(withBundleIdentifier: Engine.bundleID) { old.forceTerminate() }
        if DiskImages.attached()?.isEmpty != true {
            log("found an open volume at start")
            _ = Vault.close()
        }
        Traces.purge()
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        surface()
        return false
    }

    func applicationDidBecomeActive(_ n: Notification) {
        if phase == .locked, form == nil, !lockScreen.isVisible { showLock() }
    }

    func applicationDidResignActive(_ n: Notification) {
        // Already locked and unmounted, so get out of the way of other apps.
        if phase == .locked, touchContext == nil { lockScreen.hide() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch phase {
        case .open: lock("quit", quiet: true)
        case .unlocking, .locking: return .terminateCancel
        case .setup, .locked: break
        }
        return Vault.close() ? .terminateNow : .terminateCancel
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func surface() {
        switch phase {
        case .open: engine?.activate(options: [.activateIgnoringOtherApps])
        case .locked where form == nil: showLock()
        default: form?.makeKeyAndOrderFront(nil)
        }
    }

    private func leaveLockScreen() {
        guard phase == .locked else { return }
        touchContext?.invalidate()
        touchContext = nil
        lockScreen.hide()
        NSApp.hide(nil)
    }

    // MARK: Setup

    private func showSetup() {
        phase = .setup
        NSApp.setActivationPolicy(.regular)
        let m = FormModel()
        m.submit = { [weak self, weak m] in
            guard let self, let m else { return }
            self.createProfile(m)
        }
        let w = formWindow(SetupView(model: m))
        w.delegate = self
        form = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func createProfile(_ m: FormModel) {
        m.busy = true
        m.message = "Creating your encrypted profile"
        let password = m.values[0]
        Task {
            do {
                try await setUp(password: password) { text, p in
                    m.message = text
                    m.progress = p
                }
                m.values = ["", "", "", ""]
                try await open(password: password)
            } catch {
                m.busy = false
                m.message = error.localizedDescription
                if phase != .setup { closeForm(); showLock(message: error.localizedDescription) }
            }
        }
    }

    func setUp(password: String, report: @escaping (String, Double?) -> Void) async throws {
        if !Vault.exists {
            try await Task.detached { try Vault.create(password: password) }.value
            TouchID.store(password)
        }
        try await installEngine(report)
        phase = .locked
        closeForm()
    }

    private func installEngine(_ report: @escaping (String, Double?) -> Void) async throws {
        guard Engine.versions.isEmpty else { return }
        report("Preparing the browser engine", nil)
        do {
            _ = try await Engine.update { p in
                DispatchQueue.main.async { report(p < 1 ? "Downloading the browser engine" : "Preparing the browser engine", p < 1 ? p : nil) }
            }
        } catch let e as URLError {
            log("engine download failed \(e.code.rawValue)")
            throw CoveError("The browser engine could not be downloaded. Check your internet connection and try again.")
        }
    }

    private func closeForm() {
        form?.delegate = nil
        form?.close()
        form = nil
    }

    func windowWillClose(_ n: Notification) {
        guard (n.object as? NSWindow) === form else { return }
        form = nil
        if phase == .setup { NSApp.terminate(nil) } else { showLock() }
    }

    // MARK: Lock screen and unlocking

    private func showLock(message: String = "") {
        phase = .locked
        lockScreen.model.password = ""
        lockScreen.model.message = message
        lockScreen.model.busy = false
        lockScreen.show()
        offerTouchID()
        Engine.prewarm { [weak self] in self?.phase == .locked }
    }

    /// Waits for someone to touch the Mac, because the system prompt gives up after a while.
    private func offerTouchID() {
        touchWait?.invalidate()
        touchWait = nil
        touchContext?.invalidate()
        touchContext = nil
        guard phase == .locked, TouchID.isEnabled, lockout.remaining(now: Date().timeIntervalSince1970) == 0, !remoteSession else { return }
        if Triggers.idleSeconds > 3 {
            touchWait = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                guard Triggers.idleSeconds < 2 else { return }
                t.invalidate()
                MainActor.assumeIsolated {
                    guard let self, self.lockScreen.isVisible else { return }
                    self.offerTouchID()
                }
            }
            return
        }
        let context = LAContext()
        touchContext = context
        Task {
            let password = await Task.detached { TouchID.read(context: context) }.value
            guard touchContext === context else { return }
            touchContext = nil
            if let password, phase == .locked { unlock(password) }
        }
    }

    private func submitPassword() {
        let m = lockScreen.model
        guard phase == .locked, !m.password.isEmpty else { return }
        touchContext?.invalidate()
        touchContext = nil
        unlock(m.password)
    }

    private func unlock(_ password: String) {
        let m = lockScreen.model
        m.busy = true
        m.message = ""
        Task {
            do { try await open(password: password) } catch is Unavailable {
                // Someone is watching the screen: a quiet no that tells them nothing and costs no try.
                showLockKeepingTouchIDQuiet("Unavailable right now", wrong: true)
            } catch {
                showLockKeepingTouchIDQuiet(error is Vault.WrongPassword ? "Wrong password" : error.localizedDescription, wrong: error is Vault.WrongPassword)
            }
        }
    }

    private func showLockKeepingTouchIDQuiet(_ message: String, wrong: Bool = false) {
        phase = .locked
        let m = lockScreen.model
        m.password = ""
        m.busy = false
        if wrong { m.wrong(message) } else { m.message = message }
        if !lockScreen.isVisible { lockScreen.show() }
    }

    private var lockoutWait: Double { settings.number("lockoutMinutes") * 60 }

    /// For the test driver only: the window is usable before the companion, but the tests talk to it at once.
    func waitForCompanion() async throws {
        for _ in 0..<80 where !companionReady && phase == .open { try await Task.sleep(nanoseconds: 100_000_000) }
    }

    func open(password: String) async throws {
        guard phase == .locked else { throw CoveError("Cove is busy") }
        // Before the password is even tried, so it does not count as a wrong one.
        if remoteSession { throw Unavailable() }
        lockout.wait = lockoutWait
        let wait = lockout.remaining(now: Date().timeIntervalSince1970)
        guard wait == 0 else { throw CoveError("Too many tries. Wait \(Int((wait / 60).rounded(.up))) min.") }
        phase = .unlocking
        let began = Date()
        unlockBegan = began
        startup = []
        phaseStart = 0
        launchedAt = 0
        func since() -> String { String(format: "%.1f", Date().timeIntervalSince(began)) }
        var timing = ""
        do {
            try await Task.detached { try Vault.mount(password: password) }.value
        } catch {
            phase = .locked
            if error is Vault.WrongPassword {
                lockout.fail(now: Date().timeIntervalSince1970)
                saveJSON(lockout, Paths.lockout)
                log("wrong password")
            }
            throw error
        }
        timing += "mounted \(since())"
        mark("Password check and mount")
        lockout.succeed()
        saveJSON(lockout, Paths.lockout)
        // Also renews a key that a new fingerprint made invalid.
        TouchID.store(password)

        var launchTried = false
        do {
            try await installEngine { [weak self] text, n in
                self?.lockScreen.model.message = n.map { "\(text) \(Int($0 * 100))%" } ?? text
            }
            guard let version = Engine.versions.first else { throw CoveError("The browser engine is missing") }
            mark("Engine check")
            engineVersion = version
            let config = EngineConfig(mount: Paths.mount.path, extensions: Paths.resources.appendingPathComponent("extension").path,
                                      battery: settings.flag("batterySaver"), dark: settings.flag("darkPages"))
            engineDark = config.dark
            historyDatabases = config.historyDatabases
            let setup = try Engine.configure(config)
            firstRun = setup.first
            if setup.approve {
                lockScreen.model.message = "Setting up your profile, about 20 seconds"
                // Approving an extension enables it: that is the setup's doing, not the user's, so it is not saved.
                approving = true
                defer { approving = false }
                do { try await Task.detached { try Engine.approveExtensions(config, version: version) }.value } catch {
                    // The companion opens the store pages instead.
                    log("profile setup failed")
                }
                lockScreen.model.message = ""
                // The hidden run above connected too and used it up.
                firstRun = setup.first
            }
            companionReady = false
            timing += ", configured \(since())"
            mark(firstRun ? "Profile settings and extension install" : "Profile settings")
            launchTried = true
            let started = try await Engine.launch(config, version: version)
            engine = started
            timing += ", started \(since())"
            mark("Browser launch")
            launchedAt = phaseStart
            for _ in 0..<150 where !Engine.hasWindow(started.processIdentifier) && !started.isTerminated {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if !Engine.hasWindow(started.processIdentifier) { log("no window after 15 s") }
            timing += ", window \(since())"
            mark("Session restore and window")
            guard !started.isTerminated else { throw CoveError("The browser engine did not start") }
        } catch {
            log("open failed")
            // A new engine that never got going is removed, so the next unlock uses the previous one again.
            if Engine.versions.count > 1, Engine.versions.first == engineVersion, launchTried, engine?.isTerminated ?? true {
                try? FileManager.default.removeItem(at: Engine.app(engineVersion).deletingLastPathComponent())
                log("new engine failed; back to the previous one")
            }
            stopEngine()
            Traces.purge()
            _ = Vault.close()
            phase = .locked
            lockWhenOpen = false
            throw error
        }

        phase = .open
        // The new engine works, so older ones can go.
        Engine.removeOldVersions()
        lockScreen.model.password = ""
        lockScreen.model.opening = true
        lockScreen.model.busy = false
        lockScreen.hide(reveal: lockMotion(0.35))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.lockScreen.model.opening = false }
        NSApp.setActivationPolicy(.accessory)
        engine?.activate(options: [.activateIgnoringOtherApps])
        mark("Show the window")
        log("open, engine \(engineVersion), seconds: \(timing), ready \(since())")
        let opened = engine
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if let self, self.engine === opened, self.phase == .open, !self.companionReady { log("companion late") }
        }
        triggers.watchIdle(limit: { [weak self] in self?.settings.number("idleSeconds") ?? 60 }, pid: engine!.processIdentifier,
                           audible: { [weak self] in self?.audible ?? false })
        if settings.flag("guard") { watchGuard.start() }
        if lockWhenOpen { return lock("trigger while opening") }
        // After the first pages have loaded, so the download never competes with them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            if let self, self.engine === opened, self.phase == .open { self.checkForUpdate() }
        }
    }

    // MARK: Locking

    @objc func lockNow() { if phase == .open { lock("hotkey or menu", overlay: true) } else { surface() } }

    /// Finishes before it returns: engine gone, traces removed, volume unmounted.
    /// Silent leaves no line in the log: the guard's lock must not say that it happened.
    func lock(_ why: String, quiet: Bool = false, overlay: Bool = false, silent: Bool = false) {
        if phase == .unlocking { lockWhenOpen = true }
        guard phase == .open else { return }
        phase = .locking
        lockWhenOpen = false
        if !silent { log("lock: \(why)") }
        triggers.stopWatching()
        watchGuard.stop()
        // Covers the pages at once, before the slower steps. If another app is in front, hide instead of covering it.
        let front = overlay || engine?.isActive == true || why != "idle"
        if quiet || !front { engine?.hide() } else {
            let m = lockScreen.model
            m.password = ""
            m.message = ""
            m.busy = true
            m.opening = false
            lockScreen.show(fade: lockMotion(0.25))
        }
        stopEngine()
        // Asked for by the companion after it deleted history; the marker lives in the volume, so a crash keeps it.
        let marker = Paths.mount.appendingPathComponent(".compact")
        if FileManager.default.fileExists(atPath: marker.path) {
            Engine.compact(historyDatabases)
            try? FileManager.default.removeItem(at: marker)
        }
        Traces.purge()
        let clean = Vault.close()
        audible = false
        firstRun = false
        notice = ""
        phase = .locked
        if !silent || !clean { log(clean ? "locked" : "lock incomplete") }
        if quiet { return }
        if front { showLock(message: clean ? "" : "The volume is still busy. Restart the Mac to be safe.") }
    }

    // MARK: Panic

    private var panicking = false
    private var shellHidden = false

    /// Everything out of sight and silent at once, then lock and quit. Nothing animates and nothing is left to see:
    /// no lock screen, no Dock or menu bar icon. The next start shows the normal lock screen.
    /// Silent: started by the guard, so nothing in the log says it ran; its time is kept inside the volume instead.
    func panic(silent: Bool = false) {
        guard !panicking else { return }
        panicking = true
        let began = DispatchTime.now()
        func ms() -> Int { Int((DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1_000_000) }
        let pid = engine?.processIdentifier ?? Engine.running.first?.processIdentifier ?? 0

        // 1. Hidden. The shell hides the engine's windows from inside (browser, private, settings, command bar,
        // screenshot overlay, picture in picture); hiding the engine from here covers a shell that is slow to answer.
        shellHidden = false
        bridge.send(["type": "panic"], to: .shell)
        touchWait?.invalidate()
        touchContext?.invalidate()
        touchContext = nil
        for w in NSApp.windows { w.animationBehavior = .none; w.alphaValue = 0; w.orderOut(nil) }
        lockScreen.hide()
        form?.delegate = nil
        form = nil
        NSApp.setActivationPolicy(.prohibited)
        for e in Engine.running { e.hide() }
        CATransaction.flush()  // out to the window server now, not when the run loop next turns
        let launcherHidden = ms()

        // 2. Silent: the engine's audio service goes at once, and every tab is muted so a restarted one stays quiet.
        if pid > 0 { DispatchQueue.global(qos: .userInteractive).async { run("/usr/bin/pkill", ["-KILL", "-P", "\(pid)", "-f", "AudioService"]) } }
        bridge.send(["type": "act", "do": "silence"], to: .companion)
        let end = Date().addingTimeInterval(0.3)
        while !shellHidden, Engine.running.contains(where: { !$0.isHidden }), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        let hidden = ms()

        // 3. Locked: the engine quits the normal way so tabs come back, then the volume closes, forced if it is busy.
        triggers.stopWatching()
        watchGuard.stop()
        if silent { noteGuard() }
        phase = .locking
        // SIGTERM is the engine's own quit without questions: it saves the tabs and skips "leave site" and download prompts.
        if engine == nil, let e = Engine.running.first { engine = e }
        stopEngine(signal: true)
        for e in Engine.running { e.forceTerminate() }
        let quit = ms()
        Traces.purge()
        let closed = Vault.close()
        if !closed { keepClosing() }
        if !silent { log("panic: launcher hidden \(launcherHidden) ms, all hidden \(hidden) ms (shell \(shellHidden ? "answered" : "silent")), engine quit \(quit) ms, \(closed ? "unmounted" : "still busy, retrying") \(ms()) ms, began at \(began.uptimeNanoseconds)") }

        // 4. Gone: no window, icon, notification or lock screen stays behind.
        exit(0)
    }

    /// A volume that would not let go: keep forcing it closed after Cove itself has quit.
    private func keepClosing() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Only Cove's own images, found again on every try; stops once none is attached, or after ten minutes.
        p.arguments = ["-c", """
            for i in $(seq 300); do
              d=$(/usr/bin/hdiutil info | /usr/bin/awk '/^image-path/ { c = index($0, "/Library/Application Support/Cove/") > 0 } c && /^[/]dev[/]disk[0-9]+[[:space:]]/ { print $1; c = 0 }')
              [ -z "$d" ] && exit 0
              for x in $d; do /usr/bin/hdiutil detach -force "$x" >/dev/null 2>&1; done
              sleep 2
            done
            """]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    /// Asks the engine to quit so tabs are saved, then insists.
    private func stopEngine(signal: Bool = false) {
        guard let e = engine else { return }
        engine = nil
        let pid = e.processIdentifier
        guard pid > 0 else { return }
        func alive() -> Bool { kill(pid, 0) == 0 }
        func wait(_ seconds: Double) {
            let end = Date().addingTimeInterval(seconds)
            while alive(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        }
        if signal { kill(pid, SIGTERM) } else { e.terminate() }
        wait(5)
        if alive() {
            log("engine forced to quit")
            kill(pid, SIGKILL)
            wait(2)
        }
    }

    /// Cmd+Q in the browser, or a crash: full quit, the password is needed to open Cove again.
    private func engineEnded(_ ended: NSRunningApplication?) {
        guard phase == .open, let e = engine, ended?.processIdentifier == e.processIdentifier else { return }
        lock("engine quit", quiet: true)
        NSApp.terminate(nil)
    }

    // MARK: Companion extension and shell

    private func connected(_ role: Bridge.Role) {
        if role == .companion { log("companion connected"); sendHello() } else { markAfterLaunch("Cove toolbar"); sendSettings() }
    }

    private func sendHello() {
        bridge.send(["type": "hello", "settings": settings.json, "notice": notice, "firstRun": firstRun, "engineDark": engineDark], to: .companion)
        firstRun = false
    }

    private var settingsMessage: [String: Any] {
        ["type": "settings", "settings": settings.json, "school": FileManager.default.fileExists(atPath: Paths.oldSchool.path),
         "engine": engineVersion, "version": appVersion, "notice": notice, "engineDark": engineDark,
         "guardLast": guardLast, "remoteManagement": WatchGuard.remoteManagement, "hotkeyConflicts": hotkeyConflicts,
         "startup": startup.map { [$0.name, $0.start, $0.end] }]
    }

    /// Both the shell and the companion keep a copy.
    private func sendSettings() {
        bridge.send(settingsMessage, to: .shell)
        bridge.send(settingsMessage, to: .companion)
    }

    private func saveSettings() {
        do { try settings.data.write(to: Paths.settings, options: .atomic) } catch { log("could not save settings.json") }
    }

    /// Checks, saves and shares a change. Returns a message to show when the value was refused.
    @discardableResult
    func apply(_ key: String, _ value: Any) -> String? {
        do {
            if key == "shortcuts", value as? String == "reset" { settings.resetShortcuts() } else { try settings.set(key, value) }
        } catch {
            sendSettings()
            return (error as? CoveError)?.message ?? "That did not work"
        }
        saveSettings()
        if key.hasPrefix("shortcuts") { registerHotKeys() }
        if key == "batterySaver" { bridge.send(["type": "battery", "on": settings.flag("batterySaver")], to: .companion) }
        if key == "guard", phase == .open { settings.flag("guard") ? watchGuard.start() : watchGuard.stop() }
        sendSettings()
        return nil
    }

    private func registerHotKeys() {
        HotKeys.clear()
        let actions: [(String, () -> Void)] = [("lock", { [weak self] in self?.lockNow() }), ("panic", { [weak self] in self?.panic() })]
        var taken: [String: String] = [:]
        for (id, action) in actions {
            let text = settings.shortcuts[id] ?? Shortcut.defaults[id]!
            if !HotKeys.register(text, action: action) || HotKeys.systemUses(text) { taken[id] = "" }
        }
        // A free combination to offer for each, never one Cove already uses.
        for id in taken.keys {
            let used = Set(settings.shortcuts.values).union(taken.values)
            taken[id] = HotKeys.freeSuggestion(avoiding: used) ?? ""
        }
        hotkeyConflicts = taken
        if !taken.isEmpty { log("global shortcut taken: \(taken.keys.sorted().joined(separator: ", "))") }
    }

    // MARK: Remote Watch Guard

    private struct Unavailable: LocalizedError { var errorDescription: String? { "Unavailable right now" } }

    /// A Screen Sharing or Remote Management session is on now (and the guard is on).
    private var remoteSession: Bool { settings.flag("guard") && WatchGuard.sessionActive(extra: settings.guardNames) }

    private func guardSeen() {
        guard phase == .open, settings.flag("guard") else { return }
        let fresh = Date().timeIntervalSince(guardSeenAt) > 3
        guardSeenAt = Date()
        switch settings.text("guardReaction") {
        case "lock":
            noteGuard()
            lock("guard", quiet: true, silent: true)
        case "hide":
            // Kept out of sight for as long as the session lasts.
            if fresh { noteGuard(); bridge.send(["type": "act", "do": "silence"], to: .companion) }
            lockScreen.hide()
            for e in Engine.running where !e.isHidden { e.hide() }
        default:
            panic(silent: true)
        }
    }

    private static let guardFile = ".guard-last"
    /// The time it last acted, kept only inside the encrypted volume.
    private func noteGuard() {
        guard Vault.isMounted else { return }
        try? Data(ISO8601DateFormatter().string(from: Date()).utf8).write(to: Paths.mount.appendingPathComponent(Self.guardFile), options: .atomic)
    }
    private var guardLast: String {
        guard Vault.isMounted, let d = try? Data(contentsOf: Paths.mount.appendingPathComponent(Self.guardFile)) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    private func received(_ from: Bridge.Role, _ m: [String: Any]) {
        // Messages between the shell and the companion pass straight through and are never stored or logged.
        if let to = m["to"] as? String {
            if to == "companion", from == .shell { bridge.send(m, to: .companion) }
            if to == "shell", from == .companion { bridge.send(m, to: .shell) }
            // Only once the companion has applied the saved positions: before that the states are the engine's defaults.
            if m["type"] as? String == "ext", from == .companion, m["settled"] as? Bool != false, !approving {
                for k in ["adblock", "vpn"] {
                    if let on = m[k] as? Bool, settings.flag(k) != on { try? settings.set(k, on); saveSettings() }
                }
            }
            if let w = m["type"] as? String, let done = waiters.removeValue(forKey: w) { done(m) }
            return
        }
        switch m["type"] as? String {
        case "step":
            // Where the companion's start got to; step names are fixed words from bg.js.
            if let step = m["step"] as? String, step.count < 40 { log("companion \(step)") }
        case "ready":
            companionReady = true
            markAfterLaunch("Extensions and tabs")
        case "compact" where from == .companion && Vault.isMounted:
            FileManager.default.createFile(atPath: Paths.mount.appendingPathComponent(".compact").path, contents: nil)
        case "audible": audible = m["on"] as? Bool ?? false
        case "lastWindowClosed" where phase == .open:
            lock("last window closed", quiet: true)
            NSApp.terminate(nil)
        case "state": driver?.gotState(m["state"] ?? [:])
        case "set" where from == .shell:
            if let key = m["key"] as? String, let message = apply(key, m["value"] ?? NSNull()) {
                bridge.send(["type": "settingError", "message": message], to: .shell)
            }
        case "lock" where from == .shell: lockNow()
        case "quit" where from == .shell:
            lock("quit", quiet: true)
            NSApp.terminate(nil)
        case "panic" where from == .shell: panic()
        case "panicHidden" where from == .shell: shellHidden = true
        case "changePassword" where from == .shell: changePassword()
        case "checkUpdate" where from == .shell: checkForUpdate()
        case "diagnostics" where from == .shell: copyDiagnostics()
        case "removeSchool" where from == .shell:
            do { try Vault.removeOldSchool(); log("old school profile removed") } catch { log("old school profile not removed") }
            sendSettings()
        case "probe", "audit": waiters.removeValue(forKey: m["type"] as? String ?? "")?(m["answer"] ?? [:])
        default: break
        }
    }

    func send(_ m: [String: Any]) { bridge.send(m, to: .companion) }
    func sendShell(_ m: [String: Any]) { bridge.send(m, to: .shell) }

    /// Waits for one message of a type, for the test driver.
    func wait(for type: String, seconds: Double = 8, _ done: @escaping (Any) -> Void) {
        waiters[type] = done
        waitCount += 1
        let mine = waitCount
        // Only this wait's own timer may give up on it: an earlier wait's timer must not cut a later one short.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.waitCount == mine, let w = self.waiters.removeValue(forKey: type) else { return }
            w(["error": "no answer"])
        }
    }

    @objc func toggleBattery() { apply("batterySaver", !settings.flag("batterySaver")) }

    // MARK: Updates

    private func checkForUpdate() {
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            do {
                guard let v = try await Engine.update(progress: { _ in }) else { return }
                notice = "Update \(v) is ready and starts at the next unlock"
                if phase == .open { sendSettings() }
            } catch { log("update check failed") }
        }
    }

    // MARK: Menus

    private var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    private func buildMenus() {
        // Cove has no menu bar extras. What the old menu bar icon did is here, in the engine's Cove menu and in the command bar.
        // Without an Edit menu, paste does not work in the password fields.
        let main = NSMenu()
        let appMenu = NSMenu(title: "Cove"), edit = NSMenu(title: "Edit")
        appMenu.delegate = self
        appMenu.autoenablesItems = false
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for m in [appMenu, edit] { let i = NSMenuItem(); i.submenu = m; main.addItem(i) }
        NSApp.mainMenu = main
        menuNeedsUpdate(appMenu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, key: String = "", enabled: Bool = true) -> NSMenuItem {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            i.target = self
            i.isEnabled = enabled && action != nil
            return i
        }
        let open = phase == .open, ready = open || phase == .locked
        _ = add(open ? "Lock Now" : "Unlock Cove", #selector(lockNow), enabled: ready)
        add("Battery Saver", #selector(toggleBattery)).state = settings.flag("batterySaver") ? .on : .off
        menu.addItem(.separator())
        _ = add("Change Password…", #selector(changePassword), enabled: ready)
        _ = add("Copy Diagnostics", #selector(copyDiagnostics))
        if !notice.isEmpty { _ = add(notice, nil) }
        menu.addItem(.separator())
        let quit = add("Quit Cove", #selector(NSApplication.terminate(_:)), key: "q")
        quit.target = NSApp
    }

    @objc private func changePassword() {
        // The disk image has to be closed while its password changes.
        if phase == .open { lock("password change", quiet: true) }
        guard phase == .locked, form == nil else { return }
        lockScreen.hide()
        NSApp.setActivationPolicy(.regular)
        let m = FormModel()
        m.submit = { [weak self, weak m] in
            guard let self, let m, !m.busy else { return }
            m.busy = true
            m.message = ""
            let (old, new) = (m.values[0], m.values[1])
            Task {
                do {
                    try await self.change(old: old, new: new)
                    self.form?.close()
                } catch {
                    m.busy = false
                    m.message = error is Vault.WrongPassword ? "The current password is wrong" : error.localizedDescription
                }
            }
        }
        let w = formWindow(ChangePasswordView(model: m))
        w.delegate = self
        form = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func change(old: String, new: String) async throws {
        lockout.wait = lockoutWait
        let wait = lockout.remaining(now: Date().timeIntervalSince1970)
        guard wait == 0 else { throw CoveError("Too many tries. Wait \(Int((wait / 60).rounded(.up))) min.") }
        do {
            try await Task.detached { try Vault.changePassword(old: old, new: new) }.value
        } catch {
            if error is Vault.WrongPassword { lockout.fail(now: Date().timeIntervalSince1970); saveJSON(lockout, Paths.lockout) }
            throw error
        }
        TouchID.forget()
        TouchID.store(new)
        log("password changed")
    }

    @objc private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnostics(), forType: .string)
    }

    func diagnostics() -> String {
        let lines = ((try? String(contentsOf: Paths.log, encoding: .utf8)) ?? "").split(separator: "\n").suffix(60)
        return """
            Cove \(appVersion)
            macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
            memory \(ProcessInfo.processInfo.physicalMemory >> 30) GB
            state \(phase.rawValue), volume mounted \(Vault.isMounted)
            engines \(Engine.versions.joined(separator: ", "))
            touch id \(TouchID.isAvailable), enrolled \(TouchID.isEnabled), old school profile \(FileManager.default.fileExists(atPath: Paths.oldSchool.path))
            battery saver \(settings.flag("batterySaver")), idle limit \(Int(settings.number("idleSeconds")))
            last unlock \(startup.map { "\($0.name) \(String(format: "%.2f", $0.end - $0.start))s" }.joined(separator: ", "))

            \(lines.joined(separator: "\n"))
            """
    }

    func showLockState(password: String, message: String, wrong: Bool) {
        guard phase == .locked else { return }
        if !lockScreen.isVisible { lockScreen.show() }
        lockScreen.model.password = password
        if wrong { lockScreen.model.wrong(message) } else { lockScreen.model.message = message }
    }

    func showNotice(_ text: String) {
        notice = text
        sendSettings()
    }

    var status: [String: Any] {
        ["phase": phase.rawValue, "mounted": Vault.isMounted, "engine": engineVersion, "pid": engine.map { Int($0.processIdentifier) } ?? 0,
         "audible": audible, "hotkeys": settings.shortcuts["lock"] ?? "", "globalKeys": HotKeys.registered,
         "appMenu": NSApp.mainMenu?.items.first?.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? [], "hotkeyConflicts": hotkeyConflicts,
         "startup": startup.map { [$0.name, $0.start, $0.end] }, "media": engine.map { Triggers.mediaPlaying($0.processIdentifier) } ?? false, "lockScreen": lockScreen.isVisible]
    }
}
