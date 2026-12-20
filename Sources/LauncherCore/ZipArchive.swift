import Foundation
import Compression

public enum ZipError: Error, Equatable, Sendable { case malformed, unsupported, tooLarge, crcMismatch, inflateFailed }

public struct ZipLimits: Sendable {
    public var maxEntries = 64
    public var maxEntryBytes = 40 << 20
    public var maxTotalBytes = 50 << 20
    public var maxArchiveBytes = 50 << 20
    public init() {}
}

public struct ZipEntry: Equatable, Sendable {
    public let name: String
    public let method: UInt16
    public let crc32: UInt32
    public let compressedSize: Int
    public let size: Int
    public let offset: Int
    /// Unix mode from the central directory when the archive was made on Unix; nil otherwise.
    public let unixMode: UInt32?
    public var isDirectory: Bool { name.hasSuffix("/") }
}

/// Read-only ZIP reader for small, untrusted archives. Supports stored and deflate only; rejects
/// encryption, ZIP64 and multi-disk archives. Sizes are checked against `ZipLimits` before anything is allocated.
public struct ZipArchive: Sendable {
    public let entries: [ZipEntry]
    private let data: Data

    public init(data input: Data, limits: ZipLimits = ZipLimits()) throws {
        guard input.count >= 22, input.count <= limits.maxArchiveBytes else { throw input.count < 22 ? ZipError.malformed : .tooLarge }
        let d = Data(input)  // re-based at index 0
        func u16(_ o: Int) throws -> Int { guard o >= 0, o + 2 <= d.count else { throw ZipError.malformed }; return Int(d[o]) | Int(d[o + 1]) << 8 }
        func u32(_ o: Int) throws -> UInt32 { guard o >= 0, o + 4 <= d.count else { throw ZipError.malformed }; return UInt32(try u16(o)) | UInt32(try u16(o + 2)) << 16 }
        var eocd = -1
        var i = d.count - 22
        while i >= max(0, d.count - 22 - 65_535) { if try u32(i) == 0x06054b50 { eocd = i; break }; i -= 1 }
        guard eocd >= 0 else { throw ZipError.malformed }
        guard try u16(eocd + 4) == 0, try u16(eocd + 6) == 0 else { throw ZipError.unsupported }
        guard eocd + 22 + (try u16(eocd + 20)) == d.count else { throw ZipError.malformed }
        guard try u16(eocd + 8) == (try u16(eocd + 10)) else { throw ZipError.malformed }
        let count = try u16(eocd + 10), cdSize = try u32(eocd + 12), cdOff = try u32(eocd + 16)
        guard count != 0xffff, cdSize != 0xffff_ffff, cdOff != 0xffff_ffff else { throw ZipError.unsupported }
        guard count <= limits.maxEntries else { throw ZipError.tooLarge }
        var pos = Int(cdOff), total = 0, list: [ZipEntry] = []
        guard Int(cdOff) + Int(cdSize) <= eocd else { throw ZipError.malformed }
        for _ in 0..<count {
            guard try u32(pos) == 0x02014b50 else { throw ZipError.malformed }
            let madeBy = try u16(pos + 4), flags = try u16(pos + 8), method = try u16(pos + 10)
            let crc = try u32(pos + 16), csize = Int(try u32(pos + 20)), size = Int(try u32(pos + 24))
            let nlen = try u16(pos + 28), xlen = try u16(pos + 30), clen = try u16(pos + 32)
            let attr = try u32(pos + 38), off = Int(try u32(pos + 42))
            guard flags & 1 == 0 else { throw ZipError.unsupported }
            guard method == 0 || method == 8 else { throw ZipError.unsupported }
            guard size <= limits.maxEntryBytes, csize <= limits.maxEntryBytes else { throw ZipError.tooLarge }
            total += size
            guard total <= limits.maxTotalBytes else { throw ZipError.tooLarge }
            guard pos + 46 + nlen <= d.count, let name = String(data: d[(pos + 46)..<(pos + 46 + nlen)], encoding: .utf8) else { throw ZipError.malformed }
            list.append(ZipEntry(name: name, method: UInt16(method), crc32: crc, compressedSize: csize, size: size, offset: off,
                                 unixMode: ((madeBy >> 8) == 3 || (madeBy >> 8) == 19) ? attr >> 16 : nil))
            pos += 46 + nlen + xlen + clen
            guard pos <= Int(cdOff) + Int(cdSize) else { throw ZipError.malformed }
        }
        // Each entry's local record (header, name, extra, data) must lie inside the file before the central directory
        // and must not overlap another's: two entries sharing bytes is never a legitimate archive (#139).
        var spans: [(start: Int, end: Int)] = []
        for e in list {
            guard e.offset >= 0, e.offset + 30 <= Int(cdOff), try u32(e.offset) == 0x04034b50 else { throw ZipError.malformed }
            let end = e.offset + 30 + (try u16(e.offset + 26)) + (try u16(e.offset + 28)) + e.compressedSize
            guard end <= Int(cdOff) else { throw ZipError.malformed }
            spans.append((e.offset, end))
        }
        spans.sort { $0.start < $1.start }
        for (a, b) in zip(spans, spans.dropFirst()) where b.start < a.end { throw ZipError.malformed }
        entries = list
        data = d
    }

    public func read(_ e: ZipEntry) throws -> Data {
        func u16(_ o: Int) throws -> Int { guard o >= 0, o + 2 <= data.count else { throw ZipError.malformed }; return Int(data[o]) | Int(data[o + 1]) << 8 }
        guard e.offset + 30 <= data.count, try u16(e.offset) == 0x4b50, try u16(e.offset + 2) == 0x0403 else { throw ZipError.malformed }
        let start = e.offset + 30 + (try u16(e.offset + 26)) + (try u16(e.offset + 28))
        guard start >= 0, start + e.compressedSize <= data.count else { throw ZipError.malformed }
        let raw = data[start..<(start + e.compressedSize)]
        let out: Data
        if e.method == 0 {
            guard e.compressedSize == e.size else { throw ZipError.malformed }
            out = Data(raw)
        } else {
            out = try Self.inflate(Data(raw), size: e.size)
        }
        guard Self.crc32(out) == e.crc32 else { throw ZipError.crcMismatch }
        return out
    }

    /// Raw DEFLATE (Apple's `COMPRESSION_ZLIB`) into a buffer of exactly the declared size plus one byte, so a
    /// stream that expands past its declared size fails instead of growing.
    static func inflate(_ src: Data, size: Int) throws -> Data {
        if size == 0 { return Data() }
        guard !src.isEmpty else { throw ZipError.malformed }
        var out = [UInt8](repeating: 0, count: size + 1)
        let n = src.withUnsafeBytes { s in
            out.withUnsafeMutableBytes { d in
                compression_decode_buffer(d.bindMemory(to: UInt8.self).baseAddress!, size + 1,
                                          s.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == size else { throw ZipError.inflateFailed }
        return Data(out[0..<size])
    }

    /// CRC-32 (IEEE), slicing-by-8 over an unsafe buffer: the plain byte loop was slow on a 40 MiB archive in debug builds (#137).
    public static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xffff_ffff
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            var i = 0
            tables.withUnsafeBufferPointer { t in
                while i + 8 <= n {
                    let lo = c ^ (UInt32(p[i]) | UInt32(p[i + 1]) << 8 | UInt32(p[i + 2]) << 16 | UInt32(p[i + 3]) << 24)
                    c = t[7 * 256 + Int(lo & 0xff)] ^ t[6 * 256 + Int((lo >> 8) & 0xff)]
                        ^ t[5 * 256 + Int((lo >> 16) & 0xff)] ^ t[4 * 256 + Int(lo >> 24)]
                        ^ t[3 * 256 + Int(p[i + 4])] ^ t[2 * 256 + Int(p[i + 5])]
                        ^ t[1 * 256 + Int(p[i + 6])] ^ t[Int(p[i + 7])]
                    i += 8
                }
                while i < n { c = t[Int((c ^ UInt32(p[i])) & 0xff)] ^ (c >> 8); i += 1 }
            }
        }
        return ~c
    }
    /// Eight 256-entry tables laid out one after the other: table k maps a byte that is k positions further from the end.
    private static let tables: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 8 * 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) == 1 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }
            t[i] = c
        }
        for i in 0..<256 { for k in 1..<8 { let prev = t[(k - 1) * 256 + i]; t[k * 256 + i] = t[Int(prev & 0xff)] ^ (prev >> 8) } }
        return t
    }()
}
