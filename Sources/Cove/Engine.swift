import AppKit
import CryptoKit
import CoveCore

/// Downloads, rebrands, configures and starts the browser engine.
enum Engine {
    static let bundleID = "app.cove.engine"
    private static let feed = URL(string: "https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json")!
    private static let realExecutable = "Google Chrome for Testing"

    /// Installed versions, newest first.
    static var versions: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: Paths.engines.path)) ?? [])
            .filter { $0.first?.isNumber == true && !$0.hasSuffix(".partial") }
            .sorted { isNewer($0, than: $1) }
    }
    /// Every running engine, including one this launcher did not start.
    static var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) }
    /// Reads the engine's large files once while the lock screen is up, so the launch after the password finds them
    /// in memory. Nothing secret is involved: the engine lives outside the encrypted volume.
    private static var warmed = Date.distantPast
    /// `locked` is asked on the main thread before each file: once Cove is unlocked again the reads stop, so they never
    /// compete with a running engine (a panic hides every window in well under 300 ms only with the disk quiet).
    static func prewarm(while locked: @escaping () -> Bool) {
        guard Date().timeIntervalSince(warmed) > 600, let version = versions.first else { return }
        warmed = Date()
        let root = app(version).appendingPathComponent("Contents")
        // Background priority, after the lock has finished: the disk reads never compete with the engine quitting
        // or the volume closing.
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 10) {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
            while DispatchQueue.main.sync(execute: locked), let url = files?.nextObject() as? URL {
                guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true,
                      (v.fileSize ?? 0) > 1 << 20, let h = try? FileHandle(forReadingFrom: url) else { continue }
                // Each chunk is freed before the next is read, so the launcher never holds more than 8 MB.
                while autoreleasepool(invoking: { (try? h.read(upToCount: 8 << 20))?.isEmpty == false }) {}
                try? h.close()
            }
        }
    }

    static func app(_ version: String) -> URL { Paths.engines.appendingPathComponent("\(version)/Cove.app") }

    // MARK: Download and install

    /// The engine that ships inside Cove.app (Google's own zip, checked at build time), so setup needs no internet.
    /// `version.txt` holds "<version> <Google's MD5, base64>".
    private static var bundled: (version: String, md5: String, zip: URL)? {
        let dir = Paths.resources.appendingPathComponent("engine")
        let parts = ((try? String(contentsOf: dir.appendingPathComponent("version.txt"), encoding: .utf8)) ?? "").split(separator: " ")
        let zip = dir.appendingPathComponent("engine.zip")
        guard parts.count == 2, FileManager.default.fileExists(atPath: zip.path) else { return nil }
        return (String(parts[0]), String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines), zip)
    }

    /// Returns the version when a new one was installed. The engine inside Cove.app comes first; the internet only for a newer one.
    static func update(progress: @escaping (Double) -> Void) async throws -> String? {
        if let b = bundled, versions.first.map({ isNewer(b.version, than: $0) }) ?? true {
            log("engine from the app \(b.version)")
            return try await install(b.version) { work in
                let zip = work.appendingPathComponent("engine.zip")
                try FileManager.default.copyItem(at: b.zip, to: zip)
                guard md5(zip) == b.md5 else { throw CoveError("The engine inside Cove is damaged. Download Cove again.") }
                return zip
            }
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let data = try await session.data(from: feed).0
        let release: EngineRelease
        do { release = try parseEngineFeed(data, platform: "mac-x64") } catch {
            // Usually a sign-in page or a network filter answered instead of Google.
            throw CoveError("Cove could not reach the engine update list. A network filter, VPN or Wi-Fi sign-in page may be in the way.")
        }
        if let have = versions.first, !isNewer(release.version, than: have) { return nil }
        log("engine download \(release.version)")
        return try await install(release.version) { work in
            let zip = work.appendingPathComponent("engine.zip")
            let response = try await Downloader(progress: progress).download(release.url, to: zip)
            try verify(zip, response)
            return zip
        }
    }

    /// Unpacks, rebrands and signs one engine zip, which `fetch` puts in the work folder.
    private static func install(_ version: String, _ fetch: (URL) async throws -> URL) async throws -> String {
        let fm = FileManager.default
        let work = Paths.engines.appendingPathComponent("\(version).partial")
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let zip = try await fetch(work)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path]).status == 0 else { throw CoveError("The engine download was damaged") }
        try fm.removeItem(at: zip)
        guard let folder = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).first(where: \.hasDirectoryPath),
              let original = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" })
        else { throw CoveError("The engine download had no app in it") }

        let ready = work.appendingPathComponent("ready")
        try fm.createDirectory(at: ready, withIntermediateDirectories: true)
        let cove = ready.appendingPathComponent("Cove.app")
        try fm.moveItem(at: original, to: cove)
        try rebrandApp(cove)
        try fm.moveItem(at: ready, to: Paths.engines.appendingPathComponent(version))
        log("engine ready \(version)")
        return version
    }

    private static func md5(_ file: URL) -> String? {
        (try? Data(contentsOf: file, options: .mappedIfSafe)).map { Data(Insecure.MD5.hash(data: $0)).base64EncodedString() }
    }

    /// Google publishes an MD5 with each file. It catches a damaged download; HTTPS is what proves the source.
    /// Chrome for Testing has no Developer ID signature to check, so a download without the MD5 is refused.
    private static func verify(_ file: URL, _ response: HTTPURLResponse) throws {
        guard response.statusCode == 200 else { throw CoveError("The engine server answered \(response.statusCode)") }
        guard let header = response.value(forHTTPHeaderField: "x-goog-hash"), let r = header.range(of: "md5=") else {
            throw CoveError("The engine download came without Google's checksum, so Cove did not install it")
        }
        let expected = String(header[r.upperBound...].prefix { $0 != "," })
        guard md5(file) == expected else { throw CoveError("The engine download was damaged") }
    }

    /// Deleted history stays readable in a database file until the file is rewritten; VACUUM rewrites it.
    /// Only with the engine gone.
    static func compact(_ databases: [String]) {
        for db in databases where FileManager.default.fileExists(atPath: db) {
            if run("/usr/bin/sqlite3", [db, "VACUUM;"]).status != 0 { log("compact failed") }
        }
    }

    /// Called with no engine running. Keeps only the newest.
    static func removeOldVersions() {
        for v in versions.dropFirst() { try? FileManager.default.removeItem(at: Paths.engines.appendingPathComponent(v)) }
    }

    // MARK: Rebrand

    private static func rebrandApp(_ app: URL) throws {
        let fm = FileManager.default
        let contents = app.appendingPathComponent("Contents")
        guard fm.fileExists(atPath: contents.appendingPathComponent("MacOS/\(realExecutable)").path) else {
            throw CoveError("The engine layout changed")
        }

        try editPlist(contents.appendingPathComponent("Info.plist")) { p in
            p["CFBundleName"] = "Cove"
            p["CFBundleDisplayName"] = "Cove"
            p["CFBundleIdentifier"] = bundleID
            p["CFBundleExecutable"] = "Cove"
            p["CFBundleIconFile"] = "app.icns"
            // No links, files or Handoff from outside: those would open or announce pages outside Cove's control.
            for key in ["CFBundleIconName", "CFBundleURLTypes", "CFBundleDocumentTypes", "NSUserActivityTypes", "LSHasLocalizedDisplayName"] {
                p[key] = nil
            }
            for (k, v) in p where k.hasSuffix("UsageDescription") { p[k] = rebrand(v as? String ?? "") }
        }
        let resources = contents.appendingPathComponent("Resources")
        for dir in try fm.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil) where dir.pathExtension == "lproj" {
            try editPlist(dir.appendingPathComponent("InfoPlist.strings")) { p in
                for (k, v) in p { if let s = v as? String { p[k] = rebrand(s) } }
            }
        }
        let icon = resources.appendingPathComponent("app.icns")
        try? fm.removeItem(at: icon)
        try fm.copyItem(at: Paths.resources.appendingPathComponent("AppIcon.icns"), to: icon)

        // The stub refuses to start unless the launcher asked, so clicking a pinned Dock icon can never
        // open a browser that writes outside the encrypted volume.
        try fm.copyItem(at: Paths.helpers.appendingPathComponent("engine-stub"), to: contents.appendingPathComponent("MacOS/Cove"))

        guard let walker = fm.enumerator(at: contents.appendingPathComponent("Frameworks"), includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            throw CoveError("The engine layout changed")
        }
        var texts = 0, images = 0
        for case let url as URL in walker {
            if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { continue }
            switch url.lastPathComponent {
            case "locale.pak":
                var pak = try Pak(Data(contentsOf: url))
                pak.rebrandStrings()
                try pak.serialized().write(to: url)
                texts += 1
            case "chrome_100_percent.pak", "chrome_200_percent.pak", "resources.pak":
                var pak = try Pak(Data(contentsOf: url))
                images += pak.rebrandImages(sha256: { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }, logo: logoPNG)
                try pak.serialized().write(to: url)
            case "Info.plist" where url.path.contains("/Helpers/"):
                try editPlist(url) { p in
                    for k in ["CFBundleName", "CFBundleDisplayName"] { if let s = p[k] as? String { p[k] = rebrand(s) } }
                    if let id = p["CFBundleIdentifier"] as? String {
                        p["CFBundleIdentifier"] = id.replacingOccurrences(of: "com.google.chrome.for.testing", with: bundleID)
                    }
                }
            default: break
            }
        }
        log("engine rebranded, \(texts) languages, \(images) images")
        guard texts > 0 else { throw CoveError("The engine layout changed") }

        run("/usr/bin/xattr", ["-cr", app.path])
        let sign = run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", app.path])
        guard sign.status == 0 else {
            log("engine signing failed: \(sign.output.suffix(300))")
            throw CoveError("The engine could not be signed")
        }
    }

    private static func editPlist(_ url: URL, _ edit: (inout [String: Any]) -> Void) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard var p = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any] else {
            throw CoveError("The engine layout changed")
        }
        edit(&p)
        try PropertyListSerialization.data(fromPropertyList: p, format: .binary, options: 0).write(to: url)
    }

    private static func logoPNG(_ size: Int) -> Data {
        let px = abs(size)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        if size > 0, let logo = NSImage(contentsOf: Paths.resources.appendingPathComponent("logo.png")) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current?.imageInterpolation = .high
            logo.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep.representation(using: .png, properties: [:])!
    }

    // MARK: Start

    /// Returns true when this profile has never been opened before.
    /// first: a new profile. approve: the extensions Cove comes with changed since the profile was last set up, so they
    /// need the one-time approval below (a new profile, or an upgrade that brings another VPN).
    static func configure(_ c: EngineConfig) throws -> (first: Bool, approve: Bool) {
        let fm = FileManager.default
        let profile = c.userData + "/Default"
        for dir in [profile, c.downloads, c.userData + "/Avatars", c.userData + "/NativeMessagingHosts", c.userData + "/External Extensions"] {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try? fm.removeItem(atPath: c.temp)
        try fm.createDirectory(atPath: c.temp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        func write(_ object: [String: Any], _ path: String) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        func merge(_ path: String, _ new: [String: Any]) throws {
            var old: [String: Any] = [:]
            if let data = fm.contents(atPath: path) {
                // An unreadable file is left alone: overwriting it would lose the user's settings.
                guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return log("preferences unreadable") }
                old = o
            }
            try write(deepMerge(old, new), path)
        }
        let first = !fm.fileExists(atPath: profile + "/Preferences")
        try merge(profile + "/Preferences", first ? deepMerge(c.firstPreferences, c.preferences) : c.preferences)
        try merge(c.userData + "/Local State", c.localState)
        try write([
            "name": "app.cove.host", "description": "Cove", "type": "stdio",
            "path": Paths.helpers.appendingPathComponent("cove-host").path,
            "allowed_origins": ["chrome-extension://\(ExtensionID.core)/"],
        ], c.userData + "/NativeMessagingHosts/app.cove.host.json")
        for id in ExtensionID.store {
            try write(["external_update_url": "https://clients2.google.com/service/update2/crx"], c.userData + "/External Extensions/\(id).json")
        }
        // Without its file the engine uninstalls Cove 1.4's VPN at this start.
        try? fm.removeItem(atPath: c.userData + "/External Extensions/\(ExtensionID.oldVPN).json")
        // Chromium prefers this file over its built-in profile picture. Invisible, so there is no avatar in the toolbar.
        try logoPNG(-192).write(to: URL(fileURLWithPath: c.userData + "/Avatars/avatar_origami_cat.png"))
        UserDefaults.standard.setPersistentDomain(
            ["NSQuitAlwaysKeepsWindows": false, "ApplePersistenceIgnoreState": true, "NSRecentDocumentsLimit": 0], forName: bundleID)
        let approved = (try? String(contentsOfFile: approvalMarker(c), encoding: .utf8)) ?? ""
        return (first, first || approved != ExtensionID.store.joined(separator: ","))
    }

    private static func approvalMarker(_ c: EngineConfig) -> String { c.userData + "/Default/.cove-extensions" }

    /// First opening of a profile. Chromium keeps extensions that another program added switched off until
    /// someone approves them on its extensions page. This does that once, in a hidden window, for the two
    /// extensions Cove comes with, and allows Pie and the companion in private windows.
    static func approveExtensions(_ c: EngineConfig, version: String) throws {
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // --remote-debugging-pipe talks on descriptors 3 and 4, which no other program can reach.
        p.arguments = ["-c", "exec \"$0\" \"$@\" 3<&0 4>&1 </dev/null >/dev/null 2>&1",
                       app(version).appendingPathComponent("Contents/MacOS/\(realExecutable)").path]
            + c.arguments.filter { $0 != "--restore-last-session" } + ["--headless=new", "--remote-debugging-pipe", "--no-startup-window"]
        p.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": c.temp]) { $1 }
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        let watchdog = DispatchWorkItem { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 75, execute: watchdog)
        defer {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
            watchdog.cancel()
        }

        var id = 0, buffer = Data()
        func call(_ method: String, _ params: [String: Any] = [:], session: String? = nil) throws -> [String: Any] {
            id += 1
            var m: [String: Any] = ["id": id, "method": method, "params": params]
            m["sessionId"] = session
            try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: m) + [0])
            while true {
                while let end = buffer.firstIndex(of: 0) {
                    let reply = (try? JSONSerialization.jsonObject(with: Data(buffer[buffer.startIndex..<end]))) as? [String: Any]
                    buffer = Data(buffer[(end + 1)...])
                    if reply?["id"] as? Int == id { return reply?["result"] as? [String: Any] ?? [:] }
                }
                let more = output.fileHandleForReading.availableData
                guard !more.isEmpty else { throw CoveError("The engine stopped during profile setup") }
                buffer.append(more)
            }
        }
        func targets() throws -> [[String: Any]] { try call("Target.getTargets")["targetInfos"] as? [[String: Any]] ?? [] }
        // Chromium accepts a new tab extension without asking only if it is loaded before the profile's very first tab.
        for _ in 0..<50 where !(try targets().contains { ($0["url"] as? String ?? "").contains(ExtensionID.core) }) {
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let target = try call("Target.createTarget", ["url": "chrome://extensions/"])["targetId"] as? String,
              let session = try call("Target.attachToTarget", ["targetId": target, "flatten": true])["sessionId"] as? String
        else { throw CoveError("The extensions page did not open") }
        let script = """
            (async () => {
              const want = ['\(ExtensionID.core)', '\(ExtensionID.pie)', \(ExtensionID.vpns.map { "'\($0)'" }.joined(separator: ", "))];
              const list = await chrome.developerPrivate.getExtensionsInfo({ includeDisabled: true, includeTerminated: true });
              let ready = 0;
              for (const id of want) {
                const e = list.find(x => x.id === id);
                if (!e) continue;
                // The companion and the ad blocker also work in private windows; the VPNs do not need to.
                const wantPrivate = id === want[0] || id === want[1];
                if (wantPrivate && !e.incognitoAccess.isActive) {
                  await chrome.developerPrivate.updateExtensionConfiguration({ extensionId: id, incognitoAccess: true });
                } else if (e.state !== 'ENABLED') await chrome.management.setEnabled(id, true);
                else ready++;
              }
              return ready;
            })()
            """
        var ready = 0
        let count = 2 + ExtensionID.vpns.count
        for _ in 0..<45 where ready < count {
            Thread.sleep(forTimeInterval: 1)
            let r = try call("Runtime.evaluate", ["expression": script, "awaitPromise": true, "returnByValue": true, "userGesture": true], session: session)
            ready = (r["result"] as? [String: Any])?["value"] as? Int ?? ready
        }
        log("profile setup, \(ready) of \(count) extensions ready")
        if ready == count { try? ExtensionID.store.joined(separator: ",").write(toFile: approvalMarker(c), atomically: true, encoding: .utf8) }
        // The first real start restores what is open here, so leave a single new tab.
        for t in try targets() where t["type"] as? String == "page" && t["targetId"] as? String != target {
            _ = try call("Target.closeTarget", ["targetId": t["targetId"] ?? ""])
        }
        _ = try call("Page.navigate", ["url": "chrome://newtab/"], session: session)
        Thread.sleep(forTimeInterval: 0.5)
        _ = try? call("Browser.close")
        for _ in 0..<50 where p.isRunning { Thread.sleep(forTimeInterval: 0.1) }
    }

    @MainActor
    static func launch(_ c: EngineConfig, version: String) async throws -> NSRunningApplication {
        let o = NSWorkspace.OpenConfiguration()
        o.arguments = c.arguments
        o.environment = ["TMPDIR": c.temp, "COVE_LAUNCH": "1",
                         "COVE_SHELL": Paths.helpers.appendingPathComponent("libCoveShell.dylib").path,
                         "COVE_LOADER": Paths.helpers.appendingPathComponent("libCoveLoader.dylib").path]
        o.createsNewApplicationInstance = true
        o.allowsRunningApplicationSubstitution = false
        o.addsToRecentItems = false
        return try await NSWorkspace.shared.openApplication(at: app(version), configuration: o)
    }

    static func hasWindow(_ pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }
    }
}

private final class Downloader: NSObject, URLSessionDownloadDelegate {
    private let progress: (Double) -> Void
    private var target = URL(fileURLWithPath: "/")
    private var moveError: Error?
    private var done: CheckedContinuation<HTTPURLResponse, Error>?

    init(progress: @escaping (Double) -> Void) { self.progress = progress }

    func download(_ url: URL, to target: URL) async throws -> HTTPURLResponse {
        self.target = target
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation {
            done = $0
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do { try FileManager.default.moveItem(at: location, to: target) } catch { moveError = error }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error ?? moveError { done?.resume(throwing: e) }
        else if let r = task.response as? HTTPURLResponse { done?.resume(returning: r) }
        else { done?.resume(throwing: CoveError("No answer from the engine server")) }
        done = nil
    }
}
