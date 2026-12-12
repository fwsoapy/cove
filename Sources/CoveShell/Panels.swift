import AppKit
import CoveCore
import ShellHooks
import WebKit

/// Short messages at the bottom of the window, some with Undo.
enum Toast {
    private static var live: [KeyPanel] = []
    static var count: Int { live.count }

    static func show(_ text: String, undo: (() -> Void)? = nil) {
        guard !text.isEmpty, let w = Shell.shared.current?.window else { return }
        // The same message again replaces the one still showing, so two "Tab asleep" never stack.
        if undo == nil { live.filter { $0.identifier?.rawValue == text }.forEach(dismiss) }
        let l = label(text, size: 13, weight: .medium)
        // The label's own size, padding included, so a short message is never cut; a long one ends in an ellipsis.
        l.sizeToFit()
        let textWidth = min(ceil(l.frame.width) + 4, w.frame.width - 160)
        let width = textWidth + (undo == nil ? 40 : 110)
        let (p, fx) = glassPanel(NSSize(width: width, height: 40), radius: 20)
        p.becomesKeyOnlyIfNeeded = true
        if undo == nil { p.identifier = NSUserInterfaceItemIdentifier(text) }
        l.frame = NSRect(x: 20, y: 11, width: textWidth, height: 18)
        fx.addSubview(l)
        if let undo {
            let b = IconButton(.back, size: 12, tip: "Undo")
            let t = label("Undo", size: 13, weight: .semibold, color: Theme.accentLight)
            b.frame = NSRect(x: width - 84, y: 6, width: 72, height: 28)
            t.frame = NSRect(x: 26, y: 5, width: 44, height: 18)
            b.addSubview(t)
            b.action = { [weak p] in undo(); if let p { dismiss(p) } }
            fx.addSubview(b)
        }
        let area = w.frame
        // Older toasts move up to make room.
        for (n, old) in live.reversed().enumerated() {
            var r = old.frame
            r.origin.y = area.minY + 28 + CGFloat(n + 1) * 48
            old.animator().setFrame(r, display: true)
        }
        let r = NSRect(x: area.midX - width / 2, y: area.minY + 28, width: width, height: 40)
        p.setFrame(r.offsetBy(dx: 0, dy: Theme.moves ? -12 : 0), display: false)
        p.alphaValue = 0
        w.addChildWindow(p, ordered: .above)
        p.orderFront(nil)
        live.append(p)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Theme.time(0.22)
            c.timingFunction = Theme.easeOut
            p.animator().alphaValue = 1
            p.animator().setFrame(r, display: true)
        } completionHandler: {
            p.invalidateShadow()  // the shadow follows the rounded pill, not the panel's square edge
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (undo == nil ? 2.6 : 5)) { dismiss(p) }
    }

    static func dismiss(_ p: KeyPanel) {
        guard let i = live.firstIndex(of: p) else { return }
        live.remove(at: i)
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = Theme.time(0.16)
            p.animator().alphaValue = 0
        }, completionHandler: { p.parent?.removeChildWindow(p); p.orderOut(nil) })
    }
}

/// Cmd+Shift+S. Files go to the Screenshots folder inside the encrypted volume.
enum Screenshots {
    /// The selected area, and the width of the page it was drawn on, to scale it to the capture's pixels.
    private static var pendingRegion: (rect: NSRect, width: CGFloat)?
    private static var thumb: KeyPanel?
    static var thumbnailVisible: Bool { thumb?.isVisible ?? false }
    static var lastFile: URL?

    static var folder: URL? {
        guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--user-data-dir=") }) else { return nil }
        return URL(fileURLWithPath: String(arg.dropFirst(16))).deletingLastPathComponent().appendingPathComponent("Screenshots")
    }

    static func take(_ mode: String) {
        guard let f = Shell.shared.current, let tab = Shell.shared.chromeWindow(f)?.active else { return }
        if mode == "region" {
            RegionOverlay.shared.begin(f) { rect in
                pendingRegion = (rect, RegionOverlay.shared.bounds.width)
                Shell.shared.link.act("capture", ["mode": "visible", "tab": tab.id, "window": f.chromeId])
            }
            return
        }
        pendingRegion = nil
        Shell.shared.link.act("capture", ["mode": mode, "tab": tab.id, "window": f.chromeId])
    }

    static func received(_ m: [String: Any]) {
        guard let s = m["data"] as? String, let comma = s.firstIndex(of: ","),
              var data = Data(base64Encoded: String(s[s.index(after: comma)...])) else {
            return Toast.show(m["error"] as? String ?? "The screenshot did not work on this page")
        }
        if let r = pendingRegion, let cropped = crop(data, r.rect, pageWidth: r.width) { data = cropped }
        pendingRegion = nil
        guard let dir = folder else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let file = dir.appendingPathComponent("Cove \(f.string(from: Date())).png")
            try data.write(to: file, options: .atomic)
            lastFile = file
            if Shell.shared.settings.flag("screenshotClipboard") { copy(file) }
            showThumbnail(file, NSImage(data: data))
        } catch {
            Toast.show("The screenshot could not be saved")
        }
    }

    /// Cuts the selected area out of a capture of the visible page. The rectangle is in page points, top left origin.
    private static func crop(_ png: Data, _ r: NSRect, pageWidth: CGFloat) -> Data? {
        guard let src = NSBitmapImageRep(data: png)?.cgImage, pageWidth > 0 else { return nil }
        let s = CGFloat(src.width) / pageWidth
        let px = CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral
            .intersection(CGRect(x: 0, y: 0, width: src.width, height: src.height))
        guard !px.isEmpty, let cut = src.cropping(to: px) else { return nil }
        return NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:])
    }

    static func copy(_ file: URL) {
        guard let img = NSImage(contentsOf: file) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([img])
    }

    private static func showThumbnail(_ file: URL, _ image: NSImage?) {
        thumb?.orderOut(nil)
        guard let w = Shell.shared.current?.window, let image else { return }
        let width: CGFloat = 220, ih = min(160, width * image.size.height / max(1, image.size.width))
        let (p, fx) = glassPanel(NSSize(width: width + 16, height: ih + 56), radius: 14)
        let v = NSImageView(frame: NSRect(x: 8, y: 48, width: width, height: ih))
        v.image = image
        v.imageScaling = .scaleProportionallyUpOrDown
        v.wantsLayer = true
        v.layer?.cornerRadius = 8
        v.layer?.masksToBounds = true
        fx.addSubview(v)
        let buttons: [(Icon, String, () -> Void)] = [
            (.copy, "Copy", { copy(file); Toast.show("Copied") }),
            (.open, "Open", { Shell.shared.link.act("open", ["url": file.absoluteString]); hideThumbnail() }),
            (.trash, "Delete", { try? FileManager.default.removeItem(at: file); hideThumbnail(); Toast.show("Screenshot deleted") }),
        ]
        for (n, b) in buttons.enumerated() {
            let ib = IconButton(b.0, size: 15, tip: b.1)
            ib.frame = NSRect(x: 8 + CGFloat(n) * (width / 3), y: 10, width: width / 3, height: 30)
            ib.action = b.2
            fx.addSubview(ib)
        }
        let screen = w.screen?.visibleFrame ?? w.frame
        let r = NSRect(x: screen.maxX - width - 36, y: screen.minY + 20, width: width + 16, height: ih + 56)
        p.setFrame(r.offsetBy(dx: Theme.moves ? width : 0, dy: 0), display: false)
        p.alphaValue = 0
        p.orderFront(nil)
        thumb = p
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Theme.time(0.24)
            c.timingFunction = Theme.easeOut
            p.animator().alphaValue = 1
            p.animator().setFrame(r, display: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak p] in if p === thumb { hideThumbnail() } }
    }

    static func hideThumbnail() {
        guard let p = thumb else { return }
        thumb = nil
        NSAnimationContext.runAnimationGroup({ c in c.duration = Theme.time(0.18); p.animator().alphaValue = 0 },
                                             completionHandler: { p.orderOut(nil) })
    }
}

/// Dims the page and lets the person drag out an area.
final class RegionOverlay: NSView {
    static let shared = RegionOverlay()
    private var start: NSPoint?, rect = NSRect.zero
    private var done: (NSRect) -> Void = { _ in }
    private let box = CAShapeLayer(), dim = CAShapeLayer()
    private weak var page: NSView?
    private var keys: Any?

    override var isFlipped: Bool { true }

    func begin(_ f: Frame, _ done: @escaping (NSRect) -> Void) {
        guard let p = CovePageView(f.window), let fr = f.window.contentView?.superview else { return }
        page = p
        self.done = done
        wantsLayer = true
        frame = fr.convert(f.window.contentView!.layer!.mask!.frame, from: f.window.contentView)
        fr.addSubview(self, positioned: .above, relativeTo: nil)
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor(white: 0, alpha: 0.45).cgColor
        box.fillColor = nil
        box.strokeColor = Theme.accentLight.cgColor
        box.lineWidth = 1.5
        box.lineDashPattern = [6, 4]
        if dim.superlayer == nil { layer?.addSublayer(dim); layer?.addSublayer(box) }
        rect = .zero
        redraw()
        if let l = layer { animate(l, "opacity", from: 0, to: 1, duration: 0.15) }
        let dash = CABasicAnimation(keyPath: "lineDashPhase")
        dash.fromValue = 0
        dash.toValue = 10
        dash.duration = 0.6
        dash.repeatCount = .infinity
        if Theme.moves { box.add(dash, forKey: "ants") }
        window?.makeFirstResponder(self)
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 { self?.end(); return nil }
            return e
        }
        NSCursor.crosshair.push()
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dim.frame = bounds
        box.frame = bounds
        let path = CGMutablePath()
        path.addRect(bounds)
        if !rect.isEmpty { path.addRect(rect) }
        dim.path = path
        box.path = rect.isEmpty ? nil : CGPath(rect: rect, transform: nil)
        CATransaction.commit()
    }

    override func mouseDown(with e: NSEvent) { start = convert(e.locationInWindow, from: nil) }
    override func mouseDragged(with e: NSEvent) {
        guard let s = start else { return }
        let p = convert(e.locationInWindow, from: nil)
        rect = NSRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y)).intersection(bounds)
        redraw()
    }
    override func mouseUp(with e: NSEvent) { select(rect) }
    var active: Bool { superview != nil }

    /// The overlay covers exactly the visible page, so its flipped coordinates are page coordinates.
    func select(_ r: NSRect) {
        let r = r.intersection(bounds)
        end()
        guard r.width > 4, r.height > 4 else { return }
        // After the overlay has left the screen, so it is not in the capture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [done] in done(r) }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private func end() {
        guard active else { return }
        if let k = keys { NSEvent.removeMonitor(k) }
        keys = nil
        NSCursor.pop()
        box.removeAllAnimations()
        removeFromSuperview()
        start = nil
    }
}

/// The site icon in the address pill opens this: what Cove remembers for the site in the active tab.
final class SitePopover {
    static let shared = SitePopover()
    private var panel: KeyPanel?
    private(set) var host: String?
    private var tabId = 0
    private let title = label("", size: 13, weight: .semibold)
    private let zoomText = label("", size: 12.5, weight: .medium)
    private let zoomOut = IconButton(.minus, size: 12, tip: "Zoom out"), zoomIn = IconButton(.plus, size: 12, tip: "Zoom in")
    private let zoomReset = IconButton(.reload, size: 12, tip: "Actual size")
    private let mute = Switch(.speakerMuted, name: "Always mute"), adblock = Switch(.shield, name: "Ad blocker")
    private let dark = Switch(.contrast, name: "Dark mode"), awake = Switch(.moon, name: "Never sleep")
    private let reset = NSButton(title: "Reset", target: nil, action: nil)
    private let note = label("", size: 11, color: Theme.muted)

    var isOpen: Bool { panel?.isVisible ?? false }

    func show(host h: String, tab: Int, under anchor: NSRect, parent: NSWindow) {
        host = h
        tabId = tab
        let p = panel ?? build()
        refresh()
        let size = NSSize(width: 280, height: 272)
        let r = NSRect(x: anchor.minX - 8, y: anchor.minY - size.height - 6, width: size.width, height: size.height)
        p.setFrame(r, display: false)
        parent.addChildWindow(p, ordered: .above)
        p.makeKeyAndOrderFront(nil)
        // 150 ms fade, settling a few points down from the pill.
        p.alphaValue = 0
        p.setFrame(r.offsetBy(dx: 0, dy: 6), display: false)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Theme.time(0.15)
            c.timingFunction = Theme.easeOut
            p.animator().alphaValue = 1
            p.animator().setFrame(r, display: true)
        }
    }

    func close() {
        guard let p = panel, p.isVisible else { return }
        host = nil
        NSAnimationContext.runAnimationGroup({ c in c.duration = Theme.time(0.1); p.animator().alphaValue = 0 },
                                             completionHandler: { if self.host == nil { p.parent?.removeChildWindow(p); p.orderOut(nil) } })
    }

    /// Shows the saved values, or what applies when nothing is saved.
    func refresh() {
        guard let h = host else { return }
        let s = Shell.shared, saved = s.sites[h] ?? [:]
        title.stringValue = h
        zoomText.stringValue = "\(Int(((saved["zoom"] as? Double) ?? 1) * 100 + 0.5))%"
        mute.set(saved["mute"] as? Bool ?? false)
        adblock.set(saved["adblock"] as? Bool ?? true)
        dark.set(saved["dark"] as? Bool ?? s.settings.flag("darkPages"))
        awake.set(saved["awake"] as? Bool ?? false)
        reset.isEnabled = !saved.isEmpty
        note.stringValue = s.adblock ? "Saved in the encrypted profile." : "The ad blocker is off everywhere right now."
    }

    private func set(_ key: String, _ value: Bool) {
        guard let h = host else { return }
        Shell.shared.link.act("site", ["host": h, "key": key, "value": value])
    }

    private func build() -> KeyPanel {
        let (p, fx) = glassPanel(NSSize(width: 280, height: 272), radius: 12)
        p.onResign = { [weak self] in self?.close() }
        let root = FlippedView(frame: fx.bounds)
        root.autoresizingMask = [.width, .height]
        fx.addSubview(root)
        title.frame = NSRect(x: 16, y: 14, width: 248, height: 18)
        title.lineBreakMode = .byTruncatingMiddle
        root.addSubview(title)
        var y: CGFloat = 46
        func row(_ name: String, _ control: NSView, width: CGFloat) {
            let l = label(name, size: 12.5)
            l.frame = NSRect(x: 16, y: y + 6, width: 140, height: 16)
            root.addSubview(l)
            control.frame = NSRect(x: 264 - width, y: y, width: width, height: 28)
            root.addSubview(control)
            y += 36
        }
        let zoom = FlippedView(frame: NSRect(x: 0, y: 0, width: 128, height: 28))
        zoomOut.frame = NSRect(x: 0, y: 0, width: 28, height: 28)
        zoomText.alignment = .center
        zoomText.frame = NSRect(x: 28, y: 6, width: 44, height: 16)
        zoomIn.frame = NSRect(x: 72, y: 0, width: 28, height: 28)
        zoomReset.frame = NSRect(x: 100, y: 0, width: 28, height: 28)
        for v in [zoomOut, zoomText, zoomIn, zoomReset] as [NSView] { zoom.addSubview(v) }
        zoomOut.action = { [weak self] in self?.zoom(-1) }
        zoomIn.action = { [weak self] in self?.zoom(1) }
        zoomReset.action = { [weak self] in self?.zoom(0) }
        row("Zoom", zoom, width: 128)
        row("Always mute", mute, width: 50)
        row("Ad blocker", adblock, width: 50)
        row("Dark mode", dark, width: 50)
        row("Never sleep", awake, width: 50)
        mute.flip = { [weak self] in guard let self else { return }; self.mute.set(!self.mute.on); self.set("mute", self.mute.on) }
        adblock.flip = { [weak self] in guard let self else { return }; self.adblock.set(!self.adblock.on); self.set("adblock", self.adblock.on) }
        dark.flip = { [weak self] in guard let self else { return }; self.dark.set(!self.dark.on); self.set("dark", self.dark.on) }
        awake.flip = { [weak self] in guard let self else { return }; self.awake.set(!self.awake.on); self.set("awake", self.awake.on) }
        note.frame = NSRect(x: 16, y: y + 8, width: 170, height: 28)
        note.maximumNumberOfLines = 2
        note.cell?.wraps = true
        root.addSubview(note)
        reset.bezelStyle = .rounded
        reset.target = self
        reset.action = #selector(resetPressed)
        reset.setAccessibilityLabel("Reset site settings")
        reset.frame = NSRect(x: 190, y: y + 6, width: 74, height: 28)
        root.addSubview(reset)
        panel = p
        return p
    }

    private func zoom(_ step: Int) { Shell.shared.link.act("siteZoom", ["tab": tabId, "step": step]) }
    @objc private func resetPressed() { if let h = host { Shell.shared.link.act("siteReset", ["host": h]) } }
}
