import AppKit
import CoveCore

struct Result {
    var title: String, detail: String, icon: NSImage?, kind: String
    var run: () -> Void
    /// Tab rows: the group's color, small state icons (sound, muted, asleep), and dimmed while asleep.
    var groupColor: NSColor? = nil, marks: [Icon] = [], dim = false
}

/// Fuzzy search over commands, open tabs, bookmarks and history.
enum Finder {
    static let commands: [(id: String, title: String, icon: Icon)] = [
        ("lock", "Lock now", .lock), ("panic", "Panic: hide, lock and quit at once", .lock), ("adblock", "Turn ad blocker on or off", .shield), ("vpn", "Turn VPN on or off", .globe),
        ("battery", "Battery saver", .bolt), ("split", "Split screen", .split),
        ("shotVisible", "Screenshot of the visible page", .camera), ("shotFull", "Screenshot of the whole page", .camera),
        ("shotRegion", "Screenshot of a selected area", .camera), ("pip", "Pop out video", .pip), ("transcript", "Open video transcript", .transcript),
        ("settings", "Settings", .gear), ("private", "New private window", .eye), ("accent", "Change accent color", .star),
        ("newFolder", "New bookmark folder", .folder), ("bookmarksBar", "Show or hide the bookmarks bar", .star),
        ("sidebar", "Tabs in sidebar", .sidebar), ("extensions", "Manage extensions", .puzzle),
        ("muteTab", "Mute tab", .speakerMuted), ("muteAll", "Mute all tabs", .speakerMuted),
        ("sleepTab", "Sleep tab", .moon), ("sleepOthers", "Sleep other tabs", .moon),
        ("darkPages", "Turn dark websites on or off", .contrast), ("siteSettings", "Site settings", .sliders),
        ("changePassword", "Change password", .lock), ("diagnostics", "Copy diagnostics", .gear), ("quit", "Quit Cove", .close),
    ]

    /// Calls back once at once and again when history has answered.
    static func search(_ q: String, limit: Int, commands withCommands: Bool = false, newTab: Bool = false, _ done: @escaping ([Result]) -> Void) {
        let s = Shell.shared
        let tq = TabQuery(q, prefix: withCommands), query = tq.text
        func go(_ url: String) {
            if newTab, !(s.activeTab?.isNewTab ?? false) { s.link.act("open", ["url": url]) }
            else if let t = s.activeTab { s.link.act("go", ["tab": t.id, "url": url]) } else { s.link.act("open", ["url": url]) }
        }
        var scored: [(Int, Result)] = []
        // Tabs from every window, the most recently used first among equal matches.
        let open = s.windows.values.flatMap(\.tabs).filter { !$0.isNewTab }
        let recent = Dictionary(uniqueKeysWithValues: open.sorted { $0.lastAccessed > $1.lastAccessed }.enumerated().map { ($1.id, $0) })
        let tabs = open.compactMap { t in tq.score(title: t.title, url: t.url, recency: recent[t.id] ?? 99).map { ($0, tabResult(t)) } }
            .sorted { $0.0 > $1.0 }.prefix(tq.tabsOnly ? 12 : 5).map(\.1)
        if withCommands, !tq.tabsOnly {
            for c in commands {
                if let sc = query.isEmpty ? 0 : fuzzyScore(query, c.title) {
                    let r = Result(title: c.title, detail: s.settings.shortcuts[c.id].flatMap(Shortcut.init)?.symbols ?? "",
                                   icon: c.icon.image(16, color: Theme.accentLight), kind: "command") { s.run(c.id) }
                    scored.append((sc + 4, r))
                }
            }
            for name in Settings.accents where !query.isEmpty {
                if let sc = fuzzyScore(query, "accent color \(name)") {
                    scored.append((sc, Result(title: "Accent color: \(name.capitalized)", detail: "Appearance", icon: Icon.star.image(16, color: Theme.accentLight), kind: "command") { s.set("accent", name) }))
                }
            }
        }
        if !query.isEmpty, !tq.tabsOnly {
            for b in s.marks.all + s.other.all {
                guard let url = b.url, let sc = max(fuzzyScore(query, b.title) ?? -1, fuzzyScore(query, url) ?? -1) as Int?, sc >= 0 else { continue }
                scored.append((sc + 3, Result(title: b.title.isEmpty ? displayDomain(url) : b.title, detail: "Bookmark · " + displayDomain(url),
                                              icon: Icons.image(iconKey(url)) ?? Icon.star.image(16, color: Theme.muted), kind: "bookmark") { go(url) }))
            }
        }
        func finish(_ extra: [(Int, Result)]) {
            // The Tabs section comes first.
            var out: [Result] = tabs
            if !query.isEmpty, !tq.tabsOnly, let target = resolveInput(query) {
                let isSearch = target == searchURL(query)
                out.append(Result(title: isSearch ? "Search Google for “\(query)”" : "Open \(displayDomain(target))", detail: isSearch ? "Search" : target,
                                  icon: (isSearch ? Icon.search : Icon.globe).image(16, color: Theme.accentLight), kind: "go") { go(target) })
            }
            var seen = Set<String>()
            for (_, r) in (scored + extra).sorted(by: { $0.0 > $1.0 }) where seen.insert(r.kind + r.title).inserted {
                out.append(r)
                if out.count >= limit { break }
            }
            done(out)
        }
        finish([])
        guard !query.isEmpty, !tq.tabsOnly else { return }
        s.history(query) { items in
            let h = items.compactMap { d -> (Int, Result)? in
                guard let url = d["url"] as? String else { return nil }
                let title = d["title"] as? String ?? ""
                guard let sc = max(fuzzyScore(query, title) ?? -1, fuzzyScore(query, url) ?? -1) as Int?, sc >= 0 else { return nil }
                return (sc, Result(title: title.isEmpty ? displayDomain(url) : title, detail: "History · " + displayDomain(url),
                                   icon: Icons.image(iconKey(url)) ?? Icon.page.image(16, color: Theme.muted), kind: "history") { go(url) })
            }
            finish(h)
        }
    }

    static func iconKey(_ url: String) -> String { URL(string: url)?.host ?? "" }

    /// A tab as a result row. Choosing it switches to the tab and brings its window forward; a sleeping tab wakes.
    static func tabResult(_ t: Tab) -> Result {
        let group = Shell.shared.windows[t.windowId]?.groups[t.groupId]
        var marks: [Icon] = []
        if t.audible && !t.muted { marks.append(.speaker) }
        if t.muted { marks.append(.speakerMuted) }
        if t.asleep { marks.append(.moon) }
        return Result(title: t.label, detail: displayDomainOrBlank(t.url), icon: Icons.image(t.icon), kind: "tab",
                      run: { Shell.shared.link.act("activate", ["tab": t.id]) },
                      groupColor: group.map { NSColor(hex: Theme.groupColors[$0.color] ?? 0x94A3B8) }, marks: marks, dim: t.asleep)
    }
}

/// Rows of results with one selected.
final class ResultList: NSView {
    var rows: [Result] = [] { didSet { selected = rows.isEmpty ? -1 : 0; rebuild() } }
    var selected = -1 { didSet { paint() } }
    /// Draws a focus ring on the selected row, for lists driven by the keyboard.
    var showsFocus = false { didSet { paint() } }
    var picked: (Result) -> Void = { _ in }
    var rowHeight: CGFloat = 40
    private var views: [HoverRow] = []
    override var isFlipped: Bool { true }

    var height: CGFloat { CGFloat(rows.count) * rowHeight }

    private func rebuild() {
        views.forEach { $0.removeFromSuperview() }
        views = rows.enumerated().map { n, r in
            let v = HoverRow(r, height: rowHeight)
            v.frame = NSRect(x: 0, y: CGFloat(n) * rowHeight, width: bounds.width, height: rowHeight)
            v.autoresizingMask = [.width]
            v.onHover = { [weak self] in self?.selected = n }
            v.onClick = { [weak self] in self?.picked(r) }
            addSubview(v)
            return v
        }
        paint()
    }

    private func paint() { for (n, v) in views.enumerated() { v.isSelected = n == selected; v.showsFocus = showsFocus } }

    func move(_ by: Int) {
        guard !rows.isEmpty else { return }
        selected = selected < 0 ? (by > 0 ? 0 : rows.count - 1) : (selected + by + rows.count) % rows.count
        if views.indices.contains(selected) { views[selected].scrollToVisible(views[selected].bounds) }
    }
    var current: Result? { rows.indices.contains(selected) ? rows[selected] : nil }
}

final class HoverRow: HoverView {
    var onHover: () -> Void = {}, onClick: () -> Void = {}
    var isSelected = false { didSet { paint() } }
    /// Moved to with the keyboard: a ring as well as the fill, so the place is plain to see.
    var showsFocus = false { didSet { paint() } }
    private let title: NSTextField, detail: NSTextField
    private let stripe = CALayer()
    private var markViews: [NSImageView] = []

    init(_ r: Result, height: CGFloat) {
        let big = height >= 40
        title = label(r.title, size: big ? 14 : 13)
        detail = label(r.detail, size: 12, color: Theme.muted)
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: height))
        layer?.cornerRadius = 8
        let icon = NSImageView(frame: NSRect(x: 12, y: (height - 16) / 2, width: 16, height: 16))
        icon.image = r.icon ?? Icon.page.image(16, color: Theme.muted)
        addSubview(icon)
        detail.alignment = .right
        title.frame = NSRect(x: 38, y: (height - 18) / 2, width: 300, height: 18)
        detail.frame = NSRect(x: 300, y: (height - 16) / 2, width: 100, height: 16)
        addSubview(title)
        addSubview(detail)
        if let c = r.groupColor {
            stripe.backgroundColor = c.cgColor
            stripe.cornerRadius = 1.5
            stripe.frame = NSRect(x: 4, y: (height - 16) / 2, width: 3, height: 16)
            layer?.addSublayer(stripe)
        }
        for m in r.marks {
            let v = NSImageView(frame: NSRect(x: 0, y: (height - 14) / 2, width: 14, height: 14))
            v.image = m.image(14, color: Theme.muted)
            addSubview(v)
            markViews.append(v)
        }
        // Asleep: dimmed until it is chosen.
        if r.dim { for v in [icon, title] as [NSView] { v.alphaValue = 0.55 } }
        setAccessibilityRole(.button)
        let said: [Icon: String] = [.speaker: "playing sound", .speakerMuted: "muted", .moon: "asleep"]
        let states = r.marks.compactMap { said[$0] }
        setAccessibilityLabel(([r.title] + states).joined(separator: ", "))
    }
    required init?(coder: NSCoder) { fatalError() }

    private func paint() {
        layer?.backgroundColor = isSelected ? Theme.accent.withAlphaComponent(0.28).cgColor : nil
        layer?.borderWidth = isSelected && showsFocus ? 1.5 : 0
        layer?.borderColor = Theme.accentLight.withAlphaComponent(0.9).cgColor
    }

    override func layout() {
        super.layout()
        let dw = detail.stringValue.isEmpty ? 0 : min(220, bounds.width * 0.38)
        detail.frame = NSRect(x: bounds.width - dw - 12, y: detail.frame.minY, width: dw, height: detail.frame.height)
        // State icons sit between the title and the detail.
        var x = bounds.width - dw - 12 - (dw > 0 ? 8 : 0)
        for v in markViews.reversed() { x -= 16; v.frame.origin.x = x }
        title.frame = NSRect(x: 38, y: title.frame.minY, width: max(20, x - 38 - 8), height: title.frame.height)
    }
    override func hoverChanged() { if hovering { onHover() } }
    override func mouseUp(with e: NSEvent) { onClick() }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }
}

/// A borderless panel that can take typing.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onResign: () -> Void = {}
    /// Keys the panel handles itself; true when used.
    var onKey: ((String) -> Bool)?
    override func resignKey() { super.resignKey(); onResign() }
    override func keyDown(with e: NSEvent) {
        let names: [UInt16: String] = [125: "down", 126: "up", 124: "right", 123: "left", 53: "escape", 36: "enter", 76: "enter"]
        if let name = names[e.keyCode], e.modifierFlags.intersection([.command, .control, .option]).isEmpty, onKey?(name) == true { return }
        super.keyDown(with: e)
    }
}

func glassPanel(_ size: NSSize, radius: CGFloat = 14) -> (KeyPanel, NSVisualEffectView) {
    let p = KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.level = .floating
    p.isReleasedWhenClosed = false
    p.appearance = NSAppearance(named: .darkAqua)
    let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
    fx.material = .hudWindow
    fx.blendingMode = .behindWindow
    fx.state = .active
    fx.wantsLayer = true
    fx.layer?.cornerRadius = radius
    fx.layer?.masksToBounds = true
    // The blur and the window shadow follow this mask; a corner radius alone leaves a faint square edge around the panel.
    let mask = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { r in
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        return true
    }
    mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    mask.resizingMode = .stretch
    fx.maskImage = mask
    fx.layer?.borderWidth = 1
    fx.layer?.borderColor = NSColor(white: 1, alpha: 0.1).cgColor
    fx.autoresizingMask = [.width, .height]
    // Cove's navy over the blur, so panels match the windows instead of macOS grey.
    let tint = NSView(frame: fx.bounds)
    tint.wantsLayer = true
    tint.layer?.backgroundColor = Theme.back.withAlphaComponent(0.55).cgColor
    tint.autoresizingMask = [.width, .height]
    fx.addSubview(tint)
    p.contentView = fx
    return (p, fx)
}

/// Cmd+K: a floating search over everything, with commands.
final class CommandBar: NSObject, NSTextFieldDelegate {
    static let shared = CommandBar()
    private var panel: KeyPanel?
    private let field = NSTextField(), list = ResultList()
    private var parent: NSWindow?
    var isOpen: Bool { panel?.isVisible ?? false }
    private let width: CGFloat = 640

    func toggle(over w: NSWindow?) { isOpen ? close() : open(over: w) }

    func open(over w: NSWindow?) {
        let (p, fx) = panel.map { ($0, $0.contentView as! NSVisualEffectView) } ?? build()
        parent = w
        field.stringValue = ""
        update()
        let area = w?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let h = 64 + max(list.height, 0) + (list.rows.isEmpty ? 0 : 12)
        let r = NSRect(x: area.midX - width / 2, y: area.maxY - area.height * 0.22 - h, width: width, height: h)
        p.setFrame(r, display: true)
        _ = fx
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
        let t = Theme.time(0.15)
        let from = r.offsetBy(dx: 0, dy: Theme.moves ? 8 : 0)
        p.setFrame(from, display: false)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = t
            c.timingFunction = Theme.easeOut
            p.animator().alphaValue = 1
            p.animator().setFrame(r, display: true)
        }
    }

    /// For the visual audit: what a person would have typed.
    func type(_ text: String) {
        guard isOpen else { return }
        field.stringValue = text
        update()
    }

    /// For the tests: the keys a person would press in the field.
    func press(_ key: String) {
        let keys: [String: Selector] = ["down": #selector(NSResponder.moveDown(_:)), "up": #selector(NSResponder.moveUp(_:)),
                                        "enter": #selector(NSResponder.insertNewline(_:)), "escape": #selector(NSResponder.cancelOperation(_:))]
        guard let s = keys[key] else { return }
        _ = control(field, textView: NSTextView(), doCommandBy: s)
    }

    /// What the tests read: each row as shown, and which one is selected.
    var shown: [String: Any] {
        ["rows": list.rows.map { ["title": $0.title, "detail": $0.detail, "kind": $0.kind, "dim": $0.dim, "group": $0.groupColor != nil,
                                  "marks": $0.marks.map(\.rawValue)] as [String: Any] }, "selected": list.selected]
    }

    func close() {
        guard let p = panel, p.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = Theme.time(0.1)
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
        parent?.makeKeyAndOrderFront(nil)
    }

    private func build() -> (KeyPanel, NSVisualEffectView) {
        let (p, fx) = glassPanel(NSSize(width: width, height: 64), radius: 16)
        p.onResign = { [weak self] in self?.close() }
        let glass = NSImageView(frame: NSRect(x: 20, y: 0, width: 18, height: 18))
        glass.image = Icon.search.image(18, color: Theme.muted)
        glass.autoresizingMask = [.minYMargin]
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.font(19)
        field.textColor = Theme.text
        field.placeholderString = "Search tabs, bookmarks, history, or type a command"
        field.delegate = self
        field.autoresizingMask = [.width, .minYMargin]
        list.autoresizingMask = [.width, .height]
        list.picked = { [weak self] r in self?.close(); r.run() }
        fx.addSubview(glass)
        fx.addSubview(field)
        fx.addSubview(list)
        panel = p
        return (p, fx)
    }

    private func update() {
        Finder.search(field.stringValue, limit: 8, commands: true, newTab: true) { [weak self] rows in
            guard let self else { return }
            self.list.rows = self.field.stringValue.isEmpty ? Array(rows.prefix(8)) : rows
            self.resize()
        }
    }

    private func resize() {
        guard let p = panel, let fx = p.contentView else { return }
        let h = 64 + list.height + (list.rows.isEmpty ? 0 : 12)
        var r = p.frame
        r.origin.y += r.height - h
        r.size.height = h
        p.setFrame(r, display: true)
        field.frame = NSRect(x: 50, y: h - 44, width: fx.bounds.width - 70, height: 26)
        fx.subviews.first { $0 is NSImageView }?.frame = NSRect(x: 20, y: h - 41, width: 18, height: 18)
        list.frame = NSRect(x: 8, y: 6, width: fx.bounds.width - 16, height: list.height)
    }

    func controlTextDidChange(_ n: Notification) { update() }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.moveDown(_:)): list.move(1); return true
        case #selector(NSResponder.moveUp(_:)): list.move(-1); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        case #selector(NSResponder.insertNewline(_:)):
            if let r = list.current { close(); r.run() }
            return true
        default: return false
        }
    }
}

/// The small list under the address pill while typing.
final class Suggestions {
    private var panel: KeyPanel?
    private let list = ResultList()
    var picked: (Result) -> Void = { _ in } { didSet { list.picked = picked } }
    var selected: Result? { panel?.isVisible == true && list.selected >= 0 ? list.current : nil }

    func show(_ rows: [Result], under r: NSRect, parent: NSWindow) {
        list.rowHeight = 32
        list.rows = rows
        list.selected = -1
        guard !rows.isEmpty else { return close() }
        let p = panel ?? {
            let (p, fx) = glassPanel(NSSize(width: 400, height: 100), radius: 12)
            list.autoresizingMask = [.width, .height]
            fx.addSubview(list)
            panel = p
            return p
        }()
        let h = list.height + 12
        p.setFrame(NSRect(x: r.minX, y: r.minY - h - 6, width: r.width, height: h), display: true)
        list.frame = NSRect(x: 6, y: 6, width: r.width - 12, height: list.height)
        if !p.isVisible {
            parent.addChildWindow(p, ordered: .above)
            p.alphaValue = 0
            p.orderFront(nil)
            NSAnimationContext.runAnimationGroup { c in c.duration = Theme.time(0.12); p.animator().alphaValue = 1 }
        }
    }

    func move(_ by: Int) { if panel?.isVisible == true { list.move(by) } }

    func close() {
        guard let p = panel, p.isVisible else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
    }
}
