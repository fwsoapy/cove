import AppKit
import CoveCore

private let markType = NSPasteboard.PasteboardType("app.cove.mark")

/// The bookmarks bar under the toolbar. Folders open as a dropdown; items can be dragged to reorder or into folders.
final class BookmarksBar: NSView {
    weak var frameOwner: Frame?
    private(set) var buttons: [MarkButton] = []
    private let overflow = IconButton(.chevronDown, size: 12, tip: "More bookmarks")
    private let indicator = CALayer()
    private var dropTarget: (parent: String, index: Int)?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(overflow)
        indicator.backgroundColor = Theme.accentLight.cgColor
        indicator.cornerRadius = 1
        indicator.isHidden = true
        layer?.addSublayer(indicator)
        registerForDraggedTypes([markType])
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Bookmarks bar")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() { super.layout(); reload() }

    func reload() {
        let items = Shell.shared.marks.children
        if buttons.map(\.mark.id) != items.map(\.id) || zip(buttons, items).contains(where: { $0.mark.title != $1.title || $0.mark.children.count != $1.children.count }) {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = items.map { MarkButton($0) }
            buttons.forEach { addSubview($0) }
        }
        var x: CGFloat = 4
        var hidden: [Mark] = []
        for b in buttons {
            let w = b.idealWidth
            if x + w > bounds.width - 34 { b.isHidden = true; hidden.append(b.mark); continue }
            b.isHidden = false
            b.frame = NSRect(x: x, y: 3, width: w, height: 24)
            x += w + 2
        }
        overflow.isHidden = hidden.isEmpty
        overflow.frame = NSRect(x: bounds.width - 28, y: 3, width: 24, height: 24)
        overflow.dropdown = { Self.menu(hidden) }
    }

    static func menu(_ marks: [Mark]) -> NSMenu {
        let m = NSMenu()
        for b in marks {
            if b.isFolder {
                let i = m.add(b.title) {}
                i.image = Icon.folder.image(14, color: Theme.muted)
                i.submenu = menu(b.children)
            } else if let url = b.url {
                let i = m.add(b.title.isEmpty ? displayDomain(url) : b.title) { open(url, newTab: false) }
                i.image = Icons.image(Finder.iconKey(url))
            }
        }
        return m
    }

    static func open(_ url: String, newTab: Bool) {
        let s = Shell.shared
        if !newTab, let t = s.activeTab { s.link.act("go", ["tab": t.id, "url": url]) } else { s.link.act("open", ["url": url]) }
    }

    static func newFolder(in parent: String) {
        guard !parent.isEmpty, let name = Ask.text("New folder", value: "New Folder", button: "Create") else { return }
        Shell.shared.link.act("newFolder", ["parent": parent, "title": name])
    }

    static func rename(_ m: Mark) {
        guard let name = Ask.text(m.isFolder ? "Rename folder" : "Rename bookmark", value: m.title) else { return }
        Shell.shared.link.act("renameMark", ["id": m.id, "title": name])
    }

    /// Deletes at once and offers undo, which puts the whole item back where it was.
    static func remove(_ m: Mark, parent: String, index: Int) {
        Shell.shared.link.act("removeMark", ["id": m.id])
        Toast.show(m.isFolder ? "Folder deleted" : "Bookmark deleted") {
            Shell.shared.link.act("restoreMark", ["tree": m.tree, "parent": parent, "index": index])
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.add("New Folder…") { Self.newFolder(in: Shell.shared.marks.id) }
        return m
    }

    // MARK: Dragging

    private func target(_ p: NSPoint) -> (parent: String, index: Int, folder: MarkButton?) {
        let bar = Shell.shared.marks.id
        let visible = buttons.filter { !$0.isHidden }
        for (n, b) in visible.enumerated() {
            if b.mark.isFolder, p.x > b.frame.minX + b.frame.width * 0.25, p.x < b.frame.maxX - b.frame.width * 0.25 {
                return (b.mark.id, b.mark.children.count, b)
            }
            if p.x < b.frame.midX { return (bar, n, nil) }
        }
        return (bar, visible.count, nil)
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        let p = convert(s.draggingLocation, from: nil)
        let t = target(p)
        dropTarget = (t.parent, t.index)
        buttons.forEach { $0.highlighted = $0 === t.folder }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        indicator.isHidden = t.folder != nil
        let visible = buttons.filter { !$0.isHidden }
        let x = t.index < visible.count ? visible[t.index].frame.minX - 2 : (visible.last?.frame.maxX ?? 4) + 1
        indicator.frame = NSRect(x: x, y: 4, width: 2, height: 22)
        CATransaction.commit()
        return .move
    }
    override func draggingExited(_ s: NSDraggingInfo?) { clearDrop() }
    private func clearDrop() {
        indicator.isHidden = true
        buttons.forEach { $0.highlighted = false }
    }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        defer { clearDrop() }
        guard let id = s.draggingPasteboard.string(forType: markType), let t = dropTarget, id != t.parent else { return false }
        Shell.shared.link.act("moveMark", ["id": id, "parent": t.parent, "index": t.index])
        return true
    }
}

extension Mark {
    /// The item and everything in it, to recreate it after an undo.
    var tree: [String: Any] {
        var d: [String: Any] = ["title": title]
        if let url { d["url"] = url } else { d["children"] = children.map(\.tree) }
        return d
    }
}

final class MarkButton: HoverView, NSDraggingSource {
    let mark: Mark
    var highlighted = false { didSet { paint() } }
    private let icon = NSImageView(), name = label("", size: 12)
    private var downAt: NSPoint?

    init(_ m: Mark) {
        mark = m
        super.init(frame: .zero)
        layer?.cornerRadius = 7
        icon.image = m.isFolder ? Icon.folder.image(14, color: Theme.accentLight)
            : (Icons.image(Finder.iconKey(m.url ?? "")) ?? Icon.page.image(14, color: Theme.muted))
        name.stringValue = m.title.isEmpty ? displayDomain(m.url ?? "") : m.title
        name.textColor = Theme.text.withAlphaComponent(0.85)
        addSubview(icon)
        addSubview(name)
        toolTip = m.url ?? m.title
        setAccessibilityRole(.button)
        setAccessibilityLabel(name.stringValue)
    }
    required init?(coder: NSCoder) { fatalError() }

    var idealWidth: CGFloat {
        let w = (name.stringValue as NSString).size(withAttributes: [.font: name.font!]).width
        return min(170, ceil(w) + (mark.isFolder ? 42 : 34))
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 8, y: 5, width: 14, height: 14)
        name.frame = NSRect(x: 26, y: 4, width: bounds.width - (mark.isFolder ? 38 : 30), height: 16)
    }

    private func paint() {
        layer?.backgroundColor = highlighted ? Theme.accent.withAlphaComponent(0.35).cgColor : (hovering ? Theme.faint.cgColor : nil)
    }
    override func hoverChanged() { paint() }

    override func mouseDown(with e: NSEvent) { downAt = e.locationInWindow; press(true) }
    override func mouseDragged(with e: NSEvent) {
        guard let d = downAt, hypot(e.locationInWindow.x - d.x, e.locationInWindow.y - d.y) > 4 else { return }
        downAt = nil
        press(false)
        let item = NSPasteboardItem()
        item.setString(mark.id, forType: markType)
        let drag = NSDraggingItem(pasteboardWriter: item)
        drag.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [drag], event: e, source: self)
    }
    override func mouseUp(with e: NSEvent) {
        press(false)
        guard downAt != nil else { return }
        downAt = nil
        if mark.isFolder { FolderDropdown.shared.show(mark, under: self) }
        else if let url = mark.url { BookmarksBar.open(url, newTab: e.modifierFlags.contains(.command)) }
    }
    override func accessibilityPerformPress() -> Bool {
        if mark.isFolder { FolderDropdown.shared.show(mark, under: self) } else if let url = mark.url { BookmarksBar.open(url, newTab: false) }
        return true
    }

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .move }

    private func snapshot() -> NSImage {
        let rep = bitmapImageRepForCachingDisplay(in: bounds)!
        cacheDisplay(in: bounds, to: rep)
        let img = NSImage(size: bounds.size)
        img.addRepresentation(rep)
        return img
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu(), bar = Shell.shared.marks
        let index = bar.children.firstIndex { $0.id == mark.id } ?? 0
        if let url = mark.url {
            m.add("Open in New Tab") { BookmarksBar.open(url, newTab: true) }
            m.addItem(.separator())
        }
        m.add("Rename…") { [mark] in BookmarksBar.rename(mark) }
        m.add("Delete") { [mark] in BookmarksBar.remove(mark, parent: bar.id, index: index) }
        m.addItem(.separator())
        m.add("New Folder…") { BookmarksBar.newFolder(in: bar.id) }
        return m
    }
}

/// A folder's contents in a small animated panel. Folders inside it open in place, with a way back.
final class FolderDropdown {
    static let shared = FolderDropdown()
    private var panel: KeyPanel?
    private let list = ResultList()
    private let scroll = NSScrollView()
    private var path: [Mark] = []
    private var anchor = NSRect.zero
    /// Set once a key is used, so the selection shows a focus ring from then on.
    private var byKeyboard = false

    func show(_ folder: Mark, under v: NSView) {
        guard let w = v.window else { return }
        anchor = w.convertToScreen(v.convert(v.bounds, to: nil))
        path = [folder]
        byKeyboard = false
        render(parent: w, fresh: true)
    }

    /// Arrows move, Right opens a folder, Left or Escape go back a level or close, Enter opens.
    @discardableResult
    func press(_ key: String) -> Bool {
        guard panel?.isVisible == true else { return false }
        byKeyboard = true
        list.showsFocus = true
        switch key {
        case "down": list.move(1)
        case "up": list.move(-1)
        case "right": if list.current?.kind == "folder" { list.current?.run() }
        case "left", "escape": if path.count > 1 { path.removeLast(); render(parent: nil, fresh: false) } else { close() }
        case "enter": if let r = list.current, r.kind != "none" { r.run() }
        default: return false
        }
        return true
    }

    /// What the tests read.
    var shown: [String: Any] {
        ["open": panel?.isVisible ?? false, "depth": path.count, "selected": list.selected, "focus": list.showsFocus,
         "rows": list.rows.map(\.title)]
    }

    private func render(parent: NSWindow?, fresh: Bool) {
        guard let folder = path.last else { return }
        var rows: [Result] = []
        if path.count > 1 {
            rows.append(Result(title: "Back", detail: "", icon: Icon.back.image(14, color: Theme.muted), kind: "back") { [weak self] in
                self?.path.removeLast(); self?.render(parent: nil, fresh: false)
            })
        }
        for (n, m) in folder.children.enumerated() {
            if m.isFolder {
                rows.append(Result(title: m.title, detail: "\(m.children.count)", icon: Icon.folder.image(14, color: Theme.accentLight), kind: "folder") { [weak self] in
                    self?.path.append(m); self?.render(parent: nil, fresh: false)
                })
            } else if let url = m.url {
                rows.append(Result(title: m.title.isEmpty ? displayDomain(url) : m.title, detail: "",  // titles only, as in other browsers, so long titles fit
                                   icon: Icons.image(Finder.iconKey(url)) ?? Icon.page.image(14, color: Theme.muted), kind: "link") { [weak self] in
                    self?.close(); BookmarksBar.open(url, newTab: false)
                })
            }
            _ = n
        }
        if folder.children.isEmpty {
            rows.append(Result(title: "Empty folder. Drag bookmarks here.", detail: "", icon: nil, kind: "none") {})
        }
        list.rowHeight = 30
        list.rows = rows
        // From the keyboard the first item of a new level is ready to use; a mouse user sees no selection yet.
        list.selected = byKeyboard ? (path.count > 1 && rows.count > 1 ? 1 : 0) : -1
        list.showsFocus = byKeyboard
        list.picked = { $0.run() }
        let p = panel ?? {
            let (p, fx) = glassPanel(NSSize(width: 340, height: 100), radius: 12)
            // A folder taller than the panel scrolls.
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            scroll.documentView = list
            scroll.autoresizingMask = [.width, .height]
            fx.addSubview(scroll)
            p.onResign = { [weak self] in self?.close() }
            p.onKey = { [weak self] in self?.press($0) ?? false }
            panel = p
            return p
        }()
        let h = min(480, list.height + 12), width: CGFloat = 340
        let r = NSRect(x: anchor.minX, y: anchor.minY - h - 4, width: width, height: h)
        p.setFrame(r, display: true)
        scroll.frame = NSRect(x: 6, y: 6, width: width - 12, height: h - 12)
        list.frame = NSRect(x: 0, y: 0, width: width - 12, height: list.height)
        scroll.contentView.scroll(to: .zero)
        guard fresh else { return }
        parent?.addChildWindow(p, ordered: .above)
        p.makeKeyAndOrderFront(nil)
        // Grows down from the folder it belongs to.
        p.alphaValue = 0
        p.setFrame(NSRect(x: r.minX, y: r.maxY - r.height * 0.92, width: width, height: r.height * 0.92), display: false)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Theme.time(0.16)
            c.timingFunction = Theme.easeOut
            p.animator().alphaValue = 1
            p.animator().setFrame(r, display: true)
        }
    }

    func close() {
        guard let p = panel, p.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ c in c.duration = Theme.time(0.1); p.animator().alphaValue = 0 },
                                             completionHandler: { p.parent?.removeChildWindow(p); p.orderOut(nil) })
    }
}

/// Vertical tabs, chosen in settings. It can fold down to icons only.
final class Sidebar: NSView {
    weak var frameOwner: Frame?
    private let fold = IconButton(.sidebar, tip: "Fold the sidebar")
    private let newTab = IconButton(.plus, tip: "New tab")
    private let scroll = NSScrollView()
    private let list = FlippedView()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(fold)
        addSubview(newTab)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        addSubview(scroll)
        fold.action = { Shell.shared.set("sidebarCollapsed", !Shell.shared.settings.flag("sidebarCollapsed")) }
        newTab.action = { [weak self] in Shell.shared.link.act("newTab", ["window": self?.frameOwner?.chromeId ?? 0]) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() { super.layout(); reload() }

    func reload() {
        guard let f = frameOwner else { return }
        let narrow = bounds.width < 100
        fold.frame = narrow ? NSRect(x: 16, y: 44, width: 28, height: 28) : NSRect(x: bounds.width - 38, y: 8, width: 28, height: 28)
        newTab.frame = narrow ? NSRect(x: 16, y: 78, width: 28, height: 28) : NSRect(x: bounds.width - 68, y: 8, width: 28, height: 28)
        let top: CGFloat = narrow ? 112 : 48
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: bounds.height - top - 8)
        list.subviews.forEach { $0.removeFromSuperview() }
        guard let w = Shell.shared.chromeWindow(f) else { return }
        var y: CGFloat = 0, seen = Set<Int>()
        for t in w.tabs {
            if t.groupId != -1, let g = w.groups[t.groupId] {
                if seen.insert(g.id).inserted, !narrow {
                    let p = GroupPill()
                    p.show(g)
                    p.frame = NSRect(x: 10, y: y + 2, width: min(bounds.width - 20, GroupPill.width(g) + 10), height: 28)
                    list.addSubview(p)
                    y += 32
                }
                if g.collapsed { continue }
            }
            let p = TabPill()
            p.show(t, group: w.groups[t.groupId])
            p.frame = narrow ? NSRect(x: 12, y: y + 2, width: 36, height: 32) : NSRect(x: 10, y: y + 2, width: bounds.width - 20, height: 32)
            list.addSubview(p)
            y += 36
        }
        list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(y, scroll.bounds.height))
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }
