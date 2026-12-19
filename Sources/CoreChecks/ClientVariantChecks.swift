import Foundation
import LauncherCore

func makeStoredZip(_ files: [(name: String, data: Data, mode: UInt32?)]) -> Data {
    var out = Data(), central = Data()
    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
    func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * UInt32($0))) & 0xff) } }
    for f in files {
        let name = Data(f.name.utf8), crc = ZipArchive.crc32(f.data), off = out.count
        out += le32(0x04034b50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
        out += le32(crc) + le32(UInt32(f.data.count)) + le32(UInt32(f.data.count)) + le16(name.count) + le16(0)
        out += name + f.data
        central += le32(0x02014b50) + le16(f.mode == nil ? 20 : 0x031e) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
        central += le32(crc) + le32(UInt32(f.data.count)) + le32(UInt32(f.data.count))
        central += le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0)
        central += le32((f.mode ?? 0) << 16) + le32(UInt32(off)) + name
    }
    let cdOff = out.count
    out += central
    out += le32(0x06054b50) + le16(0) + le16(0) + le16(files.count) + le16(files.count)
    out += le32(UInt32(central.count)) + le32(UInt32(cdOff)) + le16(0)
    return out
}

func runClientVariantChecks() async {
    // MARK: Task 1 ZipArchive
    let hello = Data("hello world".utf8)
    let zip = makeStoredZip([("a/b.txt", hello, nil), ("dir/", Data(), nil)])
    do {
        let z = try ZipArchive(data: zip)
        check("zip: two entries", z.entries.count == 2)
        check("zip: stored entry reads back", (try? z.read(z.entries[0])) == hello)
        check("zip: directory flagged", z.entries[1].isDirectory)
    } catch { check("zip: opens stored archive", false, "\(error)") }
    func expectZipError(_ name: String, _ data: Data, limits: ZipLimits = ZipLimits()) {
        do { _ = try ZipArchive(data: data, limits: limits).entries.map { _ in () }; check(name, false, "no error") }
        catch is ZipError { check(name, true) } catch { check(name, false, "wrong error type") }
    }
    expectZipError("zip: empty data rejected", Data())
    expectZipError("zip: garbage rejected", Data(repeating: 0x41, count: 200))
    expectZipError("zip: truncated end record rejected", zip.prefix(zip.count - 30))
    func patched(_ off: Int, _ bytes: [UInt8]) -> Data { var d = zip; for (i, b) in bytes.enumerated() { d[d.startIndex + off + i] = b }; return d }
    let eocdAt = zip.count - 22, cdAt = Int(zip[zip.startIndex + eocdAt + 16]) | Int(zip[zip.startIndex + eocdAt + 17]) << 8
    expectZipError("zip: encrypted flag rejected", patched(cdAt + 8, [1, 0]))
    expectZipError("zip: unsupported method 12 rejected", patched(cdAt + 10, [12, 0]))
    expectZipError("zip: ZIP64 sentinel rejected", patched(eocdAt + 10, [0xff, 0xff]))
    expectZipError("zip: multi-disk end record rejected", patched(eocdAt + 4, [1, 0]))
    expectZipError("zip: directory past end rejected", patched(eocdAt + 16, [0xf0, 0xff, 0, 0]))
    expectZipError("zip: comment length mismatch rejected", patched(eocdAt + 20, [5, 0]))
    expectZipError("zip: entries-on-disk differs from total rejected", patched(eocdAt + 8, [1, 0]))
    if let z = try? ZipArchive(data: patched(cdAt + 42, [0xf0, 0xff, 0, 0])), z.entries.count > 0 { check("zip: local offset past end rejected on read", (try? z.read(z.entries[0])) == nil) }
    var tooMany = ZipLimits(); tooMany.maxEntries = 1
    expectZipError("zip: entry-count limit", zip, limits: tooMany)
    var small = ZipLimits(); small.maxArchiveBytes = 10
    expectZipError("zip: archive-size limit", zip, limits: small)
    var bad = zip; bad[bad.startIndex + 40] ^= 0xff  // flip a payload byte of entry 0
    if let z = try? ZipArchive(data: bad) { check("zip: crc mismatch detected", (try? z.read(z.entries[0])) == nil) }
    else { check("zip: crc mismatch detected", false, "archive failed to open") }
    // Deflate: build with the system zip tool (test fixture only).
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cc-zip-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let big = Data((0..<20_000).map { UInt8($0 % 7) })
    try? big.write(to: tmp.appendingPathComponent("big.bin"))
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); p.currentDirectoryURL = tmp
    p.arguments = ["-q", "-X", "out.zip", "big.bin"]
    if (try? p.run()) != nil { p.waitUntilExit() }
    if let d = FileManager.default.contents(atPath: tmp.appendingPathComponent("out.zip").path), let z = try? ZipArchive(data: d) {
        check("zip: deflate entry uses method 8", z.entries.first?.method == 8)
        check("zip: deflate entry reads back", (try? z.read(z.entries[0])) == big)
    } else { check("zip: deflate fixture built", false, "/usr/bin/zip unavailable?") }
    try? FileManager.default.removeItem(at: tmp)
    // MARK: Task 2 ClientPatch
    let app = "Pokemon Trading Card Game Online.app/Contents/"
    let dll = Data("dll".utf8), exe = Data("exe".utf8)
    func patchZip(m2h: String?, extra: [(String, Data)] = [], skip: String? = nil) -> Data {
        var files: [(name: String, data: Data, mode: UInt32?)] = []
        if let m2h { files.append(("PATCHDATA.M2H", Data(m2h.utf8), nil)) }
        for (n, d) in [(app + "Resources/Data/Managed/core.dll", dll), (app + "MacOS/Pokemon Trading Card Game Online", exe)] + extra where n != skip {
            files.append((n, d, nil))
        }
        return makeStoredZip(files)
    }
    let goodM2H = "N\(app)Resources/Data/Managed/core.dll\nN\(app)MacOS/Pokemon Trading Card Game Online\n"
    if let v = try? ClientPatch.verify(zip: patchZip(m2h: goodM2H)) {
        check("patch: two files", v.files.count == 2)
        check("patch: paths relative to Contents", Set(v.files.map(\.path)) == ["Resources/Data/Managed/core.dll", "MacOS/Pokemon Trading Card Game Online"])
        check("patch: MacOS file mode 755, others 644", v.files.first { $0.path.hasPrefix("MacOS/") }?.mode == 0o755 && v.files.first { $0.path.hasPrefix("Resources/") }?.mode == 0o644)
        check("patch: sha256 is 64 hex chars", v.zipSHA256.count == 64 && v.zipSHA256.allSatisfy { $0.isHexDigit })
    } else { check("patch: valid zip verifies", false) }
    func expectPatchError(_ name: String, _ zip: Data, _ expected: PatchError) {
        do { _ = try ClientPatch.verify(zip: zip); check(name, false, "no error") }
        catch let e as PatchError { check(name, e == expected, "got \(e)") } catch { check(name, false, "wrong error type") }
    }
    expectPatchError("patch: not a zip", Data("nope".utf8), .badArchive)
    expectPatchError("patch: missing PATCHDATA", patchZip(m2h: nil), .missingPatchData)
    expectPatchError("patch: bad op letter", patchZip(m2h: "D\(app)MacOS/x\n"), .badPatchData)
    expectPatchError("patch: zip entry not listed", patchZip(m2h: goodM2H, extra: [(app + "Resources/Data/Managed/extra.dll", dll)]), .unlistedEntry(app + "Resources/Data/Managed/extra.dll"))
    expectPatchError("patch: listed entry missing", patchZip(m2h: goodM2H, skip: app + "MacOS/Pokemon Trading Card Game Online"), .missingEntry(app + "MacOS/Pokemon Trading Card Game Online"))
    for (name, bad) in [("dotdot", app + "../../evil"), ("absolute", "/etc/evil"), ("backslash", app + "a\\b"), ("dot component", app + "./x"), ("no Contents", "Foo.app/Resources/x"), ("not .app root", "Foo/Contents/x")] {
        expectPatchError("patch: unsafe path \(name)", patchZip(m2h: goodM2H + "N\(bad)\n", extra: [(bad, dll)]), .unsafePath(bad))
    }
    for bad in [app + "Resources/cake.cfg", app + "Resources/cake.cfg.orig", app + "Resources/.sparklab-client"] {
        expectPatchError("patch: forbidden \(bad.split(separator: "/").last!)", patchZip(m2h: goodM2H + "N\(bad)\n", extra: [(bad, dll)]), .forbiddenPath(bad))
    }
    let sym = makeStoredZip([("PATCHDATA.M2H", Data("N\(app)MacOS/link\n".utf8), nil), (app + "MacOS/link", Data("/etc/passwd".utf8), 0o120755)])
    expectPatchError("patch: symlink entry rejected", sym, .symlinkEntry(app + "MacOS/link"))
    // review amendments: case-insensitive forbidden names, case-fold duplicates, allowed roots, long names, CRLF
    for bad in [app + "Resources/CAKE.CFG", app + "Resources/Cake.Cfg.Orig", app + "Resources/.SPARKLAB-client"] {
        expectPatchError("patch: forbidden (case) \(bad.split(separator: "/").last!)", patchZip(m2h: goodM2H + "N\(bad)\n", extra: [(bad, dll)]), .forbiddenPath(bad))
    }
    let upper = app + "MacOS/POKEMON TRADING CARD GAME ONLINE"
    expectPatchError("patch: case-folded duplicate", patchZip(m2h: goodM2H + "N\(upper)\n", extra: [(upper, exe)]), .duplicatePath(upper))
    let outside = app + "Resources/Other/file.bin"
    expectPatchError("patch: path outside allowed roots", patchZip(m2h: goodM2H + "N\(outside)\n", extra: [(outside, dll)]), .unsafePath(outside))
    let longName = app + "MacOS/" + String(repeating: "a", count: 1000)
    do { _ = try ClientPatch.verify(zip: patchZip(m2h: goodM2H, extra: [(longName, dll)])); check("patch: error names clipped", false) }
    catch let PatchError.unlistedEntry(n) { check("patch: error names clipped", n.count <= 256) } catch { check("patch: error names clipped", false) }
    expectPatchError("patch: CRLF in PATCHDATA rejected", patchZip(m2h: goodM2H.replacingOccurrences(of: "\n", with: "\r\n")), .badPatchData)

    // MARK: Task 3 PatchFetcher
    let goodZip = patchZip(m2h: goodM2H)
    func manifest(_ link: String?, build: Int = 5840) -> String {
        link.map { #"{"LatestMacClientVersion":\#(build),"MacClientDownloadLink":"\#($0)"}"# } ?? #"{"LatestMacClientVersion":\#(build)}"#
    }
    let zipURL = "https://assets.example.org/patch/5840/mac-repair.zip"
    func fetch(_ routes: [String: FakeProbeTransport.Route], versionURL: String = "https://assets.example.org/") async -> (Result<PatchOffer, PatchFetchError>, FakeProbeTransport) {
        let t = FakeProbeTransport(routes: routes)
        do { return (.success(try await PatchFetcher(transport: t).offer(versionURL: versionURL)), t) }
        catch let e as PatchFetchError { return (.failure(e), t) }
        catch { return (.failure(.network), t) }
    }
    func expectFetch(_ name: String, _ routes: [String: FakeProbeTransport.Route], _ expected: PatchFetchError, versionURL: String = "https://assets.example.org/") async -> FakeProbeTransport {
        let (r, t) = await fetch(routes, versionURL: versionURL)
        if case .failure(let e) = r { check(name, e == expected, "got \(e)") } else { check(name, false, "no error") }
        return t
    }
    do {
        let (r, t) = await fetch(["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL)), "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: goodZip)])
        if case .success(let o) = r {
            check("fetch: offer build", o.build == 5840)
            check("fetch: offer files", o.patch.files.count == 2)
            check("fetch: only manifest then zip requested", t.requested.map(\.absoluteString) == ["https://assets.example.org/patch/manifest.json", zipURL], "\(t.requested)")
        } else { check("fetch: good manifest yields offer", false, "\(r)") }
    }
    _ = await expectFetch("fetch: http link rejected", ["/patch/manifest.json": .reply(status: 200, body: manifest("http://assets.example.org/patch/5840/mac-repair.zip"))], .insecureURL)
    do {
        let t = await expectFetch("fetch: other host rejected", ["/patch/manifest.json": .reply(status: 200, body: manifest("https://evil.example.net/patch/5840/mac-repair.zip"))], .hostMismatch)
        check("fetch: other host never requested", t.requested.count == 1)
    }
    _ = await expectFetch("fetch: userinfo rejected", ["/patch/manifest.json": .reply(status: 200, body: manifest("https://user@assets.example.org/patch/5840/mac-repair.zip"))], .insecureURL)
    _ = await expectFetch("fetch: other port rejected", ["/patch/manifest.json": .reply(status: 200, body: manifest("https://assets.example.org:8443/patch/5840/mac-repair.zip"))], .hostMismatch)
    _ = await expectFetch("fetch: no link", ["/patch/manifest.json": .reply(status: 200, body: manifest(nil))], .noPatchLink)
    _ = await expectFetch("fetch: manifest 404", ["/patch/manifest.json": .reply(status: 404, body: "")], .noManifest)
    _ = await expectFetch("fetch: zip 404", ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL)), "/patch/5840/mac-repair.zip": .rawReply(status: 404, body: Data())], .badStatus(404))
    _ = await expectFetch("fetch: zip too large", ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL)), "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: Data(count: (50 << 20) + 1))], .tooLarge)
    _ = await expectFetch("fetch: zip body {} invalid", ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL)), "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: Data("{}".utf8))], .invalid(.badArchive))
    _ = await expectFetch("fetch: redirect to other host rejected", ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL)), "/patch/5840/mac-repair.zip": .reply(status: 200, body: "x", finalURL: URL(string: "https://evil.example.net/z.zip")!)], .hostMismatch)
    _ = await expectFetch("fetch: redirect to other port rejected", ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL)), "/patch/5840/mac-repair.zip": .reply(status: 200, body: "x", finalURL: URL(string: "https://assets.example.org:8443/z.zip")!)], .hostMismatch)

    // MARK: Task 4 store and marker
    do {
        let (r, _) = await fetch(["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL)), "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: goodZip)])
        if case .success(let offer) = r {
            let sha = offer.patch.zipSHA256
            let storeDir = tempDir()
            let store = ClientVariantStore(directory: storeDir)
            let rec = try? store.save(offer, serverHost: "assets.example.org")
            check("store: save returns record", rec?.build == 5840 && rec?.zipSHA256 == sha && rec?.files.count == 2 && rec?.serverHost == "assets.example.org")
            check("store: record reloads equal", store.record(sha256: sha) == rec)
            check("store: allRecords lists it", store.allRecords() == [rec].compactMap { $0 })
            check("store: patch files byte-identical", (try? store.patchFiles(sha256: sha)) == offer.patch.files)
            check("store: dir mode 0700", mode(storeDir) == 0o700, "\(String(describing: mode(storeDir)))")
            check("store: zip file mode 0600", mode(storeDir.appendingPathComponent("\(sha)/patch.zip")) == 0o600)
            check("store: second save keeps the first record", (try? store.save(offer, serverHost: "other.example.org")) == rec)
            check("store: non-hex hash gives no record", store.record(sha256: "../x") == nil)
            check("store: upper-case hash refused", store.record(sha256: sha.uppercased()) == nil)
            do { _ = try store.patchFiles(sha256: "../x"); check("store: non-hex hash refused", false) } catch { check("store: non-hex hash refused", true) }
            try? Data("tampered".utf8).write(to: storeDir.appendingPathComponent("\(sha)/patch.zip"))
            do { _ = try store.patchFiles(sha256: sha); check("store: altered zip fails patchFiles", false) } catch { check("store: altered zip fails patchFiles", true) }
        } else { check("store: fixture offer", false, "\(r)") }
    }
    do {
        let a = makeFixtureBundle("A.app", build: "2.95.0.5815")
        let b = makeFixtureBundle("B.app", build: "2.95.0.5815")
        let store = ClientVariantStore(directory: tempDir())
        let paths = ["Resources/Data/Managed/core.dll", "MacOS/x"]
        try? store.saveOriginals(from: a, paths: paths)
        let first = try? store.originals(for: a)
        check("originals: captured with bytes and modes", (first ?? nil)?.count == 2
              && (first ?? nil)?.first { $0.path == "MacOS/x" }?.mode == 0o755
              && (first ?? nil)?.first { $0.path.hasSuffix("core.dll") }?.data == Data("stock-dll".utf8))
        try? Data("changed".utf8).write(to: a.root.appendingPathComponent("Contents/Resources/Data/Managed/core.dll"))
        try? store.saveOriginals(from: a, paths: paths)
        check("originals: first copy kept", ((try? store.originals(for: a)) ?? nil)?.first { $0.path.hasSuffix("core.dll") }?.data == Data("stock-dll".utf8))
        check("originals: other bundle gets none", ((try? store.originals(for: b)) ?? nil) == nil)
        check("originals: unknown bundle id differs per path", store.bundleID(a) != store.bundleID(b))
        let idBefore = store.bundleID(a)
        let c = makeFixtureBundle("A.app", build: "2.95.0.5840", reuse: a.root.deletingLastPathComponent())
        check("originals: same path, other build, other id", idBefore != store.bundleID(c))
        for bad in ["../../evil", "Resources/cake.cfg", "Resources/Other/x.bin", "/etc/passwd"] {
            do { try store.saveOriginals(from: a, paths: [bad]); check("originals: refuses \(bad)", false) } catch { check("originals: refuses \(bad)", true) }
        }
        do { try store.saveOriginals(from: a, paths: ["MacOS/missing"]); check("originals: refuses missing file", false) } catch { check("originals: refuses missing file", true) }
    }
    do {
        let a = makeFixtureBundle("M.app", build: "2.95.0.5815")
        check("marker: none before write", ClientMarker.read(a) == nil)
        check("installedBuild: plist build without marker", ClientVersion.installedBuild(bundle: a.root) == 5815)
        let m = ClientMarker(build: 5840, zipSHA256: String(repeating: "a", count: 64))
        try? ClientMarker.write(m, to: a)
        check("marker: round trips", ClientMarker.read(a) == m)
        check("installedBuild: marker wins", ClientVersion.installedBuild(bundle: a.root) == 5840)
        let markerURL = a.root.appendingPathComponent("Contents/Resources/.sparklab-client")
        try? Data("garbage{".utf8).write(to: markerURL)
        check("marker: garbage reads as nil", ClientMarker.read(a) == nil)
        check("installedBuild: corrupt marker falls back", ClientVersion.installedBuild(bundle: a.root) == 5815)
        try? Data(#"{"build":99999999999,"zipSHA256":"x"}"#.utf8).write(to: markerURL)
        check("marker: build clamped", ClientMarker.read(a)?.build == 1_000_000_000)
        try? Data(#"{"build":-4,"zipSHA256":"x"}"#.utf8).write(to: markerURL)
        check("marker: negative build clamped", ClientMarker.read(a)?.build == 1)
        try? Data(repeating: 0x20, count: 5000).write(to: markerURL)
        check("marker: oversize file refused", ClientMarker.read(a) == nil)
        try? FileManager.default.removeItem(at: markerURL)
        try? FileManager.default.createSymbolicLink(at: markerURL, withDestinationURL: a.root.appendingPathComponent("Contents/Info.plist"))
        check("marker: symlink refused", ClientMarker.read(a) == nil)
        try? FileManager.default.removeItem(at: markerURL)
        try? ClientMarker.write(m, to: a)
        try? ClientMarker.remove(from: a)
        check("marker: remove deletes it", ClientMarker.read(a) == nil)
        check("marker: remove when absent is fine", (try? ClientMarker.remove(from: a)) != nil)
    }
}

/// Throwaway game bundle: cake.cfg, MacOS/x (755), Info.plist with the given CFBundleVersion, one managed dll.
func makeFixtureBundle(_ name: String, build: String, reuse: URL? = nil) -> GameBundle {
    let parent = reuse ?? FileManager.default.temporaryDirectory.appendingPathComponent("cv-bundle-\(UUID().uuidString)")
    let root = parent.appendingPathComponent(name)
    let fm = FileManager.default
    for d in ["Contents/Resources/Data/Managed", "Contents/MacOS"] { try? fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
    try? Data("hostname=127.0.0.1\n".utf8).write(to: root.appendingPathComponent("Contents/Resources/cake.cfg"))
    try? Data("stock-exe".utf8).write(to: root.appendingPathComponent("Contents/MacOS/x"))
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("Contents/MacOS/x").path)
    try? Data("stock-dll".utf8).write(to: root.appendingPathComponent("Contents/Resources/Data/Managed/core.dll"))
    let plist = try! PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": build], format: .xml, options: 0)
    try? plist.write(to: root.appendingPathComponent("Contents/Info.plist"))
    return try! BundleLocator.validate(root)
}
