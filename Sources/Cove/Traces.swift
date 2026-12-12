import Foundation
import SQLite3
import CoveCore

/// Removes what macOS itself records about the engine outside the encrypted volume.
enum Traces {
    static func purge() {
        let fm = FileManager.default
        let library = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let owners = [Engine.bundleID, "com.google.chrome.for.testing", "app.cove.launcher"]
        var dirs = ["Caches", "HTTPStorages", "WebKit", "Saved Application State", "Cookies",
                    "Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"]
            .map { library.appendingPathComponent($0) }
        for name in [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR] {
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            if confstr(name, &buf, buf.count) > 0 { dirs.append(URL(fileURLWithPath: String(cString: buf))) }
        }
        for dir in dirs {
            for item in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            where owners.contains(where: { item.lowercased().hasPrefix($0) }) {
                try? fm.removeItem(at: dir.appendingPathComponent(item))
            }
        }
        // Last used folders of open and save panels end up here.
        for owner in owners { UserDefaults.standard.removePersistentDomain(forName: owner) }
        purgeQuarantine(library.appendingPathComponent("Preferences/com.apple.LaunchServices.QuarantineEventsV2").path)
    }

    /// macOS keeps the address of every downloaded file in this database. Only rows made by the engine are removed.
    private static func purgeQuarantine(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return log("quarantine list not opened") }
        sqlite3_busy_timeout(db, 2000)
        let sql = """
            PRAGMA secure_delete=ON;
            DELETE FROM LSQuarantineEvent WHERE LSQuarantineAgentBundleIdentifier='\(Engine.bundleID)' OR LSQuarantineAgentName='Cove';
            VACUUM;
            PRAGMA wal_checkpoint(TRUNCATE);
            """
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK { log("quarantine list not cleaned") }
    }
}
