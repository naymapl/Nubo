import Foundation

enum SFTPType {
    static let initPacket: UInt8 = 1, version: UInt8 = 2, open: UInt8 = 3, close: UInt8 = 4, read: UInt8 = 5,
               write: UInt8 = 6, lstat: UInt8 = 7, fstat: UInt8 = 8, setstat: UInt8 = 9, opendir: UInt8 = 11,
               readdir: UInt8 = 12, remove: UInt8 = 13, mkdir: UInt8 = 14, rmdir: UInt8 = 15, realpath: UInt8 = 16,
               stat: UInt8 = 17, rename: UInt8 = 18,
               status: UInt8 = 101, handle: UInt8 = 102, data: UInt8 = 103, name: UInt8 = 104, attrs: UInt8 = 105
}

enum SFTPOpen {
    static let read: UInt32 = 0x01, write: UInt32 = 0x02, append: UInt32 = 0x04, creat: UInt32 = 0x08, trunc: UInt32 = 0x10
}

enum SFTPStatus {
    static let ok: UInt32 = 0, eof: UInt32 = 1, noSuchFile: UInt32 = 2, permissionDenied: UInt32 = 3, failure: UInt32 = 4
}

struct SFTPAttrs {
    var size: UInt64?
    var uid: UInt32?
    var gid: UInt32?
    var permissions: UInt32?
    var atime: UInt32?
    var mtime: UInt32?

    static let ifmt: UInt32 = 0o170000, ifdir: UInt32 = 0o040000, iflnk: UInt32 = 0o120000

    var isDirectory: Bool { (permissions ?? 0) & Self.ifmt == Self.ifdir }
    var isSymlink: Bool { (permissions ?? 0) & Self.ifmt == Self.iflnk }
}

struct SFTPWriter {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func bytes(_ d: Data) { u32(UInt32(d.count)); data.append(d) }
    mutating func string(_ s: String) { bytes(Data(s.utf8)) }
    mutating func attrs(_ a: SFTPAttrs) {
        var flags: UInt32 = 0
        if a.size != nil { flags |= 0x1 }
        if a.uid != nil && a.gid != nil { flags |= 0x2 }
        if a.permissions != nil { flags |= 0x4 }
        if a.atime != nil && a.mtime != nil { flags |= 0x8 }
        u32(flags)
        if let s = a.size { u64(s) }
        if let u = a.uid, let g = a.gid { u32(u); u32(g) }
        if let p = a.permissions { u32(p) }
        if let at = a.atime, let mt = a.mtime { u32(at); u32(mt) }
    }
}

struct SFTPReader {
    let data: Data
    var pos: Int

    init(_ data: Data, pos: Int = 0) { self.data = data; self.pos = pos }

    enum Err: Error { case truncated }

    var remaining: Int { data.count - pos }

    mutating func u8() throws -> UInt8 {
        guard remaining >= 1 else { throw Err.truncated }
        defer { pos += 1 }
        return data[data.startIndex + pos]
    }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw Err.truncated }
        var v: UInt32 = 0
        for i in 0..<4 { v = (v << 8) | UInt32(data[data.startIndex + pos + i]) }
        pos += 4
        return v
    }

    mutating func u64() throws -> UInt64 {
        let hi = UInt64(try u32()), lo = UInt64(try u32())
        return (hi << 32) | lo
    }

    mutating func bytes() throws -> Data {
        let n = Int(try u32())
        guard remaining >= n else { throw Err.truncated }
        let start = data.startIndex + pos
        pos += n
        return data.subdata(in: start..<start + n)
    }

    mutating func string() throws -> String {
        let d = try bytes()
        return String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)
    }

    mutating func attrs() throws -> SFTPAttrs {
        var a = SFTPAttrs()
        let flags = try u32()
        if flags & 0x1 != 0 { a.size = try u64() }
        if flags & 0x2 != 0 { a.uid = try u32(); a.gid = try u32() }
        if flags & 0x4 != 0 { a.permissions = try u32() }
        if flags & 0x8 != 0 { a.atime = try u32(); a.mtime = try u32() }
        if flags & 0x8000_0000 != 0 {
            let count = try u32()
            for _ in 0..<count { _ = try bytes(); _ = try bytes() }
        }
        return a
    }
}

struct SFTPPacket {
    let type: UInt8
    let id: UInt32
    let payload: Data   // after type + id

    var reader: SFTPReader { SFTPReader(payload) }

    /// Status code + message if this is a STATUS packet.
    func status() -> (UInt32, String)? {
        guard type == SFTPType.status else { return nil }
        var r = reader
        guard let code = try? r.u32() else { return nil }
        let msg = (try? r.string()) ?? ""
        return (code, msg)
    }
}
