import AppKit
import CoveCore

/// Cmd+, : every Cove setting. Changes apply at once; the launcher saves them in settings.json.
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private let sections = ["General", "Appearance", "Tabs", "Lock and Security", "Extensions", "Bookmarks", "Shortcuts",
                            "Video and YouTube", "Screenshots", "Battery", "Updates", "Privacy", "Sites", "About"]
    private let icons: [Icon] = [.gear, .star, .moon, .lock, .puzzle, .folder, .bolt, .pip, .camera, .bolt, .reload, .eye, .sliders, .page]
    private var current = 0
    private let content = FlippedView()
    private let scroll = NSScrollView()
    private let side = FlippedView()
    private let error = label("", size: 12, weight: .medium, color: NSColor(hex: 0xF87171))
    private var recording: (id: String, button: NSButton, monitor: Any)?
    private var wasOpen = false
    /// Every row is built at its final width, so nothing depends on autoresizing.
    private var rowWidth: CGFloat = 560

    var isVisible: Bool { window?.isVisible ?? false }

    func open() {
        let w = window ?? build()
        reload()
        if !w.isVisible {
            w.center()
            w.alphaValue = 0
            w.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { c in c.duration = Theme.time(0.2); c.timingFunction = Theme.easeOut; w.animator().alphaValue = 1 }
        } else { w.makeKeyAndOrderFront(nil) }
    }

    func close() { window?.close() }

    func open(section: String) {
        if let n = sections.firstIndex(of: section) { current = n; stopRecording() }
        open()
    }

    /// For the audit's picture of the rows below the fold (Remote Watch Guard).
    func scrollToEnd() { content.scrollToVisible(NSRect(x: 0, y: content.bounds.maxY - 1, width: 1, height: 1)) }


    func showError(_ text: String) {
        error.stringValue = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in if self?.error.stringValue == text { self?.error.stringValue = "" } }
        reload()
    }

    private func build() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = "Cove Settings"
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: .darkAqua)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.delegate = self
        let root = NSVisualEffectView(frame: w.contentRect(forFrameRect: w.frame))
        root.material = .sidebar
        root.blendingMode = .behindWindow
        root.state = .active
        w.contentView = root
        let tint = NSView(frame: root.bounds)
        tint.wantsLayer = true
        tint.layer?.backgroundColor = Theme.back.withAlphaComponent(0.7).cgColor
        tint.autoresizingMask = [.width, .height]
        root.addSubview(tint)
        side.frame = NSRect(x: 0, y: 0, width: 210, height: root.bounds.height)
        side.autoresizingMask = [.height]
        root.addSubview(side)
        let panel = NSView(frame: NSRect(x: 210, y: 10, width: root.bounds.width - 220, height: root.bounds.height - 20))
        panel.wantsLayer = true
        panel.layer?.backgroundColor = Theme.surface.withAlphaComponent(0.85).cgColor
        panel.layer?.cornerRadius = 12
        panel.autoresizingMask = [.width, .height]
        root.addSubview(panel)
        scroll.frame = panel.bounds.insetBy(dx: 0, dy: 8)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = content
        panel.addSubview(scroll)
        window = w
        return w
    }

    func windowWillClose(_ n: Notification) { stopRecording() }

    func reload() {
        guard let w = window else { return }
        buildSide()
        content.subviews.forEach { $0.removeFromSuperview() }
        // The panel's width, from the window: the scroll view may not have its final size yet.
        let width = (w.contentView?.bounds.width ?? 820) - 220
        // Sized before the rows go in, or their autoresizing would stretch them by the change.
        content.frame.size.width = width
        var y: CGFloat = 22
        let title = label(sections[current], size: 22, weight: .bold)
        title.frame = NSRect(x: 28, y: y, width: width - 56, height: 28)
        content.addSubview(title)
        y += 44
        if !error.stringValue.isEmpty {
            error.frame = NSRect(x: 28, y: y, width: width - 56, height: 18)
            content.addSubview(error)
            y += 28
        }
        rowWidth = width - 40
        for row in rows() {
            row.frame = NSRect(x: 20, y: y, width: width - 40, height: row.frame.height)
            row.autoresizingMask = [.width]
            content.addSubview(row)
            y += row.frame.height + 8
        }
        content.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 20, scroll.contentSize.height))
    }

    private func buildSide() {
        side.subviews.forEach { $0.removeFromSuperview() }
        for (n, name) in sections.enumerated() {
            let r = HoverRow(Result(title: name, detail: "", icon: icons[n].image(15, color: n == current ? Theme.accentLight : Theme.muted), kind: "section") {},
                             height: 30)
            r.frame = NSRect(x: 10, y: 46 + CGFloat(n) * 32, width: 190, height: 30)
            r.isSelected = n == current
            r.onClick = { [weak self] in self?.current = n; self?.stopRecording(); self?.reload() }
            side.addSubview(r)
        }
    }

    // MARK: Rows

    private var s: Settings { Shell.shared.settings }

    private func rows() -> [NSView] {
        let shell = Shell.shared
        switch sections[current] {
        case "General":
            return [toggle("Show the bookmarks bar", "Also on every new tab page.", key: "bookmarksBar"),
                    note("Cove keeps one profile in an encrypted volume. History, cookies, bookmarks, passwords, downloads and screenshots stay inside it.")]
        case "Appearance":
            var out = [accents(),
                    toggle("Tabs in a sidebar", "Vertical tabs on the left instead of the top row.", key: "verticalTabs"),
                    toggle("Fold the sidebar", "Only show site icons in the sidebar.", key: "sidebarCollapsed"),
                    toggle("Always show the toolbar in full screen", "Off: it hides and comes back when the pointer touches the top of the screen.", key: "fullscreenToolbar"),
                    choice("Animations", "Battery saver halves them; Reduce Motion in macOS also shortens them.", key: "animation",
                           options: [("full", "Full"), ("reduced", "Reduced"), ("off", "Off")]),
                    toggle("Dark websites", "Turns bright pages dark. Photos and videos stay as they are. Each site can differ.", key: "darkPages")]
            if s.flag("darkPages") != shell.engineDark { out.append(note("Until the next unlock, each page switches a moment after it opens.")) }
            return out
        case "Tabs":
            return [sleepChoice(),
                    toggle("Keep pinned tabs awake", "Pinned tabs never sleep.", key: "keepPinnedAwake"),
                    note("A sleeping tab is dimmed with a small moon and wakes when you click it. Tabs never sleep while they are in front, play sound or video, "
                         + "show picture in picture, download, or hold text you have not sent. Sites can be kept awake in their site settings. "
                         + "Battery saver puts tabs to sleep after 2 minutes. After an unlock only the tab in front of each window loads; the others wake when you click them.")]
        case "Lock and Security":
            var out = [number("Lock after idle", "Seconds without use. Never while video or sound plays.", key: "idleSeconds", step: 15, unit: "s"),
                       number("Lockout after 10 wrong passwords", "Minutes to wait.", key: "lockoutMinutes", step: 5, unit: "min"),
                       button("Change password", "Cove locks first, then asks for the old and new passwords.", "Change…") { shell.link.send(["type": "changePassword"]) },
                       shortcut("lock"), shortcut("panic"),
                       note("Panic hides every Cove window and stops all sound at once, then locks and quits Cove. It works from any app. Tabs come back at the next unlock; private windows do not."),
                       toggle("Remote Watch Guard", "Acts when someone views this Mac with Screen Sharing or Remote Management.", key: "guard"),
                       choice("When someone is watching", "Cove also refuses to unlock until they leave.", key: "guardReaction",
                              options: [("panic", "Panic"), ("lock", "Lock only"), ("hide", "Hide only")]),
                       field("Other apps that count as watching", "Advanced. Process names, comma separated.", key: "guardNames"),
                       note("Only add apps that run while someone watches. An app that is always running, such as a remote support agent, would set the guard off all the time and keep Cove locked."),
                       note(guardLastText),
                       note(remoteManagementText),
                       note("Remote Watch Guard is best effort. It reacts in about 1 to 2 seconds, so a watcher may see Cove for a moment. "
                            + "It cannot hide anything from someone with full administrator or MDM control of this Mac.")]
            if shell.schoolExists {
                out.append(button("Old School profile", "Left over from Cove 1.0. Cove no longer uses it.", "Remove…", destructive: true) {
                    if Ask.confirm("Remove the old School profile?", "Its encrypted volume is deleted from this Mac. This cannot be undone.", button: "Remove") {
                        shell.link.send(["type": "removeSchool"])
                    }
                })
            }
            return out
        case "Extensions":
            return [switchRow("Ad blocker", "Pie Adblock. Turning it off reloads the page.", on: shell.adblock) { shell.setExtension("adblock", $0) },
                    switchRow("VPN", "Covers pages in Cove, not other apps. Off releases the proxy completely.", on: shell.vpn) { shell.setExtension("vpn", $0) },
                    choice("VPN provider", "Both are free and need no account. Touch VPN was the fastest in Cove's tests; Planet VPN is the backup.", key: "vpnProvider",
                           options: [("touch", "Touch VPN"), ("planet", "Planet VPN")]),
                    button("Network check", shell.netcheckRunning ? "Measuring \(shell.netcheckStep)…"
                           : "Measures page loads directly, with the ad blocker and with each VPN. Only the test pages and downloads leave this Mac.",
                           shell.netcheckRunning ? "Running" : "Run") {
                        guard !shell.netcheckRunning else { return }
                        shell.link.act("networkCheck"); Toast.show("Network check started, about a minute")
                    },
                    button("Extension manager", "Install from the Chrome Web Store, turn extensions on and off.", "Open") { shell.run("extensions") }]
                + (shell.netcheckRows.isEmpty ? [] : [note(netcheckText)])
        case "Bookmarks":
            var out: [NSView] = [button("Bookmarks bar", "Right-click the bar for a new folder. Drag items to reorder them or drop them on a folder.", "New Folder…") {
                BookmarksBar.newFolder(in: shell.marks.id)
            }]
            out += markRows(shell.marks.children, depth: 0, parent: shell.marks.id)
            if shell.marks.children.isEmpty { out.append(note("No bookmarks yet. Press \(Shortcut(s.shortcuts["bookmark"] ?? "")?.symbols ?? "⌘D") on any page.")) }
            return out
        case "Shortcuts":
            return Shortcut.defaults.keys.sorted { (Shortcut.names[$0] ?? $0) < (Shortcut.names[$1] ?? $1) }.map(shortcut)
                + [button("Reset", "Put every shortcut back to its default.", "Reset All") { shell.set("shortcuts", "reset") }]
        case "Video and YouTube":
            return [shortcut("pip"),
                    toggle("Speed keys", "[ and ] change the speed, up to 3×.", key: "ytSpeed"),
                    toggle("Skip sponsor segments", "Uses SponsorBlock with a hashed lookup, so the video is not sent.", key: "ytSponsor"),
                    toggle("Loop button", "Adds a loop button next to the video controls.", key: "ytLoop"),
                    toggle("Play in 1080p", "When the video has it.", key: "ytQuality"),
                    toggle("Turn off autoplay", "The next video does not start on its own.", key: "ytNoAutoplay"),
                    toggle("Hide Shorts", "Removes the Shorts shelf.", key: "ytHideShorts"),
                    toggle("Hide comments", "", key: "ytHideComments"),
                    toggle("Transcript button", "Loads the transcript in the background on watch pages.", key: "ytTranscript"), shortcut("transcript")]
        case "Screenshots":
            return [shortcut("screenshot"),
                    choice("Default mode", "", key: "screenshotMode", options: [("visible", "Visible area"), ("full", "Full page"), ("region", "Selected area")]),
                    toggle("Also copy to the clipboard", "", key: "screenshotClipboard"),
                    button("Screenshots folder", "Inside the encrypted volume.", "Show") {
                        if let f = Screenshots.folder { try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true); shell.link.act("open", ["url": f.absoluteString]) }
                    }]
        case "Battery":
            return [toggle("Battery saver", "Pauses hidden tabs sooner, lowers frame rates and halves animations. Only when you turn it on.", key: "batterySaver"),
                    note("Battery saver also puts tabs you are not using to sleep after 2 minutes. Settings, Tabs has the usual time.")]
        case "Updates":
            return [note("Browser engine \(shell.engineVersion.isEmpty ? "unknown" : shell.engineVersion). Cove \(shell.appVersion)."),
                    button("Engine updates", shell.notice.isEmpty ? "Checked at every unlock. A new engine starts at the next unlock." : shell.notice, "Check Now") {
                        shell.link.send(["type": "checkUpdate"]); Toast.show("Checking for an engine update")
                    }]
        case "Privacy":
            let days = Int(s.number("historyDays")), presets = [0, 7, 30, 90]
            var keep: [NSView] = [historyChoice(days, presets)]
            if !presets.contains(days) { keep.append(number("Days of history to keep", "Older pages are deleted at every unlock and every hour.", key: "historyDays", step: 1, unit: "days")) }
            return keep + [
                    deleteNow(),
                    button("Cookies and site data", "Signs you out of websites.", "Clear", destructive: true) { clear("cookies", "cookies and site data") },
                    button("Cache", "Pictures and files saved to load pages faster.", "Clear", destructive: true) { clear("cache", "the cache") },
                    button("Everything", "History, cookies, cache, downloads list, form data and saved passwords.", "Clear All", destructive: true) { clear("all", "everything") }]
        case "Sites":
            let hosts = shell.sites.keys.sorted()
            if hosts.isEmpty { return [note("No saved sites. Click the icon at the left of the address to change zoom, sound, the ad blocker, dark mode or sleeping for a site.")] }
            return [note("Only inside the encrypted profile. Click the icon at the left of the address to change the site you are on.")] + hosts.map(siteRow)
        default:
            return [note("Cove \(shell.appVersion), engine \(shell.engineVersion). A private browser with an encrypted profile. No password recovery."),
                    button("Diagnostics", "Event names only, never pages or passwords.", "Copy") { shell.run("diagnostics") },
                    note(startupText)]
        }

        func clear(_ what: String, _ name: String) {
            guard Ask.confirm("Clear \(name)?", "This cannot be undone.", button: "Clear") else { return }
            shell.link.act("clearData", ["what": what])
        }
    }

    private var guardLastText: String {
        guard let d = ISO8601DateFormatter().date(from: Shell.shared.guardLast) else { return "Remote Watch Guard has not acted since this profile was made." }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return "Remote Watch Guard last acted on \(f.string(from: d)). This time is kept only inside the encrypted volume."
    }

    private var remoteManagementText: String {
        let steps = "To turn it off: System Settings, General, Sharing, then switch off Remote Management. If the switch is locked, your Mac is managed by an organization."
        switch Shell.shared.remoteManagement {
        case "on": return "Remote Management on this Mac: On. " + steps
        case "off": return "Remote Management on this Mac: Off."
        default: return "Remote Management on this Mac: Unknown. " + steps
        }
    }

    private func sleepChoice() -> NSView {
        let r = row("Sleep unused tabs after", "Frees their memory.")
        let c = NSSegmentedControl(labels: ["Never", "5 min", "10 min", "15 min", "30 min"], trackingMode: .selectOne, target: self, action: #selector(choseSleep(_:)))
        c.selectedSegment = Settings.sleepChoices.firstIndex(of: Int(s.number("sleepMinutes"))) ?? 2
        c.setAccessibilityLabel("Sleep unused tabs after")
        c.sizeToFit()
        trailing(c, in: r, width: c.frame.width)
        return r
    }
    @objc private func choseSleep(_ c: NSSegmentedControl) {
        if Settings.sleepChoices.indices.contains(c.selectedSegment) { Shell.shared.set("sleepMinutes", Settings.sleepChoices[c.selectedSegment]) }
    }

    private func historyChoice(_ days: Int, _ presets: [Int]) -> NSView {
        let r = row("Delete history older than", "Pages, downloads list, site icons and suggestions. Bookmarks, passwords and sign-ins stay.")
        let c = NSSegmentedControl(labels: ["Off", "7 days", "30 days", "90 days", "Custom"], trackingMode: .selectOne, target: self, action: #selector(choseDays(_:)))
        c.selectedSegment = presets.firstIndex(of: days) ?? 4
        c.setAccessibilityLabel("Delete history older than")
        c.sizeToFit()
        trailing(c, in: r, width: c.frame.width)
        return r
    }
    @objc private func choseDays(_ c: NSSegmentedControl) {
        let now = Int(s.number("historyDays"))
        let value = [0, 7, 30, 90].indices.contains(c.selectedSegment) ? [0, 7, 30, 90][c.selectedSegment] : ([0, 7, 30, 90].contains(now) ? 14 : now)
        Shell.shared.set("historyDays", value)
    }

    private func deleteNow() -> NSView {
        let r = row("Delete history now", "Removes visited pages and download records from that span.")
        var x = rowWidth - 16
        for (span, name) in [("all", "All Time"), ("day", "Last Day"), ("hour", "Last Hour")] {
            let b = NSButton(title: name, target: self, action: #selector(pressed(_:)))
            b.bezelStyle = .rounded
            b.contentTintColor = NSColor(hex: 0xF87171)
            b.sizeToFit()
            objc_setAssociatedObject(b, &changeKey, {
                if Ask.confirm("Delete history from \(name == "All Time" ? "all time" : "the " + name.lowercased())?", "This cannot be undone.", button: "Delete") {
                    Shell.shared.link.act("deleteHistory", ["span": span])
                }
            } as () -> Void, .OBJC_ASSOCIATION_RETAIN)
            x -= b.frame.width
            b.frame.origin = NSPoint(x: x, y: (r.frame.height - b.frame.height) / 2)
            b.autoresizingMask = [.minXMargin]
            r.addSubview(b)
            x -= 6
        }
        // Title and detail end before the buttons.
        for case let t as NSTextField in r.subviews where t.frame.maxX > x - 6 {
            t.frame.size.width = max(40, x - 6 - t.frame.minX)
            t.autoresizingMask = [.width]
        }
        return r
    }

    private func siteRow(_ host: String) -> NSView {
        let saved = Shell.shared.sites[host] ?? [:]
        var parts: [String] = []
        if let z = saved["zoom"] as? Double { parts.append("Zoom \(Int(z * 100 + 0.5))%") }
        if saved["mute"] as? Bool == true { parts.append("Always muted") }
        if let a = saved["adblock"] as? Bool { parts.append("Ad blocker \(a ? "on" : "off")") }
        if let d = saved["dark"] as? Bool { parts.append("Dark mode \(d ? "on" : "off")") }
        if saved["awake"] as? Bool == true { parts.append("Never sleeps") }
        let r = row(host, parts.joined(separator: ", "), height: 86)
        let link = Shell.shared.link
        var x = rowWidth - 16
        func add(_ title: String, _ tint: NSColor?, _ act: @escaping () -> Void) {
            let b = NSButton(title: title, target: self, action: #selector(pressed(_:)))
            b.bezelStyle = .rounded
            if let tint { b.contentTintColor = tint }
            b.sizeToFit()
            objc_setAssociatedObject(b, &changeKey, act, .OBJC_ASSOCIATION_RETAIN)
            x -= b.frame.width
            b.frame.origin = NSPoint(x: x, y: 52)
            b.setAccessibilityLabel("\(title) \(host)")
            r.addSubview(b)
            x -= 6
        }
        add("Delete", NSColor(hex: 0xF87171)) { link.act("siteReset", ["host": host]) }
        add(saved["awake"] as? Bool == true ? "Let Sleep" : "Keep Awake", nil) { link.act("site", ["host": host, "key": "awake", "value": !(saved["awake"] as? Bool ?? false)]) }
        // Each button flips one setting, so every saved value can be changed here as well as in the popover.
        add(saved["dark"] as? Bool ?? Shell.shared.settings.flag("darkPages") ? "Light" : "Dark", nil) {
            link.act("site", ["host": host, "key": "dark", "value": !(saved["dark"] as? Bool ?? Shell.shared.settings.flag("darkPages"))])
        }
        add(saved["adblock"] as? Bool ?? true ? "Allow Ads" : "Block Ads", nil) { link.act("site", ["host": host, "key": "adblock", "value": !(saved["adblock"] as? Bool ?? true)]) }
        add(saved["mute"] as? Bool == true ? "Unmute" : "Mute", nil) { link.act("site", ["host": host, "key": "mute", "value": !(saved["mute"] as? Bool ?? false)]) }
        return r
    }

    private func row(_ title: String, _ detail: String, height: CGFloat = 58) -> NSView {
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: rowWidth, height: detail.isEmpty ? 44 : height))
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(white: 1, alpha: 0.04).cgColor
        v.layer?.cornerRadius = 10
        let t = label(title, size: 13.5, weight: .medium)
        t.frame = NSRect(x: 16, y: detail.isEmpty ? 13 : 11, width: 330, height: 18)
        v.addSubview(t)
        if !detail.isEmpty {
            let d = label(detail, size: 11.5, color: Theme.muted)
            d.frame = NSRect(x: 16, y: 31, width: 360, height: 16)
            d.toolTip = detail
            v.addSubview(d)
        }
        return v
    }

    private func trailing(_ v: NSView, in r: NSView, width: CGFloat) {
        v.frame = NSRect(x: rowWidth - width - 16, y: (r.frame.height - v.frame.height) / 2, width: width, height: v.frame.height)
        v.autoresizingMask = [.minXMargin]
        // The row's title and detail end before the control and keep that gap as the window resizes.
        for case let t as NSTextField in r.subviews where t.frame.minX < v.frame.minX && t.frame.maxX > v.frame.minX - 12 {
            t.frame.size.width = max(40, v.frame.minX - 12 - t.frame.minX)
            t.autoresizingMask = [.width]
        }
        r.addSubview(v)
    }

    private func toggle(_ title: String, _ detail: String, key: String) -> NSView {
        switchRow(title, detail, on: s.flag(key)) { Shell.shared.set(key, $0) }
    }

    private func switchRow(_ title: String, _ detail: String, on: Bool, _ change: @escaping (Bool) -> Void) -> NSView {
        let r = row(title, detail)
        let sw = NSSwitch()
        sw.state = on ? .on : .off
        sw.frame.size = NSSize(width: 40, height: 22)
        sw.target = self
        sw.action = #selector(flipped(_:))
        objc_setAssociatedObject(sw, &changeKey, change, .OBJC_ASSOCIATION_RETAIN)
        sw.setAccessibilityLabel(title)
        trailing(sw, in: r, width: 40)
        return r
    }
    @objc private func flipped(_ sw: NSSwitch) {
        (objc_getAssociatedObject(sw, &changeKey) as? (Bool) -> Void)?(sw.state == .on)
    }

    private func choice(_ title: String, _ detail: String, key: String, options: [(String, String)]) -> NSView {
        let r = row(title, detail)
        let c = NSSegmentedControl(labels: options.map(\.1), trackingMode: .selectOne, target: self, action: #selector(chose(_:)))
        c.selectedSegment = options.firstIndex { $0.0 == s.text(key) } ?? 0
        c.identifier = NSUserInterfaceItemIdentifier(key + "|" + options.map(\.0).joined(separator: ","))
        c.sizeToFit()
        trailing(c, in: r, width: c.frame.width)
        return r
    }
    @objc private func chose(_ c: NSSegmentedControl) {
        let parts = (c.identifier?.rawValue ?? "").split(separator: "|")
        guard parts.count == 2 else { return }
        let values = parts[1].split(separator: ",").map(String.init)
        if values.indices.contains(c.selectedSegment) { Shell.shared.set(String(parts[0]), values[c.selectedSegment]) }
    }

    private func number(_ title: String, _ detail: String, key: String, step: Double, unit: String) -> NSView {
        let r = row(title, detail)
        let f = NSTextField(string: String(Int(s.number(key))))
        f.alignment = .right
        f.frame.size = NSSize(width: 60, height: 24)
        f.identifier = NSUserInterfaceItemIdentifier(key)
        f.target = self
        f.action = #selector(typedNumber(_:))
        let st = NSStepper()
        st.increment = step
        st.minValue = 0
        st.maxValue = 100_000
        st.doubleValue = s.number(key)
        st.identifier = NSUserInterfaceItemIdentifier(key)
        st.target = self
        st.action = #selector(stepped(_:))
        st.frame.size = NSSize(width: 19, height: 27)
        let u = label(unit, size: 12, color: Theme.muted)
        u.frame.size = NSSize(width: 30, height: 16)
        trailing(u, in: r, width: 30)
        trailing(st, in: r, width: 19 + 34)
        st.frame.size.width = 19
        trailing(f, in: r, width: 60 + 58)
        f.frame.size.width = 60
        return r
    }
    @objc private func typedNumber(_ f: NSTextField) { if let k = f.identifier?.rawValue { Shell.shared.set(k, f.doubleValue) } }
    @objc private func stepped(_ st: NSStepper) { if let k = st.identifier?.rawValue { Shell.shared.set(k, st.doubleValue) } }

    private func field(_ title: String, _ detail: String, key: String) -> NSView {
        let r = row(title, detail)
        let f = NSTextField(string: s.text(key))
        f.frame.size = NSSize(width: 250, height: 24)
        f.identifier = NSUserInterfaceItemIdentifier(key)
        f.target = self
        f.action = #selector(typedText(_:))
        trailing(f, in: r, width: 250)
        return r
    }
    @objc private func typedText(_ f: NSTextField) { if let k = f.identifier?.rawValue { Shell.shared.set(k, f.stringValue) } }

    private func button(_ title: String, _ detail: String, _ text: String, destructive: Bool = false, _ act: @escaping () -> Void) -> NSView {
        let r = row(title, detail)
        let b = NSButton(title: text, target: self, action: #selector(pressed(_:)))
        b.bezelStyle = .rounded
        if destructive { b.contentTintColor = NSColor(hex: 0xF87171) }
        objc_setAssociatedObject(b, &changeKey, act, .OBJC_ASSOCIATION_RETAIN)
        b.sizeToFit()
        trailing(b, in: r, width: max(80, b.frame.width))
        return r
    }
    @objc private func pressed(_ b: NSButton) { (objc_getAssociatedObject(b, &changeKey) as? () -> Void)?() }

    /// Settings, Extensions: the last network check as a small table, then the plain sentence.
    private var netcheckText: String {
        func n(_ v: Any?, _ unit: String) -> String { (v as? NSNumber).map { "\($0)\(unit)" } ?? "–" }
        let lines = Shell.shared.netcheckRows.map { r -> String in
            let name = (r["name"] as? String ?? "").padding(toLength: 16, withPad: " ", startingAt: 0)
            if let note = r["note"] as? String { return "\(name) \(note)" }
            let load = (r["load"] as? NSNumber).map { String(format: "%.1f s", $0.doubleValue / 1000) } ?? "–"
            return "\(name) load \(load)   first byte \(n(r["ttfb"], " ms"))   ping \(n(r["latency"], " ms"))   \(n(r["mbps"], " Mbps"))"
        }
        return "Network check\n" + lines.joined(separator: "\n") + "\n\n" + Shell.shared.netcheckSummary
    }

    /// Settings, About: each step of the last unlock. Steps after the launch run side by side, so they show when they finished.
    private var startupText: String {
        let steps = Shell.shared.startup
        guard let total = steps.first(where: { $0.name == "Show the window" })?.end else { return "Startup timing appears after the next unlock." }
        let lines = steps.map { s -> String in
            s.name == "Cove toolbar" || s.name == "Extensions and tabs"
                ? "\(s.name): ready at \(String(format: "%.2f", s.end)) s"
                : "\(s.name): \(String(format: "%.2f", s.end - s.start)) s"
        }
        return "Startup timing, last unlock: window ready in \(String(format: "%.2f", total)) s\n" + lines.joined(separator: "\n")
    }

    private func note(_ text: String) -> NSView {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = Theme.font(12)
        l.textColor = Theme.muted
        // As tall as the text needs, so a long note is never cut off.
        let h = max(34, ceil(l.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: rowWidth - 32, height: 1000)).height ?? 34))
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: rowWidth, height: h + 6))
        l.frame = NSRect(x: 16, y: 4, width: rowWidth - 32, height: h)
        l.autoresizingMask = [.width]
        v.addSubview(l)
        return v
    }

    private func accents() -> NSView {
        let r = row("Accent color", "Used for the active tab, switches and focus glow.")
        var x: CGFloat = rowWidth - 16 - CGFloat(Settings.accents.count) * 30
        for name in Settings.accents {
            let b = IconButton(name == s.text("accent") ? .starFilled : .star, size: 12, tip: name.capitalized)
            b.wantsLayer = true
            b.frame = NSRect(x: x, y: 15, width: 24, height: 24)
            b.layer?.cornerRadius = 12
            let saved = Theme.accentName
            Theme.accentName = name
            b.layer?.backgroundColor = Theme.accent.cgColor
            Theme.accentName = saved
            b.tint = .white
            b.action = { Shell.shared.set("accent", name) }
            b.autoresizingMask = [.minXMargin]
            r.addSubview(b)
            x += 30
        }
        return r
    }

    private func shortcut(_ id: String) -> NSView {
        // A global shortcut another app or macOS already holds: said in the row, with a free one to switch to.
        let taken = Shell.shared.hotkeyConflicts[id]
        let free = taken.flatMap { $0.isEmpty ? nil : Shortcut($0) }
        let detail = taken == nil ? (Shortcut.global.contains(id) ? "Works in every app." : (Shortcut.pageOnly.contains(id) ? "On YouTube pages." : ""))
            : "Taken by another app or macOS." + (free.map { " \($0.symbols) is free." } ?? " Choose another.")
        let r = row(Shortcut.names[id] ?? id, detail)
        if taken != nil, let d = r.subviews.compactMap({ $0 as? NSTextField }).last { d.textColor = NSColor(hex: 0xFCA5A5) }
        let b = NSButton(title: Shortcut(s.shortcuts[id] ?? "")?.symbols ?? "None", target: self, action: #selector(record(_:)))
        b.bezelStyle = .rounded
        b.identifier = NSUserInterfaceItemIdentifier(id)
        b.frame.size = NSSize(width: 130, height: 24)
        b.setAccessibilityLabel("Shortcut for \(Shortcut.names[id] ?? id)")
        if let free {
            let use = NSButton(title: "Use \(free.symbols)", target: self, action: #selector(pressed(_:)))
            use.bezelStyle = .rounded
            objc_setAssociatedObject(use, &changeKey, { Shell.shared.set("shortcuts.\(id)", free.text) } as () -> Void, .OBJC_ASSOCIATION_RETAIN)
            use.sizeToFit()
            let w = use.frame.width
            trailing(use, in: r, width: w + 138)
            use.frame.size.width = w
        }
        trailing(b, in: r, width: 130)
        return r
    }

    @objc private func record(_ b: NSButton) {
        stopRecording()
        guard let id = b.identifier?.rawValue else { return }
        b.title = "Type a shortcut"
        let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let text = Shell.text(of: e) else { return e }
            if e.keyCode == 53 { self.stopRecording(); self.reload(); return nil }
            self.stopRecording()
            Shell.shared.set("shortcuts.\(id)", text)
            return nil
        }
        recording = (id, b, m)
    }

    private func stopRecording() {
        if let r = recording { NSEvent.removeMonitor(r.monitor) }
        recording = nil
    }

    private func markRows(_ marks: [Mark], depth: Int, parent: String) -> [NSView] {
        var out: [NSView] = []
        for (n, m) in marks.enumerated() {
            let r = row(String(repeating: "    ", count: depth) + (m.title.isEmpty ? displayDomain(m.url ?? "") : m.title),
                        m.url.map(displayDomain) ?? "Folder, \(m.children.count) items")
            let rename = NSButton(title: "Rename", target: self, action: #selector(pressed(_:)))
            rename.bezelStyle = .rounded
            objc_setAssociatedObject(rename, &changeKey, { BookmarksBar.rename(m) } as () -> Void, .OBJC_ASSOCIATION_RETAIN)
            let del = NSButton(title: "Delete", target: self, action: #selector(pressed(_:)))
            del.bezelStyle = .rounded
            del.contentTintColor = NSColor(hex: 0xF87171)
            objc_setAssociatedObject(del, &changeKey, { BookmarksBar.remove(m, parent: parent, index: n) } as () -> Void, .OBJC_ASSOCIATION_RETAIN)
            del.frame.size = NSSize(width: 74, height: 24)
            rename.frame.size = NSSize(width: 80, height: 24)
            trailing(del, in: r, width: 74)
            trailing(rename, in: r, width: 80 + 80)
            rename.frame.size.width = 80
            out.append(r)
            if m.isFolder { out += markRows(m.children, depth: depth + 1, parent: m.id) }
        }
        return out
    }
}

private var changeKey = 0
