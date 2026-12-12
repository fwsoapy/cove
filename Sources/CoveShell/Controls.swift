import AppKit
import CoveCore

/// A flipped view whose layer draws the background, with hover tracking.
class HoverView: NSView {
    var hovering = false { didSet { if oldValue != hovering { hoverChanged() } } }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovering = true }
    override func mouseExited(with e: NSEvent) { hovering = false }
    override var mouseDownCanMoveWindow: Bool { false }
    // A role alone does not show a plain NSView to VoiceOver; anything given a role and a name is a control.
    override func isAccessibilityElement() -> Bool { accessibilityRole() != nil && accessibilityLabel()?.isEmpty == false }
    func hoverChanged() {}

    /// Icons are drawn for the screen they are on, so they stay sharp on Retina and standard displays alike.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        func walk(_ l: CALayer) { if l.contents != nil { l.contentsScale = scale }; l.sublayers?.forEach(walk) }
        layer?.sublayers?.forEach(walk)
    }

    /// The small squeeze that confirms a press.
    func press(_ down: Bool) {
        guard let l = layer, Theme.moves else { return }
        let s: CGFloat = down ? 0.92 : 1
        var t = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        t = CATransform3DScale(t, s, s, 1)
        t = CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
        animate(l, "sublayerTransform", from: nil, to: NSValue(caTransform3D: t), duration: 0.12)
    }
}

/// A round icon button.
final class IconButton: HoverView {
    var icon: Icon { didSet { draw() } }
    var tint: NSColor? { didSet { draw() } }
    var action: () -> Void = {}
    var dropdown: (() -> NSMenu?)?
    var enabled = true { didSet { alphaValue = enabled ? 1 : 0.35 } }
    private let image = CALayer()
    private let size: CGFloat

    init(_ icon: Icon, size: CGFloat = 16, tip: String) {
        self.icon = icon
        self.size = size
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        toolTip = tip
        setAccessibilityRole(.button)
        setAccessibilityLabel(tip)
        layer?.cornerRadius = 8
        layer?.addSublayer(image)
        draw()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        image.frame = NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
        layer?.cornerRadius = min(8, bounds.height / 2)
    }
    private func draw() {
        image.contents = icon.image(size, color: tint ?? Theme.text.withAlphaComponent(0.82))
        image.contentsScale = window?.backingScaleFactor ?? 2
        image.contentsGravity = .resizeAspect
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); draw() }
    override func hoverChanged() { layer?.backgroundColor = hovering && enabled ? Theme.faint.cgColor : nil }
    private func pressedLook(_ on: Bool) { layer?.backgroundColor = on ? NSColor(white: 1, alpha: 0.14).cgColor : nil; if !on { hoverChanged() } }
    override func mouseDown(with e: NSEvent) {
        guard enabled else { return }
        pressedLook(true)
        if let m = dropdown?() {
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
            pressedLook(false)
            return
        }
        press(true)
    }
    override func mouseUp(with e: NSEvent) {
        guard enabled, dropdown == nil else { return }
        pressedLook(false)
        press(false)
        if bounds.contains(convert(e.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
}

/// The ad blocker and VPN toggles: a solid accent icon with a soft glow when on, a muted outline when off.
final class Switch: HoverView {
    private(set) var on = false
    var flip: () -> Void = {}
    private let glyph = CALayer()
    private let icon: Icon, name: String
    private var pressed = false

    init(_ icon: Icon, name: String) {
        self.icon = icon
        self.name = name
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 28))
        layer?.cornerRadius = 8
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(name)
        glyph.contentsGravity = .resizeAspect
        glyph.shadowColor = Theme.accent.cgColor
        glyph.shadowRadius = 5
        glyph.shadowOffset = .zero
        layer?.addSublayer(glyph)
        set(false, animated: false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        glyph.frame = NSRect(x: (bounds.width - 18) / 2, y: (bounds.height - 18) / 2, width: 18, height: 18)
    }

    func set(_ value: Bool, animated: Bool = true) {
        let changed = value != on
        on = value
        toolTip = "\(name) is \(on ? "on" : "off"). Click to turn it \(on ? "off" : "on")."
        setAccessibilityValue(on)
        draw()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated && changed { animate(glyph, "shadowOpacity", from: nil, to: on ? 0.75 : 0, duration: 0.18) } else { glyph.shadowOpacity = on ? 0.75 : 0 }
        CATransaction.commit()
    }

    private func draw() {
        glyph.contents = icon.image(18, color: on ? Theme.accent : Theme.muted.withAlphaComponent(0.8), filled: on)
        glyph.contentsScale = window?.backingScaleFactor ?? 2
        paint()
    }
    private func paint() {
        layer?.backgroundColor = pressed ? NSColor(white: 1, alpha: 0.14).cgColor : (hovering ? Theme.faint.cgColor : nil)
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); draw() }
    override func hoverChanged() { paint() }
    override func mouseDown(with e: NSEvent) { pressed = true; paint(); press(true) }
    override func mouseUp(with e: NSEvent) {
        pressed = false
        paint()
        press(false)
        if bounds.contains(convert(e.locationInWindow, from: nil)) { flip() }
    }
    override func accessibilityPerformPress() -> Bool { flip(); return true }
}

func label(_ text: String, size: CGFloat = 12.5, weight: NSFont.Weight = .regular, color: NSColor = Theme.text) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = Theme.font(size, weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    l.cell?.truncatesLastVisibleLine = true
    return l
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, _ shortcut: String? = nil, state: Bool? = nil, enabled: Bool = true, _ act: @escaping () -> Void) -> NSMenuItem {
        let i = ClosureItem(title: title, act)
        if let s = shortcut.flatMap(Shortcut.init) {
            i.keyEquivalent = s.key.count == 1 ? s.key : ""
            var m: NSEvent.ModifierFlags = []
            if s.modifiers.contains("cmd") { m.insert(.command) }
            if s.modifiers.contains("opt") { m.insert(.option) }
            if s.modifiers.contains("ctrl") { m.insert(.control) }
            if s.modifiers.contains("shift") { m.insert(.shift) }
            i.keyEquivalentModifierMask = m
        }
        if let state { i.state = state ? .on : .off }
        i.isEnabled = enabled
        addItem(i)
        return i
    }
}

final class ClosureItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
