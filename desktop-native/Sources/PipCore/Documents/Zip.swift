import Foundation

/// Minimal ZIP reader and writer for Office Open XML files (.xlsx, .docx).
/// Unchanged entries are copied with their original compressed bytes. No ZIP64, no encryption.
struct ZipArchive {
    struct Entry {
        let name: String
        let method: UInt16
        let flags: UInt16
        let time: UInt16
        let date: UInt16
        let crc: UInt32
        let versionMade: UInt16
        let versionNeeded: UInt16
        let internalAttributes: UInt16
        let externalAttributes: UInt32
        let extra: [UInt8]
        let compressed: [UInt8]
        let size: Int
    }

    enum Failure: Error { case malformed, unsupported, checksum }

    private(set) var entries: [Entry]
    private var replaced: [String: [UInt8]] = [:]

    init(_ data: Data) throws {
        let b = [UInt8](data)
        func u16(_ p: Int) throws -> UInt16 {
            guard p + 2 <= b.count else { throw Failure.malformed }
            return UInt16(b[p]) | UInt16(b[p + 1]) << 8
        }
        func u32(_ p: Int) throws -> UInt32 {
            guard p + 4 <= b.count else { throw Failure.malformed }
            return UInt32(b[p]) | UInt32(b[p + 1]) << 8 | UInt32(b[p + 2]) << 16 | UInt32(b[p + 3]) << 24
        }
        // End of central directory: search back over a possible comment.
        var eocd: Int?
        var p = b.count - 22
        while p >= max(0, b.count - 22 - 65_535) {
            if try u32(p) == 0x0605_4b50 { eocd = p; break }
            p -= 1
        }
        guard let e = eocd else { throw Failure.malformed }
        let count = Int(try u16(e + 10))
        let cdOffset = Int(try u32(e + 16))
        guard count < 0xFFFF, cdOffset < 0xFFFF_FFFF, count <= 10_000 else { throw Failure.unsupported }
        var entries: [Entry] = []
        var q = cdOffset
        for _ in 0..<count {
            guard try u32(q) == 0x0201_4b50 else { throw Failure.malformed }
            let versionMade = try u16(q + 4), versionNeeded = try u16(q + 6)
            let flags = try u16(q + 8), method = try u16(q + 10)
            let time = try u16(q + 12), date = try u16(q + 14)
            let crc = try u32(q + 16)
            let csize = Int(try u32(q + 20)), usize = Int(try u32(q + 24))
            let nameLen = Int(try u16(q + 28)), extraLen = Int(try u16(q + 30)), commentLen = Int(try u16(q + 32))
            let internalAttributes = try u16(q + 36)
            let externalAttributes = try u32(q + 38)
            let local = Int(try u32(q + 42))
            guard flags & 0x1 == 0, csize < 0xFFFF_FFFF, usize < 0xFFFF_FFFF, usize <= 64 << 20,
                  method == 0 || method == 8 else { throw Failure.unsupported }
            guard q + 46 + nameLen <= b.count else { throw Failure.malformed }
            let name = String(decoding: b[(q + 46)..<(q + 46 + nameLen)], as: UTF8.self)
            let extra = Array(b[(q + 46 + nameLen)..<min(b.count, q + 46 + nameLen + extraLen)])
            guard try u32(local) == 0x0403_4b50 else { throw Failure.malformed }
            let start = local + 30 + Int(try u16(local + 26)) + Int(try u16(local + 28))
            guard start + csize <= b.count else { throw Failure.malformed }
            entries.append(Entry(name: name, method: method, flags: flags, time: time, date: date, crc: crc,
                                 versionMade: versionMade, versionNeeded: versionNeeded,
                                 internalAttributes: internalAttributes, externalAttributes: externalAttributes,
                                 extra: extra, compressed: Array(b[start..<(start + csize)]), size: usize))
            q += 46 + nameLen + extraLen + commentLen
        }
        self.entries = entries
    }

    var names: [String] { entries.map(\.name) }

    func contains(_ name: String) -> Bool { replaced[name] != nil || entries.contains { $0.name == name } }

    func read(_ name: String) throws -> [UInt8] {
        if let r = replaced[name] { return r }
        guard let e = entries.first(where: { $0.name == name }) else { throw Failure.malformed }
        let out: [UInt8]
        if e.method == 0 {
            out = e.compressed
        } else {
            guard e.size > 0 else { return [] }
            guard let d = try? (Data(e.compressed) as NSData).decompressed(using: .zlib) else { throw Failure.malformed }
            out = [UInt8](d as Data)
        }
        guard out.count == e.size, CRC32.checksum(out) == e.crc else { throw Failure.checksum }
        return out
    }

    mutating func write(_ name: String, _ bytes: [UInt8]) throws {
        guard entries.contains(where: { $0.name == name }) else { throw Failure.unsupported }
        replaced[name] = bytes
    }

    /// Serialize. Unchanged entries keep their compressed bytes, method, time and attributes.
    func data() throws -> Data {
        var out: [UInt8] = []
        var central: [UInt8] = []
        func put16(_ v: UInt16, _ a: inout [UInt8]) { a += [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func put32(_ v: UInt32, _ a: inout [UInt8]) {
            a += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]
        }
        for e in entries {
            var method = e.method, crc = e.crc, size = e.size, body = e.compressed
            if let new = replaced[e.name] {
                crc = CRC32.checksum(new)
                size = new.count
                if let d = try? (Data(new) as NSData).compressed(using: .zlib), new.count > 0 {
                    method = 8
                    body = [UInt8](d as Data)
                } else {
                    method = 0
                    body = new
                }
            }
            let name = Array(e.name.utf8)
            let offset = UInt32(out.count)
            let flags = e.flags & ~UInt16(0x0008)   // sizes are in the local header now
            put32(0x0403_4b50, &out)
            put16(e.versionNeeded, &out); put16(flags, &out); put16(method, &out)
            put16(e.time, &out); put16(e.date, &out); put32(crc, &out)
            put32(UInt32(body.count), &out); put32(UInt32(size), &out)
            put16(UInt16(name.count), &out); put16(0, &out)
            out += name
            out += body

            put32(0x0201_4b50, &central)
            put16(e.versionMade, &central); put16(e.versionNeeded, &central); put16(flags, &central)
            put16(method, &central); put16(e.time, &central); put16(e.date, &central); put32(crc, &central)
            put32(UInt32(body.count), &central); put32(UInt32(size), &central)
            put16(UInt16(name.count), &central); put16(UInt16(e.extra.count), &central); put16(0, &central)
            put16(0, &central); put16(e.internalAttributes, &central); put32(e.externalAttributes, &central)
            put32(offset, &central)
            central += name
            central += e.extra
        }
        let cdOffset = UInt32(out.count)
        out += central
        put32(0x0605_4b50, &out)
        put16(0, &out); put16(0, &out)
        put16(UInt16(entries.count), &out); put16(UInt16(entries.count), &out)
        put32(UInt32(central.count), &out); put32(cdOffset, &out)
        put16(0, &out)
        return Data(out)
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
