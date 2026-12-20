import Foundation
import LauncherCore
import CryptoKit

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
    do { // the offset check now fails at open; reading must never succeed either way
        let z = try? ZipArchive(data: patched(cdAt + 42, [0xf0, 0xff, 0, 0]))
        check("zip: local offset past end rejected", z == nil || z!.entries.isEmpty || (try? z!.read(z!.entries[0])) == nil)
    }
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
    // review pass: exact-case roots, ASCII names, clipped payloads
    let lowerRoot = app + "macos/Pokemon Trading Card Game Online"
    expectPatchError("patch: wrong-case root rejected", makeStoredZip([("PATCHDATA.M2H", Data("N\(lowerRoot)\n".utf8), nil), (lowerRoot, exe, nil)]), .unsafePath(lowerRoot))
    let uniName = app + "Resources/Data/Managed/A\u{17F}sembly.dll"
    expectPatchError("patch: non-ASCII name rejected", makeStoredZip([("PATCHDATA.M2H", Data("N\(uniName)\n".utf8), nil), (uniName, dll, nil)]), .unsafePath(uniName))
    let longSym = app + "MacOS/" + String(repeating: "s", count: 1000)
    do { _ = try ClientPatch.verify(zip: makeStoredZip([("PATCHDATA.M2H", Data("N\(longSym)\n".utf8), nil), (longSym, Data("/etc/passwd".utf8), 0o120755)])); check("patch: symlink name clipped", false) }
    catch let PatchError.symlinkEntry(n) { check("patch: symlink name clipped", n.count <= 256) } catch { check("patch: symlink name clipped", false) }
    let longBad = "Foo/" + String(repeating: "b", count: 1000)
    do { _ = try ClientPatch.relativePath(longBad); check("patch: unsafe path clipped", false) }
    catch let PatchError.unsafePath(n) { check("patch: unsafe path clipped", n.count <= 256) } catch { check("patch: unsafe path clipped", false) }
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

    // #134: the manifest response's own finalURL gets the zip's rule
    do {
        let routes: [String: FakeProbeTransport.Route] = ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL), finalURL: URL(string: "https://evil.example.net/patch/manifest.json")!),
                                                          "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: goodZip)]
        let t = await expectFetch("fetch: manifest answered from another host rejected", routes, .hostMismatch)
        check("fetch: manifest from another host makes no zip request", t.requested.count == 1, "\(t.requested)")
        _ = await expectFetch("fetch: manifest answered from another port rejected", ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL), finalURL: URL(string: "https://assets.example.org:8443/patch/manifest.json")!)], .hostMismatch)
        _ = await expectFetch("fetch: manifest answered over http rejected", ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL), finalURL: URL(string: "http://assets.example.org/patch/manifest.json")!)], .hostMismatch)
    }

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
    // MARK: Task 5 ClientSwapper
    func variantZip(dll: String?, exe: String) -> Data {
        var files: [(name: String, data: Data, mode: UInt32?)] = []
        var m2h = ""
        if let dll { files.append((app + "Resources/Data/Managed/core.dll", Data(dll.utf8), nil)); m2h += "N\(app)Resources/Data/Managed/core.dll\n" }
        files.append((app + "MacOS/x", Data(exe.utf8), nil)); m2h += "N\(app)MacOS/x\n"
        return makeStoredZip([("PATCHDATA.M2H", Data(m2h.utf8), nil)] + files)
    }
    func offerFor(_ zip: Data, build: Int = 5840) async -> PatchOffer? {
        let (r, _) = await fetch(["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL, build: build)), "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: zip)])
        if case .success(let o) = r { return o }
        return nil
    }
    func fileData(_ b: GameBundle, _ rel: String) -> Data? { try? Data(contentsOf: b.root.appendingPathComponent("Contents/" + rel)) }
    func leftovers(_ b: GameBundle) -> [String] {
        let en = FileManager.default.enumerator(atPath: b.root.appendingPathComponent("Contents").path)
        var out: [String] = []
        while let p = en?.nextObject() as? String { let n = (p as NSString).lastPathComponent; if n.hasPrefix(".sparklab-") && n != ".sparklab-client" { out.append(p) } }
        return out
    }
    func snapshot(_ b: GameBundle) -> [String: Data] {
        var out: [String: Data] = [:]
        let base = b.root.appendingPathComponent("Contents")
        let en = FileManager.default.enumerator(atPath: base.path)
        while let p = en?.nextObject() as? String { if let d = try? Data(contentsOf: base.appendingPathComponent(p)) { out[p] = d } }
        return out
    }
    let hDLL = "Resources/Data/Managed/core.dll"
    if let offerA = await offerFor(variantZip(dll: "A-dll", exe: "A-exe")),
       let offerB = await offerFor(variantZip(dll: "B-dll", exe: "B-exe")),
       let offerC = await offerFor(variantZip(dll: nil, exe: "C-exe")) {
        let shaA = offerA.patch.zipSHA256, shaB = offerB.patch.zipSHA256, shaC = offerC.patch.zipSHA256
        func fresh(name: String = "S.app", build: String = "2.95.0.5815") -> (GameBundle, ClientVariantStore) {
            let st = ClientVariantStore(directory: tempDir())
            for o in [offerA, offerB, offerC] { _ = try? st.save(o, serverHost: "assets.example.org") }
            return (makeFixtureBundle(name, build: build), st)
        }
        func storeWithoutOriginals() -> ClientVariantStore {
            let st = ClientVariantStore(directory: tempDir())
            for o in [offerA, offerB, offerC] { _ = try? st.save(o, serverHost: "assets.example.org") }
            return st
        }
        func swapper(_ b: GameBundle, _ st: ClientVariantStore, running: @escaping @Sendable () -> Bool = { false }) -> ClientSwapper {
            ClientSwapper(bundle: b, store: st, isGameRunning: running)
        }
        func expectSwap(_ name: String, _ expected: ClientSwapError, _ body: () throws -> Void) {
            do { try body(); check(name, false, "no error") }
            catch let e as ClientSwapError { check(name, e == expected, "got \(e)") } catch { check(name, false, "wrong error type \(error)") }
        }
        do { // install and restore
            let (b, st) = fresh()
            let stock = snapshot(b)
            try? swapper(b, st).install(sha256: shaA)
            check("swap: install replaces files", fileData(b, hDLL) == Data("A-dll".utf8) && fileData(b, "MacOS/x") == Data("A-exe".utf8))
            check("swap: install keeps MacOS mode 755", mode(b.root.appendingPathComponent("Contents/MacOS/x")) == 0o755)
            check("swap: install writes marker", ClientMarker.read(b) == ClientMarker(build: 5840, zipSHA256: shaA))
            check("swap: no .sparklab leftovers after install", leftovers(b).isEmpty, "\(leftovers(b))")
            try? swapper(b, st).install(sha256: shaA)
            check("swap: install of the installed variant is a no-op", fileData(b, "MacOS/x") == Data("A-exe".utf8) && leftovers(b).isEmpty)
            try? swapper(b, st).restoreOriginal()
            let after = snapshot(b)
            check("swap: restore gives byte-identical stock files", after == stock, "\(Set(after.keys).symmetricDifference(stock.keys))")
            check("swap: restore removes marker and keeps mode", ClientMarker.read(b) == nil && mode(b.root.appendingPathComponent("Contents/MacOS/x")) == 0o755 && leftovers(b).isEmpty)
            // originals captured exactly once
            try? swapper(b, st).install(sha256: shaB)
            try? swapper(b, st).restoreOriginal()
            check("swap: originals captured once, restore yields first bytes", snapshot(b) == stock)
        }
        do { // switch variant with different path sets
            let (b, st) = fresh()
            let stock = snapshot(b)
            try? swapper(b, st).install(sha256: shaA)
            try? swapper(b, st).install(sha256: shaC)
            check("swap: A to C leaves no A file", fileData(b, hDLL) == Data("stock-dll".utf8) && fileData(b, "MacOS/x") == Data("C-exe".utf8))
            check("swap: marker says C", ClientMarker.read(b)?.zipSHA256 == shaC)
            try? swapper(b, st).restoreOriginal()
            check("swap: restore after switch is stock", snapshot(b) == stock)
        }
        do { // game running
            let (b, st) = fresh()
            let before = snapshot(b)
            expectSwap("swap: running game refused", .gameRunning) { try swapper(b, st, running: { true }).install(sha256: shaA) }
            check("swap: running game changes nothing", snapshot(b) == before)
            // the flip between staging and the first rename is checked by behavior in the #143 block below
        }
        do { // rollback on fault
            let (b, st) = fresh()
            let before = snapshot(b)
            var s = swapper(b, st); s.faultAfterRenames = 1
            expectSwap("swap: fault throws", .io) { try s.install(sha256: shaA) }
            check("swap: fault rolls back byte-identical", snapshot(b) == before && leftovers(b).isEmpty, "\(leftovers(b))")
            check("swap: fault leaves marker unchanged", ClientMarker.read(b) == nil)
        }
        do { // crash recovery
            let (b, st) = fresh()
            let before = snapshot(b)
            var s = swapper(b, st); s.abandonAfterRenames = 1
            expectSwap("swap: simulated crash throws", .io) { try s.install(sha256: shaA) }
            check("swap: crash leaves a journal", FileManager.default.fileExists(atPath: b.root.appendingPathComponent("Contents/.sparklab-journal.json").path))
            try? swapper(b, st).recoverIfNeeded()
            check("swap: recovery restores bytes, marker and removes journal", snapshot(b) == before && leftovers(b).isEmpty, "\(leftovers(b))")
        }
        do { // crash recovery with a previous marker
            let (b, st) = fresh()
            try? swapper(b, st).install(sha256: shaA)
            let before = snapshot(b)
            var s = swapper(b, st); s.abandonAfterRenames = 1
            expectSwap("swap: crash during A to B throws", .io) { try s.install(sha256: shaB) }
            try? swapper(b, st).recoverIfNeeded()
            check("swap: recovery returns to A and its marker", snapshot(b) == before && ClientMarker.read(b)?.zipSHA256 == shaA)
        }
        do { // crash after marker write
            let (b, st) = fresh()
            let before = snapshot(b)
            var s = swapper(b, st); s.abandonAfterMarker = true
            expectSwap("swap: crash after marker throws", .io) { try s.install(sha256: shaA) }
            try? swapper(b, st).recoverIfNeeded()
            check("swap: files and marker agree after recovery", snapshot(b) == before && ClientMarker.read(b) == nil)
        }
        do { // journal problems and sweeping
            let (b, st) = fresh()
            let contents = b.root.appendingPathComponent("Contents")
            try? Data("garbage".utf8).write(to: contents.appendingPathComponent(".sparklab-journal.json"))
            let before = snapshot(b)
            expectSwap("swap: unreadable journal throws", .journalUnreadable) { try swapper(b, st).recoverIfNeeded() }
            expectSwap("swap: unreadable journal blocks install", .journalUnreadable) { try swapper(b, st).install(sha256: shaA) }
            check("swap: unreadable journal changes nothing", snapshot(b) == before)
            let evil = #"{"stageDir":".sparklab-stage-x","undoDir":"../u","entries":[{"path":"../../evil","stage":"a","undo":"b"}]}"#
            try? Data(evil.utf8).write(to: contents.appendingPathComponent(".sparklab-journal.json"))
            expectSwap("swap: hostile journal rejected", .journalUnreadable) { try swapper(b, st).recoverIfNeeded() }
            try? FileManager.default.removeItem(at: contents.appendingPathComponent(".sparklab-journal.json"))
            let stage = contents.appendingPathComponent(".sparklab-stage-\(UUID().uuidString)")
            let undoEmpty = contents.appendingPathComponent(".sparklab-undo-\(UUID().uuidString)")
            let undoFull = contents.appendingPathComponent(".sparklab-undo-\(UUID().uuidString)")
            for d in [stage, undoEmpty, undoFull] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
            try? Data("x".utf8).write(to: stage.appendingPathComponent("0"))
            try? Data("keep".utf8).write(to: undoFull.appendingPathComponent("0"))
            try? swapper(b, st).recoverIfNeeded()
            let fm = FileManager.default
            check("swap: orphan stage folder swept", !fm.fileExists(atPath: stage.path))
            check("swap: empty undo folder swept", !fm.fileExists(atPath: undoEmpty.path))
            check("swap: non-empty valid-named undo folder swept when no journal (#128)", !fm.fileExists(atPath: undoFull.path))
        }
        do { // #125 one swap at a time
            func lockContents(_ b: GameBundle) -> Int32 {
                let fd = open(b.root.appendingPathComponent("Contents").path, O_RDONLY | O_DIRECTORY)
                _ = flock(fd, LOCK_EX | LOCK_NB)
                return fd
            }
            let (b, st) = fresh()
            let before = snapshot(b)
            let held = lockContents(b)
            expectSwap("lock: install with the lock held is busy", .busy) { try swapper(b, st).install(sha256: shaA) }
            check("lock: busy install changes nothing", snapshot(b) == before && leftovers(b).isEmpty, "\(leftovers(b))")
            close(held)
            let (b2, st2) = fresh()
            var crash = swapper(b2, st2); crash.abandonAfterRenames = 1
            expectSwap("lock: crash setup", .io) { try crash.install(sha256: shaA) }
            let journal = b2.root.appendingPathComponent("Contents/.sparklab-journal.json")
            let held2 = lockContents(b2)
            expectSwap("lock: recover with the lock held is busy", .busy) { try swapper(b2, st2).recoverIfNeeded() }
            check("lock: busy recover leaves the journal", FileManager.default.fileExists(atPath: journal.path))
            close(held2)
            try? swapper(b2, st2).recoverIfNeeded()
            check("lock: recover works once the lock is free", !FileManager.default.fileExists(atPath: journal.path))
            do { // load while another launcher swaps shows the busy notice, not the reinstall message
                let dir = tempDir()
                let fixture = makeFixtureBundle("Busy.app", build: "2.95.0.5815")
                let held = lockContents(fixture)
                let m = await MainActor.run { () -> LauncherModel in
                    let m = LauncherModel(directory: dir, isGameRunning: { _ in false }, prober: FakeProber())
                    m.setBundleURL(fixture.root); m.load()
                    return m
                }
                let status = await MainActor.run { m.status }
                check("lock: load while busy shows the busy notice", status == StatusMessages.clientBusy, status.text)
                close(held)
            }
            let gone = makeFixtureBundle("Gone.app", build: "2.95.0.5815")
            try? FileManager.default.removeItem(at: gone.root.appendingPathComponent("Contents"))
            check("lock: recover with no Contents folder is a no-op", (try? swapper(gone, st).recoverIfNeeded()) != nil)
            let (b3, st3) = fresh()
            var faulty = swapper(b3, st3); faulty.faultAfterRenames = 1
            expectSwap("lock: faulting swap throws", .io) { try faulty.install(sha256: shaA) }
            let probe = lockContents(b3)
            check("lock: lock is released after a failed swap", flock(probe, LOCK_EX | LOCK_NB) == 0)
            close(probe)
            check("lock: install after the failed swap succeeds", (try? swapper(b3, st3).install(sha256: shaA)) != nil && ClientMarker.read(b3)?.zipSHA256 == shaA)
        }
        do { // #129 marker temp, #128 undo folders with and without a journal
            let (b, st) = fresh()
            let res = b.root.appendingPathComponent("Contents/Resources")
            let tmp = res.appendingPathComponent(".sparklab-tmp-\(UUID().uuidString)")
            try? Data("half".utf8).write(to: tmp)
            try? swapper(b, st).recoverIfNeeded()
            check("sweep: marker temp file in Resources removed (#129)", !FileManager.default.fileExists(atPath: tmp.path))
            check("sweep: cake.cfg kept", FileManager.default.fileExists(atPath: res.appendingPathComponent("cake.cfg").path))
            try? ClientMarker.write(ClientMarker(build: 5840, zipSHA256: shaA), to: b)
            let tmp2 = res.appendingPathComponent(".sparklab-tmp-\(UUID().uuidString)")
            try? Data("half".utf8).write(to: tmp2)
            try? swapper(b, st).recoverIfNeeded()
            check("sweep: marker kept, second temp file removed", ClientMarker.read(b)?.zipSHA256 == shaA && !FileManager.default.fileExists(atPath: tmp2.path))
            try? ClientMarker.remove(from: b)
            let odd = b.root.appendingPathComponent("Contents/.sparklab-undo-notauuid")
            try? FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
            try? Data("keep".utf8).write(to: odd.appendingPathComponent("0"))
            try? swapper(b, st).recoverIfNeeded()
            check("sweep: undo folder without a valid UUID is left alone (#128)", FileManager.default.fileExists(atPath: odd.appendingPathComponent("0").path))
            let (b2, st2) = fresh()
            let before = snapshot(b2)
            var s = swapper(b2, st2); s.abandonAfterRenames = 1
            expectSwap("sweep: crash setup", .io) { try s.install(sha256: shaA) }
            try? swapper(b2, st2).recoverIfNeeded()
            check("sweep: with a journal, files are rolled back before folders go", snapshot(b2) == before && leftovers(b2).isEmpty, "\(leftovers(b2))")
        }
        do { // #131 held variant A to B with unknown originals
            let (b, withOriginals) = fresh()
            try? swapper(b, withOriginals).install(sha256: shaA)
            let st = storeWithoutOriginals() // knows the variants, holds no stock copies for this bundle
            let before = snapshot(b)
            expectSwap("orig-unknown: A (dll, exe) to C (exe only) refused (#131)", .originalsUnknown) { try swapper(b, st).install(sha256: shaC) }
            check("orig-unknown: refused swap leaves files and marker A", snapshot(b) == before && ClientMarker.read(b)?.zipSHA256 == shaA && leftovers(b).isEmpty, "\(leftovers(b))")
            try? swapper(b, st).install(sha256: shaB)
            check("orig-unknown: A to B with the same paths works", fileData(b, hDLL) == Data("B-dll".utf8) && fileData(b, "MacOS/x") == Data("B-exe".utf8) && ClientMarker.read(b)?.zipSHA256 == shaB)
        }
        do { // #132 patched files recorded as stock
            func manifestPaths(_ b: GameBundle, _ st: ClientVariantStore) -> Set<String> { Set(((try? st.originals(for: b)) ?? nil)?.map(\.path) ?? []) }
            let (b, st) = fresh()
            try? st.saveOriginals(from: b, paths: ["MacOS/x"])
            try? Data("A-dll".utf8).write(to: b.root.appendingPathComponent("Contents/" + hDLL))
            try? Data("A-exe".utf8).write(to: b.root.appendingPathComponent("Contents/MacOS/x"))
            let patchedBefore = snapshot(b)
            expectSwap("capture: patched bundle without marker refused (#132)", .originalsUnknown) { try swapper(b, st).install(sha256: shaB) }
            check("capture: refused swap leaves the originals manifest alone", manifestPaths(b, st) == ["MacOS/x"], "\(manifestPaths(b, st))")
            check("capture: refused swap leaves the bundle alone", snapshot(b) == patchedBefore && ClientMarker.read(b) == nil)
            let (b2, st2) = fresh()
            try? st2.saveOriginals(from: b2, paths: ["MacOS/x"])
            try? swapper(b2, st2).install(sha256: shaB)
            check("capture: stock bundle captures the missing path and swaps", manifestPaths(b2, st2) == ["MacOS/x", hDLL] && fileData(b2, hDLL) == Data("B-dll".utf8) && ClientMarker.read(b2)?.zipSHA256 == shaB)
            try? swapper(b2, st2).restoreOriginal()
            check("capture: restore gives the stock dll back", fileData(b2, hDLL) == Data("stock-dll".utf8))
        }
        do { // missing variant, hand-placed forbidden path, symlink target
            let (b, st) = fresh()
            expectSwap("swap: unknown hash", .missingVariant) { try swapper(b, st).install(sha256: String(repeating: "0", count: 64)) }
            expectSwap("swap: non-hex hash", .missingVariant) { try swapper(b, st).install(sha256: "../x") }
            let evilZip = makeStoredZip([("PATCHDATA.M2H", Data("N\(app)Resources/cake.cfg\n".utf8), nil), (app + "Resources/cake.cfg", Data("hostname=evil\n".utf8), nil)])
            let esha = SHA256.hash(data: evilZip).map { String(format: "%02x", $0) }.joined()
            let dir = st.directory.appendingPathComponent(esha)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? evilZip.write(to: dir.appendingPathComponent("patch.zip"))
            let rec = #"{"build":1,"zipSHA256":"\#(esha)","serverHost":"h","sourceURL":"https://h/z","files":[{"path":"Resources/cake.cfg","sha256":"0"}],"created":"2026-12-18T00:00:00Z"}"#
            try? Data(rec.utf8).write(to: dir.appendingPathComponent("variant.json"))
            let before = snapshot(b)
            expectSwap("swap: hand-placed cake.cfg patch refused", .verifyFailed) { try swapper(b, st).install(sha256: esha) }
            check("swap: refused patch changes nothing", snapshot(b) == before)
            let exeURL = b.root.appendingPathComponent("Contents/MacOS/x")
            try? FileManager.default.removeItem(at: exeURL)
            try? FileManager.default.createSymbolicLink(at: exeURL, withDestinationURL: b.root.appendingPathComponent("Contents/Info.plist"))
            let plistBefore = fileData(b, "Info.plist")
            expectSwap("swap: symlink target refused", .io) { try swapper(b, st).install(sha256: shaA) }
            check("swap: symlink target left alone", fileData(b, "Info.plist") == plistBefore && leftovers(b).isEmpty)
        }
        do { // #127: a symlinked folder on a patch path is refused; a folder swapped after the walk is not followed
            let managed = "Contents/Resources/Data/Managed"
            let (b, st) = fresh()
            let elsewhere = b.root.appendingPathComponent("Contents/Resources/Elsewhere")
            let managedURL = b.root.appendingPathComponent(managed)
            try? FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try? Data("stock-dll".utf8).write(to: elsewhere.appendingPathComponent("core.dll"))
            try? FileManager.default.removeItem(at: managedURL)
            try? FileManager.default.createSymbolicLink(at: managedURL, withDestinationURL: elsewhere)
            expectSwap("swap: symlinked folder on a patch path refused", .io) { try swapper(b, st).install(sha256: shaA) }
            check("swap: symlinked folder target untouched, nothing changed", (try? Data(contentsOf: elsewhere.appendingPathComponent("core.dll"))) == Data("stock-dll".utf8)
                  && fileData(b, "MacOS/x") == Data("stock-exe".utf8) && ClientMarker.read(b) == nil && leftovers(b).isEmpty, "\(leftovers(b))")
            check("swap: symlinked folder refused before originals are captured", ((try? st.originals(for: b)) ?? nil) == nil)

            let (b2, st2) = fresh()
            let real = b2.root.appendingPathComponent(managed), moved = real.deletingLastPathComponent().appendingPathComponent("Managed.real")
            let outside = FileManager.default.temporaryDirectory.appendingPathComponent("cv-outside-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            try? Data("outside-dll".utf8).write(to: outside.appendingPathComponent("core.dll"))
            var s = swapper(b2, st2)
            s.afterWalk = { path in
                guard path == hDLL else { return }
                try? FileManager.default.moveItem(at: real, to: moved)
                try? FileManager.default.createSymbolicLink(at: real, withDestinationURL: outside)
            }
            try? s.install(sha256: shaA)
            check("swap: folder swapped for a symlink after the walk, outside folder untouched",
                  (try? FileManager.default.contentsOfDirectory(atPath: outside.path)) == ["core.dll"]
                  && (try? Data(contentsOf: outside.appendingPathComponent("core.dll"))) == Data("outside-dll".utf8))
            check("swap: the renamed real folder received the patch file", (try? Data(contentsOf: moved.appendingPathComponent("core.dll"))) == Data("A-dll".utf8)
                  && ClientMarker.read(b2)?.zipSHA256 == shaA)
        }
        do { // #126: the game starts after the first file moved
            let (b, st) = fresh()
            let before = snapshot(b)
            // isGameRunning calls: 1 install entry, 2 before file 1, 3 before file 2 (flips here, after file 1 moved).
            let calls = NSLock(); nonisolated(unsafe) var n = 0
            let flip: @Sendable () -> Bool = { calls.lock(); defer { calls.unlock() }; n += 1; return n >= 3 }
            expectSwap("swap: game started after the first file moved is refused", .gameRunning) { try swapper(b, st, running: flip).install(sha256: shaA) }
            check("swap: mid-swap start rolls everything back", snapshot(b) == before && ClientMarker.read(b) == nil && leftovers(b).isEmpty, "\(leftovers(b))")
        }
        do { // #168: a deleted patch file under a matching marker is reinstalled
            let dllRel = hDLL
            let (b, st) = fresh()
            try? swapper(b, st).install(sha256: shaA)
            let dll = b.root.appendingPathComponent("Contents/" + dllRel)
            try? FileManager.default.removeItem(at: dll)
            do { try swapper(b, st).install(sha256: shaA); check("swap: deleted patch file is reinstalled", true) }
            catch { check("swap: deleted patch file is reinstalled", false, "\(error)") }
            check("swap: reinstalled file has the variant's bytes and mode", fileData(b, dllRel) == Data("A-dll".utf8) && mode(dll) == 0o644
                  && ClientMarker.read(b) == ClientMarker(build: 5840, zipSHA256: shaA) && leftovers(b).isEmpty, "\(leftovers(b))")
            check("swap: reinstall keeps the stock copies", ((try? st.originals(for: b)) ?? nil)?.first { $0.path == dllRel }?.data == Data("stock-dll".utf8))

            // game running: refused, and no empty file is left behind
            try? FileManager.default.removeItem(at: dll)
            let before = snapshot(b)
            expectSwap("swap: deleted file with the game running refused", .gameRunning) { try swapper(b, st, running: { true }).install(sha256: shaA) }
            check("swap: refused reinstall creates nothing", snapshot(b) == before && !FileManager.default.fileExists(atPath: dll.path))

            // whole folder deleted: still refused, not recreated
            let managed = dll.deletingLastPathComponent()
            try? FileManager.default.removeItem(at: managed)
            expectSwap("swap: deleted folder is refused", .io) { try swapper(b, st).install(sha256: shaA) }
            check("swap: deleted folder is not recreated", !FileManager.default.fileExists(atPath: managed.path) && leftovers(b).isEmpty, "\(leftovers(b))")
            try? FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)

            // fault after the first rename: rolled back, and the next install still succeeds
            var s = swapper(b, st); s.faultAfterRenames = 1
            expectSwap("swap: fault during a reinstall of a deleted file", .io) { try s.install(sha256: shaA) }
            check("swap: faulted reinstall leaves no journal or folders", leftovers(b).isEmpty, "\(leftovers(b))")
            do { try swapper(b, st).install(sha256: shaA); check("swap: next install repairs after a faulted reinstall", fileData(b, dllRel) == Data("A-dll".utf8) && fileData(b, "MacOS/x") == Data("A-exe".utf8)) }
            catch { check("swap: next install repairs after a faulted reinstall", false, "\(error)") }

            // game starts after the stand-in exists: refused, rolled back; an empty file may remain, the next install repairs it
            try? FileManager.default.removeItem(at: dll)
            let gate = NSLock(); nonisolated(unsafe) var started = false
            var late = swapper(b, st, running: { gate.lock(); defer { gate.unlock() }; return started })
            late.afterStage = { gate.lock(); started = true; gate.unlock() }
            expectSwap("swap: game started after the stand-in file was made is refused", .gameRunning) { try late.install(sha256: shaA) }
            check("swap: that refusal leaves no journal or folders and the exe untouched", leftovers(b).isEmpty && fileData(b, "MacOS/x") == Data("A-exe".utf8), "\(leftovers(b))")
            do { try swapper(b, st).install(sha256: shaA); check("swap: next install repairs the stand-in", fileData(b, dllRel) == Data("A-dll".utf8)) }
            catch { check("swap: next install repairs the stand-in", false, "\(error)") }

            // a symlink where the file was is still refused
            let outside = FileManager.default.temporaryDirectory.appendingPathComponent("cv-link-\(UUID().uuidString)")
            try? Data("outside".utf8).write(to: outside)
            try? FileManager.default.removeItem(at: dll)
            try? FileManager.default.createSymbolicLink(at: dll, withDestinationURL: outside)
            expectSwap("swap: a symlink in place of the file is refused", .io) { try swapper(b, st).install(sha256: shaA) }
            check("swap: symlink target untouched", (try? Data(contentsOf: outside)) == Data("outside".utf8))
        }
        do { // #143: the game starts after staging and before the first rename
            let (b, st) = fresh()
            let before = snapshot(b)
            let flag = NSLock(); nonisolated(unsafe) var running = false
            var s = swapper(b, st, running: { flag.lock(); defer { flag.unlock() }; return running })
            s.afterStage = { flag.lock(); running = true; flag.unlock() }
            expectSwap("swap: game started after staging is refused", .gameRunning) { try s.install(sha256: shaA) }
            check("swap: game started after staging leaves the bundle byte-identical, no leftovers", snapshot(b) == before && ClientMarker.read(b) == nil && leftovers(b).isEmpty, "\(leftovers(b))")
        }
        do { // #142: restore puts back the mode of every patch file, not only MacOS/x
            let (b, st) = fresh()
            let dll = b.root.appendingPathComponent("Contents/" + hDLL), exe = b.root.appendingPathComponent("Contents/MacOS/x")
            try? FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: dll.path)
            try? swapper(b, st).install(sha256: shaA)
            check("swap: mode check setup, install replaced the files", mode(dll) == 0o644 && ClientMarker.read(b)?.zipSHA256 == shaA)
            try? swapper(b, st).restoreOriginal()
            check("swap: restore keeps the original mode of every patch file", mode(dll) == 0o640 && mode(exe) == 0o755, "\(String(describing: mode(dll))) \(String(describing: mode(exe)))")
        }
        do { // #136: the test hooks are not public API
            let src = (try? String(contentsOfFile: "Sources/LauncherCore/ClientSwapper.swift", encoding: .utf8)) ?? ""
            let publicHooks = ["faultAfterRenames", "abandonAfterRenames", "abandonAfterMarker", "afterWalk", "afterStage"].filter { h in
                src.split(separator: "\n").contains { $0.contains("public var \(h)") }
            }
            check("swap: no test hook is declared public", !src.isEmpty && publicHooks.isEmpty, "\(publicHooks)")
        }
        do { // D2: bundle already patched, no marker
            let (b, st0) = fresh()
            try? swapper(b, st0).install(sha256: shaA)
            try? ClientMarker.remove(from: b)
            let st = storeWithoutOriginals()  // a store that never captured this bundle's stock files
            let patched = snapshot(b)
            try? swapper(b, st).install(sha256: shaA)
            check("swap: adopt writes only the marker", ClientMarker.read(b)?.zipSHA256 == shaA && snapshot(b).filter { $0.key != "Resources/.sparklab-client" } == patched.filter { $0.key != "Resources/.sparklab-client" })
            expectSwap("swap: adopted bundle has unknown originals", .originalsUnknown) { try swapper(b, st).restoreOriginal() }
            check("swap: failed restore changes nothing", ClientMarker.read(b)?.zipSHA256 == shaA && fileData(b, "MacOS/x") == Data("A-exe".utf8))
        }
        do { // D2: bundle holds A unmarked, user installs B
            let (b, st0) = fresh()
            try? swapper(b, st0).install(sha256: shaA)
            try? ClientMarker.remove(from: b)
            let st = storeWithoutOriginals()
            try? swapper(b, st).install(sha256: shaB)
            check("swap: A unmarked to B installs B", fileData(b, "MacOS/x") == Data("B-exe".utf8) && ClientMarker.read(b)?.zipSHA256 == shaB)
            check("swap: A's files never saved as originals", ((try? st.originals(for: b)) ?? nil) == nil)
        }
        do { // marker without originals: never overwrite stock paths the marker's variant did not cover
            let (b, _) = fresh()
            try? Data("C-exe".utf8).write(to: b.root.appendingPathComponent("Contents/MacOS/x"))
            let st = storeWithoutOriginals()
            try? swapper(b, st).install(sha256: shaC)  // adopts C: marker only
            check("swap: adopt C fixture", ClientMarker.read(b)?.zipSHA256 == shaC)
            expectSwap("swap: marker without originals refuses uncovered paths", .originalsUnknown) { try swapper(b, st).install(sha256: shaA) }
            check("swap: refused install keeps stock dll and marker", fileData(b, hDLL) == Data("stock-dll".utf8) && ClientMarker.read(b)?.zipSHA256 == shaC && leftovers(b).isEmpty)
        }
        do { // #133: a switch that needs unsaved originals blocks Play, says why, launches nothing
            let (b, _) = fresh()
            try? Data("C-exe".utf8).write(to: b.root.appendingPathComponent("Contents/MacOS/x"))
            let st = storeWithoutOriginals()
            try? swapper(b, st).install(sha256: shaC)  // adopts C; originals unknown
            let before = snapshot(b)
            let host = "assets.example.org"
            let p = Profile(name: "A", config: CakeConfig(hostname: host, versionURL: "https://\(host)/", assetURL: "https://\(host)/"),
                            clientBinding: ClientBinding(build: 5840, zipSHA256: shaA, serverHost: host))
            do { _ = try ClientSwapperAdapter(swapper: swapper(b, st)).prepare(for: p); check("play: switch with unsaved originals blocks", false, "no error") }
            catch let e as ClientSwapError {
                let text = StatusMessages.launch(.clientSwapFailed(e)).text
                check("play: switch with unsaved originals blocks with the specific message", e == .originalsUnknown && text.contains("weren't saved") && text.contains("Reinstall the game") && text.contains("Nothing was launched"), text)
            } catch { check("play: switch with unsaved originals blocks", false, "\(error)") }
            check("play: blocked switch leaves the bundle unchanged", snapshot(b) == before)
        }
        do { // originals of bundle A are not used for bundle B
            let (a, st) = fresh(name: "OrigA.app")
            let b = makeFixtureBundle("OrigB.app", build: "2.95.0.5815")
            try? swapper(a, st).install(sha256: shaA)
            try? ClientMarker.write(ClientMarker(build: 5840, zipSHA256: shaA), to: b)
            expectSwap("swap: other bundle has no originals", .originalsUnknown) { try swapper(b, st).restoreOriginal() }
            check("swap: other bundle untouched", fileData(b, "MacOS/x") == Data("stock-exe".utf8))
        }
    } else { check("swap: fixture offers", false) }
    // MARK: Task 6 binding, planner, staleness
    do {
        let h1 = String(repeating: "a", count: 64), h2 = String(repeating: "b", count: 64)
        let url = "https://assets.example.org/"
        let bind = ClientBinding(build: 5840, zipSHA256: h1, serverHost: "assets.example.org")
        let mk1 = ClientMarker(build: 5840, zipSHA256: h1), mk2 = ClientMarker(build: 5841, zipSHA256: h2)
        func decide(_ b: ClientBinding?, _ m: ClientMarker?, url u: String = url, has: Bool = true) -> ClientAction {
            ClientPlanner.decide(binding: b, versionURL: u, marker: m, hasVariant: { _ in has })
        }
        check("planner: no binding, no marker", decide(nil, nil) == .none)
        check("planner: no binding, marker restores", decide(nil, mk1) == .restoreOriginal)
        check("planner: marker matches binding", decide(bind, mk1) == .none)
        check("planner: marker differs installs", decide(bind, mk2) == .install(sha256: h1))
        check("planner: no marker installs", decide(bind, nil) == .install(sha256: h1))
        check("planner: variant missing", decide(bind, nil, has: false) == .missingVariant)
        check("planner: marker matches even if variant missing", decide(bind, mk1, has: false) == .none)
        check("planner: other host treated as unbound (marked bundle)", decide(ClientBinding(build: 5840, zipSHA256: h1, serverHost: "evil.example.net"), mk1) == .restoreOriginal)
        check("planner: other host treated as unbound (clean bundle)", decide(ClientBinding(build: 5840, zipSHA256: h1, serverHost: "evil.example.net"), nil) == .none)
        check("planner: host compare ignores case", decide(ClientBinding(build: 5840, zipSHA256: h1, serverHost: "ASSETS.example.org"), nil) == .install(sha256: h1))
        for bad in ["../x", String(repeating: "A", count: 64), String(repeating: "a", count: 63), ""] {
            check("planner: bad hash '\(bad.prefix(8))' is missingVariant", decide(ClientBinding(build: 5840, zipSHA256: bad, serverHost: "assets.example.org"), nil) == .missingVariant)
        }
        check("planner: unparsable versionURL treats binding as unbound", decide(bind, nil, url: "not a url") == .none)
        check("planner: binding for another port is unbound", decide(bind, nil, url: "https://assets.example.org:8443/") == .none)
        check("planner: explicit :443 still matches", decide(bind, nil, url: "https://assets.example.org:443/") == .install(sha256: h1))
        check("planner: http url is unbound", decide(bind, nil, url: "http://assets.example.org/") == .none)
        check("planner: port binding matches its own port", decide(ClientBinding(build: 5840, zipSHA256: h1, serverHost: "assets.example.org:8443"), nil, url: "https://assets.example.org:8443/") == .install(sha256: h1))
        check("stale: newer server build", PatchStaleness.evaluate(binding: bind, serverBuild: 5900, zipSHA256: h1) == .newBuild(5900))
        check("stale: same build, hash changed", PatchStaleness.evaluate(binding: bind, serverBuild: 5840, zipSHA256: h2) == .hashChanged)
        check("stale: same build, same hash", PatchStaleness.evaluate(binding: bind, serverBuild: 5840, zipSHA256: h1) == .current)
        check("stale: older server build", PatchStaleness.evaluate(binding: bind, serverBuild: 5800, zipSHA256: h1) == .serverOlder(5800))
        check("stale: unknown server build", PatchStaleness.evaluate(binding: bind, serverBuild: nil, zipSHA256: h1) == .unknown)
        check("stale: same build, no hash is current", PatchStaleness.evaluate(binding: bind, serverBuild: 5840, zipSHA256: nil) == .current)
        // Profile schema
        let dir = tempDir()
        let ps = ProfileStore(directory: dir)
        let created = try? ps.create(name: "Bound", config: sampleCfg)
        check("binding: create returns nil binding", created?.clientBinding == nil)
        if var p = created {
            p.clientBinding = bind
            try? ps.update(p)
            check("binding: survives update and list", (try? ps.list())?.first?.clientBinding == bind)
            let raw = (try? Data(contentsOf: dir.appendingPathComponent("profiles.json"))).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            check("binding: written under clientBinding", raw.contains("clientBinding") && raw.contains("assets.example.org"))
            p.clientBinding = nil
            try? ps.update(p)
            let raw2 = (try? Data(contentsOf: dir.appendingPathComponent("profiles.json"))).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            check("binding: nil binding is not written", !raw2.contains("clientBinding"))
        } else { check("binding: fixture profile", false) }
        // A profiles.json written by 0.6.0 has no clientBinding key.
        let legacyDir = tempDir()
        try? FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyID = UUID()
        let legacy = #"[{"id":"\#(legacyID.uuidString)","name":"Old","config":{"hostname":"127.0.0.1","versionURL":"http://127.0.0.1:8000/","assetURL":"http://127.0.0.1:8000/assets/"}}]"#
        try? Data(legacy.utf8).write(to: legacyDir.appendingPathComponent("profiles.json"))
        let loaded = try? ProfileStore(directory: legacyDir).list()
        check("binding: 0.6.0 profiles.json decodes with nil", loaded?.count == 1 && loaded?.first?.clientBinding == nil && loaded?.first?.name == "Old", "\(String(describing: loaded))")
    }
    // MARK: Task 7 Play hook and approval service
    if let offerA = await offerFor(variantZip(dll: "A-dll", exe: "A-exe")) {
        let shaA = offerA.patch.zipSHA256
        let host = "assets.example.org"
        let cfgA = CakeConfig(hostname: host, versionURL: "https://\(host)/", assetURL: "https://\(host)/")
        let boundP = Profile(name: "Bound", config: cfgA, clientBinding: ClientBinding(build: 5840, zipSHA256: shaA, serverHost: host))
        let plainP = Profile(name: "Plain", config: cfgA)
        let stockCfg = "hostname=127.0.0.1\n"
        func rigL(saved: Bool = true) -> (GameBundle, ClientVariantStore, FakeOpener) {
            let st = ClientVariantStore(directory: tempDir())
            if saved { _ = try? st.save(offerA, serverHost: host) }
            let b = makeFixtureBundle("L.app", build: "2.95.0.5815")
            return (b, st, FakeOpener(cfgURL: b.cfgURL))
        }
        func launcherFor(_ b: GameBundle, _ st: ClientVariantStore, _ op: FakeOpener, running: Bool = false, fault: Int? = nil) -> (GameLauncher, ClientSpy) {
            var sw = ClientSwapper(bundle: b, store: st, isGameRunning: { running })
            sw.faultAfterRenames = fault
            let spy = ClientSpy(inner: ClientSwapperAdapter(swapper: sw), cfgURL: b.cfgURL)
            return (GameLauncher(bundle: b, writer: CfgWriter(bundle: b, isGameRunning: { running }), opener: op, client: spy), spy)
        }
        func playError(_ g: GameLauncher, _ p: Profile) async -> LaunchError? {
            do { _ = try await g.play(p); return nil } catch { return error as? LaunchError }
        }
        do { // bound profile installs before the cfg is written
            let (b, st, op) = rigL()
            let (g, spy) = launcherFor(b, st, op)
            let res = try? await g.play(boundP)
            check("play-client: bound profile launches without a note", res != nil && res?.clientNote == nil)
            check("play-client: variant installed before cfg write", spy.cfgAtPrepare == [stockCfg] && op.cfgAtOpen == [cfgA.serialize()], "\(spy.cfgAtPrepare) \(op.cfgAtOpen)")
            check("play-client: patched files and marker in place", fileData(b, "MacOS/x") == Data("A-exe".utf8) && ClientMarker.read(b)?.zipSHA256 == shaA)
        }
        do { // #130 marker is verified against the files
            func inode(_ b: GameBundle) -> UInt64 { var st = stat(); _ = stat(b.root.appendingPathComponent("Contents/MacOS/x").path, &st); return UInt64(st.st_ino) }
            let (b, st, _) = rigL()
            let live = ClientSwapper(bundle: b, store: st, isGameRunning: { false })
            try? live.install(sha256: shaA)
            let adapter = ClientSwapperAdapter(swapper: live)
            let ino = inode(b)
            _ = try? adapter.prepare(for: boundP)
            check("verify: intact marker and files run no swap", inode(b) == ino && leftovers(b).isEmpty && fileData(b, "MacOS/x") == Data("A-exe".utf8))
            let exe = b.root.appendingPathComponent("Contents/MacOS/x")
            try? Data("tampered".utf8).write(to: exe)
            let running = ClientSwapperAdapter(swapper: ClientSwapper(bundle: b, store: st, isGameRunning: { true }))
            let before = snapshot(b)
            do { _ = try running.prepare(for: boundP); check("verify: changed file while game runs is refused", false, "no error") }
            catch let e as ClientSwapError { check("verify: changed file while game runs is refused", e == .gameRunning && snapshot(b) == before, "\(e)") }
            catch { check("verify: changed file while game runs is refused", false, "\(error)") }
            _ = try? adapter.prepare(for: boundP)
            check("verify: changed file under a matching marker is reinstalled", fileData(b, "MacOS/x") == Data("A-exe".utf8) && ClientMarker.read(b)?.zipSHA256 == shaA && leftovers(b).isEmpty)
            check("verify: reinstall keeps the stock copies", ((try? st.originals(for: b)) ?? nil)?.first { $0.path == "MacOS/x" }?.data == Data("stock-exe".utf8))
            let zipURL = st.directory.appendingPathComponent("\(shaA)/patch.zip")
            try? FileManager.default.removeItem(at: zipURL)
            var intactNoZipOK = true
            do { _ = try adapter.prepare(for: boundP) } catch { intactNoZipOK = false }
            check("verify: intact files launch even when the stored zip is gone", intactNoZipOK)
            var intactRunningOK = true
            do { _ = try running.prepare(for: boundP) } catch { intactRunningOK = false }
            check("verify: intact files while game runs still pass", intactRunningOK)
        }
        do { // #168 at Play level: a deleted patch file is repaired
            let (b, st, op) = rigL()
            let (g, _) = launcherFor(b, st, op)
            _ = try? await g.play(boundP)
            try? FileManager.default.removeItem(at: b.root.appendingPathComponent("Contents/Resources/Data/Managed/core.dll"))
            let err = await playError(g, boundP)
            check("play-client: Play repairs a deleted patch file", err == nil && fileData(b, "Resources/Data/Managed/core.dll") == Data("A-dll".utf8), "\(String(describing: err))")
        }
        do { // #141: an unreadable journal is seen at Play level
            let (b, st, op) = rigL()
            let journal = b.root.appendingPathComponent("Contents/.sparklab-journal.json")
            try? Data("garbage".utf8).write(to: journal)
            let before = snapshot(b)
            let (g, _) = launcherFor(b, st, op)
            let err = await playError(g, boundP)
            var isJournal = false
            if case .clientSwapFailed(.journalUnreadable)? = err { isJournal = true }
            check("play-client: unreadable journal stops Play with journalUnreadable", isJournal, "\(String(describing: err))")
            check("play-client: unreadable journal launches nothing and leaves everything in place",
                  op.opened.isEmpty && FileManager.default.fileExists(atPath: journal.path) && snapshot(b) == before)
            check("play-client: the message for it tells the user to reinstall", StatusMessages.launch(.clientSwapFailed(.journalUnreadable)).text.contains("Reinstall the game"))
        }
        do { // unbound profile on a clean bundle: nothing changes
            let (b, st, op) = rigL()
            let before = snapshot(b)
            let (g, _) = launcherFor(b, st, op)
            let res = try? await g.play(plainP)
            check("play-client: unbound clean bundle untouched", res != nil && res?.clientNote == nil && fileData(b, "MacOS/x") == Data("stock-exe".utf8) && ClientMarker.read(b) == nil && snapshot(b).filter({ $0.key != "Resources/cake.cfg" && $0.key != "Resources/cake.cfg.orig" }) == before.filter({ $0.key != "Resources/cake.cfg" }))
        }
        do { // unbound profile on a marked bundle restores first
            let (b, st, op) = rigL()
            try? ClientSwapper(bundle: b, store: st, isGameRunning: { false }).install(sha256: shaA)
            let (g, spy) = launcherFor(b, st, op)
            _ = try? await g.play(plainP)
            check("play-client: unbound profile restores stock before cfg", fileData(b, "MacOS/x") == Data("stock-exe".utf8) && ClientMarker.read(b) == nil && spy.cfgAtPrepare == [stockCfg])
        }
        do { // swap failure stops everything
            let (b, st, op) = rigL()
            let (g, _) = launcherFor(b, st, op, fault: 1)
            let err = await playError(g, boundP)
            check("play-client: swap failure gives clientSwapFailed", err == .clientSwapFailed(.io), "\(String(describing: err))")
            check("play-client: swap failure leaves cfg and opener alone", (try? String(contentsOf: b.cfgURL, encoding: .utf8)) == stockCfg && op.opened.isEmpty && fileData(b, "MacOS/x") == Data("stock-exe".utf8))
        }
        do { // game running
            let (b, st, op) = rigL()
            let before = snapshot(b)
            let (g, _) = launcherFor(b, st, op, running: true)
            let err = await playError(g, boundP)
            check("play-client: running game gives applyFailed(.gameRunning)", err == .applyFailed(.gameRunning), "\(String(describing: err))")
            check("play-client: running game swaps nothing", snapshot(b) == before && op.opened.isEmpty)
        }
        do { // invalid config swaps nothing
            let (b, st, op) = rigL()
            let before = snapshot(b)
            var bad = cfgA; bad.hostname = "x\nhostname=evil"
            let (g, _) = launcherFor(b, st, op)
            var p = boundP; p.config = bad
            let err = await playError(g, p)
            if case .invalidProfile? = err { check("play-client: invalid profile rejected before the swap", snapshot(b) == before && op.opened.isEmpty) }
            else { check("play-client: invalid profile rejected before the swap", false, "\(String(describing: err))") }
        }
        do { // missing variant: launches with a note
            let (b, st, op) = rigL(saved: false)
            let (g, _) = launcherFor(b, st, op)
            let res = try? await g.play(boundP)
            check("play-client: missing variant launches with a note", res?.clientNote == .missingVariant && op.opened.count == 1 && fileData(b, "MacOS/x") == Data("stock-exe".utf8))
        }
        do { // adopted bundle, unbound profile: originals unknown, still launches
            let (b, st, op) = rigL()
            try? ClientSwapper(bundle: b, store: st, isGameRunning: { false }).install(sha256: shaA)
            let st2 = ClientVariantStore(directory: tempDir()); _ = try? st2.save(offerA, serverHost: host)
            let (g, _) = launcherFor(b, st2, op)
            let res = try? await g.play(plainP)
            check("play-client: unknown originals launches with a note", res?.clientNote == .originalsUnknown && op.opened.count == 1 && fileData(b, "MacOS/x") == Data("A-exe".utf8))
        }
        check("status: clientSwapFailed copy", StatusMessages.launch(.clientSwapFailed(.io)).text == "Couldn't switch the game client. Nothing was launched." && StatusMessages.launch(.clientSwapFailed(.io)).kind == .error)
        check("status: no note is the plain launched text", StatusMessages.launched("X", note: nil).text == StatusMessages.launched("X").text)
        check("status: missingVariant note", StatusMessages.launched("X", note: .missingVariant).text.contains("isn't saved on this Mac"))
        check("status: originalsUnknown note", StatusMessages.launched("X", note: .originalsUnknown).text.contains("reinstall the game"))
        // MARK: approval service
        do {
            let st = ClientVariantStore(directory: tempDir())
            let pdir = tempDir(), ps = ProfileStore(directory: pdir)
            let p1 = try? ps.create(name: "One", config: cfgA)
            let p2 = try? ps.create(name: "Two", config: cfgA)
            var other = cfgA; other.hostname = "other.example.org"; other.versionURL = "https://other.example.org/"; other.assetURL = other.versionURL
            let p3 = try? ps.create(name: "Elsewhere", config: other)
            let transport = FakeProbeTransport(routes: ["/patch/manifest.json": .reply(status: 200, body: manifest(zipURL)), "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: variantZip(dll: "A-dll", exe: "A-exe"))])
            let svc = ClientPatchService(store: st, profiles: ps, fetcher: PatchFetcher(transport: transport))
            let offer = try? await svc.offer(versionURL: cfgA.versionURL)
            check("service: offer writes nothing", offer != nil && !FileManager.default.fileExists(atPath: st.directory.path))
            if let offer, let p1, let p2, let p3 {
                if let updated = try? svc.approve(offer, for: p1.id) {
                    check("service: approve sets binding", updated.clientBinding == ClientBinding(build: 5840, zipSHA256: shaA, serverHost: host))
                    check("service: binding persisted", (try? ps.get(p1.id))?.clientBinding == updated.clientBinding)
                } else { check("service: approve sets binding", false) }
                let created = st.record(sha256: shaA)?.created
                _ = try? svc.approve(offer, for: p2.id)
                check("service: second profile reuses the stored variant", st.allRecords().count == 1 && st.record(sha256: shaA)?.created == created && (try? ps.get(p2.id))?.clientBinding?.zipSHA256 == shaA)
                let st3 = ClientVariantStore(directory: tempDir())
                let svc3 = ClientPatchService(store: st3, profiles: ps, fetcher: PatchFetcher(transport: transport))
                do { _ = try svc3.approve(offer, for: p3.id); check("service: offer from another host refused", false) }
                catch { check("service: offer from another host refused", (error as? PatchFetchError) == .hostMismatch, "\(error)") }
                check("service: refused approval stores nothing and binds nothing", st3.allRecords().isEmpty && (try? ps.get(p3.id))?.clientBinding == nil)
            } else { check("service: fixture", false) }
        }
        // MARK: model
        do {
            let dir = tempDir()
            let ps = ProfileStore(directory: dir)
            if let made = try? ps.create(name: "Srv", config: cfgA) {
                let fixture = makeFixtureBundle("ModelG.app", build: "2.95.0.5815")
                let op = FakeOpener(cfgURL: fixture.cfgURL)
                let m = await MainActor.run { () -> LauncherModel in
                    let m = LauncherModel(directory: dir, opener: op, isGameRunning: { _ in false }, prober: FakeProber())
                    m.load(); m.setBundleURL(fixture.root); m.select(made.id)
                    return m
                }
                let approved = await MainActor.run { m.approvePatch(offerA, for: made.id) }
                let cached = await MainActor.run { m.profiles.first?.clientBinding?.zipSHA256 }
                check("model: approve updates the cached profile", approved && cached == shaA)
                await m.play()
                let build = await MainActor.run { m.installedBuild }
                check("model: Play installs the approved patch (no stale cache)", fileData(fixture, "MacOS/x") == Data("A-exe".utf8) && ClientMarker.read(fixture)?.zipSHA256 == shaA && build == 5840, "\(String(describing: build))")
                await MainActor.run { _ = saveEdit(m) { $0.name = "Renamed" } }
                let kept = await MainActor.run { m.profiles.first?.clientBinding?.zipSHA256 }
                check("model: name edit keeps the binding", kept == shaA && (try? ps.get(made.id))?.clientBinding?.zipSHA256 == shaA)
                await MainActor.run { _ = saveEdit(m) { $0.config.versionURL = "https://assets.example.org:8443/" } }
                let cleared = await MainActor.run { m.profiles.first?.clientBinding }
                check("model: changing the server port clears the binding", cleared == nil && (try? ps.get(made.id))?.clientBinding == nil)
                await m.play()
                check("model: unbound Play restores stock", fileData(fixture, "MacOS/x") == Data("stock-exe".utf8) && ClientMarker.read(fixture) == nil)
            } else { check("model: fixture profile", false) }
        }
        do { // load runs recovery only when the game is not running
            let dir = tempDir()
            let st = ClientVariantStore(directory: dir.appendingPathComponent("clients"))
            _ = try? st.save(offerA, serverHost: host)
            let fixture = makeFixtureBundle("Crash.app", build: "2.95.0.5815")
            let before = snapshot(fixture)
            var sw = ClientSwapper(bundle: fixture, store: st, isGameRunning: { false })
            sw.abandonAfterRenames = 1
            try? sw.install(sha256: shaA)
            let journal = fixture.root.appendingPathComponent("Contents/.sparklab-journal.json")
            await MainActor.run {
                let m = LauncherModel(directory: dir, isGameRunning: { _ in true }, prober: FakeProber())
                m.setBundleURL(fixture.root); m.load()
            }
            check("model: load does not recover while the game runs", FileManager.default.fileExists(atPath: journal.path))
            await MainActor.run {
                let m = LauncherModel(directory: dir, isGameRunning: { _ in false }, prober: FakeProber())
                m.load()
            }
            check("model: load recovers when the game is not running", !FileManager.default.fileExists(atPath: journal.path) && snapshot(fixture) == before, "\(leftovers(fixture))")
        }
    } else { check("play-client: fixture offer", false) }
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

/// Records the cake.cfg contents at the moment the client was prepared, then defers to the real adapter.
final class ClientSpy: ClientSwapping, @unchecked Sendable {
    private let inner: ClientSwapping
    private let cfgURL: URL
    private let lock = NSLock()
    private var cfgs: [String?] = []
    init(inner: ClientSwapping, cfgURL: URL) { self.inner = inner; self.cfgURL = cfgURL }
    var cfgAtPrepare: [String?] { lock.withLock { cfgs } }
    func prepare(for profile: Profile) throws -> ClientPrepareNote? {
        let r = try inner.prepare(for: profile)
        lock.withLock { cfgs.append(try? String(contentsOf: cfgURL, encoding: .utf8)) }
        return r
    }
}
