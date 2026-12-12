import Foundation

// Decisions of the toolbar and the command bar, without any drawing, so that they can be tested anywhere.

// MARK: - Search

/// How well `text` matches what was typed; nil when it does not. Every word typed must appear, letters in order.
public func fuzzyScore(_ query: String, _ text: String) -> Int? {
    let words = query.lowercased().split(separator: " ")
    let t = Array(text.lowercased())
    var total = 0
    for word in words {
        guard let s = wordScore(Array(word), t) else { return nil }
        total += s
    }
    return total
}

private func wordScore(_ q: [Character], _ t: [Character]) -> Int? {
    guard !q.isEmpty, q.count <= t.count else { return q.isEmpty ? 0 : nil }
    func starts(_ i: Int) -> Bool { i == 0 || !(t[i - 1].isLetter || t[i - 1].isNumber) }
    // A run of the whole word beats scattered letters.
    var best: Int?
    for i in 0...(t.count - q.count) where Array(t[i..<(i + q.count)]) == q {
        best = max(best ?? 0, 100 + (starts(i) ? 60 : 0) + (i == 0 ? 30 : 0) - min(i, 40) / 2)
    }
    if let best { return best }
    var score = 0, at = 0, last = -2
    for c in q {
        guard let i = t[at...].firstIndex(of: c) else { return nil }
        score += starts(i) ? 12 : i == last + 1 ? 8 : 1
        last = i
        at = i + 1
    }
    // Letters strewn over a long address are noise.
    return score >= q.count * 4 ? score : nil
}

// MARK: - Addresses

/// What to open for typed text: an address, or a Google search.
public func resolveInput(_ typed: String) -> String? {
    let s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return nil }
    let lower = s.lowercased()
    if !s.contains(" ") {
        if ["http://", "https://", "chrome://", "chrome-extension://", "file://", "view-source:"].contains(where: lower.hasPrefix) || lower == "about:blank" {
            return s
        }
        let host = lower.prefix { !"/?#".contains($0) }
        let name = host.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let port = host.dropFirst(name.count)
        let portOK = port.isEmpty || (port.dropFirst().allSatisfy(\.isNumber) && port.count > 1)
        if portOK {
            if name == "localhost" || name.hasSuffix(".localhost") || isIPv4(name) { return "http://" + s }
            let labels = name.split(separator: ".", omittingEmptySubsequences: false)
            if labels.count > 1, let top = labels.last, top.count > 1, top.allSatisfy(\.isLetter),
               labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }) {
                return "https://" + s
            }
        }
    }
    return searchURL(s)
}

func isIPv4(_ s: String) -> Bool {
    let p = s.split(separator: ".", omittingEmptySubsequences: false)
    return p.count == 4 && p.allSatisfy { Int($0).map { 0...255 ~= $0 } ?? false }
}

public func searchURL(_ s: String) -> String {
    var ok = CharacterSet.alphanumerics
    ok.insert(charactersIn: "-._~")
    return "https://www.google.com/search?q=" + (s.addingPercentEncoding(withAllowedCharacters: ok) ?? "")
}

/// The address pill at rest: only the domain.
/// What the command bar searches for. "t " at the start keeps the results to open tabs.
public struct TabQuery {
    public let text: String, tabsOnly: Bool

    /// The "t " prefix only counts where it is offered (the command bar), not in the address field.
    public init(_ raw: String, prefix: Bool = true) {
        let lead = String(raw.drop(while: { $0 == " " }))
        tabsOnly = prefix && lead.lowercased().hasPrefix("t ")
        text = (tabsOnly ? String(lead.dropFirst(2)) : lead).trimmingCharacters(in: .whitespaces)
    }

    /// How well a tab matches, or nil. Recency is the tab's place among all tabs by last use, 0 for the latest:
    /// recently used tabs come first among matches that are about as good.
    public func score(title: String, url: String, recency: Int) -> Int? {
        let base: Int?
        if text.isEmpty { base = tabsOnly ? 0 : nil } else {
            base = [fuzzyScore(text, title), fuzzyScore(text, displayDomain(url)),
                    url.lowercased().contains(text.lowercased()) ? 110 : nil].compactMap { $0 }.max()
        }
        return base.map { $0 + max(0, 60 - recency * 6) }
    }
}

public func displayDomain(_ url: String) -> String {
    if url.isEmpty || url == "about:blank" || url.hasPrefix("chrome://newtab") { return "" }
    if url.hasPrefix("chrome-extension://\(ExtensionID.core)/") { return "Cove" }
    guard let u = URL(string: url), let host = u.host, !host.isEmpty else { return url.hasPrefix("file:") ? "Local file" : url }
    switch u.scheme {
    case "http", "https": return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    case "chrome": return host.prefix(1).uppercased() + host.dropFirst()
    case "chrome-extension": return "Extension"
    default: return host
    }
}

// MARK: - Tab pills

public struct Span: Equatable {
    public var x: Double, width: Double
    public init(_ x: Double, _ width: Double) { self.x = x; self.width = width }
    public var end: Double { x + width }
}

public struct TabLayout: Equatable {
    /// One per item, in order. Nil for the items that did not fit; those go into the "more" menu.
    public var items: [Span?]
    public var newTab: Span
    public var more: Span?
}

/// Lays out tabs in one row that has the address pill in the middle: they fill the space left of it first,
/// then continue on its right. `fixed` gives the width of items that do not stretch (group names, pinned tabs).
public func layoutTabs(fixed: [Double?], left: Span, right: Span, widest: Double = 190, narrowest: Double = 34, gap: Double = 4) -> TabLayout {
    let button = 28.0
    func place(_ w: Double, reserve: Double) -> (items: [Span?], x: Double, zone: Int, missed: Bool) {
        var out: [Span?] = [], zone = 0, x = left.x, missed = false
        for f in fixed {
            let width = min(f ?? w, max(left.width, right.width))
            if zone == 0, x + width > left.end { zone = 1; x = right.x }
            if missed || (zone == 1 && x + width > right.end - reserve) { out.append(nil); missed = true; continue }
            out.append(Span(x, width))
            x += width + gap
        }
        return (out, x, zone, missed)
    }
    // Widest size at which everything fits, down to just the icon.
    var w = widest
    while w > narrowest, place(w, reserve: button).missed { w = max(narrowest, w - 2) }
    var r = place(w, reserve: button)
    var more: Span?
    if r.missed {
        r = place(w, reserve: 2 * button + gap)
        more = Span(r.x, button)
        r.x += button + gap
    }
    var plus = Span(r.x, button)
    if r.zone == 0, more == nil, plus.end > left.end { plus.x = right.x }
    return TabLayout(items: r.items, newTab: plus, more: more)
}

// MARK: - Motion

/// Seconds for an animation. Battery saver halves it; "off" and the system's Reduce Motion remove movement.
public func motionTime(_ base: Double, level: String, batterySaver: Bool, reduceMotion: Bool) -> Double {
    if level == "off" { return 0 }
    let t = level == "reduced" || reduceMotion ? min(base, 0.12) : base
    return batterySaver ? t / 2 : t
}
