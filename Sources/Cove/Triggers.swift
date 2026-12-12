import AppKit
import Carbon.HIToolbox
import IOKit.pwr_mgt
import CoveCore

/// Everything that can lock Cove without a click.
final class Triggers {
    /// The closure must finish the lock before it returns: macOS waits for it before sleeping.
    var lock: (String) -> Void = { _ in }
    private var timer: Timer?
    private var lidWasClosed = false

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        for (name, why) in [(NSWorkspace.willSleepNotification, "sleep"),
                            (NSWorkspace.screensDidSleepNotification, "display sleep"),
                            (NSWorkspace.sessionDidResignActiveNotification, "user switch")] {
            ws.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.lock(why) }
        }
        let d = DistributedNotificationCenter.default()
        for (name, why) in [("com.apple.screenIsLocked", "screen lock"), ("com.apple.screensaver.didstart", "screensaver")] {
            d.addObserver(forName: .init(name), object: nil, queue: nil, using: { [weak self] _ in self?.lock(why) })
        }
    }

    /// Runs only while Cove is open.
    func watchIdle(limit: @escaping () -> Double, pid: pid_t, audible: @escaping () -> Bool) {
        lidWasClosed = Self.lidClosed
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let lid = Self.lidClosed
            if lid, !self.lidWasClosed { return self.lock("lid closed") }
            self.lidWasClosed = lid
            let idle = Self.idleSeconds
            guard idle >= limit() else { return }
            if shouldIdleLock(idle: idle, limit: limit(), mediaPlaying: audible() || Self.mediaPlaying(pid)) { self.lock("idle") }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    static var idleSeconds: Double {
        // ~0 means any input event.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    static var lidClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?.takeRetainedValue() as? Bool ?? false
    }

    static func mediaPlaying(_ pid: pid_t) -> Bool {
        var out: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&out) == kIOReturnSuccess,
              let all = out?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return (all[NSNumber(value: pid)] ?? []).contains {
            isMediaAssertion(type: $0[kIOPMAssertionTypeKey] as? String ?? "", name: $0[kIOPMAssertionNameKey] as? String ?? "")
        }
    }
}

/// System wide shortcuts. Carbon hot keys need no Accessibility permission.
enum HotKeys {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef] = []
    private static var installed = false
    /// The combinations Cove holds right now, for the tests.
    private(set) static var registered: [String] = []

    /// US layout key codes, which is what Carbon hot keys use.
    static let codes: [String: Int] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50, "space": 49, "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    /// Drops the old ones; used when the shortcuts change in settings.
    static func clear() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        actions = [:]
        registered = []
    }

    /// False when another app already holds the combination, so Cove would never hear it.
    @discardableResult
    static func register(_ text: String, action: @escaping () -> Void) -> Bool {
        guard let s = Shortcut(text), let key = codes[s.key] else { log("hotkey not understood"); return false }
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
                HotKeys.actions[id.id]?()
                return noErr
            }, 1, &spec, nil, nil)
        }
        let id = UInt32(actions.count + 1)
        actions[id] = action
        var ref: EventHotKeyRef?
        // Exclusive: registering fails instead of sharing the keys with an app that already has them.
        let status = RegisterEventHotKey(UInt32(key), carbonModifiers(s), EventHotKeyID(signature: 0x434F5645, id: id), GetApplicationEventTarget(),
                                         OptionBits(kEventHotKeyExclusive), &ref)
        if status != noErr { log("hotkey \(id) not registered"); return false }
        if let ref { refs.append(ref) }
        registered.append(s.text)
        return true
    }

    private static func carbonModifiers(_ s: Shortcut) -> UInt32 {
        var mods = 0
        if s.modifiers.contains("ctrl") { mods |= controlKey }
        if s.modifiers.contains("opt") { mods |= optionKey }
        if s.modifiers.contains("shift") { mods |= shiftKey }
        if s.modifiers.contains("cmd") { mods |= cmdKey }
        return UInt32(mods)
    }

    /// A shortcut macOS itself has turned on in System Settings, Keyboard, Keyboard Shortcuts.
    static func systemUses(_ text: String) -> Bool {
        guard let s = Shortcut(text), let key = codes[s.key] else { return false }
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        let mods = carbonModifiers(s)
        return all.contains {
            ($0[kHISymbolicHotKeyEnabled as String] as? Bool ?? false) && ($0[kHISymbolicHotKeyCode as String] as? Int) == key
                && UInt32(($0[kHISymbolicHotKeyModifiers as String] as? Int ?? 0) & (controlKey | optionKey | shiftKey | cmdKey)) == mods
        }
    }

    /// The first Control, Option and Command combination no app and no Cove shortcut uses.
    static func freeSuggestion(avoiding used: Set<String>) -> String? {
        for k in "jhgfdsnbvczyuiopqrtwe1234567890" {
            let text = "ctrl+opt+cmd+\(k)"
            guard !used.contains(text), Shortcut.reserved[text] == nil, !systemUses(text), let s = Shortcut(text), let key = codes[s.key] else { continue }
            var ref: EventHotKeyRef?
            guard RegisterEventHotKey(UInt32(key), carbonModifiers(s), EventHotKeyID(signature: 0x434F5646, id: 1), GetApplicationEventTarget(),
                                      OptionBits(kEventHotKeyExclusive), &ref) == noErr, let ref else { continue }
            UnregisterEventHotKey(ref)
            return text
        }
        return nil
    }
}
