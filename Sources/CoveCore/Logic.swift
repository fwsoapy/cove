import Foundation

// MARK: - Wrong password lockout

public struct Lockout: Codable, Equatable {
    public static let limit = 10
    public static let duration = 300.0
    /// Seconds to wait after the limit. Settings can only make it longer.
    public var wait = Lockout.duration
    public private(set) var failures = 0
    public private(set) var lockedAt: Double?

    public init() {}

    /// Seconds left, 0 when unlocking is allowed.
    public func remaining(now: Double) -> Double {
        guard let t = lockedAt else { return 0 }
        // Turning the clock back must not shorten the wait, and must not lock forever either.
        return now < t ? wait : max(0, t + wait - now)
    }

    public mutating func fail(now: Double) {
        if lockedAt != nil, remaining(now: now) == 0 { succeed() }
        failures += 1
        if failures >= Lockout.limit, lockedAt == nil { lockedAt = now }
    }

    public mutating func succeed() { failures = 0; lockedAt = nil }
}

// MARK: - Idle

/// Power assertions Chromium takes while something plays or a call is running. A plain download does not count.
public func isMediaAssertion(type: String, name: String) -> Bool {
    if type == "PreventUserIdleDisplaySleep" || type == "NoDisplaySleepAssertion" { return true }
    let n = name.lowercased()
    return ["audio", "video", "webrtc", "wake lock"].contains { n.contains($0) }
}

public func shouldIdleLock(idle: Double, limit: Double, mediaPlaying: Bool) -> Bool {
    idle >= limit && !mediaPlaying
}

// MARK: - Engine feed

public struct EngineRelease: Equatable {
    public let version: String
    public let url: URL
}

public func parseEngineFeed(_ data: Data, platform: String) throws -> EngineRelease {
    struct Feed: Decodable {
        struct Channel: Decodable { let version: String; let downloads: [String: [Download]] }
        struct Download: Decodable { let platform: String; let url: String }
        let channels: [String: Channel]
    }
    guard let stable = try JSONDecoder().decode(Feed.self, from: data).channels["Stable"],
          let item = stable.downloads["chrome"]?.first(where: { $0.platform == platform }),
          let url = URL(string: item.url),
          url.scheme == "https", url.host == "storage.googleapis.com",
          stable.version.range(of: #"^\d+(\.\d+){3}$"#, options: .regularExpression) != nil
    else { throw CoveError("The engine update list was not in the expected form") }
    return EngineRelease(version: stable.version, url: url)
}

public func isNewer(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
        if l != r { return l > r }
    }
    return false
}

// MARK: - Native messaging frames: 4 byte little endian length, then JSON

public struct FrameReader {
    private var buffer = Data()
    public init() {}

    /// Returns complete messages, or nil when the peer sends something that is not a valid frame.
    public mutating func feed(_ data: Data) -> [[String: Any]]? {
        buffer.append(data)
        var out: [[String: Any]] = []
        while buffer.count >= 4 {
            let n = buffer.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            guard n <= 80 << 20 else { return nil }
            guard buffer.count >= 4 + n else { break }
            let body = Data(buffer.dropFirst(4).prefix(n))
            buffer = Data(buffer.dropFirst(4 + n))
            guard let m = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
            out.append(m)
        }
        return out
    }
}

public func frame(_ message: [String: Any]) -> Data {
    let body = (try? JSONSerialization.data(withJSONObject: message)) ?? Data("{}".utf8)
    return Data((0..<4).map { UInt8(body.count >> (8 * $0) & 255) }) + body
}

// MARK: - Engine configuration

public enum ExtensionID {
    public static let core = "bolcjoidhfgddfjdlmneejnklmelbhmg"
    public static let pie = "jpkfgepcmmchgfbjblnodjhldacghenp"
    public static let touch = "bihmplhobchoageeokmgbdihknkjbknd"
    public static let planet = "hipncndjamdcmphkgngojegjblibadbe"
    /// The VPNs Cove comes with, the default first. Settings, Extensions picks which one the VPN switch drives.
    public static let vpns = [touch, planet]
    /// Cove 1.4's VPN (CyberGhost). No longer installed; an upgrade removes it.
    public static let oldVPN = "ffbkglfijbcbgblgflchnbphjdllaogb"
    /// Installed from the Chrome Web Store by the engine itself.
    public static let store = [pie] + vpns
}

/// Merges b into a; b wins, dictionaries are merged key by key.
public func deepMerge(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] {
    a.merging(b) { old, new in
        if let o = old as? [String: Any], let n = new as? [String: Any] { return deepMerge(o, n) }
        return new
    }
}

public struct EngineConfig {
    public let mount: String, extensions: String, battery: Bool, dark: Bool
    public init(mount: String, extensions: String, battery: Bool, dark: Bool = true) {
        self.mount = mount
        self.extensions = extensions
        self.battery = battery
        self.dark = dark
    }

    public var userData: String { mount + "/Data" }
    public var downloads: String { mount + "/Downloads" }
    public var temp: String { mount + "/tmp" }

    public var arguments: [String] {
        let packs = ["core", "theme"].map { "\(extensions)/\($0)" }
        // Off: macOS notifications and Screen Time keep their own copies of page titles and addresses
        // outside the volume. Cast would trigger a local network prompt. WebContentsDiscard puts tabs to sleep in place,
        // which in a test with 30 pages left every page process running; the older way ends them and frees the memory.
        let off = ["NativeNotifications", "SystemNotifications", "ScreenTime", "Translate", "MediaRouter",
                   "DialMediaRouteProvider", "ChromeWhatsNewUI", "Glic", "WebContentsDiscard",
                   // In full screen this moved the engine's own tab strip and toolbar into windows of their own that
                   // macOS slides in at the top edge, over Cove's: two tab rows and two address bars.
                   "ImmersiveFullscreen",
                   // The engine's Gemini launcher puts a magnifier in the menu bar; Cove puts nothing there.
                   "GlicRollout", "GlicStatusIcon", "GlicZeroStateSuggestions"]
        return [
            "--user-data-dir=\(userData)",
            "--disk-cache-dir=\(mount)/Cache",
            "--load-extension=\(packs.joined(separator: ","))",
            "--allowlisted-extension-id=\(ExtensionID.core)",
            "--use-mock-keychain",
            "--no-first-run", "--no-default-browser-check", "--disable-sync",
            "--disable-breakpad", "--disable-crash-reporter", "--disable-domain-reliability",
            "--disable-infobars", "--hide-crash-restore-bubble", "--restore-last-session",
            // Full page screenshots and video pop out use the debugger API; this keeps its banner away.
            "--silent-debugger-extension-api",
            // Lets the companion press the VPN's own connect button the first time it is switched on.
            "--extensions-on-extension-urls",
            "--disable-features=\(off.joined(separator: ","))",
        ] + (dark ? [
            // Pages see a dark preference, so sites with a real dark theme use it; Chromium darkens the rest.
            // Photos are left alone: only icon-like images are inverted, and video never is.
            "--force-dark-mode",
            "--enable-features=WebContentsForceDark:inversion_method/cielab_based/image_behavior/selective",
        ] : [])
    }

    /// The databases that keep addresses of visited pages. Compacted after the engine has quit.
    public var historyDatabases: [String] {
        ["History", "Favicons", "Shortcuts", "Top Sites", "Network Action Predictor"].map { "\(userData)/Default/\($0)" }
    }

    /// Written once, when the profile is new. The user may change any of these later.
    public var firstPreferences: [String: Any] {
        [
            "bookmark_bar": ["show_on_all_tabs": false],
            "browser": ["show_home_button": false, "pin_split_tab_button": false, "has_seen_welcome_page": true,
                        "theme": ["color_scheme2": 2]],
            "tab_search": ["pinned_to_tabstrip": false],
            "toolbar": ["pinned_actions": [String]()],
            "extensions": ["pinned_extensions": [String]()],
            "omnibox": ["show_ai_mode_omnibox_button": false],
            "ntp_footer": ["settings": ["extension_attribution": false]],
        ]
    }

    /// Written before every launch.
    public var preferences: [String: Any] {
        [
            "download": ["default_directory": downloads, "prompt_for_download": false],
            // Cove draws its own bookmarks bar; the engine's stays hidden so its hidden toolbar keeps one height.
            "bookmark_bar": ["visibility_state": 2, "show_on_all_tabs": false],
            "savefile": ["default_directory": downloads],
            "signin": ["allowed": false, "allowed_on_next_startup": false],
            "translate": ["enabled": false],
            "profile": ["avatar_index": 27, "name": "Cove"],
            // The engine's hidden toolbar keeps one height in full screen too, so Cove's mask covers it exactly.
            "browser": ["show_fullscreen_toolbar": true],
        ]
    }

    public var localState: [String: Any] {
        [
            "background_mode": ["enabled": false],
            "glic": ["launcher_enabled": false],
            "performance_tuning": [
                "high_efficiency_mode": ["state": 2],
                "battery_saver_mode": ["state": battery ? 3 : 0],
            ],
            "profile": ["info_cache": ["Default": [
                "avatar_icon": "chrome://theme/IDR_PROFILE_AVATAR_27", "is_using_default_avatar": false,
                "name": "Cove", "is_using_default_name": false,
            ] as [String: Any]]],
            "user_experience_metrics": ["reporting_enabled": false],
        ]
    }
}
