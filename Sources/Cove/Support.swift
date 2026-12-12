import Foundation
import CoveCore

enum Paths {
    static let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Cove")
    static let mount = support.appendingPathComponent(".mnt")
    static let engines = support.appendingPathComponent("Engine")
    static let settings = support.appendingPathComponent("settings.json")
    static let lockout = support.appendingPathComponent("lockout.json")
    static let log = support.appendingPathComponent("cove.log")
    static let resources = Bundle.main.resourceURL!
    static let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
    /// Cove 1.0 kept two profiles. The personal one is the only profile now; the school one is left alone until removed in settings.
    static let image = support.appendingPathComponent("personal.sparsebundle")
    static let touchID = support.appendingPathComponent("personal.touchid")
    static let oldSchool = support.appendingPathComponent("school.sparsebundle")
    static let oldSchoolTouchID = support.appendingPathComponent("school.touchid")

    static func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let noIndex = support.appendingPathComponent(".metadata_never_index")
        if !fm.fileExists(atPath: noIndex.path) { fm.createFile(atPath: noIndex.path, contents: nil) }
    }
}

/// Event names only. Never pass a URL, page title or password to this.
func log(_ event: String) {
    let line = Data("\(ISO8601DateFormatter().string(from: Date())) \(event)\n".utf8)
    if let size = try? FileManager.default.attributesOfItem(atPath: Paths.log.path)[.size] as? Int, size > 200_000 {
        try? FileManager.default.removeItem(at: Paths.log)
    }
    if let h = try? FileHandle(forWritingTo: Paths.log) {
        h.seekToEndOfFile()
        h.write(line)
        try? h.close()
    } else {
        FileManager.default.createFile(atPath: Paths.log.path, contents: line, attributes: [.posixPermissions: 0o600])
    }
}

func loadJSON<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
}

func saveJSON<T: Encodable>(_ value: T, _ url: URL) {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    do { try e.encode(value).write(to: url, options: .atomic) } catch { log("could not save \(url.lastPathComponent)") }
}
