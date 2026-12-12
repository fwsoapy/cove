import AppKit
import CoveCore

/// What the companion extension reports about windows, tabs and bookmarks. Kept in memory only.
struct Tab {
    var id = 0, windowId = 0, index = 0, groupId = -1
    var title = "", url = "", icon = ""
    var active = false, pinned = false, audible = false, muted = false, loading = false
    /// Asleep: unloaded to save memory, woken by a click.
    var asleep = false
    /// When it was last the active tab, in milliseconds since 1970.
    var lastAccessed = 0.0

    init(_ d: [String: Any]) {
        id = d["id"] as? Int ?? 0
        windowId = d["windowId"] as? Int ?? 0
        index = d["index"] as? Int ?? 0
        groupId = d["groupId"] as? Int ?? -1
        title = d["title"] as? String ?? ""
        url = d["url"] as? String ?? ""
        icon = d["icon"] as? String ?? ""
        active = d["active"] as? Bool ?? false
        pinned = d["pinned"] as? Bool ?? false
        audible = d["audible"] as? Bool ?? false
        muted = d["muted"] as? Bool ?? false
        loading = d["loading"] as? Bool ?? false
        asleep = d["asleep"] as? Bool ?? false
        lastAccessed = d["lastAccessed"] as? Double ?? 0
    }
    var isNewTab: Bool { url.isEmpty || url.hasPrefix("chrome://newtab") || url.hasSuffix("/newtab.html") }
    var label: String { title.isEmpty ? (displayDomainOrBlank(url)) : title }
}

struct TabGroup {
    var id = 0, title = "", color = "grey", collapsed = false
    init(_ d: [String: Any]) {
        id = d["id"] as? Int ?? 0
        title = d["title"] as? String ?? ""
        color = d["color"] as? String ?? "grey"
        collapsed = d["collapsed"] as? Bool ?? false
    }
}

struct BrowserWindow {
    var id = 0, incognito = false, type = "normal", focused = false
    var tabs: [Tab] = [], groups: [Int: TabGroup] = [:]
    init(_ d: [String: Any]) {
        id = d["id"] as? Int ?? 0
        incognito = d["incognito"] as? Bool ?? false
        type = d["type"] as? String ?? "normal"
        focused = d["focused"] as? Bool ?? false
        tabs = (d["tabs"] as? [[String: Any]] ?? []).map(Tab.init).sorted { $0.index < $1.index }
        for g in (d["groups"] as? [[String: Any]] ?? []).map(TabGroup.init) { groups[g.id] = g }
    }
    var active: Tab? { tabs.first(where: \.active) }
}

struct Mark {
    var id = "", title = "", url: String?
    var children: [Mark] = []
    init(_ d: [String: Any]) {
        id = d["id"] as? String ?? ""
        title = d["title"] as? String ?? ""
        url = d["url"] as? String
        children = (d["children"] as? [[String: Any]] ?? []).map(Mark.init)
    }
    var isFolder: Bool { url == nil }
    var all: [Mark] { isFolder ? children.flatMap(\.all) : [self] }
}

func displayDomainOrBlank(_ url: String) -> String {
    let d = displayDomain(url)
    return d.isEmpty ? "New Tab" : d
}

/// Favicons arrive as data URLs, one per site, and are decoded once.
enum Icons {
    private static var cache: [String: NSImage] = [:]
    static func store(_ key: String, _ dataURL: String) {
        guard let comma = dataURL.firstIndex(of: ","), let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
              let img = NSImage(data: data) else { return }
        if cache.count > 600 { cache.removeAll() }
        cache[key] = img
    }
    static func image(_ key: String) -> NSImage? { key.isEmpty ? nil : cache[key] }
}
