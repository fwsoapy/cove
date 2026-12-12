import XCTest
@testable import CoveCore

final class CoreTests: XCTestCase {
    func testPakRoundTripAndRebrand() throws {
        var p = Pak(encoding: 1, resources: [(5, Data("About Google Chrome for Testing".utf8)), (9, Data([0xff, 0xfe]))],
                    aliases: [(12, 0)])
        p = try Pak(p.serialized())
        XCTAssertEqual(p.resources.map(\.id), [5, 9])
        XCTAssertEqual(p.aliases.first?.id, 12)
        p.rebrandStrings()
        let q = try Pak(p.serialized())
        XCTAssertEqual(String(decoding: q.resources[0].data, as: UTF8.self), "About Cove")
        XCTAssertEqual(q.resources[1].data, Data([0xff, 0xfe]))
    }

    func testPakRejectsDamage() {
        XCTAssertThrowsError(try Pak(Data([5, 0, 0, 0, 1, 0, 0, 0, 9, 0, 0, 0])))
        XCTAssertThrowsError(try Pak(Data([4, 0, 0, 0])))
        XCTAssertThrowsError(try Pak(Data()))
    }

    func testPakImages() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1])
        var p = Pak(encoding: 0, resources: [(1, png), (2, Data("x".utf8))], aliases: [])
        let known = brandedImages.first { $0.value > 0 }!
        XCTAssertEqual(p.rebrandImages(sha256: { _ in known.key }, logo: { Data("\($0)".utf8) }), 1)
        XCTAssertEqual(p.resources[0].data, Data("\(known.value)".utf8))
        XCTAssertEqual(p.resources[1].data, Data("x".utf8))
    }

    func testRebrandKeepsStoreAndHardware() {
        XCTAssertEqual(rebrand("Get it in the Chrome Web Store for Chrome"), "Get it in the Chrome Web Store for Cove")
        XCTAssertEqual(rebrand("Chromium on ChromeOS and Chromebook"), "Cove on ChromeOS and Chromebook")
        XCTAssertEqual(rebrand("chrome://settings"), "chrome://settings")
    }

    func testLockout() {
        var l = Lockout()
        for _ in 0..<9 { l.fail(now: 100) }
        XCTAssertEqual(l.remaining(now: 100), 0)
        l.fail(now: 100)
        XCTAssertEqual(l.remaining(now: 100), 300)
        XCTAssertEqual(l.remaining(now: 50), 300, "turning the clock back does not help")
        XCTAssertEqual(l.remaining(now: 400), 0)
        l.fail(now: 401)
        XCTAssertEqual(l.failures, 1, "a fresh set of tries after the wait")
        l.succeed()
        XCTAssertEqual(l, Lockout())
    }

    func testIdle() {
        XCTAssertTrue(shouldIdleLock(idle: 60, limit: 60, mediaPlaying: false))
        XCTAssertFalse(shouldIdleLock(idle: 59, limit: 60, mediaPlaying: false))
        XCTAssertFalse(shouldIdleLock(idle: 999, limit: 60, mediaPlaying: true))
        XCTAssertTrue(isMediaAssertion(type: "NoIdleSleepAssertion", name: "Playing audio"))
        XCTAssertTrue(isMediaAssertion(type: "PreventUserIdleDisplaySleep", name: "x"))
        XCTAssertFalse(isMediaAssertion(type: "NoIdleSleepAssertion", name: "Download in progress"))
    }

    func testFeed() throws {
        func feed(_ url: String, _ v: String = "159.0.8154.59") -> Data {
            Data(#"{"channels":{"Stable":{"version":"\#(v)","downloads":{"chrome":[{"platform":"mac-x64","url":"\#(url)"}]}}}}"#.utf8)
        }
        XCTAssertEqual(try parseEngineFeed(feed("https://storage.googleapis.com/a.zip"), platform: "mac-x64").version, "159.0.8154.59")
        XCTAssertThrowsError(try parseEngineFeed(feed("https://evil.example/a.zip"), platform: "mac-x64"))
        XCTAssertThrowsError(try parseEngineFeed(feed("https://storage.googleapis.com/a.zip", "../../x"), platform: "mac-x64"))
        XCTAssertTrue(isNewer("160.0.1.2", than: "159.9.9.9"))
        XCTAssertFalse(isNewer("159.0.8154.59", than: "159.0.8154.59"))
        XCTAssertTrue(isNewer("159.0.8154.100", than: "159.0.8154.59"))
    }

    func testFrames() {
        var r = FrameReader()
        let d = frame(["type": "a"]) + frame(["type": "b"])
        XCTAssertEqual(r.feed(d.prefix(7))?.count, 0)
        XCTAssertEqual(r.feed(d.dropFirst(7))?.compactMap { $0["type"] as? String }, ["a", "b"])
        XCTAssertNil(r.feed(Data([255, 255, 255, 255])))
    }

    func testLockoutWaitFromSettings() {
        var l = Lockout()
        l.wait = 900
        for _ in 0..<10 { l.fail(now: 0) }
        XCTAssertEqual(l.remaining(now: 600), 300)
        XCTAssertEqual(l.remaining(now: 900), 0)
    }

    func testConfigStaysInsideVolume() {
        let c = EngineConfig(mount: "/m", extensions: "/x", battery: false)
        XCTAssertTrue(c.arguments.contains("--user-data-dir=/m/Data"))
        XCTAssertTrue(c.arguments.contains("--disk-cache-dir=/m/Cache"))
        XCTAssertFalse(c.arguments.contains { $0.contains("http") })
        XCTAssertTrue(c.arguments.contains("--silent-debugger-extension-api"))
        XCTAssertFalse(c.arguments.contains { $0.contains("NtpSimplificationBookmarkBar") }, "the engine's own bar must stay switchable to hidden")
        XCTAssertEqual((c.preferences["bookmark_bar"] as? [String: Any])?["visibility_state"] as? Int, 2)
        XCTAssertEqual((c.firstPreferences["extensions"] as? [String: Any])?["pinned_extensions"] as? [String], [])
        XCTAssertEqual(c.arguments.first { $0.hasPrefix("--load-extension=") }, "--load-extension=/x/core,/x/theme")
        for d in [c.preferences, c.firstPreferences, c.localState] { XCTAssertTrue(JSONSerialization.isValidJSONObject(d)) }
        // Dark websites: the engine's own dark rendering only when the setting was on at start.
        XCTAssertTrue(c.arguments.contains("--force-dark-mode"))
        XCTAssertTrue(c.arguments.contains { $0.hasPrefix("--enable-features=WebContentsForceDark") })
        let light = EngineConfig(mount: "/m", extensions: "/x", battery: false, dark: false)
        XCTAssertFalse(light.arguments.contains { $0.contains("ForceDark") || $0 == "--force-dark-mode" })
        XCTAssertEqual(c.historyDatabases.first, "/m/Data/Default/History")
        XCTAssertTrue(c.historyDatabases.allSatisfy { $0.hasPrefix("/m/") }, "compaction stays inside the volume")
        let m = deepMerge(["a": ["b": 1, "c": 2]], ["a": ["b": 3]])
        XCTAssertEqual(m["a"] as? [String: Int], ["b": 3, "c": 2])
    }

    func testAttachedImages() {
        func list(_ images: String) -> String {
            """
            hdiutil: warning
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>images</key><array>\(images)</array></dict></plist>
            """
        }
        func image(_ path: String, _ devices: [String]) -> String {
            "<dict><key>image-path</key><string>\(path)</string><key>system-entities</key><array>"
                + devices.map { "<dict><key>dev-entry</key><string>\($0)</string></dict>" }.joined() + "</array></dict>"
        }
        let school = image("/Users/a/Library/Application Support/Cove/school.sparsebundle", ["/dev/disk5s1", "/dev/disk4", "/dev/disk5", "/dev/disk4s1"])
        let other = image("/Users/a/Downloads/Cove.dmg", ["/dev/disk6"])
        XCTAssertEqual(DiskImages.devices(info: list(other + school)), ["/dev/disk4", "/dev/disk5"])
        XCTAssertEqual(DiskImages.devices(info: list(other)), [])
        XCTAssertNil(DiskImages.devices(info: "hdiutil: info failed"))
        XCTAssertNil(DiskImages.devices(info: list(image("/Users/a/Library/Application Support/Cove/school.sparsebundle", []))))
    }
}
