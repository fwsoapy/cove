import AppKit

/// For the visual audit in CI: walks Cove's own views in every visible window and reports text that is cut off
/// without an ellipsis, controls that sit on top of each other, text below 4.5:1 contrast, and blurry images.
/// Only Cove's interface strings are read; page content is never in these views.
enum Audit {
    static func report() -> [String: Any] {
        var issues: [[String: Any]] = []
        var checked = 0
        for w in NSApp.windows where w.isVisible && w.alphaValue > 0.05 {
            guard let root = w.contentView?.superview ?? w.contentView else { continue }
            walk(root, in: w, &issues, &checked)
        }
        return ["checked": checked, "issues": issues]
    }

    private static func name(_ v: NSView) -> String {
        if let t = v as? NSTextField { return String(t.stringValue.prefix(40)) }
        if let b = v as? NSButton { return String(b.title.prefix(40)) }
        return v.accessibilityLabel() ?? NSStringFromClass(type(of: v))
    }

    private static func walk(_ v: NSView, in w: NSWindow, _ issues: inout [[String: Any]], _ checked: inout Int) {
        guard !v.isHidden, v.alphaValue > 0.05, v.bounds.width > 0, v.bounds.height > 0 else { return }
        let cls = NSStringFromClass(type(of: v))
        // The engine's page and its own native views are not Cove's to judge.
        if cls.hasPrefix("RenderWidget") || cls.hasPrefix("WebContents") || cls.hasPrefix("Bridged") { return }
        let windowClass = NSStringFromClass(type(of: w))

        // Editable fields scroll their text; labels inside system controls and the window title are drawn by AppKit.
        if let t = v as? NSTextField, !t.stringValue.isEmpty, !t.isEditable, !(t.superview is NSControl),
           !NSStringFromClass(type(of: t.superview ?? t)).contains("Titlebar") {
            checked += 1
            let need = t.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: t.bounds.height)).width ?? 0
            let wraps = t.cell?.wraps == true || t.maximumNumberOfLines != 1 && t.cell?.lineBreakMode == .byWordWrapping
            let ellipsis = [.byTruncatingTail, .byTruncatingMiddle, .byTruncatingHead].contains(t.cell?.lineBreakMode ?? .byClipping)
            if !wraps, !ellipsis, need > t.bounds.width + 2 {
                issues.append(["kind": "clipped", "text": name(t), "window": windowClass, "need": Int(need), "has": Int(t.bounds.width)])
            }
            if wraps, let cell = t.cell {
                let h = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: t.bounds.width, height: 10_000)).height
                if h > t.bounds.height + 2 { issues.append(["kind": "overflow", "text": name(t), "window": windowClass, "need": Int(h), "has": Int(t.bounds.height)]) }
            }
            // System colours resolve for the window's own light or dark look, not the process default.
            var ratio: Double?
            t.effectiveAppearance.performAsCurrentDrawingAppearance { ratio = contrast(t) }
            if let ratio, ratio < ((t.font?.pointSize ?? 13) >= 18 ? 3 : 4.5), t.isEnabled {
                issues.append(["kind": "contrast", "text": name(t), "window": windowClass, "ratio": (ratio * 100).rounded() / 100])
            }
        }
        if let iv = v as? NSImageView, let img = iv.image {
            checked += 1
            // A bitmap drawn larger than its pixels on this screen looks soft.
            let scale = w.backingScaleFactor
            if let rep = img.representations.compactMap({ $0 as? NSBitmapImageRep }).max(by: { $0.pixelsWide < $1.pixelsWide }),
               CGFloat(rep.pixelsWide) < iv.bounds.width * scale * 0.95, img.representations.allSatisfy({ $0 is NSBitmapImageRep }) {
                issues.append(["kind": "blurry", "text": name(iv), "window": windowClass, "pixels": rep.pixelsWide, "points": Int(iv.bounds.width)])
            }
        }

        // VoiceOver needs a name for everything that can be clicked.
        if cls.hasPrefix("CoveShell"), ["Button", "Switch", "Pill", "Row", "Tab", "Field"].contains(where: cls.contains) {
            checked += 1
            let label = [v.accessibilityLabel(), v.accessibilityTitle(), (v as? NSButton)?.title].compactMap { $0 }.first { !$0.isEmpty }
            if label == nil && !(v is NSTextField) { issues.append(["kind": "unlabeled", "text": cls, "window": windowClass]) }
            else if !v.isAccessibilityElement() && !(v is NSControl) { issues.append(["kind": "hiddenFromVoiceOver", "text": cls + " " + (label ?? ""), "window": windowClass]) }
        }

        // Controls side by side must not overlap.
        let controls = v.subviews.filter { s in
            !s.isHidden && s.alphaValue > 0.05 && s.frame.width > 1 && s.frame.height > 1 && (s is NSControl || s is NSImageView)
        }
        for (i, a) in controls.enumerated() {
            for b in controls[(i + 1)...] {
                let overlap = a.frame.intersection(b.frame)
                if !overlap.isNull, overlap.width > 2, overlap.height > 2, !(a is NSImageView && b is NSTextField) && !(b is NSImageView && a is NSTextField) {
                    issues.append(["kind": "overlap", "text": "\(name(a)) / \(name(b))", "window": windowClass])
                }
            }
        }
        for s in v.subviews { walk(s, in: w, &issues, &checked) }
    }

    /// Text color against the first solid background behind it, blended over the window's own color.
    private static func contrast(_ t: NSTextField) -> Double? {
        guard let fg = t.textColor?.usingColorSpace(.sRGB) else { return nil }
        var back: NSColor?
        var v: NSView? = t
        while let cur = v, back == nil {
            if let c = cur.layer?.backgroundColor, let ns = NSColor(cgColor: c)?.usingColorSpace(.sRGB), ns.alphaComponent > 0.5 { back = ns }
            if let tf = cur as? NSTextField, tf.drawsBackground, let c = tf.backgroundColor?.usingColorSpace(.sRGB) { back = c }
            v = cur.superview
        }
        let base = back ?? Theme.back.usingColorSpace(.sRGB)!
        func blend(_ c: NSColor, over b: NSColor) -> (Double, Double, Double) {
            let a = Double(c.alphaComponent)
            return (Double(c.redComponent) * a + Double(b.redComponent) * (1 - a), Double(c.greenComponent) * a + Double(b.greenComponent) * (1 - a),
                    Double(c.blueComponent) * a + Double(b.blueComponent) * (1 - a))
        }
        func lum(_ c: (Double, Double, Double)) -> Double {
            let f = { (x: Double) in x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(c.0) + 0.7152 * f(c.1) + 0.0722 * f(c.2)
        }
        let b = blend(base, over: Theme.back.usingColorSpace(.sRGB)!)
        let bColor = NSColor(srgbRed: b.0, green: b.1, blue: b.2, alpha: 1)
        let l1 = lum(blend(fg, over: bColor)), l2 = lum(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

extension Audit {
    /// One PNG with every icon: rows are icons, columns are 16, 20 and 24 points at 1x then 2x, then the filled
    /// toggle look. Each cell is drawn at that pixel density, the way a standard or a Retina screen draws it.
    static func iconSheet(to path: String) {
        let all: [Icon] = [.back, .forward, .reload, .stop, .plus, .close, .star, .starFilled, .shield, .globe, .puzzle, .menu, .sidebar, .search,
                           .folder, .lock, .camera, .pip, .transcript, .bolt, .split, .eye, .gear, .chevronDown, .chevronRight, .page, .moon,
                           .copy, .trash, .open, .speaker, .speakerMuted, .contrast, .sliders, .minus]
        let cells: [(CGFloat, CGFloat, Bool)] = [(16, 1, false), (20, 1, false), (24, 1, false), (16, 2, false), (20, 2, false), (24, 2, false),
                                                 (16, 2, true), (24, 2, true)]
        let cell = 60, w = cell * cells.count, h = cell * all.count
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        Theme.back.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        for (r, icon) in all.enumerated() {
            for (c, (size, scale, filled)) in cells.enumerated() {
                // Pixels, not points: a 2x cell is drawn twice as large, which is what a Retina screen shows.
                let px = size * scale
                let img = icon.image(size, color: filled ? Theme.accent : Theme.text, filled: filled)
                let x = CGFloat(c * cell) + (CGFloat(cell) - px) / 2, y = CGFloat(h - (r + 1) * cell) + (CGFloat(cell) - px) / 2
                img.draw(in: NSRect(x: x.rounded(), y: y.rounded(), width: px, height: px))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
