import Foundation
import LauncherCore

/// MVP 0.11.0 plan items 10 to 12 (#137 to #140, #144): ZIP reader speed, check gaps, and the env-gated real zip.

/// Deflate zip built with the system tool (test fixture only). Each file's name and bytes.
private func systemZip(_ files: [(String, Data)]) -> Data? {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cc-zr-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    guard (try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil else { return nil }
    for (n, d) in files { guard (try? d.write(to: tmp.appendingPathComponent(n))) != nil else { return nil } }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); p.currentDirectoryURL = tmp
    p.arguments = ["-q", "-X", "out.zip"] + files.map { $0.0 }
    guard (try? p.run()) != nil else { return nil }
    p.waitUntilExit()
    return FileManager.default.contents(atPath: tmp.appendingPathComponent("out.zip").path)
}

/// Offsets of the central directory records (signature 0x02014b50).
private func centralOffsets(_ d: Data) -> [Int] {
    var out: [Int] = [], i = 0
    while i + 4 <= d.count {
        if d[i] == 0x50, d[i + 1] == 0x4b, d[i + 2] == 0x01, d[i + 3] == 0x02 { out.append(i) }
        i += 1
    }
    return out
}

private func setU32(_ d: inout Data, _ at: Int, _ v: UInt32) {
    for k in 0..<4 { d[d.startIndex + at + k] = UInt8((v >> (8 * UInt32(k))) & 0xff) }
}
private func getU32(_ d: Data, _ at: Int) -> UInt32 {
    (0..<4).reduce(UInt32(0)) { $0 | UInt32(d[d.startIndex + at + $1]) << (8 * UInt32($1)) }
}

private func expectZip(_ name: String, _ data: Data, _ expected: ZipError, limits: ZipLimits = ZipLimits(), readAll: Bool = false) {
    do {
        let z = try ZipArchive(data: data, limits: limits)
        if readAll { for e in z.entries { _ = try z.read(e) } }
        check(name, false, "no error")
    } catch let e as ZipError { check(name, e == expected, "got \(e)") }
    catch { check(name, false, "wrong error type \(error)") }
}

func runZipReaderChecks() {
    // #137: crc32 vectors and speed
    check("crc32: known vectors", ZipArchive.crc32(Data("123456789".utf8)) == 0xCBF43926 && ZipArchive.crc32(Data()) == 0
          && ZipArchive.crc32(Data("a".utf8)) == 0xE8B7BE43 && ZipArchive.crc32(Data("The quick brown fox jumps over the lazy dog".utf8)) == 0x414FA339)
    do {
        // Longer than one 8-byte stride, odd lengths and a slice that does not start at index 0 must agree with the byte-wise result.
        let src = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        func reference(_ d: Data) -> UInt32 {
            var table = [UInt32](repeating: 0, count: 256)
            for i in 0..<256 { var c = UInt32(i); for _ in 0..<8 { c = (c & 1) == 1 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }; table[i] = c }
            var c: UInt32 = 0xffff_ffff
            for b in d { c = table[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
            return ~c
        }
        var ok = true
        for n in [1, 7, 8, 9, 15, 16, 17, 63, 64, 999, 1000] { if ZipArchive.crc32(src.prefix(n)) != reference(src.prefix(n)) { ok = false } }
        ok = ok && ZipArchive.crc32(src.suffix(500)) == reference(src.suffix(500))
        check("crc32: agrees with the byte-wise result for odd lengths and slices", ok)
    }
    do {
        let big = Data(repeating: 0xA5, count: 40 << 20)
        let t0 = Date()
        _ = ZipArchive.crc32(big)
        let s = Date().timeIntervalSince(t0)
        check("crc32: 40 MiB in under 0.3 s in a debug build (was 0.39 s, now about 0.10 s)", s < 0.3, "\(s) s")
    }

    guard let deflated = systemZip([("a.bin", Data((0..<30_000).map { UInt8($0 % 11) })), ("b.bin", Data((0..<30_000).map { UInt8($0 % 11) }))]) else {
        check("zip reader: system zip fixture", false, "/usr/bin/zip unavailable?"); return
    }
    let cds = centralOffsets(deflated)
    check("zip reader: fixture has two deflate entries", cds.count == 2 && (try? ZipArchive(data: deflated))?.entries.allSatisfy { $0.method == 8 } == true)
    guard cds.count == 2 else { return }

    // #138: a deflate stream that expands past its declared size
    do {
        var d = deflated
        let declared = getU32(d, cds[0] + 24)
        setU32(&d, cds[0] + 24, declared / 2)
        expectZip("zip reader: deflate stream expanding past its declared size", d, .inflateFailed, readAll: true)
    }
    // #139: two entries whose local records overlap
    do {
        var d = deflated
        setU32(&d, cds[1] + 42, getU32(d, cds[0] + 42))
        expectZip("zip reader: overlapping local offsets rejected", d, .malformed)
    }
    // an offset that lands inside another entry's data, not at its start, overlaps too
    do {
        var d = deflated
        setU32(&d, cds[1] + 42, getU32(d, cds[0] + 42) + 40)
        expectZip("zip reader: an offset inside another entry's data is rejected", d, .malformed)
    }
    // #140: sizes each under the per-entry limit that add up past the total limit
    do {
        var d = deflated
        setU32(&d, cds[0] + 24, 30 << 20); setU32(&d, cds[1] + 24, 30 << 20)
        expectZip("zip reader: total declared bytes past the limit", d, .tooLarge)
        var tight = ZipLimits(); tight.maxTotalBytes = 40_000
        expectZip("zip reader: total-bytes limit is configurable", deflated, .tooLarge, limits: tight)
    }
    check("zip reader: the untouched fixture still reads", (try? ZipArchive(data: deflated)).map { z in z.entries.allSatisfy { (try? z.read($0)) != nil } } == true)
}

/// Env-gated (#144): the real server patch, no game bundle needed. SKIP without CORECHECKS_REAL_PATCH_ZIP.
func runRealZipChecks() {
    guard let path = ProcessInfo.processInfo.environment["CORECHECKS_REAL_PATCH_ZIP"] else {
        print("SKIP  real zip (set CORECHECKS_REAL_PATCH_ZIP)"); return
    }
    guard let data = FileManager.default.contents(atPath: path), let zip = try? ZipArchive(data: data) else { check("real zip: opens with the shipping reader", false); return }
    check("real zip: every entry reads with a matching CRC", zip.entries.allSatisfy { $0.isDirectory || (try? zip.read($0)) != nil })
    guard let verified = try? ClientPatch.verify(zip: data) else { check("real zip: verifies with the shipping verifier", false); return }
    let listed = Set(verified.files.map(\.path))
    let onDisk = Set(zip.entries.filter { !$0.isDirectory && $0.name != "PATCHDATA.M2H" }.map { $0.name.components(separatedBy: ".app/Contents/").last ?? $0.name })
    check("real zip: the files verify() returns are exactly the entries the zip carries", listed == onDisk, "\(listed.symmetricDifference(onDisk))")
    check("real zip: no entry outside the app's Contents", zip.entries.allSatisfy { $0.name == "PATCHDATA.M2H" || $0.name.contains(".app/Contents/") || $0.isDirectory })
}
