import AppKit
import CoveCore
import ShellHooks

@_cdecl("CoveShellStart") public func coveShellStart() { Shell.shared.start() }
@_cdecl("CoveWindowWillShow") public func coveWindowWillShow(_ p: UnsafeMutableRawPointer) {
    Shell.shared.decorate(Unmanaged<NSWindow>.fromOpaque(p).takeUnretainedValue())
}

/// Cove's own browser interface, drawn natively over the engine's windows. It lives inside the engine process.
final class Shell: NSObject {
    static let shared = Shell()
    let link = Link()

    private(set) var windows: [Int: BrowserWindow] = [:]
    private(set) var marks = Mark([:]), other = Mark([:])
    private(set) var settings = Settings()
    private(set) var extensions: [[String: Any]] = []
    private(set) var adblock = true, vpn = false
    /// Per-site settings by hostname. The companion keeps them inside the encrypted volume; this is a copy in memory.
    private(set) var sites: [String: [String: Any]] = [:]
    private(set) var schoolExists = false, engineVersion = "", appVersion = "", notice = ""
    /// Whether the running engine darkens pages by itself; set when it starts.
    private(set) var engineDark = true
    /// Remote Watch Guard's last action (inside the volume) and Remote Management on this Mac: on, off or unknown.
    private(set) var guardLast = "", remoteManagement = "unknown"
    /// Global shortcuts that another app or macOS holds, with a free one to suggest ("" when none was found).
    private(set) var hotkeyConflicts: [String: String] = [:]
    /// The last unlock, step by step: name, start and end in seconds after Enter.
    private(set) var startup: [(name: String, start: Double, end: Double)] = []
    /// The last network check, while it runs and after. Only in memory.
    private(set) var netcheckRows: [[String: Any]] = [], netcheckSummary = "", netcheckStep = "", netcheckRunning = false
    private var warnedConflicts = false
    private var frames: [ObjectIdentifier: Frame] = [:]
    private var historyWait: (([[String: Any]]) -> Void)?

    static func dropProfilesMenu() {
        guard let main = NSApp.mainMenu else { return }
        for item in main.items where item.title == "Profiles" || item.submenu?.title == "Profiles" { item.isHidden = true }
        addCoveItems(main.items.first?.submenu)
    }

    /// Cove has no menu bar extras. What the old menu bar icon did sits at the top of the engine's Cove menu instead.
    private static func addCoveItems(_ app: NSMenu?) {
        guard let app, !app.items.contains(where: { $0.identifier?.rawValue == "cove" }) else { return }
        let s = Shell.shared, k = s.settings.shortcuts, m = NSMenu()
        m.add("Lock Now", k["lock"]) { s.run("lock") }
        m.add("Battery Saver") { s.run("battery") }
        m.add("Change Password…") { s.run("changePassword") }
        m.add("Copy Diagnostics") { s.run("diagnostics") }
        m.add("Cove Settings…") { s.run("settings") }
        m.addItem(.separator())
        for (n, i) in m.items.enumerated() {
            m.removeItem(i)
            i.identifier = NSUserInterfaceItemIdentifier("cove")
            app.insertItem(i, at: n)
        }
    }

    /// The battery saver tick follows the setting.
    static func refreshCoveItems() {
        for i in NSApp.mainMenu?.items.first?.submenu?.items ?? [] where i.identifier?.rawValue == "cove" && i.title == "Battery Saver" {
            i.state = Shell.shared.settings.flag("batterySaver") ? .on : .off
        }
    }

    func start() {
        link.onMessage = { [weak self] in self?.received($0) }
        link.connect()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) == true ? nil : e }
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] n in
            guard let w = n.object as? NSWindow else { return }
            self?.frames[ObjectIdentifier(w)] = nil
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let w = n.object as? NSWindow else { return }
                self?.frame(w)?.fullScreenChanged()
                self?.hideEngineOverlays()
            }
        }
        // macOS brings the engine's full screen toolbar window in a moment after the window enters full screen.
        // While any window is in full screen, every pass of the event loop checks for it, so it is never seen.
        nc.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.frames.values.contains(where: \.isFullScreen) else { return }
            self.hideEngineOverlays()
        }
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            self?.hideEngineOverlays()
            Shell.dropProfilesMenu()
        }
        // Cove has one profile: the engine's Profiles menu never shows.
        nc.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { n in
            if (n.object as? NSMenu) === NSApp.mainMenu { Shell.dropProfilesMenu() }
        }
        Shell.dropProfilesMenu()
        hideEngineOverlays()
        // The engine can add a menu bar item at any time after start; a light check every few seconds catches it.
        // The engine can also swap in a new main menu, which sends no add notice, so the same check hides Profiles again.
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.hideEngineOverlays()
            Shell.dropProfilesMenu()
        }.tolerance = 1
        for w in NSApp.windows where CoveIsBrowserWindow(w) { decorate(w) }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.refreshAll() }
    }

    // MARK: Windows

    func decorate(_ w: NSWindow) {
        guard CoveIsBrowserWindow(w), frames[ObjectIdentifier(w)] == nil, w.contentView?.superview != nil else { return }
        let f = Frame(w)
        frames[ObjectIdentifier(w)] = f
        f.install()
    }

    func frame(_ w: NSWindow?) -> Frame? { w.flatMap { frames[ObjectIdentifier($0)] } }
    var allFrames: [Frame] { Array(frames.values) }

    /// The window the person is using: the key browser window, else the frontmost one.
    var current: Frame? {
        if let f = frame(NSApp.keyWindow) { return f }
        return NSApp.orderedWindows.lazy.compactMap { self.frame($0) }.first
    }

    func chromeWindow(_ f: Frame) -> BrowserWindow? { windows[f.chromeId] }
    var activeTab: Tab? { current.flatMap { chromeWindow($0)?.active } }

    /// In full screen the engine shows its toolbar in separate windows at the top of the screen. Cove keeps its own.
    func hideEngineOverlays() {
        for w in NSApp.windows {
            let name = NSStringFromClass(type(of: w))
            if name == "NativeWidgetMacOverlayNSWindow" || name == "NSToolbarFullScreenWindow", w.alphaValue != 0 || !w.ignoresMouseEvents {
                w.alphaValue = 0
                w.ignoresMouseEvents = true
            }
            // Cove puts nothing in the menu bar: an item the engine adds on its own (its search launcher) is hidden.
            if name == "NSStatusBarWindow", w.isVisible {
                if w.responds(to: Selector(("statusItem"))), let item = w.value(forKey: "statusItem") as? NSStatusItem {
                    item.isVisible = false
                } else {
                    w.orderOut(nil)
                }
            }
        }
    }

    private func refreshAll() { for f in frames.values { f.refresh() } }

    // MARK: Messages

    private func received(_ m: [String: Any]) {
        switch m["type"] as? String {
        case "tabs":
            var all: [Int: BrowserWindow] = [:]
            for d in m["windows"] as? [[String: Any]] ?? [] { let w = BrowserWindow(d); all[w.id] = w }
            windows = all
            let ids = CoveBrowserWindows()
            for (key, w) in ids { frame(w)?.chromeId = Int(key) ?? 0 }
            refreshAll()
        case "icons":
            for (k, v) in m["icons"] as? [String: String] ?? [:] { Icons.store(k, v) }
            refreshAll()
        case "marks":
            marks = Mark(m["bar"] as? [String: Any] ?? [:])
            other = Mark(m["other"] as? [String: Any] ?? [:])
            refreshAll()
            SettingsWindow.shared.reload()
        case "settings":
            settings = Settings((try? JSONSerialization.data(withJSONObject: m["settings"] ?? [:])))
            schoolExists = m["school"] as? Bool ?? false
            engineVersion = m["engine"] as? String ?? ""
            appVersion = m["version"] as? String ?? ""
            notice = m["notice"] as? String ?? ""
            engineDark = m["engineDark"] as? Bool ?? engineDark
            guardLast = m["guardLast"] as? String ?? ""
            remoteManagement = m["remoteManagement"] as? String ?? "unknown"
            hotkeyConflicts = m["hotkeyConflicts"] as? [String: String] ?? [:]
            startup = (m["startup"] as? [[Any]] ?? []).compactMap { r in
                guard r.count == 3, let n = r[0] as? String, let a = r[1] as? Double, let b = r[2] as? Double else { return nil }
                return (n, a, b)
            }
            Shell.refreshCoveItems()
            // Said once a session; Settings shows it at the shortcut too.
            if !hotkeyConflicts.isEmpty, !warnedConflicts {
                warnedConflicts = true
                let names = hotkeyConflicts.keys.sorted().compactMap { Shortcut.names[$0] }.joined(separator: " and ")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Toast.show("Another app uses the \(names) shortcut. Change it in Settings, Shortcuts.") }
            }
            Theme.accentName = settings.text("accent")
            Theme.animation = settings.text("animation")
            Theme.batterySaver = settings.flag("batterySaver")
            refreshAll()
            SettingsWindow.shared.reload()
        case "settingError":
            SettingsWindow.shared.showError(m["message"] as? String ?? "That did not work")
        case "ext":
            adblock = m["adblock"] as? Bool ?? adblock
            vpn = m["vpn"] as? Bool ?? vpn
            extensions = m["list"] as? [[String: Any]] ?? extensions
            refreshAll()
            SettingsWindow.shared.reload()
        case "netcheck":
            netcheckRunning = m["running"] as? Bool ?? false
            netcheckStep = m["step"] as? String ?? ""
            netcheckRows = m["rows"] as? [[String: Any]] ?? []
            netcheckSummary = m["summary"] as? String ?? ""
            if !netcheckRunning, !netcheckSummary.isEmpty { Toast.show("Network check done") }
            SettingsWindow.shared.reload()
        case "sites":
            sites = m["sites"] as? [String: [String: Any]] ?? [:]
            SitePopover.shared.refresh()
            SettingsWindow.shared.reload()
        case "history":
            historyWait?(m["items"] as? [[String: Any]] ?? [])
            historyWait = nil
        case "shot":
            Screenshots.received(m)
        case "fullscreenContent":
            let on = m["on"] as? Bool ?? false
            for f in frames.values where f.chromeId == m["window"] as? Int { f.contentFullScreen = on }
        case "panic": panic()
        // For the tests, which cannot move the pointer to the top of the screen.
        case "reveal": for f in frames.values { f.reveal(m["on"] as? Bool ?? true) }
        // For the visual audit: every icon at 16, 20 and 24 points, drawn at 1x and 2x, outline and filled.
        case "iconSheet": if let path = m["path"] as? String { Audit.iconSheet(to: path) }
        // For the tests: the green button, on the window in front.
        case "fullscreen":
            if let f = current ?? frames.values.first(where: { $0.window.isVisible }), f.isFullScreen != (m["on"] as? Bool ?? true) {
                f.window.toggleFullScreen(nil)
            }
        case "toast": Toast.show(m["text"] as? String ?? "")
        case "command": run(m["id"] as? String ?? "")
        case "probe": link.send(["type": "probe", "answer": probe()])
        case "audit": link.send(["type": "audit", "answer": Audit.report()])
        // For the tests' screenshots of each part of settings.
        case "settingsSection":
            let name = m["name"] as? String ?? ""
            if name.isEmpty { SettingsWindow.shared.close() } else { SettingsWindow.shared.open(section: name) }
            if m["end"] as? Bool == true { SettingsWindow.shared.scrollToEnd() }
        // For the visual audit: text in the command bar, and the first bookmark folder opened.
        case "commandQuery": CommandBar.shared.type(m["text"] as? String ?? "")
        case "commandKey": CommandBar.shared.press(m["key"] as? String ?? "")
        case "folderKey": FolderDropdown.shared.press(m["key"] as? String ?? "")
        case "openFolder":
            if let f = current, let b = f.bar.buttons.first(where: { $0.mark.isFolder && !$0.isHidden }) { FolderDropdown.shared.show(b.mark, under: b) }
        // For the tests, which cannot drag a mouse: the area to cut out, in page points.
        case "selectRegion":
            if let r = m["rect"] as? [Double], r.count == 4 { RegionOverlay.shared.select(NSRect(x: r[0], y: r[1], width: r[2], height: r[3])) }
        default: break
        }
    }

    /// Changes a setting. The launcher checks and saves it, then sends the new settings back.
    func set(_ key: String, _ value: Any) { link.send(["type": "set", "key": key, "value": value]) }

    func history(_ q: String, _ done: @escaping ([[String: Any]]) -> Void) {
        historyWait = done
        link.act("history", ["q": q])
    }

    // MARK: Commands and keys

    /// Every named action, used by the hotkeys, the command bar and the menus.
    func run(_ id: String) {
        let tab = activeTab
        switch id {
        case "lock": link.send(["type": "lock"])
        case "panic": link.send(["type": "panic"])
        case "adblock": setExtension("adblock", !adblock)
        case "vpn": setExtension("vpn", !vpn)
        case "battery": set("batterySaver", !settings.flag("batterySaver"))
        case "commandBar": CommandBar.shared.toggle(over: current?.window)
        case "settings": SettingsWindow.shared.open()
        case "bookmark": bookmarkCurrent()
        case "bookmarksBar": set("bookmarksBar", !settings.flag("bookmarksBar"))
        case "screenshot": Screenshots.take(settings.text("screenshotMode"))
        case "shotVisible": Screenshots.take("visible")
        case "shotFull": Screenshots.take("full")
        case "shotRegion": Screenshots.take("region")
        case "pip": link.act("pip", ["tab": tab?.id ?? 0])
        case "transcript": link.act("transcript", ["tab": tab?.id ?? 0])
        case "split": link.act("split")
        case "group": link.act("group")
        case "collapse": link.act("collapse")
        case "address": current?.toolbar.address.edit()
        case "sidebar":
            if settings.flag("verticalTabs") { set("sidebarCollapsed", !settings.flag("sidebarCollapsed")) } else { set("verticalTabs", true) }
        case "private": link.act("newWindow", ["incognito": true])
        case "muteTab": if let t = tab { link.act("mute", ["tab": t.id, "on": !t.muted]); Toast.show(t.muted ? "Tab unmuted" : "Tab muted") }
        case "muteAll": link.act("muteAll")
        case "sleepTab": if let t = tab { link.act("sleep", ["tab": t.id]) }
        case "sleepOthers": if let t = tab { link.act("sleepOthers", ["tab": t.id]) }
        case "darkPages":
            let on = !settings.flag("darkPages")
            set("darkPages", on)
            Toast.show("Dark websites \(on ? "on" : "off")")
        case "siteSettings": current?.toolbar.address.openSite()
        case "newFolder": BookmarksBar.newFolder(in: marks.id)
        case "accent":
            let all = Settings.accents, i = all.firstIndex(of: settings.text("accent")) ?? 0
            set("accent", all[(i + 1) % all.count])
        case "extensions": link.act("open", ["url": "chrome://extensions/"])
        case "changePassword": link.send(["type": "changePassword"])
        case "diagnostics": link.send(["type": "diagnostics"]); Toast.show("Diagnostics copied")
        // The launcher locks first, the same as when the last window closes, then quits.
        case "quit": link.send(["type": "quit"])
        default:
            if id.hasPrefix("accent.") { set("accent", String(id.dropFirst(7))) }
        }
    }

    /// Every window of the engine out of sight in one go, with no animation: browser and private windows,
    /// settings, the command bar, screenshot overlay and thumbnail, menus and picture in picture. The launcher then quits the engine.
    private func panic() {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        for w in NSApp.windows {
            w.animationBehavior = .none
            w.alphaValue = 0
            w.orderOut(nil)
        }
        NSAnimationContext.endGrouping()
        CATransaction.flush()
        NSApp.hide(nil)
        link.send(["type": "panicHidden"])
    }

    func setExtension(_ which: String, _ on: Bool) {
        // Shown at once; the companion confirms the real state a moment later.
        if which == "adblock" { adblock = on } else { vpn = on }
        refreshAll()
        link.act("setExtension", ["which": which, "on": on])
        Toast.show("\(which == "adblock" ? "Ad blocker" : "VPN") \(on ? "on" : "off")")
    }

    private func bookmarkCurrent() {
        guard let t = activeTab, !t.isNewTab else { return }
        if let found = marks.all.first(where: { $0.url == t.url }) ?? other.all.first(where: { $0.url == t.url }) {
            Toast.show("Already in bookmarks", undo: nil)
            _ = found
            return
        }
        link.act("bookmark", ["title": t.title, "url": t.url, "parent": marks.id])
        Toast.show("Added to the bookmarks bar", undo: { [weak self] in self?.link.act("unbookmark", ["url": t.url]) })
    }

    func isBookmarked(_ url: String) -> Bool { !url.isEmpty && (marks.all + other.all).contains { $0.url == url } }

    /// Turns a key press into a shortcut name. Global ones (lock, panic) belong to the launcher.
    static func text(of e: NSEvent) -> String? {
        let f = e.modifierFlags
        var parts: [String] = []
        if f.contains(.control) { parts.append("ctrl") }
        if f.contains(.option) { parts.append("opt") }
        if f.contains(.shift) { parts.append("shift") }
        if f.contains(.command) { parts.append("cmd") }
        let named: [UInt16: String] = [123: "left", 124: "right", 125: "down", 126: "up", 49: "space"]
        guard let k = named[e.keyCode] ?? e.characters(byApplyingModifiers: [])?.lowercased(), !k.isEmpty else { return nil }
        return (parts + [k]).joined(separator: "+")
    }

    private func key(_ e: NSEvent) -> Bool {
        guard let text = Self.text(of: e) else { return false }
        if e.keyCode == 53, CommandBar.shared.isOpen { CommandBar.shared.close(); return true }
        for (id, s) in settings.shortcuts where s == text && !Shortcut.global.contains(id) && !Shortcut.pageOnly.contains(id) {
            run(id)
            return true
        }
        // The engine's own hidden shortcuts that would open parts of its interface Cove hides.
        if ["cmd+l", "opt+cmd+l", "ctrl+cmd+c", "ctrl+cmd+p", "ctrl+cmd+w", "ctrl+cmd+x", "ctrl+cmd+z"].contains(text) {
            if text == "cmd+l" { current?.toolbar.address.edit() }
            return true
        }
        return false
    }

    /// What the tests read: where Cove's own views are and what they show.
    func probe() -> [String: Any] {
        let screen = NSScreen.screens.first?.frame.height ?? 0
        func box(_ v: NSView) -> [Double] {
            guard let w = v.window else { return [] }
            let r = w.convertToScreen(v.convert(v.bounds, to: nil))
            return [r.minX, screen - r.maxY, r.width, r.height].map { Double($0) }
        }
        return [
            "frames": frames.values.map { f -> [String: Any] in
                var d: [String: Any] = ["id": f.chromeId, "visible": f.window.isVisible, "toolbar": box(f.toolbar),
                                        "address": f.toolbar.address.shown, "tabs": f.toolbar.tabViews.count, "bar": !f.bar.isHidden,
                                        "sidebar": !f.sidebar.isHidden, "adblock": f.toolbar.adblock.on, "vpn": f.toolbar.vpn.on,
                                        "sound": f.toolbar.tabViews.values.filter(\.soundShown).map { ["tab": $0.tab?.id ?? 0, "muted": $0.tab?.muted ?? false, "animated": $0.soundAnimating] }]
                if let p = CovePageView(f.window) { d["page"] = box(p) }
                d["fullScreen"] = f.isFullScreen
                d["revealed"] = f.revealed
                d["pageFullScreen"] = f.contentFullScreen
                d["rows"] = f.twoRows ? 2 : 1
                d["toolbarShown"] = !f.toolbar.isHidden
                d["controls"] = ["back": box(f.toolbar.back), "reload": box(f.toolbar.reloadButton), "address": box(f.toolbar.address),
                                 "adblock": box(f.toolbar.adblock), "vpn": box(f.toolbar.vpn), "extensions": box(f.toolbar.extensionsButton),
                                 "split": box(f.toolbar.splitButton), "star": box(f.toolbar.star)]
                d["bookmarks"] = f.bar.buttons.map { box($0) }
                return d
            },
            "windows": NSApp.windows.filter(\.isVisible).map { ["class": NSStringFromClass(type(of: $0)), "title": $0.title.isEmpty ? "" : "set",
                                                                "frame": [Double($0.frame.minX), Double($0.frame.minY), Double($0.frame.width), Double($0.frame.height)],
                                                                "alpha": Double($0.alphaValue)] },
            "commandBar": CommandBar.shared.isOpen, "settings": SettingsWindow.shared.isVisible,
            "toasts": Toast.count, "thumbnail": Screenshots.thumbnailVisible, "region": RegionOverlay.shared.active, "menus": NSApp.mainMenu?.items.filter { !$0.isHidden }.map(\.title) ?? [],
            "appMenu": NSApp.mainMenu?.items.first?.submenu?.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title) ?? [],
            "shot": Screenshots.lastFile?.lastPathComponent ?? "",
            "netcheck": ["running": netcheckRunning, "rows": netcheckRows.count, "summary": netcheckSummary],
            "sitePopover": SitePopover.shared.host ?? "",
            "commandRows": CommandBar.shared.shown, "dropdown": FolderDropdown.shared.shown,
            "asleep": frames.values.flatMap { $0.toolbar.tabViews.values.compactMap { v in v.tab.map { ["tab": $0.id, "asleep": $0.asleep, "dimmed": v.showsAsleep] } } },
        ]
    }
}
