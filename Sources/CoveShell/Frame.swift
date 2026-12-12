import AppKit
import CoveCore
import ShellHooks

/// Cove's decoration of one engine window: glass background, toolbar, bookmarks bar, sidebar and the inset page.
final class Frame: NSObject {
    unowned let window: NSWindow
    var chromeId = 0
    let backdrop = NSVisualEffectView()
    private let tint = NSView()
    private let shade = NSView()
    let toolbar: Toolbar
    let bar = BookmarksBar()
    let sidebar = Sidebar()
    private var measuredHidden: CGFloat = 0
    var contentFullScreen = false { didSet { if oldValue != contentFullScreen { layout() } } }

    static let barHeight: CGFloat = 30, margin: CGFloat = 8, radius: CGFloat = 12
    /// A thin strip along the top of the screen in full screen: touching it brings the toolbar back.
    private let edge = EdgeStrip()
    /// In full screen the toolbar is out of sight until the pointer touches the top edge, unless Settings says to keep it.
    private(set) var revealed = false
    private var hideLater: DispatchWorkItem?

    init(_ w: NSWindow) {
        window = w
        toolbar = Toolbar()
        super.init()
        toolbar.frameOwner = self
        bar.frameOwner = self
        sidebar.frameOwner = self
    }

    private var themeFrame: NSView? { window.contentView?.superview }
    private var content: NSView? { window.contentView }

    func install() {
        guard let fr = themeFrame, let cv = content else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .followsWindowActiveState
        backdrop.frame = fr.bounds
        backdrop.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        tint.frame = fr.bounds
        tint.autoresizingMask = [.width, .height]
        fr.addSubview(backdrop, positioned: .below, relativeTo: cv)
        fr.addSubview(tint, positioned: .above, relativeTo: backdrop)
        shade.wantsLayer = true
        fr.addSubview(shade, positioned: .below, relativeTo: cv)
        for v in [sidebar, toolbar, bar, edge] as [NSView] { fr.addSubview(v, positioned: .above, relativeTo: cv) }
        edge.touched = { [weak self] in self?.reveal(true) }
        cv.wantsLayer = true
        cv.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(contentMoved), name: NSView.frameDidChangeNotification, object: cv)
        NotificationCenter.default.addObserver(self, selector: #selector(windowResized), name: NSWindow.didResizeNotification, object: window)
        layout()
        // The engine finishes its first layout a moment later, then the height of its hidden toolbar is known.
        DispatchQueue.main.async { [weak self] in self?.measure(); self?.layout() }
    }

    var isFullScreen: Bool { window.styleMask.contains(.fullScreen) }
    /// Tabs on a row of their own, above the address row.
    var twoRows: Bool { !isPopup && sidebarWidth == 0 }
    var toolbarHeight: CGFloat { twoRows ? Toolbar.tabRow + Toolbar.navRow : Toolbar.singleRow }
    var autoHide: Bool { isFullScreen && !contentFullScreen && !isPopup && !Shell.shared.settings.flag("fullscreenToolbar") }

    /// Slides the toolbar in over the page, or away again.
    func reveal(_ on: Bool) {
        hideLater?.cancel()
        guard autoHide, on != revealed else { return }
        revealed = on
        layout()
        guard Theme.moves, let fr = themeFrame else { return }
        let end = toolbar.frame
        if on { toolbar.frame.origin.y = fr.bounds.height }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Theme.time(0.18)
            c.timingFunction = Theme.easeOut
            toolbar.animator().frame = end
        }
    }

    /// The toolbar goes away a moment after the pointer leaves it, unless the address is being typed in.
    func pointerInToolbar(_ inside: Bool) {
        hideLater?.cancel()
        guard autoHide, revealed, !inside else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.toolbar.address.editing else { return }
            let p = self.window.mouseLocationOutsideOfEventStream
            if let fr = self.themeFrame, p.y > fr.bounds.height - self.toolbarHeight - (self.showsBar ? Self.barHeight : 0) - 4 { return }
            self.reveal(false)
        }
        hideLater = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }
    var isPopup: Bool { Shell.shared.chromeWindow(self).map { $0.type != "normal" } ?? false }
    var incognito: Bool { Shell.shared.chromeWindow(self)?.incognito ?? false }

    /// Height of the engine's own tab strip and toolbar, from where its page view begins.
    private func measure() {
        guard let cv = content, let p = CovePageView(window) else { return }
        let r = cv.convert(p.bounds, from: p)
        let t = cv.bounds.height - r.maxY
        guard t >= 0, t < 400 else { return }
        // An info bar above the page makes the engine's part look taller for a while. Only a smaller value is a better measure.
        if measuredHidden == 0 || t < measuredHidden { measuredHidden = t }
    }

    func fullScreenChanged() {
        revealed = false
        measuredHidden = 0
        layout()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.measuredHidden = 0
            CoveInsetsFor(self.window).hidden = 0
            CoveRelayout(self.window)
            self.measure()
            self.layout()
        }
    }

    var sidebarWidth: CGFloat {
        guard Shell.shared.settings.flag("verticalTabs"), !isPopup else { return 0 }
        return Shell.shared.settings.flag("sidebarCollapsed") ? 60 : 236
    }

    var showsBar: Bool {
        guard !isPopup else { return false }
        let newTab = Shell.shared.chromeWindow(self)?.active?.isNewTab ?? false
        return (Shell.shared.settings.flag("bookmarksBar") || newTab) && !Shell.shared.marks.children.isEmpty
    }

    func layout() {
        guard let fr = themeFrame else { return }
        let i = CoveInsetsFor(window)
        let plain = contentFullScreen
        // Hidden in full screen: the page takes the whole screen and the toolbar comes in over it.
        let hide = autoHide
        let side = plain ? 0 : sidebarWidth
        let top = plain || hide ? 0 : toolbarHeight + (showsBar ? Self.barHeight : 0)
        let m = plain || hide ? 0 : Self.margin
        let changed = i.top != top || i.left != (side > 0 ? side : m) || i.hidden != measuredHidden || i.right != m
        i.top = top
        i.left = side > 0 ? side : m
        i.right = m
        i.bottom = m
        // The window buttons are centered in this height, so on the tab row.
        i.titlebar = plain ? 0 : (twoRows ? Toolbar.tabRow : Toolbar.singleRow)
        if measuredHidden > 0 { i.hidden = measuredHidden }
        if changed { CoveRelayout(window) }
        let b = fr.bounds
        let away = plain || (hide && !revealed)
        toolbar.isHidden = away
        toolbar.overlay = hide
        bar.isHidden = away || !showsBar
        sidebar.isHidden = plain || side == 0
        edge.isHidden = !hide || revealed
        edge.frame = NSRect(x: 0, y: b.height - 3, width: b.width, height: 3)
        // In full screen the menu bar comes down with the toolbar; the toolbar sits below it.
        let menuBar: CGFloat = hide && revealed ? (NSApp.mainMenu?.menuBarHeight ?? 24) : 0
        let th = toolbarHeight
        toolbar.frame = NSRect(x: side, y: b.height - th - menuBar, width: b.width - side, height: th + menuBar)
        toolbar.bounds.origin.y = -menuBar
        bar.frame = NSRect(x: side + 6, y: b.height - menuBar - th - Self.barHeight, width: b.width - side - 12, height: Self.barHeight)
        sidebar.frame = NSRect(x: 0, y: 0, width: side, height: b.height)
        tint.layer?.backgroundColor = (incognito ? NSColor(hex: 0x1A1033) : Theme.back).withAlphaComponent(0.72).cgColor
        contentMoved()
        refresh()
    }

    @objc private func windowResized() { layout() }

    /// Rounds the page and hides the part of the engine's view that sits behind Cove's toolbar.
    @objc private func contentMoved() {
        guard let cv = content, let fr = themeFrame else { return }
        let i = CoveInsetsFor(window)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let visible = NSRect(x: 0, y: 0, width: cv.bounds.width, height: max(0, cv.bounds.height - i.hidden))
        let mask = cv.layer?.mask ?? CALayer()
        mask.backgroundColor = NSColor.black.cgColor
        mask.cornerRadius = contentFullScreen ? 0 : Self.radius
        mask.frame = visible
        cv.layer?.mask = mask
        let onScreen = fr.convert(visible, from: cv)
        shade.frame = onScreen
        if let l = shade.layer {
            l.cornerRadius = Self.radius
            l.backgroundColor = Theme.surface.cgColor
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = contentFullScreen ? 0 : 0.45
            l.shadowRadius = 14
            l.shadowOffset = NSSize(width: 0, height: -3)
            l.shadowPath = CGPath(roundedRect: shade.bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
            l.borderWidth = contentFullScreen ? 0 : 1
            l.borderColor = NSColor(white: 1, alpha: 0.07).cgColor
        }
        CATransaction.commit()
        if CovePageView(window) != nil, measuredHidden == 0 { measure() }
    }

    /// Redraws Cove's views from the latest state.
    func refresh() {
        let wantBar = !contentFullScreen && showsBar && (!autoHide || revealed)
        let i = CoveInsetsFor(window)
        let side = contentFullScreen ? 0 : sidebarWidth
        // The same margin rule as layout(): none in page full screen or while the toolbar auto-hides. A different
        // rule here made layout() and refresh() call each other forever in full screen.
        if bar.isHidden == wantBar || i.left != (side > 0 ? side : (contentFullScreen || autoHide ? 0 : Self.margin)) {
            return layout()
        }
        toolbar.reload()
        if !bar.isHidden { bar.reload() }
        if !sidebar.isHidden { sidebar.reload() }
    }
}

/// Reports the pointer reaching the top edge of the screen.
final class EdgeStrip: NSView {
    var touched: () -> Void = {}
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { touched() }
}
