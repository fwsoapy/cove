import Foundation

/// settings.json. Every value has a default and a rule, so a missing, old or damaged entry can never break Cove.
public struct Settings {
    enum Rule {
        case flag(Bool), number(Double, ClosedRange<Double>), choice(String, [String]), address(String)
        /// Process names, comma separated.
        case names

        var standard: Any {
            switch self {
            case .flag(let d): return d
            case .number(let d, _): return d
            case .choice(let d, _): return d
            case .address(let d): return d
            case .names: return ""
            }
        }
        /// The value to keep, or nil when it makes no sense for this setting.
        func accept(_ v: Any) -> Any? {
            switch self {
            case .flag: return (v as? NSNumber)?.boolValue
            case .number(_, let range): return (v as? NSNumber).map { min(max($0.doubleValue, range.lowerBound), range.upperBound) }
            case .choice(_, let all): return (v as? String).flatMap { all.contains($0) ? $0 : nil }
            case .address:
                guard let s = v as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme ?? ""), u.host != nil else { return nil }
                return s
            case .names:
                guard let s = v as? String else { return nil }
                let names = s.split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard names.count <= 20, names.allSatisfy(Self.isProcessName) else { return nil }
                return names.joined(separator: ", ")
            }
        }

        static func isProcessName(_ n: String) -> Bool {
            n.count <= 64 && n.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "._- ".unicodeScalars.contains($0) }
        }
    }

    public static let accents = ["blue", "cyan", "violet", "green", "amber", "rose"]
    static let rules: [String: Rule] = [
        "idleSeconds": .number(60, 15...3600),
        "lockoutMinutes": .number(5, 5...60),
        "suggestions": .flag(true),
        "bookmarksBar": .flag(false),
        "accent": .choice("blue", accents),
        "verticalTabs": .flag(false),
        "sidebarCollapsed": .flag(false),
        "animation": .choice("full", ["full", "reduced", "off"]),
        "adblock": .flag(true),
        "vpn": .flag(false),
        // Which VPN the switch drives. Both are free and need no account.
        "vpnProvider": .choice("touch", ["touch", "planet"]),
        "batterySaver": .flag(false),
        "screenshotMode": .choice("visible", ["visible", "full", "region"]),
        "screenshotClipboard": .flag(true),
        "ytSpeed": .flag(true),
        "ytSponsor": .flag(true),
        "ytLoop": .flag(true),
        "ytQuality": .flag(true),
        "ytNoAutoplay": .flag(true),
        "ytHideShorts": .flag(false),
        "ytHideComments": .flag(false),
        "ytTranscript": .flag(true),
        "darkPages": .flag(true),
        // 0 keeps history forever.
        "historyDays": .number(30, 0...3650),
        // Remote Watch Guard: what to do when someone watches the Mac through Screen Sharing or Remote Management.
        "guard": .flag(true),
        "guardReaction": .choice("panic", ["panic", "lock", "hide"]),
        "guardNames": .names,
        // Minutes before an unused tab sleeps; 0 never.
        "sleepMinutes": .number(10, 0...30),
        "keepPinnedAwake": .flag(true),
        // Off: in full screen the toolbar hides and comes back when the pointer touches the top edge.
        "fullscreenToolbar": .flag(false),
    ]
    public static let sleepChoices = [0, 5, 10, 15, 30]

    private var values: [String: Any] = rules.mapValues(\.standard)
    public private(set) var shortcuts = Shortcut.defaults

    public init() {}
    public init(_ data: Data?) {
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        for (k, v) in o { if let rule = Self.rules[k], let ok = rule.accept(v) { values[k] = ok } }
        for (id, text) in o["shortcuts"] as? [String: String] ?? [:] { try? setShortcut(id, text) }
    }

    public func flag(_ key: String) -> Bool { values[key] as? Bool ?? false }
    public func number(_ key: String) -> Double { values[key] as? Double ?? 0 }
    public func text(_ key: String) -> String { values[key] as? String ?? "" }

    public var json: [String: Any] { values.merging(["shortcuts": shortcuts]) { a, _ in a } }
    public var data: Data {
        (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Keys are the names above, or "shortcuts.<id>". Throws a message that can be shown.
    public mutating func set(_ key: String, _ value: Any) throws {
        if key.hasPrefix("shortcuts.") { return try setShortcut(String(key.dropFirst(10)), value as? String ?? "") }
        guard let rule = Self.rules[key] else { throw CoveError("Unknown setting") }
        guard let ok = rule.accept(value) else {
            if case .address = rule { throw CoveError("Enter a full web address, like https://example.com") }
            if case .names = rule { throw CoveError("Use process names separated by commas, like zoom.us") }
            throw CoveError("That value does not work here")
        }
        if key == "sleepMinutes", let n = ok as? Double, !Self.sleepChoices.contains(Int(n)) { throw CoveError("That value does not work here") }
        values[key] = ok
    }

    /// The extra process names that count as someone watching.
    public var guardNames: [String] { text("guardNames").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    public mutating func setShortcut(_ id: String, _ text: String) throws {
        guard Shortcut.defaults[id] != nil else { throw CoveError("Unknown shortcut") }
        guard let s = Shortcut(text) else { throw CoveError("Hold Command, Control or Option with another key") }
        let pageKey = Shortcut.pageOnly.contains(id)
        guard pageKey || !s.modifiers.subtracting(["shift"]).isEmpty else { throw CoveError("Hold Command, Control or Option with another key") }
        if let use = Shortcut.reserved[s.text] { throw CoveError("Already used for \(use)") }
        if let other = shortcuts.first(where: { $0.key != id && $0.value == s.text })?.key {
            throw CoveError("Already used for \(Shortcut.names[other] ?? other)")
        }
        shortcuts[id] = s.text
    }

    public mutating func resetShortcuts() { shortcuts = Shortcut.defaults }
}

/// A key combination in one fixed spelling: "ctrl+opt+shift+cmd+k".
public struct Shortcut: Equatable {
    public static let order = ["ctrl", "opt", "shift", "cmd"]
    public let modifiers: Set<String>
    public let key: String

    public init?(_ text: String) {
        var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: true).map(String.init)
        guard let k = parts.popLast(), k.count == 1 || ["left", "right", "up", "down", "space"].contains(k) else { return nil }
        guard parts.allSatisfy(Self.order.contains), Set(parts).count == parts.count else { return nil }
        modifiers = Set(parts)
        key = k
    }

    public var text: String { (Self.order.filter(modifiers.contains) + [key]).joined(separator: "+") }
    /// ⌃⌥⇧⌘K
    public var symbols: String {
        let glyph = ["ctrl": "⌃", "opt": "⌥", "shift": "⇧", "cmd": "⌘", "left": "←", "right": "→", "up": "↑", "down": "↓", "space": "Space"]
        return Self.order.filter(modifiers.contains).compactMap { glyph[$0] }.joined() + (glyph[key] ?? key.uppercased())
    }

    /// These work in every app. The others only while Cove is in front.
    public static let global: Set<String> = ["lock", "panic"]
    /// Single keys that only act on a YouTube page.
    public static let pageOnly: Set<String> = ["slower", "faster"]
    public static let defaults = [
        "lock": "ctrl+opt+cmd+l", "panic": "ctrl+opt+cmd+x", "adblock": "opt+cmd+a", "vpn": "opt+cmd+v",
        "commandBar": "cmd+k", "settings": "cmd+,", "bookmark": "cmd+d", "bookmarksBar": "shift+cmd+b",
        "screenshot": "shift+cmd+s", "pip": "opt+cmd+p", "transcript": "opt+cmd+t", "split": "ctrl+shift+s",
        "group": "ctrl+shift+g", "collapse": "ctrl+shift+e", "address": "cmd+l", "sidebar": "opt+cmd+s",
        "private": "shift+cmd+n", "muteTab": "opt+cmd+m", "slower": "[", "faster": "]",
    ]
    public static let names = [
        "lock": "Lock now", "panic": "Panic", "adblock": "Ad blocker", "vpn": "VPN", "commandBar": "Command bar",
        "settings": "Settings", "bookmark": "Bookmark this page", "bookmarksBar": "Bookmarks bar", "screenshot": "Screenshot",
        "pip": "Pop out video", "transcript": "Video transcript", "split": "Split screen", "group": "Group tabs",
        "collapse": "Collapse tab group", "address": "Address field", "sidebar": "Tabs in sidebar", "private": "Private window",
        "muteTab": "Mute tab", "slower": "Slower video", "faster": "Faster video",
    ]
    /// Taking these over would break the browser or the Mac.
    public static let reserved = [
        "cmd+q": "Quit", "cmd+w": "Close tab", "shift+cmd+w": "Close window", "cmd+t": "New tab", "shift+cmd+t": "Reopen closed tab",
        "cmd+n": "New window", "cmd+c": "Copy", "cmd+v": "Paste", "cmd+x": "Cut", "cmd+a": "Select all", "cmd+z": "Undo",
        "shift+cmd+z": "Redo", "cmd+r": "Reload", "shift+cmd+r": "Reload", "cmd+f": "Find", "cmd+g": "Find next", "cmd+p": "Print",
        "cmd+h": "Hide Cove", "opt+cmd+h": "Hide others", "cmd+m": "Minimize", "cmd+space": "Spotlight", "cmd+[": "Back", "cmd+]": "Forward",
        "cmd+left": "moving in text", "cmd+right": "moving in text", "shift+cmd+3": "macOS screenshots", "shift+cmd+4": "macOS screenshots",
        "shift+cmd+5": "macOS screenshots", "cmd+=": "Zoom in", "cmd+-": "Zoom out", "cmd+0": "Actual size", "ctrl+cmd+f": "Full screen",
        "ctrl+cmd+q": "locking the Mac", "shift+cmd+q": "logging out", "opt+cmd+d": "showing the Dock", "cmd+`": "switching windows",
        "ctrl+space": "switching keyboards", "ctrl+opt+space": "switching keyboards", "ctrl+cmd+space": "emoji",
        "opt+cmd+space": "Finder search", "ctrl+up": "Mission Control", "ctrl+down": "app windows", "ctrl+left": "moving between Spaces",
        "ctrl+right": "moving between Spaces", "shift+cmd+/": "Help", "ctrl+cmd+d": "looking up words",
        "shift+cmd+.": "showing hidden files", "ctrl+opt+cmd+8": "inverting colors", "opt+cmd+8": "zoom",
    ]
}
