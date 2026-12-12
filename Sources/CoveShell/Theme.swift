import AppKit
import CoveCore

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

/// Cove's look: deep navy glass, one blue accent, the system font.
enum Theme {
    static let back = NSColor(hex: 0x0B1220), surface = NSColor(hex: 0x121C2E), text = NSColor(hex: 0xE6EDF7)
    static let muted = NSColor(hex: 0x9DB0CC), faint = NSColor(hex: 0xE6EDF7, alpha: 0.08)
    private static let presets: [String: (UInt32, UInt32)] = [
        "blue": (0x3B82F6, 0x60A5FA), "cyan": (0x06B6D4, 0x22D3EE), "violet": (0x8B5CF6, 0xA78BFA),
        "green": (0x10B981, 0x34D399), "amber": (0xF59E0B, 0xFBBF24), "rose": (0xF43F5E, 0xFB7185),
    ]
    static var accentName = "blue"
    static var accent: NSColor { NSColor(hex: presets[accentName]?.0 ?? 0x3B82F6) }
    static var accentLight: NSColor { NSColor(hex: presets[accentName]?.1 ?? 0x60A5FA) }
    static let groupColors: [String: UInt32] = [
        "grey": 0x94A3B8, "blue": 0x60A5FA, "red": 0xF87171, "yellow": 0xFACC15, "green": 0x4ADE80,
        "pink": 0xF472B6, "purple": 0xA78BFA, "cyan": 0x22D3EE, "orange": 0xFB923C,
    ]

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }

    // Motion. Reduce Motion and the animation setting are read every time, so a change applies at once.
    static var animation = "full"
    static var batterySaver = false
    static func time(_ base: Double) -> Double {
        motionTime(base, level: animation, batterySaver: batterySaver, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    static var moves: Bool { animation == "full" && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
}

/// Thin rounded line icons drawn for Cove, on a 16 point grid, with a 1.5 point stroke at every size. They are drawn
/// again for each screen scale, so they stay sharp at 16, 20 and 24 points on Retina and standard displays.
/// `filled`: the shield, globe and puzzle become a solid shape in the color, with their inner lines in white.
enum Icon: String {
    case back, forward, reload, stop, plus, close, star, starFilled, shield, globe, puzzle, menu, sidebar, search, folder,
         lock, camera, pip, transcript, bolt, split, eye, gear, chevronDown, chevronRight, page, moon, copy, trash, open,
         speaker, speakerMuted, contrast, sliders, minus

    func image(_ size: CGFloat = 16, color: NSColor = Theme.text, weight: CGFloat = 1.5, filled: Bool = false) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            let p = NSBezierPath(), d = NSBezierPath()
            d.lineWidth = weight * 16 / size
            d.lineCapStyle = .round
            d.lineJoinStyle = .round
            p.lineWidth = weight * 16 / size
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            var fill = false
            let ctx = NSGraphicsContext.current!.cgContext
            ctx.scaleBy(x: size / 16, y: size / 16)
            func line(_ pts: [(CGFloat, CGFloat)]) {
                p.move(to: NSPoint(x: pts[0].0, y: pts[0].1))
                for q in pts.dropFirst() { p.line(to: NSPoint(x: q.0, y: q.1)) }
            }
            func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { p.appendOval(in: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
            func detail(_ pts: [(CGFloat, CGFloat)]) {
                d.move(to: NSPoint(x: pts[0].0, y: pts[0].1))
                for q in pts.dropFirst() { d.line(to: NSPoint(x: q.0, y: q.1)) }
            }
            func c(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
                p.appendRoundedRect(NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
            }
            switch self {
            case .back: line([(10, 3.5), (5.5, 8), (10, 12.5)])
            case .forward: line([(6, 3.5), (10.5, 8), (6, 12.5)])
            case .reload:
                p.appendArc(withCenter: NSPoint(x: 8, y: 8.5), radius: 4.8, startAngle: -60, endAngle: 220)
                line([(12.6, 2.6), (12.4, 5.2), (9.8, 5)])
            case .stop, .close: line([(4.5, 4.5), (11.5, 11.5)]); line([(11.5, 4.5), (4.5, 11.5)])
            case .plus: line([(8, 3.5), (8, 12.5)]); line([(3.5, 8), (12.5, 8)])
            case .minus: line([(3.5, 8), (12.5, 8)])
            case .star, .starFilled:
                let pts = (0..<10).map { i -> (CGFloat, CGFloat) in
                    let a = CGFloat(i) * .pi / 5 - .pi / 2, r: CGFloat = i % 2 == 0 ? 6 : 2.7
                    return (8 + r * cos(a), 8.6 + r * sin(a))
                }
                line(pts + [pts[0]])
                fill = self == .starFilled
            case .shield:
                // A shield with a tick: pages are protected.
                p.move(to: c(8, 1.75))
                p.curve(to: c(13.25, 3.75), controlPoint1: c(9.8, 2.9), controlPoint2: c(11.6, 3.5))
                p.line(to: c(13.25, 7.4))
                p.curve(to: c(8, 14.25), controlPoint1: c(13.25, 11), controlPoint2: c(10.8, 13.2))
                p.curve(to: c(2.75, 7.4), controlPoint1: c(5.2, 13.2), controlPoint2: c(2.75, 11))
                p.line(to: c(2.75, 3.75))
                p.curve(to: c(8, 1.75), controlPoint1: c(4.4, 3.5), controlPoint2: c(6.2, 2.9))
                p.close()
                detail([(5.6, 8.1), (7.3, 9.8), (10.5, 6.4)])
            case .globe:
                circle(8, 8, 5.75)
                d.appendOval(in: NSRect(x: 5.4, y: 2.25, width: 5.2, height: 11.5))
                detail([(2.25, 8), (13.75, 8)])
            case .puzzle:
                // One piece with a knob on top and on the right.
                p.move(to: c(4.25, 5.25))
                p.line(to: c(5.5, 5.25))
                p.curve(to: c(8.5, 5.25), controlPoint1: c(5.3, 2.6), controlPoint2: c(8.7, 2.6))
                p.line(to: c(9.5, 5.25))
                p.curve(to: c(11, 6.75), controlPoint1: c(10.33, 5.25), controlPoint2: c(11, 5.92))
                p.line(to: c(11, 7.75))
                p.curve(to: c(11, 10.75), controlPoint1: c(13.65, 7.55), controlPoint2: c(13.65, 10.95))
                p.line(to: c(11, 11.75))
                p.curve(to: c(9.5, 13.25), controlPoint1: c(11, 12.58), controlPoint2: c(10.33, 13.25))
                p.line(to: c(4.25, 13.25))
                p.curve(to: c(2.75, 11.75), controlPoint1: c(3.42, 13.25), controlPoint2: c(2.75, 12.58))
                p.line(to: c(2.75, 6.75))
                p.curve(to: c(4.25, 5.25), controlPoint1: c(2.75, 5.92), controlPoint2: c(3.42, 5.25))
                p.close()
            case .menu: line([(3, 5), (13, 5)]); line([(3, 8), (13, 8)]); line([(3, 11), (13, 11)])
            case .sidebar: rect(2.5, 3, 11, 10, 2.5); line([(6.5, 3), (6.5, 13)])
            case .search: circle(7, 7, 4); line([(10, 10), (13.2, 13.2)])
            case .folder: line([(2.5, 5), (2.5, 12), (13.5, 12), (13.5, 6), (8, 6), (6.5, 4), (3.5, 4), (2.5, 5)])
            case .lock: rect(3.5, 7, 9, 6.5, 1.8); p.appendArc(withCenter: NSPoint(x: 8, y: 7), radius: 2.7, startAngle: 180, endAngle: 0, clockwise: false)
            case .camera: rect(2.5, 5, 11, 8, 2); circle(8, 9, 2.2); line([(6, 5), (6.8, 3.5), (9.2, 3.5), (10, 5)])
            case .pip: rect(2.5, 3.5, 11, 9, 2); rect(8, 8, 4, 3, 0.8)
            case .transcript: rect(3, 2.5, 10, 11, 2); line([(5.5, 6), (10.5, 6)]); line([(5.5, 8.5), (10.5, 8.5)]); line([(5.5, 11), (8.5, 11)])
            case .bolt: line([(9, 2.5), (4.5, 9), (8, 9), (7, 13.5), (11.5, 7), (8, 7), (9, 2.5)])
            case .split: rect(2.5, 3.5, 11, 9, 2); line([(8, 3.5), (8, 12.5)])
            case .eye:
                p.move(to: NSPoint(x: 2, y: 8))
                p.curve(to: NSPoint(x: 14, y: 8), controlPoint1: NSPoint(x: 5, y: 3), controlPoint2: NSPoint(x: 11, y: 3))
                p.curve(to: NSPoint(x: 2, y: 8), controlPoint1: NSPoint(x: 11, y: 13), controlPoint2: NSPoint(x: 5, y: 13))
                circle(8, 8, 2)
            case .gear:
                circle(8, 8, 2.2)
                for i in 0..<8 {
                    let a = CGFloat(i) * .pi / 4
                    line([(8 + 4 * cos(a), 8 + 4 * sin(a)), (8 + 5.8 * cos(a), 8 + 5.8 * sin(a))])
                }
                circle(8, 8, 4)
            case .chevronDown: line([(4.5, 6.5), (8, 10), (11.5, 6.5)])
            case .chevronRight: line([(6.5, 4.5), (10, 8), (6.5, 11.5)])
            case .page: line([(4, 2.5), (9.5, 2.5), (12.5, 5.5), (12.5, 13.5), (4, 13.5), (4, 2.5)]); line([(9.5, 2.5), (9.5, 5.5), (12.5, 5.5)])
            case .moon:
                p.move(to: NSPoint(x: 11, y: 3))
                p.curve(to: NSPoint(x: 13, y: 10), controlPoint1: NSPoint(x: 8, y: 6), controlPoint2: NSPoint(x: 9.5, y: 10))
                p.curve(to: NSPoint(x: 11, y: 3), controlPoint1: NSPoint(x: 9, y: 16), controlPoint2: NSPoint(x: 2, y: 8))
            case .copy: rect(5.5, 5.5, 8, 8, 1.8); line([(3, 10.5), (3, 4), (4, 3), (10.5, 3)])
            case .trash: line([(3, 4.5), (13, 4.5)]); line([(4.5, 4.5), (5.3, 13.5), (10.7, 13.5), (11.5, 4.5)]); line([(6.5, 4.5), (6.5, 2.8), (9.5, 2.8), (9.5, 4.5)])
            case .speaker, .speakerMuted:
                line([(2.5, 6.2), (5, 6.2), (8.5, 3.2), (8.5, 12.8), (5, 9.8), (2.5, 9.8), (2.5, 6.2)])
                if self == .speaker {
                    p.appendArc(withCenter: NSPoint(x: 9, y: 8), radius: 2.6, startAngle: -50, endAngle: 50)
                    p.move(to: NSPoint(x: 9 + 5 * cos(-.pi / 4), y: 8 + 5 * sin(-.pi / 4)))
                    p.appendArc(withCenter: NSPoint(x: 9, y: 8), radius: 5, startAngle: -45, endAngle: 45)
                } else { line([(10.5, 6), (14, 10)]); line([(14, 6), (10.5, 10)]) }
            case .contrast:
                circle(8, 8, 5.5)
                let half = NSBezierPath()
                half.move(to: NSPoint(x: 8, y: 2.5))
                half.appendArc(withCenter: NSPoint(x: 8, y: 8), radius: 5.5, startAngle: -90, endAngle: 90)
                half.close()
                color.set()
                half.fill()
            case .sliders:
                line([(3, 5), (13, 5)]); line([(3, 11), (13, 11)]); circle(6, 5, 1.6); circle(10.5, 11, 1.6)
            case .open: line([(9, 3), (13, 3), (13, 7)]); line([(13, 3), (7.5, 8.5)]); line([(11, 9.5), (11, 13), (3, 13), (3, 5), (6.5, 5)])
            }
            color.set()
            if filled {
                p.fill()
                p.stroke()
                NSColor.white.set()
                d.stroke()
                return true
            }
            fill ? p.fill() : ()
            p.stroke()
            d.stroke()
            return true
        }
        img.accessibilityDescription = rawValue
        return img
    }
}

/// Adds a short animation to a layer property, honouring the motion settings.
func animate(_ layer: CALayer, _ key: String, from: Any?, to: Any, duration: Double, spring: Bool = false) {
    let t = Theme.time(duration)
    layer.setValue(to, forKeyPath: key)
    guard t > 0 else { return }
    let a: CABasicAnimation
    if spring {
        let s = CASpringAnimation(keyPath: key)
        s.damping = 22
        s.stiffness = 320
        s.mass = 1
        s.duration = t
        a = s
    } else {
        a = CABasicAnimation(keyPath: key)
        a.duration = t
        a.timingFunction = Theme.easeOut
    }
    a.fromValue = from ?? layer.presentation()?.value(forKeyPath: key)
    a.toValue = to
    layer.add(a, forKey: key)
}
