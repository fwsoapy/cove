import Foundation
import CoveCore

/// The profile: one AES-256 encrypted sparsebundle, mounted at a hidden place.
enum Vault {
    private static let hdiutil = DiskImages.hdiutil
    struct WrongPassword: Error {}

    static var exists: Bool { FileManager.default.fileExists(atPath: Paths.image.path) }

    static func create(password: String) throws {
        guard !exists else { throw CoveError("The profile already exists") }
        // Built under another name so that an interrupted setup never leaves half a profile behind.
        let temp = Paths.support.appendingPathComponent("new-personal.sparsebundle")
        try? FileManager.default.removeItem(at: temp)
        let r = run(hdiutil, ["create", "-size", "40g", "-type", "SPARSEBUNDLE", "-fs", "APFS", "-volname", "Cove",
                              "-encryption", "AES-256", "-stdinpass", "-quiet", temp.path], input: Data(password.utf8))
        guard r.status == 0 else {
            log("create failed \(r.status)")
            throw CoveError("Could not create the encrypted profile")
        }
        try FileManager.default.moveItem(at: temp, to: Paths.image)
    }

    static var isMounted: Bool {
        var s = statfs()
        guard statfs(Paths.mount.path, &s) == 0 else { return false }
        let at = withUnsafeBytes(of: &s.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return at.hasSuffix("/Cove/.mnt")
    }

    static func mount(password: String) throws {
        // macOS does not check the password of an image that is still attached.
        guard close() else { throw CoveError("The volume is still open. Restart the Mac.") }
        let r = run(hdiutil, ["attach", Paths.image.path, "-stdinpass", "-nobrowse", "-noautoopen", "-noverify", "-noautofsck",
                              "-owners", "on", "-mountpoint", Paths.mount.path], input: Data(password.utf8))
        guard r.status == 0, isMounted else {
            if r.output.localizedCaseInsensitiveContains("authentication") { throw WrongPassword() }
            log("mount failed \(r.status)")
            _ = close()
            throw CoveError("Could not open the profile")
        }
        FileManager.default.createFile(atPath: Paths.mount.appendingPathComponent(".metadata_never_index").path, contents: nil)
        // Needs admin rights on some systems. The marker file above already keeps Spotlight out, so this runs
        // beside the unlock instead of in front of it.
        DispatchQueue.global(qos: .utility).async { run("/usr/bin/mdutil", ["-i", "off", Paths.mount.path]) }
    }

    /// True once the image is detached, which also unmounts it.
    static func close() -> Bool {
        let closed = DiskImages.detachAll() && !isMounted
        if !closed { log("the volume did not close") }
        return closed
    }

    static func changePassword(old: String, new: String) throws {
        let r = run(hdiutil, ["chpass", "-oldstdinpass", "-newstdinpass", Paths.image.path],
                    input: Data(old.utf8) + [0] + Data(new.utf8) + [0])
        guard r.status == 0 else {
            log("chpass failed \(r.status)")
            if r.output.localizedCaseInsensitiveContains("authentication") { throw WrongPassword() }
            throw CoveError("Could not change the password")
        }
    }

    /// Deletes Cove 1.0's school profile. Only on request from settings, never on its own.
    static func removeOldSchool() throws {
        guard FileManager.default.fileExists(atPath: Paths.oldSchool.path) else { return }
        try FileManager.default.removeItem(at: Paths.oldSchool)
        try? FileManager.default.removeItem(at: Paths.oldSchoolTouchID)
    }
}
