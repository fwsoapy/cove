import AppKit
import CoreImage
import CoveCore

enum Ask {
    /// A one line question. Nil when cancelled.
    static func text(_ title: String, value: String = "", button: String = "Save") -> String? {
        let a = NSAlert()
        a.messageText = title
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        f.stringValue = value
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    static func confirm(_ title: String, _ text: String, button: String) -> Bool {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: button).hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
}

enum TabMenu {
    static func make(_ t: Tab) -> NSMenu {
        let link = Shell.shared.link, m = NSMenu()
        m.add("New Tab to the Right") { link.act("newTab", ["window": t.windowId, "index": t.index + 1]) }
        m.add("Reload") { link.act("reload", ["tab": t.id]) }
        m.add("Duplicate") { link.act("duplicate", ["tab": t.id]) }
        m.add(t.pinned ? "Unpin" : "Pin") { link.act("pin", ["tab": t.id, "on": !t.pinned]) }
        m.add(t.muted ? "Unmute Tab" : "Mute Tab", Shell.shared.settings.shortcuts["muteTab"]) { link.act("mute", ["tab": t.id, "on": !t.muted]) }
        m.add("Mute Other Tabs") { link.act("muteOthers", ["tab": t.id]) }
        m.addItem(.separator())
        if !t.asleep { m.add("Sleep Tab") { link.act("sleep", ["tab": t.id]) } }
        m.add("Sleep Other Tabs") { link.act("sleepOthers", ["tab": t.id]) }
        m.addItem(.separator())
        if t.groupId == -1 { m.add("Add to New Group") { link.act("groupTab", ["tab": t.id]) } }
        else { m.add("Remove from Group") { link.act("ungroupTab", ["tab": t.id]) } }
        m.add("Move to New Window") { link.act("detach", ["tab": t.id]) }
        m.addItem(.separator())
        m.add("Close Tab") { link.act("close", ["tab": t.id]) }
        m.add("Close Other Tabs") { link.act("closeOthers", ["tab": t.id]) }
        return m
    }
}

/// Every extension behind one button.
enum ExtensionsMenu {
    static func make() -> NSMenu {
        let s = Shell.shared, m = NSMenu()
        m.add("Ad blocker", s.settings.shortcuts["adblock"], state: s.adblock) { s.run("adblock") }.image =
            Icon.shield.image(16, color: s.adblock ? Theme.accent : Theme.muted, filled: s.adblock)
        m.add("VPN", s.settings.shortcuts["vpn"], state: s.vpn) { s.run("vpn") }.image =
            Icon.globe.image(16, color: s.vpn ? Theme.accent : Theme.muted, filled: s.vpn)
        let others = s.extensions.filter { ($0["role"] as? String ?? "") == "" }
        if !others.isEmpty { m.addItem(.separator()) }
        for e in others {
            let id = e["id"] as? String ?? "", name = e["name"] as? String ?? id, on = e["enabled"] as? Bool ?? false
            let sub = NSMenu()
            if on, let popup = popupPage(id) { sub.add("Open") { open(popup) } }
            sub.add(on ? "Turn Off" : "Turn On") { s.link.act("enable", ["id": id, "on": !on]) }
            sub.add("Details") { s.link.act("open", ["url": "chrome://extensions/?id=\(id)"]) }
            let item = m.add(name, state: on) {}
            item.submenu = sub
            item.image = icon(id, enabled: on) ?? Icon.puzzle.image(16, color: on ? Theme.text : Theme.muted)
        }
        m.addItem(.separator())
        m.add("Manage Extensions") { s.run("extensions") }
        m.add("Chrome Web Store") { s.link.act("open", ["url": "https://chromewebstore.google.com/"]) }
        return m
    }

    /// An installed extension's folder and manifest.
    static func manifest(_ id: String) -> (dir: URL, json: [String: Any])? {
        guard id.range(of: "^[a-p]{32}$", options: .regularExpression) != nil,
              let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--user-data-dir=") }) else { return nil }
        let dir = URL(fileURLWithPath: String(arg.dropFirst(16))).appendingPathComponent("Default/Extensions/\(id)")
        guard let version = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.filter({ !$0.hasPrefix(".") }).sorted().last,
              let data = try? Data(contentsOf: dir.appendingPathComponent("\(version)/manifest.json")),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return (dir.appendingPathComponent(version), o)
    }

    /// The extension's own icon at 16 points, drawn from the largest size it ships so it is sharp on Retina.
    /// Turned-off extensions show in gray.
    static func icon(_ id: String, enabled: Bool) -> NSImage? {
        guard let (dir, o) = manifest(id), let icons = o["icons"] as? [String: String],
              let best = icons.compactMap({ k, v in Int(k).map { ($0, v) } }).max(by: { $0.0 < $1.0 }),
              case let file = dir.appendingPathComponent(best.1).standardizedFileURL,
              file.path.hasPrefix(dir.path + "/"), let img = NSImage(contentsOf: file) else { return nil }
        var source = img
        if !enabled, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let gray = CIImage(cgImage: cg).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            source = NSImage(size: img.size)
            source.addRepresentation(NSCIImageRep(ciImage: gray))
        }
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            source.draw(in: r, from: .zero, operation: .sourceOver, fraction: enabled ? 1 : 0.45)
            return true
        }
    }

    /// The page an extension shows from its toolbar button, read from its installed manifest.
    static func popupPage(_ id: String) -> String? {
        guard let (_, o) = manifest(id) else { return nil }
        let action = (o["action"] ?? o["browser_action"]) as? [String: Any]
        guard let popup = action?["default_popup"] as? String, !popup.isEmpty else { return nil }
        return "chrome-extension://\(id)/\(popup.hasPrefix("/") ? String(popup.dropFirst()) : popup)"
    }

    /// Opens an extension's page in a small window under the toolbar's right side.
    static func open(_ url: String) {
        guard let f = Shell.shared.current, let screen = NSScreen.screens.first else { return }
        let r = f.window.convertToScreen(f.toolbar.convert(f.toolbar.bounds, to: nil))
        Shell.shared.link.act("popup", ["url": url, "left": Int(r.maxX - 400), "top": Int(screen.frame.height - r.minY + 4), "width": 390, "height": 600])
    }
}

/// The menu behind the button at the right end of the toolbar.
enum CoveMenu {
    static func make() -> NSMenu {
        let s = Shell.shared, k = s.settings.shortcuts, m = NSMenu()
        m.add("New Tab", "cmd+t") { s.link.act("newTab", ["window": s.current?.chromeId ?? 0]) }
        m.add("New Window", "cmd+n") { s.link.act("newWindow", ["incognito": false]) }
        m.add("New Private Window", k["private"]) { s.run("private") }
        m.addItem(.separator())
        m.add("Command Bar", k["commandBar"]) { s.run("commandBar") }
        m.add("Screenshot", k["screenshot"]) { s.run("screenshot") }
        m.add("Pop Out Video", k["pip"]) { s.run("pip") }
        m.add("Split Screen", k["split"]) { s.run("split") }
        m.add("Bookmarks Bar", k["bookmarksBar"], state: s.settings.flag("bookmarksBar")) { s.run("bookmarksBar") }
        m.add("Tabs in Sidebar", k["sidebar"], state: s.settings.flag("verticalTabs")) { s.set("verticalTabs", !s.settings.flag("verticalTabs")) }
        m.add("Battery Saver", state: s.settings.flag("batterySaver")) { s.run("battery") }
        m.add("Dark Websites", state: s.settings.flag("darkPages")) { s.run("darkPages") }
        m.add("Site Settings") { s.run("siteSettings") }
        m.addItem(.separator())
        m.add("History") { s.link.act("open", ["url": "chrome://history/"]) }
        m.add("Downloads") { s.link.act("open", ["url": "chrome://downloads/"]) }
        m.add("Extensions") { s.run("extensions") }
        m.add("Settings", k["settings"]) { s.run("settings") }
        m.addItem(.separator())
        m.add("Lock Now", k["lock"]) { s.run("lock") }
        return m
    }
}
