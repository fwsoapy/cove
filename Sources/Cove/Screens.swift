import AppKit
import SwiftUI
import CoveCore

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    static let coveBack = Color(hex: 0x0B1220), coveSurface = Color(hex: 0x121C2E), coveAccent = Color(hex: 0x3B82F6)
    static let coveLight = Color(hex: 0x60A5FA), coveText = Color(hex: 0xE6EDF7), coveMuted = Color(hex: 0x9DB0CC)
}

let coveLogo = NSImage(contentsOf: Paths.resources.appendingPathComponent("logo.png")) ?? NSImage()

struct PasswordField: View {
    let label: String
    @Binding var text: String
    var body: some View {
        SecureField("", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 16))
            .foregroundColor(.coveText)
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(alignment: .leading) {
                RoundedRectangle(cornerRadius: 12).fill(Color.coveSurface)
                if text.isEmpty { Text(label).font(.system(size: 16)).foregroundColor(.coveMuted).padding(.leading, 18).accessibilityHidden(true) }
            }
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.coveLight.opacity(0.28)))
            .accessibilityLabel(label)
    }
}

struct CoveButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0x2563EB).opacity(configuration.isPressed ? 0.8 : 1)))
            .opacity(enabled ? 1 : 0.45)
    }
}

// MARK: - Lock screen

/// Seconds for an animation on the lock screen, after the animation setting, battery saver and Reduce Motion.
var lockMotion: (Double) -> Double = { $0 }

final class LockModel: ObservableObject {
    @Published var password = ""
    @Published var message = ""
    @Published var busy = false
    /// Goes up by one for every wrong password, which shakes the field.
    @Published var shakes = 0
    /// The password was right and the browser is about to show.
    @Published var opening = false
    var submit: () -> Void = {}

    func wrong(_ text: String) {
        message = text
        let t = lockMotion(0.4)
        if t > 0 { withAnimation(.linear(duration: t)) { shakes += 1 } }
    }
}

/// 6 points left and right, three times.
struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(animatableData * 3 * 2 * .pi), y: 0))
    }
}

struct LockView: View {
    @ObservedObject var model: LockModel
    let main: Bool
    @FocusState private var focused: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            Color.coveBack.ignoresSafeArea()
            RadialGradient(colors: [Color.coveAccent.opacity(0.16), .clear], center: .center, startRadius: 10, endRadius: 520).ignoresSafeArea()
            VStack(spacing: 0) {
                Image(nsImage: coveLogo).resizable().interpolation(.high).frame(width: 148, height: 148)
                    .scaleEffect(pulse ? 1.05 : 1)
                    .shadow(color: Color.coveAccent.opacity(pulse ? 0.55 : 0.2), radius: pulse ? 26 : 12)
                    .accessibilityHidden(true)
                Text("Cove").font(.system(size: 34, weight: .semibold, design: .rounded)).foregroundColor(.coveText).padding(.top, 2)
                if main { form.padding(.top, 34).opacity(model.opening ? 0 : 1) }
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { focused = main }
        .onChange(of: model.busy) { busy in
            if !busy { focused = main }
            let t = lockMotion(0.9)
            if busy, t > 0 { withAnimation(.easeInOut(duration: t).repeatForever(autoreverses: true)) { pulse = true } }
            else { withAnimation(.easeOut(duration: lockMotion(0.2))) { pulse = false } }
        }
        .animation(.easeOut(duration: lockMotion(0.2)), value: model.opening)
    }

    private var form: some View {
        VStack(spacing: 18) {
            PasswordField(label: "Enter password", text: $model.password)
                .focused($focused)
                .frame(width: 300)
                .modifier(Shake(animatableData: CGFloat(model.shakes)))
                .onSubmit { model.submit() }
                .disabled(model.busy)
            Text(model.message).font(.system(size: 13)).foregroundColor(.coveMuted).frame(height: 18)
        }
    }
}

final class KeyWindow: NSWindow {
    var onEscape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape() }
}

/// One borderless window per display. Nothing about any page is ever drawn here.
final class LockScreen {
    let model = LockModel()
    private var windows: [KeyWindow] = []
    private var observer: Any?
    var onEscape: () -> Void = {}
    var isVisible: Bool { !windows.isEmpty }

    init() {
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // Hiding the menu bar posts this too, so only a real change of displays counts.
            guard let self, self.isVisible, self.windows.map(\.frame) != NSScreen.screens.map(\.frame) else { return }
            self.hide()
            self.show()
        }
    }

    /// Fades in over `fade` seconds. Core Animation runs the fade, so the locking work that follows does not wait for it.
    func show(fade: Double = 0) {
        NSApp.setActivationPolicy(.regular)
        let fresh = windows.isEmpty
        if windows.isEmpty {
            for (i, screen) in NSScreen.screens.enumerated() {
                let w = KeyWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.isRestorable = false
                w.animationBehavior = .none
                w.backgroundColor = .clear
                w.isOpaque = false
                // Above browser windows, below the system's fingerprint prompt.
                w.level = .floating
                w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                let host = NSHostingView(rootView: LockView(model: model, main: i == 0))
                host.wantsLayer = true
                w.contentView = host
                w.onEscape = { [weak self] in self?.onEscape() }
                w.setFrame(screen.frame, display: true)
                windows.append(w)
            }
        }
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        windows.reversed().forEach { $0.makeKeyAndOrderFront(nil) }
        NSApp.activate(ignoringOtherApps: true)
        guard fresh, fade > 0 else { return }
        for w in windows {
            guard let l = w.contentView?.layer else { continue }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0
            a.toValue = 1
            a.duration = fade
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            l.add(a, forKey: "in")
        }
        CATransaction.flush()
    }

    /// With `reveal`, the screen grows a little and fades, uncovering the browser behind it.
    func hide(reveal: Double = 0) {
        NSApp.presentationOptions = []
        let old = windows
        windows = []
        guard reveal > 0 else { old.forEach { $0.orderOut(nil); $0.close() }; return }
        for w in old {
            w.ignoresMouseEvents = true
            guard let v = w.contentView, let l = v.layer else { continue }
            let c = CGPoint(x: v.bounds.midX, y: v.bounds.midY)
            var t = CATransform3DMakeTranslation(c.x, c.y, 0)
            t = CATransform3DScale(t, 1.04, 1.04, 1)
            t = CATransform3DTranslate(t, -c.x, -c.y, 0)
            let grow = CABasicAnimation(keyPath: "transform")
            grow.fromValue = CATransform3DIdentity
            grow.toValue = t
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let g = CAAnimationGroup()
            g.animations = [grow, fade]
            g.duration = reveal
            g.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            g.fillMode = .forwards
            g.isRemovedOnCompletion = false
            l.add(g, forKey: "out")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + reveal) { old.forEach { $0.orderOut(nil); $0.close() } }
    }
}

// MARK: - First launch and password change

final class FormModel: ObservableObject {
    @Published var values = ["", "", "", ""]
    @Published var message = ""
    @Published var busy = false
    @Published var progress: Double?
    var submit: () -> Void = {}
}

struct SetupView: View {
    @ObservedObject var model: FormModel

    private var problem: String? {
        let v = model.values
        if v.allSatisfy(\.isEmpty) { return nil }
        if v[0].count < 8 { return "The password needs at least 8 characters. 12 or more is better." }
        if v[0] != v[1] { return "The passwords do not match." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: coveLogo).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                Text("Set your password").font(.system(size: 24, weight: .semibold, design: .rounded))
            }
            Text("There is no password recovery. If you forget it, everything in Cove is gone for good. Use 12 or more characters.")
                .font(.system(size: 14)).foregroundColor(.coveMuted).fixedSize(horizontal: false, vertical: true)
            if model.busy {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.message).font(.system(size: 15))
                    if let p = model.progress { ProgressView(value: p).tint(.coveLight) } else { ProgressView().progressViewStyle(.linear).tint(.coveLight) }
                }
                .padding(.vertical, 40)
            } else {
                PasswordField(label: "Password", text: $model.values[0])
                PasswordField(label: "Repeat password", text: $model.values[1])
                if let text = problem ?? (model.message.isEmpty ? nil : model.message) {
                    Text(text).font(.system(size: 13)).foregroundColor(.coveLight).fixedSize(horizontal: false, vertical: true)
                }
                Button("Create encrypted profile") { model.submit() }
                    .buttonStyle(CoveButton())
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || model.values[0].isEmpty || model.values[1].isEmpty)
            }
        }
        .foregroundColor(.coveText)
        .padding(32)
        .frame(width: 460)
        .background(Color.coveBack)
        .environment(\.colorScheme, .dark)
    }
}

struct ChangePasswordView: View {
    @ObservedObject var model: FormModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Change password").font(.system(size: 22, weight: .semibold, design: .rounded))
            PasswordField(label: "Current password", text: $model.values[0])
            PasswordField(label: "New password, 8 or more characters", text: $model.values[1])
            PasswordField(label: "Repeat new password", text: $model.values[2])
            if !model.message.isEmpty { Text(model.message).font(.system(size: 13)).foregroundColor(.coveLight) }
            Button("Change password") { model.submit() }
                .buttonStyle(CoveButton())
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || model.values[0].isEmpty || model.values[1].count < 8 || model.values[1] != model.values[2])
        }
        .foregroundColor(.coveText)
        .padding(28)
        .frame(width: 400)
        .background(Color.coveBack)
        .environment(\.colorScheme, .dark)
    }
}

func formWindow<V: View>(_ view: V) -> NSWindow {
    let host = NSHostingController(rootView: view)
    let w = NSWindow(contentViewController: host)
    w.styleMask = [.titled, .closable, .fullSizeContentView]
    w.titlebarAppearsTransparent = true
    w.titleVisibility = .hidden
    w.title = "Cove"
    w.backgroundColor = NSColor(Color.coveBack)
    w.appearance = NSAppearance(named: .darkAqua)
    w.isReleasedWhenClosed = false
    w.isRestorable = false
    w.setContentSize(host.view.fittingSize)
    w.center()
    return w
}
