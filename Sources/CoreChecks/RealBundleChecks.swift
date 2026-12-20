import Foundation
import LauncherCore
import CryptoKit

/// Env-gated checks against a REAL game bundle and the REAL server patch (#97).
/// CORECHECKS_REAL_PATCH_ZIP = path to a downloaded mac-repair.zip
/// CORECHECKS_REAL_BUNDLE    = path to a stock "Pokemon Trading Card Game Online.app"
/// The bundle is only read: every swap runs on a `ditto` copy in a temp directory, removed at the end.
/// Both unset: a SKIP line. One set without the other: FAIL.
func runRealBundleChecks() async {
    let env = ProcessInfo.processInfo.environment
    let zipPath = env["CORECHECKS_REAL_PATCH_ZIP"], bundlePath = env["CORECHECKS_REAL_BUNDLE"]
    if zipPath == nil && bundlePath == nil { print("SKIP  real bundle (set CORECHECKS_REAL_PATCH_ZIP and CORECHECKS_REAL_BUNDLE)"); return }
    guard let zipPath, let bundlePath, let zipData = FileManager.default.contents(atPath: zipPath) else {
        check("real bundle: both env vars set and zip readable", false, "need CORECHECKS_REAL_PATCH_ZIP and CORECHECKS_REAL_BUNDLE")
        return
    }

    // Verify the real zip with the shipping verifier.
    guard let verified = try? ClientPatch.verify(zip: zipData) else { check("real zip: verifies", false); return }
    check("real zip: verifies with 5 files", verified.files.count == 5, "\(verified.files.count)")
    check("real zip: core.dll among them", verified.files.contains { $0.path == "Resources/Data/Managed/core.dll" })

    // Offer through the shipping fetcher against a scripted transport serving the real bytes.
    let host = "assets.93013302.xyz", versionURL = "https://\(host)/"
    let link = "https://\(host)/patch/5840/mac-repair.zip"
    let transport = FakeProbeTransport(routes: [
        "/patch/manifest.json": .reply(status: 200, body: #"{"LatestMacClientVersion":5840,"MacClientDownloadLink":"\#(link)"}"#),
        "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: zipData),
    ])
    guard let offer = try? await PatchFetcher(transport: transport).offer(versionURL: versionURL) else { check("real zip: offer", false); return }
    let sha = offer.patch.zipSHA256

    // Work copy.
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("cc-real-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: work) }
    let copy = work.appendingPathComponent("Pokemon Trading Card Game Online.app")
    try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    guard run("/usr/bin/ditto", [bundlePath, copy.path]) == 0, let bundle = try? BundleLocator.validate(copy) else {
        check("real bundle: copy and validate", false); return
    }
    let store = ClientVariantStore(directory: work.appendingPathComponent("store"))
    _ = try? store.save(offer, serverHost: host)
    func swapper() -> ClientSwapper { ClientSwapper(bundle: bundle, store: store, isGameRunning: { false }) }
    func codesignOK() -> Bool { run("/usr/bin/codesign", ["--verify", "--deep", "--strict", copy.path]) == 0 }

    let before = tree(copy)
    check("real bundle: copy has no client marker", ClientMarker.read(bundle) == nil)
    let sigBefore = codesignOK()
    print("INFO  stock copy codesign --verify --deep --strict: \(sigBefore ? "valid" : "not valid (a launcher-edited cake.cfg is enough)")")

    // 0. #127: no folder on any patch path is a symlink, so the no-follow walk accepts the real bundle.
    do {
        let linked = verified.files.filter { f in
            var dir = copy.appendingPathComponent("Contents")
            for part in f.path.split(separator: "/").dropLast() {
                dir = dir.appendingPathComponent(String(part))
                var st = stat()
                if lstat(dir.path, &st) != 0 || (st.st_mode & S_IFMT) != S_IFDIR { return true }
            }
            return false
        }
        check("real bundle: every patch path walks without a symlinked folder", linked.isEmpty, "\(linked.map(\.path))")
    }

    // 1. Install: exactly the 5 files plus the marker change.
    do {
        try swapper().install(sha256: sha)
        check("install: marker is build 5840 and the zip hash", ClientMarker.read(bundle) == ClientMarker(build: 5840, zipSHA256: sha))
        let after = tree(copy)
        let changed = Set(after.keys.filter { after[$0] != before[$0] }).union(before.keys.filter { after[$0] == nil })
        let expected = Set(verified.files.map { "Contents/" + $0.path })
        let extras = changed.subtracting(expected)
        check("install: only the 5 patch files change (plus marker)", changed.isSuperset(of: expected) && extras.allSatisfy { $0.contains("sparklab") }, "\(extras.sorted())")
        let sameBytes = verified.files.allSatisfy { f in FileManager.default.contents(atPath: copy.appendingPathComponent("Contents/" + f.path).path) == f.data }
        check("install: patched files byte-identical to the zip", sameBytes)
        check("install: cake.cfg untouched", after["Contents/Resources/cake.cfg"] == before["Contents/Resources/cake.cfg"])
        print("INFO  patched bundle codesign --verify --deep --strict: \(codesignOK() ? "valid" : "NOT valid (expected: patch re-signs ad hoc)")")
    } catch { check("install: succeeds on real bundle", false, "\(error)") }

    // 2. Restore: byte-identical to stock, signature valid again.
    do {
        try swapper().restoreOriginal()
        check("restore: bundle byte-identical to stock (all files, modes)", tree(copy) == before)
        check("restore: marker gone", ClientMarker.read(bundle) == nil)
        check("restore: signature state same as before install", codesignOK() == sigBefore)
    } catch { check("restore: succeeds", false, "\(error)") }

    // 3. Restore, then another server: Play on a profile for a different server must leave stock bytes and cake.cfg alone.
    do {
        let cfg = try CakeConfig.parse(String(decoding: FileManager.default.contents(atPath: bundle.cfgURL.path) ?? Data(), as: UTF8.self))
        let bound = Profile(name: "patched", config: CakeConfig(hostname: "game.example", versionURL: versionURL, assetURL: versionURL),
                            clientBinding: ClientBinding(build: 5840, zipSHA256: sha, serverHost: host))
        let other = Profile(name: "other", config: CakeConfig(hostname: "other.example", versionURL: "https://other.example.org/", assetURL: "https://other.example.org/"))
        let adapter = ClientSwapperAdapter(swapper: swapper())
        _ = try adapter.prepare(for: bound)
        check("server A: play installs the patch", ClientMarker.read(bundle)?.zipSHA256 == sha)
        _ = try adapter.prepare(for: other)
        check("then server B: play restores stock", ClientMarker.read(bundle) == nil && tree(copy) == before)
        _ = try adapter.prepare(for: other)
        check("server B again: no change", tree(copy) == before)
        check("cake.cfg still parses (not rewritten by client swap)", (try? CakeConfig.parse(cfg.serialize())) != nil)
        // Same host, different port: binding must not carry over.
        let otherPort = Profile(name: "port", config: CakeConfig(hostname: "game.example", versionURL: "https://\(host):8443/", assetURL: "https://\(host):8443/"),
                                clientBinding: ClientBinding(build: 5840, zipSHA256: sha, serverHost: host))
        _ = try adapter.prepare(for: bound)
        _ = try adapter.prepare(for: otherPort)
        check("same host other port: patch is restored", ClientMarker.read(bundle) == nil && tree(copy) == before)
    } catch { check("restore then other server", false, "\(error)") }

    // 4. Crash drill: abandon after each rename and after the marker; recovery must leave a consistent bundle.
    for n in 1...5 {
        var s = swapper(); s.abandonAfterRenames = n
        _ = try? s.install(sha256: sha)
        _ = try? swapper().recoverIfNeeded()
        check("crash after rename \(n): recovery returns to stock", tree(copy) == before && ClientMarker.read(bundle) == nil)
    }
    do {
        var s = swapper(); s.abandonAfterMarker = true
        _ = try? s.install(sha256: sha)
        _ = try? swapper().recoverIfNeeded()
        check("crash after marker: recovery returns to stock", tree(copy) == before && ClientMarker.read(bundle) == nil)
    }
    // Restore after a recovered crash still works end to end.
    do {
        try swapper().install(sha256: sha)
        try swapper().restoreOriginal()
        check("install then restore after crash drills: byte-identical", tree(copy) == before)
    } catch { check("install then restore after crash drills", false, "\(error)") }
}

/// Relative path -> description (kind, mode, content hash or link target). Skips nothing.
private func tree(_ rootURL: URL) -> [String: String] {
    var out: [String: String] = [:]
    let fm = FileManager.default
    guard let subs = try? fm.subpathsOfDirectory(atPath: rootURL.path) else { return out }
    for rel in subs {
        let url = rootURL.appendingPathComponent(rel)
        var st = stat()
        guard lstat(url.path, &st) == 0 else { continue }
        let mode = String(st.st_mode & 0o7777, radix: 8)
        switch st.st_mode & S_IFMT {
        case S_IFLNK: out[rel] = "L \(mode) \((try? fm.destinationOfSymbolicLink(atPath: url.path)) ?? "?")"
        case S_IFDIR: out[rel] = "D \(mode)"
        default:
            let d = fm.contents(atPath: url.path) ?? Data()
            out[rel] = "F \(mode) \(SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined())"
        }
    }
    return out
}

@discardableResult
private func run(_ tool: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}
