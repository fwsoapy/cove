import Foundation

public struct CoveError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Chromium resource pack, format version 5.
public struct Pak {
    public var encoding: UInt8
    public var resources: [(id: UInt16, data: Data)]
    public var aliases: [(id: UInt16, index: UInt16)]

    public init(encoding: UInt8, resources: [(id: UInt16, data: Data)], aliases: [(id: UInt16, index: UInt16)]) {
        self.encoding = encoding
        self.resources = resources
        self.aliases = aliases
    }

    public init(_ raw: Data) throws {
        let b = [UInt8](raw)
        func u16(_ o: Int) throws -> UInt16 {
            guard o >= 0, o + 2 <= b.count else { throw CoveError("Resource pack is truncated") }
            return UInt16(b[o]) | UInt16(b[o + 1]) << 8
        }
        func u32(_ o: Int) throws -> Int { Int(try u16(o)) | Int(try u16(o + 2)) << 16 }

        guard try u32(0) == 5 else { throw CoveError("Unknown resource pack version") }
        encoding = b[4]
        let count = Int(try u16(8)), aliasCount = Int(try u16(10))
        resources = []
        resources.reserveCapacity(count)
        for i in 0..<count {
            let at = 12 + 6 * i
            let start = try u32(at + 2), end = try u32(at + 8)
            guard start <= end, end <= b.count else { throw CoveError("Resource pack is damaged") }
            resources.append((try u16(at), Data(b[start..<end])))
        }
        aliases = []
        for i in 0..<aliasCount {
            let at = 12 + 6 * (count + 1) + 4 * i
            aliases.append((try u16(at), try u16(at + 2)))
        }
    }

    public func serialized() -> Data {
        var out = Data()
        func u16(_ v: Int) { out.append(UInt8(v & 255)); out.append(UInt8(v >> 8 & 255)) }
        func u32(_ v: Int) { u16(v & 0xffff); u16(v >> 16) }
        u32(5)
        out.append(contentsOf: [encoding, 0, 0, 0])
        u16(resources.count)
        u16(aliases.count)
        var offset = 12 + 6 * (resources.count + 1) + 4 * aliases.count
        for r in resources {
            u16(Int(r.id))
            u32(offset)
            offset += r.data.count
        }
        u16(0)
        u32(offset)
        for a in aliases { u16(Int(a.id)); u16(Int(a.index)) }
        for r in resources { out.append(r.data) }
        return out
    }
}

/// Replaces browser names with "Cove" but leaves the store, ChromeOS, hardware names and links alone.
public func rebrand(_ text: String) -> String {
    guard text.contains("Chrom") else { return text }
    var s = text
    let keep = ["Chrome Web Store", "ChromeOS Flex", "ChromeOS", "Chrome OS", "Chromebook", "Chromecast", "Chromebox"]
    for (i, k) in keep.enumerated() { s = s.replacingOccurrences(of: k, with: "\u{1}\(i)\u{2}") }
    for name in ["Google Chrome for Testing", "Chrome for Testing", "Google Chrome", "Chromium", "Chrome"] {
        s = s.replacingOccurrences(of: name, with: "Cove")
    }
    for (i, k) in keep.enumerated() { s = s.replacingOccurrences(of: "\u{1}\(i)\u{2}", with: k) }
    return s
}

extension Pak {
    /// Text packs (one per language).
    public mutating func rebrandStrings() {
        for i in resources.indices {
            if let s = String(data: resources[i].data, encoding: .utf8) {
                let new = rebrand(s)
                if new != s { resources[i].data = Data(new.utf8) }
            }
        }
    }

    /// Image packs. Returns how many images were replaced.
    public mutating func rebrandImages(sha256: (Data) -> String, logo: (Int) -> Data) -> Int {
        var n = 0
        for i in resources.indices where resources[i].data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            if let size = brandedImages[sha256(resources[i].data)] {
                resources[i].data = logo(size)
                n += 1
            }
        }
        return n
    }
}
