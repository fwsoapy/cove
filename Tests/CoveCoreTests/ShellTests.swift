import XCTest
@testable import CoveCore

final class SettingsTests: XCTestCase {
    func testDefaults() {
        let s = Settings()
        XCTAssertEqual(s.number("idleSeconds"), 60)
        XCTAssertEqual(s.number("lockoutMinutes"), 5)
        XCTAssertTrue(s.flag("adblock"))
        XCTAssertFalse(s.flag("vpn"))
        XCTAssertFalse(s.flag("batterySaver"), "battery saver only when the user turns it on")
        XCTAssertEqual(s.text("accent"), "blue")
        XCTAssertEqual(s.text("vpnProvider"), "touch")
        XCTAssertFalse(s.flag("fullscreenToolbar"), "the toolbar hides in full screen until the pointer reaches the top")
        XCTAssertEqual(s.shortcuts["lock"], "ctrl+opt+cmd+l")
        XCTAssertNil(s.shortcuts["lunch"], "lunch mode is gone")
        XCTAssertEqual(Shortcut.global, ["lock", "panic"], "Lock and Panic are the only global hotkeys")
        XCTAssertEqual(s.shortcuts["adblock"], "opt+cmd+a")
        XCTAssertEqual(s.shortcuts["vpn"], "opt+cmd+v")
        XCTAssertEqual(s.shortcuts["commandBar"], "cmd+k")
        XCTAssertEqual(s.shortcuts["settings"], "cmd+,")
        XCTAssertEqual(s.shortcuts["screenshot"], "shift+cmd+s")
        XCTAssertEqual(s.shortcuts["pip"], "opt+cmd+p")
        XCTAssertEqual(s.shortcuts["bookmark"], "cmd+d")
        XCTAssertEqual(s.shortcuts["muteTab"], "opt+cmd+m")
        XCTAssertTrue(s.flag("darkPages"), "dark websites start on")
        XCTAssertEqual(s.number("historyDays"), 30)
    }

    /// A 1.1 settings.json has none of the 1.2 keys: they take their defaults, and nothing else changes.
    func testReadsVersionOnePointOneFile() throws {
        var s = Settings(Data(#"{"accent":"violet","adblock":false,"shortcuts":{"lunch":"ctrl+opt+cmd+j"}}"#.utf8))
        XCTAssertEqual(s.text("accent"), "violet")
        XCTAssertFalse(s.flag("adblock"))
        XCTAssertNil(s.shortcuts["lunch"])
        XCTAssertTrue(s.flag("darkPages"))
        XCTAssertEqual(s.number("historyDays"), 30)
        XCTAssertEqual(s.shortcuts["muteTab"], "opt+cmd+m")
        try s.set("historyDays", 0)
        XCTAssertEqual(s.number("historyDays"), 0, "0 means keep history")
        try s.set("historyDays", 99_999)
        XCTAssertEqual(s.number("historyDays"), 3650)
        try s.set("historyDays", -4)
        XCTAssertEqual(s.number("historyDays"), 0)
        XCTAssertThrowsError(try s.set("historyDays", "week"))
        XCTAssertNil(s.json["sites"], "per-site settings never go into settings.json")
    }

    /// Cove 1.0 wrote lunchURL, idleSeconds, batterySaver and lastProfile.
    func testReadsVersionOneFile() {
        let old = Data(#"{"batterySaver":true,"idleSeconds":120,"lastProfile":"school","lunchURL":"https://example.com/lunch"}"#.utf8)
        let s = Settings(old)
        XCTAssertTrue(s.flag("batterySaver"))
        XCTAssertEqual(s.number("idleSeconds"), 120)
        XCTAssertNil(s.json["lunchURL"])
        XCTAssertNil(s.json["lastProfile"])
    }

    /// A 1.4.1 settings.json with lunch mode set up: 1.5 keeps everything else and drops the lunch entries when it saves.
    func testDropsLunchModeFromVersionOnePointFour() throws {
        let old = Data(#"{"accent":"green","vpn":true,"lunchURL":"https://example.com/lunch","shortcuts":{"lunch":"ctrl+opt+cmd+j","lock":"ctrl+opt+cmd+o"}}"#.utf8)
        let s = Settings(old)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: s.data) as? [String: Any])
        XCTAssertNil(saved["lunchURL"])
        XCTAssertNil((saved["shortcuts"] as? [String: Any])?["lunch"])
        XCTAssertEqual((saved["shortcuts"] as? [String: Any])?["lock"] as? String, "ctrl+opt+cmd+o")
        XCTAssertEqual(saved["accent"] as? String, "green")
        XCTAssertEqual(saved["vpn"] as? Bool, true)
        XCTAssertEqual(s.text("vpnProvider"), "touch", "an upgrade starts on the default VPN")
        var t = s
        XCTAssertThrowsError(try t.set("lunchURL", "https://example.com/"))
        XCTAssertThrowsError(try t.setShortcut("lunch", "ctrl+opt+cmd+k"))
        try t.set("vpnProvider", "planet")
        XCTAssertThrowsError(try t.set("vpnProvider", "cyberghost"))
    }

    func testBadValuesAreIgnoredOrClamped() throws {
        let s = Settings(Data(#"{"vpnProvider":"javascript:alert(1)","idleSeconds":1,"accent":"plaid","animation":7,"vpn":"yes","shortcuts":{"lock":"q","adblock":"cmd+q"}}"#.utf8))
        XCTAssertEqual(s.text("vpnProvider"), "touch")
        XCTAssertEqual(s.number("idleSeconds"), 15)
        XCTAssertEqual(s.text("accent"), "blue")
        XCTAssertEqual(s.text("animation"), "full")
        XCTAssertFalse(s.flag("vpn"))
        XCTAssertEqual(s.shortcuts["lock"], "ctrl+opt+cmd+l")
        XCTAssertEqual(s.shortcuts["adblock"], "opt+cmd+a")
        XCTAssertNil(Settings(Data("not json".utf8)).json["bad"])
    }

    func testSetAndRoundTrip() throws {
        var s = Settings()
        try s.set("idleSeconds", 300)
        try s.set("verticalTabs", true)
        try s.set("accent", "violet")
        try s.set("shortcuts.panic", "ctrl+opt+cmd+j")
        XCTAssertThrowsError(try s.set("lunchURL", "ftp://x"))
        XCTAssertThrowsError(try s.set("nope", 1))
        XCTAssertThrowsError(try s.set("animation", "wild"))
        let back = Settings(s.data)
        XCTAssertEqual(back.number("idleSeconds"), 300)
        XCTAssertTrue(back.flag("verticalTabs"))
        XCTAssertEqual(back.text("accent"), "violet")
        XCTAssertEqual(back.shortcuts["panic"], "ctrl+opt+cmd+j")
        try s.set("idleSeconds", 99_999)
        XCTAssertEqual(s.number("idleSeconds"), 3600)
    }

    func testShortcutConflicts() throws {
        var s = Settings()
        XCTAssertThrowsError(try s.setShortcut("vpn", "opt+cmd+a")) { e in
            XCTAssertEqual((e as? CoveError)?.message, "Already used for Ad blocker")
        }
        XCTAssertThrowsError(try s.setShortcut("vpn", "cmd+q")) { e in XCTAssertEqual((e as? CoveError)?.message, "Already used for Quit") }
        XCTAssertThrowsError(try s.setShortcut("vpn", "k"), "a plain letter would break typing")
        XCTAssertThrowsError(try s.setShortcut("vpn", "shift+k"))
        XCTAssertThrowsError(try s.setShortcut("ghost", "cmd+j"))
        try s.setShortcut("faster", "'")
        XCTAssertEqual(s.shortcuts["faster"], "'")
        try s.setShortcut("vpn", "cmd+opt+j")
        XCTAssertEqual(s.shortcuts["vpn"], "opt+cmd+j", "one spelling whatever the order typed")
        s.resetShortcuts()
        XCTAssertEqual(s.shortcuts, Shortcut.defaults)
        XCTAssertEqual(Set(Shortcut.defaults.values).count, Shortcut.defaults.count, "no two defaults clash")
        for (id, text) in Shortcut.defaults { XCTAssertNil(Shortcut.reserved[text], id) }
        for id in Shortcut.defaults.keys { XCTAssertNotNil(Shortcut.names[id], id) }
    }

    /// 1.3: the panic key works in every app, is hard to hit by accident, and a 1.2 settings file gets it as a default.
    func testPanicShortcut() throws {
        var s = Settings(Data(#"{"shortcuts":{"lock":"ctrl+opt+cmd+l","muteTab":"opt+cmd+m"}}"#.utf8))
        XCTAssertEqual(s.shortcuts["panic"], "ctrl+opt+cmd+x")
        XCTAssertEqual(Shortcut.names["panic"], "Panic")
        XCTAssertTrue(Shortcut.global.contains("panic"))
        XCTAssertEqual(Shortcut("ctrl+opt+cmd+x")?.modifiers.count, 3, "three modifiers plus X")
        XCTAssertThrowsError(try s.setShortcut("lock", "ctrl+opt+cmd+x")) { e in XCTAssertEqual((e as? CoveError)?.message, "Already used for Panic") }
        XCTAssertThrowsError(try s.setShortcut("panic", "ctrl+up")) { e in XCTAssertEqual((e as? CoveError)?.message, "Already used for Mission Control") }
        try s.setShortcut("panic", "ctrl+opt+shift+cmd+p")
        XCTAssertEqual(s.shortcuts["panic"], "ctrl+opt+shift+cmd+p")
    }

    /// Every global key is different from the others and from the shortcuts that only act while Cove is in front.
    func testGlobalShortcutsAreDistinct() {
        let globals = Shortcut.global.compactMap { Shortcut.defaults[$0] }
        XCTAssertEqual(Set(globals).count, Shortcut.global.count)
        for g in globals { XCTAssertEqual(Shortcut(g)?.modifiers, ["ctrl", "opt", "cmd"], g) }
    }

    /// The README in the disk image lists every shortcut with its real default keys.
    func testReadmeListsEveryDefaultShortcut() throws {
        let readme = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../packaging/README.txt")
        let lines = try String(contentsOf: readme, encoding: .utf8).split(separator: "\n")
        let words = ["ctrl": "control", "opt": "option", "shift": "shift", "cmd": "command"]
        for (id, text) in Shortcut.defaults where !Shortcut.pageOnly.contains(id) {
            let s = try XCTUnwrap(Shortcut(text))
            let want = Set(s.modifiers.compactMap { words[$0] } + [s.key])
            let found = lines.contains { line in
                let keys = line.split(separator: " ").first.map { $0.lowercased().split(separator: "+").map(String.init) } ?? []
                return Set(keys) == want
            }
            XCTAssertTrue(found, "README is missing \(id) (\(text))")
        }
    }

    func testShortcutText() {
        XCTAssertEqual(Shortcut("cmd+shift+ctrl+opt+k")?.text, "ctrl+opt+shift+cmd+k")
        XCTAssertEqual(Shortcut("ctrl+opt+cmd+l")?.symbols, "⌃⌥⌘L")
        XCTAssertEqual(Shortcut("opt+cmd+left")?.symbols, "⌥⌘←")
        XCTAssertNil(Shortcut("cmd+cmd+k"))
        XCTAssertNil(Shortcut("hyper+k"))
        XCTAssertNil(Shortcut("cmd+kk"))
        XCTAssertNil(Shortcut(""))
    }
}

final class ShellLogicTests: XCTestCase {
    func testGuardAndSleepSettings() throws {
        var s = Settings()
        XCTAssertTrue(s.flag("guard"), "Remote Watch Guard starts on")
        XCTAssertEqual(s.text("guardReaction"), "panic")
        XCTAssertEqual(s.guardNames, [])
        XCTAssertEqual(s.number("sleepMinutes"), 10)
        XCTAssertTrue(s.flag("keepPinnedAwake"))
        try s.set("guardReaction", "hide")
        XCTAssertThrowsError(try s.set("guardReaction", "delete"))
        try s.set("guardNames", " zoom.us,\nTeamViewer ,, AnyDesk ")
        XCTAssertEqual(s.guardNames, ["zoom.us", "TeamViewer", "AnyDesk"])
        XCTAssertThrowsError(try s.set("guardNames", "rm -rf /"), "a slash is not part of a process name")
        try s.set("guardNames", "")
        XCTAssertEqual(s.guardNames, [])
        for m in [0, 5, 10, 15, 30] { try s.set("sleepMinutes", m) }
        XCTAssertThrowsError(try s.set("sleepMinutes", 7), "only the offered delays")
        // A 1.3 file has none of these keys: they take their defaults.
        let old = Settings(Data(#"{"accent":"green","shortcuts":{"panic":"ctrl+opt+cmd+x"}}"#.utf8))
        XCTAssertTrue(old.flag("guard"))
        XCTAssertEqual(old.number("sleepMinutes"), 10)
    }

    func testTabQuery() {
        let q = TabQuery("t mail")
        XCTAssertTrue(q.tabsOnly)
        XCTAssertEqual(q.text, "mail")
        XCTAssertFalse(TabQuery("t mail", prefix: false).tabsOnly, "the address field has no tabs-only prefix")
        XCTAssertFalse(TabQuery("tmail").tabsOnly)
        XCTAssertEqual(TabQuery("t ").score(title: "Anything", url: "https://a.com/", recency: 0), 60, "t alone lists every tab")
        XCTAssertNil(TabQuery("").score(title: "Anything", url: "https://a.com/", recency: 0), "an empty bar shows commands, not tabs")
        XCTAssertNotNil(TabQuery("inbox").score(title: "Inbox (3)", url: "https://mail.example.com/", recency: 5))
        XCTAssertNotNil(TabQuery("example").score(title: "Mail", url: "https://mail.example.com/", recency: 5), "the host matches")
        XCTAssertNotNil(TabQuery("u/0/#inbox").score(title: "Mail", url: "https://mail.example.com/u/0/#inbox", recency: 5), "part of the address matches")
        XCTAssertNil(TabQuery("zzz").score(title: "Mail", url: "https://mail.example.com/", recency: 0))
        // Two tabs that match as well: the more recent one first.
        let recent = TabQuery("docs").score(title: "Docs one", url: "https://a.com/", recency: 0)!
        let older = TabQuery("docs").score(title: "Docs two", url: "https://b.com/", recency: 8)!
        XCTAssertGreaterThan(recent, older)
    }

    func testFuzzy() {
        XCTAssertNotNil(fuzzyScore("lock", "Lock now"))
        XCTAssertNotNil(fuzzyScore("vpn", "Turn VPN on or off"))
        XCTAssertNotNil(fuzzyScore("scr full", "Screenshot of the whole page full"))
        XCTAssertNil(fuzzyScore("zzz", "Lock now"))
        XCTAssertNil(fuzzyScore("lock zebra", "Lock now"), "every word must match")
        XCTAssertGreaterThan(fuzzyScore("set", "Settings")!, fuzzyScore("set", "Reset sidebar")!, "a word start wins")
        XCTAssertGreaterThan(fuzzyScore("git", "GitHub")!, fuzzyScore("git", "g i t scattered")!)
        XCTAssertNotNil(fuzzyScore("ghb", "GitHub Blog"), "initials still match")
        XCTAssertNil(fuzzyScore("aeiou", "a long address with letters scattered everywhere in it"))
        XCTAssertEqual(fuzzyScore("", "anything"), 0)
    }

    func testResolveInput() {
        XCTAssertEqual(resolveInput("example.com"), "https://example.com")
        XCTAssertEqual(resolveInput("  news.ycombinator.com/item?id=1 "), "https://news.ycombinator.com/item?id=1")
        XCTAssertEqual(resolveInput("localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(resolveInput("192.168.1.1"), "http://192.168.1.1")
        XCTAssertEqual(resolveInput("https://a.b/c d"), "https://www.google.com/search?q=https%3A%2F%2Fa.b%2Fc%20d")
        XCTAssertEqual(resolveInput("chrome://extensions"), "chrome://extensions")
        XCTAssertEqual(resolveInput("how tall is everest"), "https://www.google.com/search?q=how%20tall%20is%20everest")
        XCTAssertEqual(resolveInput("c++ & rust"), "https://www.google.com/search?q=c%2B%2B%20%26%20rust")
        XCTAssertEqual(resolveInput("file.txt1"), searchURL("file.txt1"))
        XCTAssertEqual(resolveInput("999.1.1.1"), searchURL("999.1.1.1"))
        XCTAssertNil(resolveInput("   "))
    }

    func testDisplayDomain() {
        XCTAssertEqual(displayDomain("https://www.youtube.com/watch?v=abc"), "youtube.com")
        XCTAssertEqual(displayDomain("http://news.example.org:8080/x"), "news.example.org")
        XCTAssertEqual(displayDomain("chrome://newtab/"), "")
        XCTAssertEqual(displayDomain(""), "")
        XCTAssertEqual(displayDomain("chrome://extensions/"), "Extensions")
        XCTAssertEqual(displayDomain("chrome-extension://\(ExtensionID.core)/newtab.html"), "Cove")
        XCTAssertEqual(displayDomain("file:///Volumes/x/a.png"), "Local file")
    }

    func testTabsFillLeftThenRight() {
        let l = layoutTabs(fixed: [nil, nil], left: Span(100, 500), right: Span(900, 300))
        XCTAssertEqual(l.items, [Span(100, 190), Span(294, 190)])
        XCTAssertNil(l.more)
        XCTAssertEqual(l.newTab.x, 488)
        let many = layoutTabs(fixed: Array(repeating: nil, count: 8), left: Span(0, 400), right: Span(600, 400))
        XCTAssertTrue(many.items.allSatisfy { $0 != nil })
        XCTAssertTrue(many.items.contains { $0!.x >= 600 }, "tabs continue right of the address pill")
        for s in many.items { XCTAssertFalse(s!.x < 600 && s!.end > 400, "no tab under the address pill") }
    }

    func testTabsOverflowIntoMenu() {
        let l = layoutTabs(fixed: Array(repeating: nil, count: 40), left: Span(0, 300), right: Span(500, 300))
        XCTAssertNotNil(l.more)
        XCTAssertTrue(l.items.contains { $0 == nil })
        XCTAssertTrue(l.items.compactMap { $0 }.allSatisfy { $0.width >= 34 })
        XCTAssertLessThanOrEqual(l.newTab.end, 800)
        let pinned = layoutTabs(fixed: [34, 34, nil], left: Span(0, 600), right: Span(800, 100))
        XCTAssertEqual(pinned.items[0]?.width, 34)
        XCTAssertEqual(pinned.items[2]?.width, 190)
    }

    func testMotion() {
        XCTAssertEqual(motionTime(0.35, level: "full", batterySaver: false, reduceMotion: false), 0.35)
        XCTAssertEqual(motionTime(0.35, level: "full", batterySaver: true, reduceMotion: false), 0.175, "battery saver halves it")
        XCTAssertEqual(motionTime(0.35, level: "full", batterySaver: false, reduceMotion: true), 0.12)
        XCTAssertEqual(motionTime(0.35, level: "reduced", batterySaver: true, reduceMotion: false), 0.06)
        XCTAssertEqual(motionTime(0.1, level: "reduced", batterySaver: false, reduceMotion: false), 0.1)
        XCTAssertEqual(motionTime(0.35, level: "off", batterySaver: false, reduceMotion: false), 0)
        // The named timings from the brief.
        for (t, want) in [(0.35, 0.35), (0.4, 0.4), (0.25, 0.25), (0.2, 0.2), (0.15, 0.15), (0.18, 0.18)] {
            XCTAssertEqual(motionTime(t, level: "full", batterySaver: false, reduceMotion: false), want)
        }
    }

    func testBigFramesPass() {
        var r = FrameReader()
        let big = frame(["type": "shot", "data": String(repeating: "A", count: 20 << 20)])
        XCTAssertEqual(r.feed(big)?.first?["type"] as? String, "shot", "full page screenshots are larger than 16 MB")
    }
}
