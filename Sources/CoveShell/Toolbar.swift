import AppKit
import CoveCore

/// Two rows. Row 1: the tabs, after the window buttons. Row 2: back, forward, reload, the address pill, the ad blocker and
/// VPN switches, extensions, split screen, the bookmark star and the Cove menu. With tabs in the sidebar, and in small
/// pop-up windows, only row 2 is shown.
final class Toolbar: NSView {
    static let tabRow: CGFloat = 38, navRow: CGFloat = 42, singleRow: CGFloat = 44
    weak var frameOwner: Frame?
    let back = IconButton(.back, tip: "Back"), forward = IconButton(.forward, tip: "Forward")
    let reloadButton = IconButton(.reload, tip: "Reload")
    let address = AddressPill()
    let adblock = Switch(.shield, name: "Ad blocker"), vpn = Switch(.globe, name: "VPN")
    let extensionsButton = IconButton(.puzzle, tip: "Extensions")
    let splitButton = IconButton(.split, tip: "Split screen"), star = IconButton(.star, tip: "Bookmark this page")
    private let menuButton = IconButton(.menu, tip: "Cove menu")
    private let newTab = IconButton(.plus, tip: "New tab"), more = IconButton(.chevronDown, size: 14, tip: "More tabs")
    private(set) var tabViews: [Int: TabPill] = [:]
    private var groupViews: [Int: GroupPill] = [:]
    private var hiddenTabs: [Tab] = []
    /// In full screen the toolbar slides in over the page, so it brings its own background.
    var overlay = false { didSet { layer?.backgroundColor = overlay ? Theme.back.withAlphaComponent(0.97).cgColor : nil } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for v in [back, forward, reloadButton, address, adblock, vpn, extensionsButton, splitButton, star, menuButton, newTab, more] as [NSView] {
            addSubview(v)
        }
        back.action = { [weak self] in self?.act("back") }
        forward.action = { [weak self] in self?.act("forward") }
        reloadButton.action = { [weak self] in
            guard let t = self?.tab else { return }
            Shell.shared.link.act(t.loading ? "stop" : "reload", ["tab": t.id])
        }
        star.action = { Shell.shared.run("bookmark") }
        splitButton.action = { Shell.shared.run("split") }
        newTab.action = { [weak self] in Shell.shared.link.act("newTab", ["window": self?.frameOwner?.chromeId ?? 0]) }
        adblock.flip = { Shell.shared.run("adblock") }
        vpn.flip = { Shell.shared.run("vpn") }
        extensionsButton.dropdown = { ExtensionsMenu.make() }
        menuButton.dropdown = { CoveMenu.make() }
        more.dropdown = { [weak self] in
            let m = NSMenu()
            for t in self?.hiddenTabs ?? [] { m.add(t.label) { Shell.shared.link.act("activate", ["tab": t.id]) } }
            return m
        }
        address.owner = self
    }
    required init?(coder: NSCoder) { fatalError() }

    private func act(_ what: String) {
        guard let t = tab else { return }
        Shell.shared.link.act(what, ["tab": t.id])
    }

    var window_: BrowserWindow? { frameOwner.flatMap { Shell.shared.chromeWindow($0) } }
    var tab: Tab? { window_?.active }

    // Empty parts of the toolbar move the window, like a title bar.
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: e) }
    }

    // Leaving the toolbar lets it slide away again in full screen.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { frameOwner?.pointerInToolbar(true) }
    override func mouseExited(with e: NSEvent) { frameOwner?.pointerInToolbar(false) }

    override func layout() {
        super.layout()
        reload()
    }

    func reload() {
        guard let f = frameOwner else { return }
        let w = bounds.width, popup = f.isPopup, two = f.twoRows
        let t = tab, url = t?.url ?? "", newPage = t?.isNewTab ?? true
        // The window buttons sit at the left of the first row, or in the sidebar; full screen has none.
        let buttons: CGFloat = f.isFullScreen ? 10 : 80
        let lead: CGFloat = two || f.sidebarWidth > 0 || f.isFullScreen ? 10 : 80
        let y0: CGFloat = two ? Self.tabRow : 0, rowH = two ? Self.navRow : Self.singleRow
        let by = y0 + (rowH - 28) / 2, py = y0 + (rowH - 30) / 2
        for v in [back, forward, reloadButton, adblock, vpn, extensionsButton, splitButton, star, menuButton] as [NSView] { v.isHidden = popup }

        var x = lead
        for b in [back, forward, reloadButton] { b.frame = NSRect(x: x, y: by, width: 28, height: 28); x += 30 }
        var r = w - 10
        func right(_ v: NSView, _ width: CGFloat, gap: CGFloat = 2) {
            r -= width
            v.frame = NSRect(x: r, y: by, width: width, height: 28)
            r -= gap
        }
        right(menuButton, 28); right(star, 28); right(splitButton, 28); right(extensionsButton, 28, gap: 8)
        right(vpn, 32); right(adblock, 32)

        reloadButton.icon = t?.loading == true ? .stop : .reload
        reloadButton.toolTip = t?.loading == true ? "Stop" : "Reload"
        reloadButton.enabled = !newPage
        let marked = Shell.shared.isBookmarked(url)
        star.icon = marked ? .starFilled : .star
        star.tint = marked ? Theme.accentLight : nil
        star.toolTip = marked ? "Bookmarked" : "Bookmark this page"
        star.enabled = !newPage
        adblock.set(Shell.shared.adblock)
        vpn.set(Shell.shared.vpn)

        var pw: CGFloat, px: CGFloat
        if popup {
            pw = min(w - 100, 420)
            px = (w - pw) / 2
        } else {
            // As wide as there is room for, up to a comfortable reading width, centered when it can be.
            let start = x + 6, end = r - 6
            pw = max(120, min(720, end - start))
            px = max(start, min((w - pw) / 2, end - pw))
        }
        address.frame = NSRect(x: px, y: py, width: pw, height: 30)
        address.show(t, popup: popup, incognito: f.incognito)

        layoutTabs(left: Span(Double(buttons), 0), right: Span(Double(buttons), Double(w - 10 - buttons)), show: two)
    }

    private func layoutTabs(left: Span, right: Span, show: Bool) {
        let w = window_
        var items: [(tab: Tab?, group: TabGroup?)] = []
        var seen = Set<Int>()
        if show, let w {
            for t in w.tabs {
                if t.groupId != -1, let g = w.groups[t.groupId] {
                    if seen.insert(g.id).inserted { items.append((nil, g)) }
                    if g.collapsed { continue }
                }
                items.append((t, nil))
            }
        }
        let fixed: [Double?] = items.map { item in
            if let g = item.group { return Double(GroupPill.width(g)) }
            return item.tab!.pinned ? 34 : nil
        }
        let l = CoveCore.layoutTabs(fixed: fixed, left: left, right: right)
        var keepTabs = Set<Int>(), keepGroups = Set<Int>()
        hiddenTabs = []
        let time = Theme.time(0.18)
        for (n, item) in items.enumerated() {
            guard let s = l.items[n] else {
                if let t = item.tab { hiddenTabs.append(t) }
                continue
            }
            let r = NSRect(x: s.x, y: 4, width: s.width, height: 30)
            let view: NSView
            if let t = item.tab {
                keepTabs.insert(t.id)
                let p = tabViews[t.id] ?? TabPill()
                p.show(t, group: w?.groups[t.groupId])
                view = p
                if tabViews[t.id] == nil { tabViews[t.id] = p; place(p, r) } else { move(p, r, time) }
            } else {
                let g = item.group!
                keepGroups.insert(g.id)
                let p = groupViews[g.id] ?? GroupPill()
                p.show(g)
                view = p
                if groupViews[g.id] == nil { groupViews[g.id] = p; place(p, r) } else { move(p, r, time) }
            }
            _ = view
        }
        for (id, v) in tabViews where !keepTabs.contains(id) { v.removeFromSuperview(); tabViews[id] = nil }
        for (id, v) in groupViews where !keepGroups.contains(id) { v.removeFromSuperview(); groupViews[id] = nil }
        newTab.isHidden = !show
        newTab.frame = NSRect(x: l.newTab.x, y: 5, width: 28, height: 28)
        more.isHidden = !show || l.more == nil
        if let m = l.more { more.frame = NSRect(x: m.x, y: 5, width: 28, height: 28) }
    }

    private func place(_ v: NSView, _ r: NSRect) {
        v.frame = r
        addSubview(v, positioned: .below, relativeTo: address)
        guard Theme.moves, let l = v.layer else { return }
        animate(l, "opacity", from: 0, to: 1, duration: 0.16)
    }

    private func move(_ v: NSView, _ r: NSRect, _ t: Double) {
        guard v.frame != r else { return }
        if t == 0 { v.frame = r; return }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = t
            c.timingFunction = Theme.easeOut
            v.animator().frame = r
        }
    }
}

/// Shows that a tab makes sound: moving bars while audible, a crossed speaker while muted. A click mutes or unmutes it.
final class SoundButton: HoverView {
    var tab: Tab?
    /// A still speaker while the tab plays, crossed out while it is muted. Nothing moves.
    private let icon = CALayer()
    var shows: Bool { tab.map { $0.audible || $0.muted } ?? false }
    /// For the tests: true if anything in the button is animating.
    var animating: Bool { ([layer, icon].compactMap { $0?.animationKeys() }.joined()).contains { _ in true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = 6
        icon.contentsGravity = .resizeAspect
        layer?.addSublayer(icon)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ t: Tab) {
        tab = t
        isHidden = !shows
        let label = t.muted ? "Unmute tab" : "Mute tab"
        toolTip = label
        setAccessibilityLabel(label)
        icon.contents = (t.muted ? Icon.speakerMuted : Icon.speaker).image(14, color: t.muted ? Theme.muted : Theme.accentLight)
        icon.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: (bounds.width - 14) / 2, y: (bounds.height - 14) / 2, width: 14, height: 14)
    }
    override func hoverChanged() { layer?.backgroundColor = hovering ? Theme.faint.cgColor : nil }
    override func mouseDown(with e: NSEvent) { press(true) }
    override func mouseUp(with e: NSEvent) {
        press(false)
        if bounds.contains(convert(e.locationInWindow, from: nil)) { toggle() }
    }
    override func accessibilityPerformPress() -> Bool { toggle(); return true }
    private func toggle() { if let t = tab { Shell.shared.link.act("mute", ["tab": t.id, "on": !t.muted]) } }
}

/// A flat rounded tab.
final class TabPill: HoverView {
    private(set) var tab: Tab?
    private let icon = NSImageView(), title = label("", size: 12.5)
    private let sound = SoundButton()
    var soundShown: Bool { !sound.isHidden }
    var soundAnimating: Bool { sound.animating }
    private let close = IconButton(.close, size: 10, tip: "Close tab")
    private let stripe = CALayer()
    /// A sleeping tab: dimmed, with a small moon on its icon.
    private(set) var showsAsleep = false
    private let moon = CALayer()
    private var shownOnce = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = 9
        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon)
        addSubview(title)
        addSubview(close)
        addSubview(sound)
        layer?.addSublayer(stripe)
        moon.contentsGravity = .center
        moon.contentsScale = window?.backingScaleFactor ?? 2
        moon.cornerRadius = 6
        moon.opacity = 0
        layer?.addSublayer(moon)
        close.action = { [weak self] in if let t = self?.tab { Shell.shared.link.act("close", ["tab": t.id]) } }
        setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ t: Tab, group: TabGroup?) {
        tab = t
        icon.image = Icons.image(t.icon) ?? (t.isNewTab ? Icon.plus.image(14, color: Theme.muted) : Icon.page.image(14, color: Theme.muted))
        title.stringValue = t.isNewTab ? "New Tab" : t.label
        title.textColor = t.active ? Theme.text : Theme.text.withAlphaComponent(0.68)
        toolTip = title.stringValue
        setAccessibilityLabel(title.stringValue)
        setAccessibilityValue(t.active)
        stripe.backgroundColor = group.map { NSColor(hex: Theme.groupColors[$0.color] ?? 0x94A3B8).cgColor }
        stripe.isHidden = group == nil
        sound.show(t)
        setSleeping(t.asleep && !t.active)
        paint()
        needsLayout = true
    }

    /// 150 ms fade of the pill and a 180 ms moon; with Reduce Motion the moon only fades, and shorter.
    private func setSleeping(_ on: Bool) {
        moon.contents = Icon.moon.image(9, color: Theme.accentLight)
        moon.backgroundColor = Theme.back.cgColor
        let animate = shownOnce && on != showsAsleep
        shownOnce = true
        showsAsleep = on
        let alpha: CGFloat = on ? 0.5 : 1
        setAccessibilityValueDescription(on ? "asleep" : nil)
        guard animate else {
            icon.alphaValue = alpha
            title.alphaValue = alpha
            moon.opacity = on ? 1 : 0
            return
        }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Theme.time(0.15)
            c.timingFunction = Theme.easeOut
            icon.animator().alphaValue = alpha
            title.animator().alphaValue = alpha
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = moon.presentation()?.opacity ?? moon.opacity
        fade.toValue = on ? 1 : 0
        fade.duration = Theme.time(0.18)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        moon.opacity = on ? 1 : 0
        moon.add(fade, forKey: "fade")
        if Theme.moves, on {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.6
            grow.toValue = 1
            grow.duration = 0.18
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            moon.add(grow, forKey: "grow")
        }
    }

    private func paint() {
        let active = tab?.active ?? false
        layer?.backgroundColor = active ? NSColor(white: 1, alpha: 0.11).cgColor : (hovering ? Theme.faint.cgColor : nil)
        layer?.borderWidth = active ? 1 : 0
        layer?.borderColor = Theme.accentLight.withAlphaComponent(0.28).cgColor
        layer?.shadowColor = Theme.accent.cgColor
        layer?.shadowRadius = 8
        layer?.shadowOffset = .zero
        layer?.shadowOpacity = active ? 0.35 : 0
        close.isHidden = bounds.width < 70 || !(active || hovering)
    }

    override func hoverChanged() { paint() }

    override func layout() {
        super.layout()
        let narrow = bounds.width < 60, loud = sound.shows
        // A narrow tab shows the sound button in place of the site icon, so it can still be muted.
        icon.isHidden = narrow && loud
        icon.frame = NSRect(x: narrow ? (bounds.width - 16) / 2 : 10, y: 7, width: 16, height: 16)
        sound.frame = narrow ? NSRect(x: (bounds.width - 22) / 2, y: 4, width: 22, height: 22) : NSRect(x: 29, y: 4, width: 22, height: 22)
        title.isHidden = narrow
        let start: CGFloat = loud ? 54 : 32
        title.frame = NSRect(x: start, y: 7, width: max(0, bounds.width - start - (close.isHidden ? 10 : 30)), height: 16)
        close.frame = NSRect(x: bounds.width - 26, y: 5, width: 20, height: 20)
        stripe.frame = NSRect(x: 10, y: bounds.height - 2.5, width: bounds.width - 20, height: 2)
        stripe.cornerRadius = 1
        // The moon badge sits on the lower right corner of the site icon.
        moon.frame = NSRect(x: icon.frame.maxX - 7, y: icon.frame.minY - 3, width: 12, height: 12)
        moon.isHidden = icon.isHidden
        paint()
    }

    override func mouseDown(with e: NSEvent) {
        guard let t = tab else { return }
        if e.clickCount == 1 { Shell.shared.link.act("activate", ["tab": t.id]) }
    }
    override func otherMouseUp(with e: NSEvent) {
        if e.buttonNumber == 2, let t = tab { Shell.shared.link.act("close", ["tab": t.id]) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { tab.map(TabMenu.make) }
    override func accessibilityPerformPress() -> Bool { if let t = tab { Shell.shared.link.act("activate", ["tab": t.id]) }; return true }
}

/// The name of a tab group; a click folds it.
final class GroupPill: HoverView {
    private var group: TabGroup?
    private let dot = CALayer(), name = label("", size: 12, weight: .semibold)

    static func width(_ g: TabGroup) -> CGFloat {
        let text = g.title.isEmpty ? "" : g.title
        let w = (text as NSString).size(withAttributes: [.font: Theme.font(12, .semibold)]).width
        return min(150, ceil(w) + (text.isEmpty ? 26 : 32))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = 9
        dot.cornerRadius = 4
        layer?.addSublayer(dot)
        addSubview(name)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ g: TabGroup) {
        group = g
        let c = NSColor(hex: Theme.groupColors[g.color] ?? 0x94A3B8)
        dot.backgroundColor = c.cgColor
        name.stringValue = g.title
        name.textColor = c
        layer?.backgroundColor = c.withAlphaComponent(g.collapsed ? 0.22 : 0.12).cgColor
        toolTip = g.collapsed ? "Show this group" : "Fold this group"
        setAccessibilityLabel(g.title.isEmpty ? "Tab group" : g.title)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        dot.frame = NSRect(x: 10, y: 11, width: 8, height: 8)
        name.frame = NSRect(x: 24, y: 7, width: max(0, bounds.width - 30), height: 16)
    }
    override func mouseDown(with e: NSEvent) {
        if let g = group { Shell.shared.link.act("groupCollapse", ["group": g.id, "collapsed": !g.collapsed]) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let g = group else { return nil }
        let m = NSMenu()
        m.add("Rename Group…") {
            if let name = Ask.text("Rename group", value: g.title) { Shell.shared.link.act("groupUpdate", ["group": g.id, "title": name]) }
        }
        let colors = NSMenu()
        for c in ["grey", "blue", "red", "yellow", "green", "pink", "purple", "cyan", "orange"] {
            colors.add(c.capitalized, state: c == g.color) { Shell.shared.link.act("groupUpdate", ["group": g.id, "color": c]) }
        }
        m.addItem(withTitle: "Color", action: nil, keyEquivalent: "").submenu = colors
        m.add("Ungroup") { Shell.shared.link.act("ungroup", ["group": g.id]) }
        m.add("Close Group") { Shell.shared.link.act("closeGroup", ["group": g.id]) }
        return m
    }
}

/// The centered address field: just the site name until it is clicked.
final class AddressPill: HoverView, NSTextFieldDelegate {
    weak var owner: Toolbar?
    private let domain = label("", size: 13, weight: .medium)
    private let field = NSTextField()
    private let lead = CALayer(), progress = CALayer()
    private var tab: Tab?
    private(set) var editing = false
    var shown: String { editing ? field.stringValue : domain.stringValue }
    private let suggest = Suggestions()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = 10
        domain.alignment = .center
        addSubview(domain)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.font(13)
        field.textColor = Theme.text
        field.isHidden = true
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderString = "Search or enter address"
        addSubview(field)
        layer?.addSublayer(lead)
        progress.backgroundColor = Theme.accentLight.cgColor
        progress.cornerRadius = 1
        layer?.addSublayer(progress)
        setAccessibilityRole(.textField)
        setAccessibilityLabel("Address")
        suggest.picked = { [weak self] r in self?.finish(); r.run() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ t: Tab?, popup: Bool, incognito: Bool) {
        tab = t
        let url = t?.url ?? ""
        let newTab = t?.isNewTab ?? true
        domain.stringValue = newTab ? (incognito ? "Private" : "Search or enter address") : displayDomain(url)
        domain.textColor = newTab ? Theme.muted : Theme.text
        let icon: Icon = newTab ? .search : (url.hasPrefix("https://") ? .lock : .page)
        lead.contents = icon.image(13, color: Theme.muted)
        lead.contentsScale = window?.backingScaleFactor ?? 2
        setAccessibilityValue(url)
        showLoading(t?.loading ?? false)
        paint()
        needsLayout = true
    }

    private func showLoading(_ on: Bool) {
        if on, progress.animation(forKey: "load") == nil {
            progress.isHidden = false
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = -40
            a.toValue = bounds.width + 40
            a.duration = 1.1
            a.repeatCount = .infinity
            progress.add(a, forKey: "load")
        } else if !on {
            progress.removeAllAnimations()
            progress.isHidden = true
        }
    }

    private func paint() {
        layer?.backgroundColor = NSColor(white: 1, alpha: editing ? 0.12 : (hovering ? 0.09 : 0.065)).cgColor
        layer?.borderWidth = editing ? 1.5 : 0
        layer?.borderColor = Theme.accent.withAlphaComponent(0.8).cgColor
        layer?.shadowColor = Theme.accent.cgColor
        layer?.shadowRadius = 10
        layer?.shadowOffset = .zero
        layer?.shadowOpacity = editing ? 0.5 : 0
    }
    override func hoverChanged() { paint() }

    override func layout() {
        super.layout()
        let h = bounds.height
        lead.frame = NSRect(x: 10, y: (h - 13) / 2, width: 13, height: 13)
        let textW = (domain.stringValue as NSString).size(withAttributes: [.font: domain.font!]).width + 8
        let w = min(bounds.width - 60, textW)
        domain.frame = NSRect(x: (bounds.width - w) / 2, y: (h - 17) / 2, width: w, height: 17)
        lead.frame.origin.x = editing ? 10 : max(10, domain.frame.minX - 19)
        field.frame = NSRect(x: 30, y: (h - 17) / 2, width: bounds.width - 40, height: 17)
        progress.frame = NSRect(x: 0, y: h - 2, width: 40, height: 2)
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if !editing, lead.frame.insetBy(dx: -6, dy: -6).contains(p), openSite() { return }
        edit()
    }

    /// The site settings popover for the page in this tab. False for pages that are not websites.
    @discardableResult func openSite() -> Bool {
        guard let t = tab, !t.isNewTab, let u = URL(string: t.url), ["http", "https"].contains(u.scheme ?? ""), let h = u.host, let w = window else { return false }
        if SitePopover.shared.host == h { SitePopover.shared.close(); return true }
        SitePopover.shared.show(host: h.lowercased(), tab: t.id, under: w.convertToScreen(convert(lead.frame, to: nil)), parent: w)
        return true
    }

    /// Shows the full address, selected, ready for typing.
    func edit() {
        guard !(owner?.frameOwner?.isPopup ?? true) else { return }
        owner?.frameOwner?.reveal(true)
        editing = true
        let url = tab?.url ?? ""
        field.stringValue = (tab?.isNewTab ?? true) ? "" : url
        field.isHidden = false
        domain.isHidden = true
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        paint()
        needsLayout = true
    }

    func finish() {
        guard editing else { return }
        editing = false
        field.isHidden = true
        domain.isHidden = false
        suggest.close()
        if window?.firstResponder == field.currentEditor() { window?.makeFirstResponder(nil) }
        paint()
        needsLayout = true
    }

    func controlTextDidChange(_ n: Notification) {
        let q = field.stringValue
        guard let w = window, !q.isEmpty else { return suggest.close() }
        let below = w.convertToScreen(convert(bounds, to: nil))
        Finder.search(q, limit: 6) { [weak self] results in
            guard let self, self.editing, self.field.stringValue == q else { return }
            self.suggest.show(results, under: below, parent: w)
        }
    }

    func controlTextDidEndEditing(_ n: Notification) { finish() }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.moveDown(_:)): suggest.move(1); return true
        case #selector(NSResponder.moveUp(_:)): suggest.move(-1); return true
        case #selector(NSResponder.cancelOperation(_:)): finish(); return true
        case #selector(NSResponder.insertNewline(_:)):
            let typed = field.stringValue
            let chosen = suggest.selected
            finish()
            if let r = chosen { r.run() } else if let url = resolveInput(typed), let t = tab {
                Shell.shared.link.act("go", ["tab": t.id, "url": url])
            }
            return true
        default: return false
        }
    }
}
