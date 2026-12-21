import Foundation
import LauncherCore

setvbuf(stdout, nil, _IOLBF, 0) // line-buffered so a hang shows the last check
nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok { passes += 1; print("PASS  \(name)") }
    else { failures += 1; print("FAIL  \(name) \(detail())") }
}

let spirit = """
hostname=127.0.0.1
versionURL=http://127.0.0.1:8000/
assetURL=http://127.0.0.1:8000/
"""

// MARK: CakeConfig

do {
    let cfg = try CakeConfig.parse(spirit)
    check("spirit: round-trip byte-identical", cfg.serialize() == spirit)
    check("spirit: all 3 fields parsed", cfg == CakeConfig(
        hostname: "127.0.0.1", versionURL: "http://127.0.0.1:8000/", assetURL: "http://127.0.0.1:8000/"))
} catch { check("spirit: parses", false, "\(error)") }

// The real file is a git-ignored fixture. Missing = FAIL unless explicitly skipped.
let realPath = ProcessInfo.processInfo.environment["CORECHECKS_REAL_CFG"]
    ?? "app-bundle/macos/Contents/Resources/cake.cfg"
if let data = FileManager.default.contents(atPath: realPath), let text = String(data: data, encoding: .utf8) {
    do {
        let cfg = try CakeConfig.parse(text)
        _ = cfg; check("real cake.cfg: parses", true) // 3 URL keys survive: DropSecretsChecks
    } catch let e as CakeConfigError {
        // Never print the error payload: it can hold a real secret.
        check("real cake.cfg: parses", false, "(error case redacted: \(String(describing: e).prefix { $0 != "(" }))")
    } catch { check("real cake.cfg: parses", false, "non-CakeConfig error") }
} else if ProcessInfo.processInfo.environment["CORECHECKS_SKIP_REAL"] == "1" {
    print("SKIP  real cake.cfg (CORECHECKS_SKIP_REAL=1)")
} else {
    check("real cake.cfg present", false, "not found at \(realPath); set CORECHECKS_REAL_CFG or CORECHECKS_SKIP_REAL=1")
}

func expectError(_ name: String, _ input: String, _ expected: CakeConfigError) {
    do { _ = try CakeConfig.parse(input); check(name, false, "no error thrown") }
    catch let e as CakeConfigError { check(name, e == expected, "got \(e)") }
    catch { check(name, false, "wrong error type \(error)") }
}

let lines = spirit.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
expectError("missing key rejected", lines.filter { !$0.hasPrefix("assetURL=") }.joined(separator: "\n"), .missingKey("assetURL"))
expectError("duplicate key rejected", spirit + "\nhostname=other", .duplicateKey("hostname"))
expectError("unknown key rejected", spirit + "\nextra=1", .unknownKey("extra"))
expectError("malformed line rejected", spirit + "\nnoequals", .malformedLine(number: 4, text: "noequals"))
expectError("trailing newline rejected (strict)", spirit + "\n", .malformedLine(number: 4, text: ""))
expectError("CRLF rejected", spirit.replacingOccurrences(of: "\n", with: "\r\n"), .malformedLine(number: 1, text: "hostname=127.0.0.1\r"))
expectError("empty value rejected", spirit.replacingOccurrences(of: "hostname=127.0.0.1", with: "hostname="), .emptyValue("hostname"))
do {
    let eq = spirit.replacingOccurrences(of: "127.0.0.1\n", with: "a=b=c\n")
    let cfg = try CakeConfig.parse(eq)
    check("value containing '=' kept", cfg.hostname == "a=b=c" && cfg.serialize() == eq)
} catch { check("value containing '=' kept", false, "\(error)") }


// MARK: ProfileStore

let sampleCfg = try! CakeConfig.parse(spirit)
func tempDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("corechecks-\(UUID().uuidString)")
    return d.appendingPathComponent("store") // does not exist yet: store must create it
}
func mode(_ url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
}
func expectStoreError(_ name: String, _ expected: ProfileStoreError, _ body: () throws -> Void) {
    do { try body(); check(name, false, "no error thrown") }
    catch let e as ProfileStoreError { check(name, e == expected, "got \(e)") }
    catch { check(name, false, "wrong error type") }
}

do {
    let dir = tempDir()
    let store = ProfileStore(directory: dir)
    let file = dir.appendingPathComponent("profiles.json")
    let a = try store.create(name: "Spirit", config: sampleCfg)
    check("store: reload via fresh instance", try ProfileStore(directory: dir).list() == [a])
    check("store: get by id", try store.get(a.id) == a)

    var other = sampleCfg; other.hostname = "example.test"
    let b = try store.create(name: "Other", config: other)
    var a2 = a; a2.config = other
    try store.update(a2)
    let reloaded = try ProfileStore(directory: dir).list()
    check("store: update persists, creation order stable", reloaded == [a2, b])
    check("store: file mode 0600 after create+update", mode(file) == 0o600, "\(String(describing: mode(file)))")
    check("store: dir mode 0700", mode(dir) == 0o700, "\(String(describing: mode(dir)))")

    try store.delete(a.id)
    check("store: delete removes", try store.list() == [b])
    expectStoreError("store: get unknown id", .notFound(a.id)) { _ = try store.get(a.id) }
    expectStoreError("store: delete unknown id", .notFound(a.id)) { try store.delete(a.id) }
    expectStoreError("store: update unknown id", .notFound(a.id)) { try store.update(a) }

    expectStoreError("store: empty name rejected", .emptyName) { _ = try store.create(name: "  ", config: sampleCfg) }
    expectStoreError("store: duplicate name rejected (case-insensitive)", .duplicateName) { _ = try store.create(name: "OTHER", config: sampleCfg) }
    let c = try store.create(name: "Third", config: sampleCfg)
    var c2 = c; c2.name = "oThEr"
    expectStoreError("store: update to duplicate name rejected", .duplicateName) { try store.update(c2) }

    let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "profiles.json" }
    check("store: no temp files left", leftovers.isEmpty, "\(leftovers)")
    try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
} catch { check("store: happy path", false, "\(error)") }

do {
    let dir = tempDir()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("profiles.json")
    let garbage = Data("{not json \(sampleCfg.hostname)".utf8)
    try garbage.write(to: file)
    let store = ProfileStore(directory: dir)
    expectStoreError("corrupt: list throws", .corruptStore) { _ = try store.list() }
    expectStoreError("corrupt: create throws", .corruptStore) { _ = try store.create(name: "x", config: sampleCfg) }
    expectStoreError("corrupt: update throws", .corruptStore) { try store.update(Profile(name: "x", config: sampleCfg)) }
    expectStoreError("corrupt: delete throws", .corruptStore) { try store.delete(UUID()) }
    check("corrupt: file bytes untouched", try Data(contentsOf: file) == garbage)
    var thrown = ""
    do { _ = try store.list() } catch { thrown = "\(error) \(String(reflecting: error))" }
    check("errors carry no values", !thrown.isEmpty && !thrown.contains(sampleCfg.hostname) && !thrown.contains("not json"))
    try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
} catch { check("corrupt: setup", false, "\(error)") }


do {
    let fm = FileManager.default
    // Pre-existing loose dir and file get tightened.
    let dir = tempDir()
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    let file = dir.appendingPathComponent("profiles.json")
    let store = ProfileStore(directory: dir)
    _ = try store.create(name: "A", config: sampleCfg)
    check("hardening: pre-existing 0755 dir tightened to 0700", mode(dir) == 0o700, "\(String(describing: mode(dir)))")
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    _ = try store.list()
    check("hardening: loose file tightened to 0600 on load", mode(file) == 0o600)

    // Symlinked profiles.json refused.
    let real = dir.appendingPathComponent("real.json")
    try fm.moveItem(at: file, to: real)
    try fm.createSymbolicLink(at: file, withDestinationURL: real)
    expectStoreError("hardening: symlinked profiles.json refused", .io) { _ = try store.list() }
    try fm.removeItem(at: file); try fm.moveItem(at: real, to: file)

    // Stale temp files from a crash are removed on next save.
    let stale = dir.appendingPathComponent(".profiles-stale.tmp")
    fm.createFile(atPath: stale.path, contents: Data("x".utf8))
    _ = try store.create(name: "B", config: sampleCfg)
    check("hardening: stale temp removed on save", !fm.fileExists(atPath: stale.path))

    // Duplicate ids / names in a hand-edited file are corrupt.
    let p = Profile(name: "D", config: sampleCfg)
    try JSONEncoder().encode([p, p]).write(to: file)
    expectStoreError("hardening: duplicate ids treated as corrupt", .corruptStore) { _ = try store.list() }

    // Line injection via config values.
    var evil = sampleCfg; evil.hostname = "x\nhostname=evil"
    let fresh = ProfileStore(directory: tempDir())
    expectStoreError("config: newline in value rejected on create", .invalidConfig) { _ = try fresh.create(name: "E", config: evil) }
    var empty = sampleCfg; empty.assetURL = ""
    expectStoreError("config: empty value rejected on create", .invalidConfig) { _ = try fresh.create(name: "E", config: empty) }
    try? fm.removeItem(at: dir.deletingLastPathComponent())
} catch { check("hardening: setup", false, "\(error)") }

do {
    let p = Profile(name: "rt", config: sampleCfg)
    let back = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(p))
    check("profile: JSON round-trip all fields", back == p)
} catch { check("profile: JSON round-trip", false, "\(error)") }

// MARK: BundleLocator + CfgWriter

func makeFakeBundle(execs: Bool = true, cfg: String? = spirit) -> URL {
    let root = tempDir().appendingPathComponent("Fake.app")
    let fm = FileManager.default
    try? fm.createDirectory(at: root.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: root.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    if execs { fm.createFile(atPath: root.appendingPathComponent("Contents/MacOS/game").path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o755]) }
    if let cfg { fm.createFile(atPath: root.appendingPathComponent("Contents/Resources/cake.cfg").path, contents: Data(cfg.utf8)) }
    return root
}
func expectBundleError(_ name: String, _ url: URL, _ expected: BundleError) {
    do { _ = try BundleLocator.validate(url); check(name, false, "no error thrown") }
    catch let e as BundleError { check(name, e == expected, "got \(e)") }
    catch { check(name, false, "wrong error type \(error)") }
}
func expectWriterError(_ name: String, _ expected: CfgWriterError, _ body: () throws -> Void) {
    do { try body(); check(name, false, "no error thrown") }
    catch let e as CfgWriterError { check(name, e == expected, "got \(e)") }
    catch { check(name, false, "wrong error type \(error)") }
}

do {
    let fm = FileManager.default
    let good = makeFakeBundle()
    let bundle = try BundleLocator.validate(good)
    check("bundle: valid fake accepted", bundle.cfgURL.path.hasSuffix("Contents/Resources/cake.cfg"))
    expectBundleError("bundle: missing path rejected", good.appendingPathComponent("nope"), .notFound)
    let file = tempDir().appendingPathComponent("f"); try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true); fm.createFile(atPath: file.path, contents: Data())
    expectBundleError("bundle: regular file rejected", file, .notADirectory)
    expectBundleError("bundle: no cake.cfg rejected", makeFakeBundle(cfg: nil), .missingConfig)
    let linked = makeFakeBundle(cfg: nil)
    try fm.createSymbolicLink(atPath: linked.appendingPathComponent("Contents/Resources/cake.cfg").path, withDestinationPath: "/etc/hosts")
    expectBundleError("bundle: symlinked cake.cfg rejected", linked, .configNotRegularFile)
    expectBundleError("bundle: empty MacOS rejected", makeFakeBundle(execs: false), .missingExecutable)

    // symlinked Resources dir (review: lstat only checks last component)
    let sl = makeFakeBundle(cfg: nil)
    let outside = tempDir(); try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    fm.createFile(atPath: outside.appendingPathComponent("cake.cfg").path, contents: Data(spirit.utf8))
    try fm.removeItem(at: sl.appendingPathComponent("Contents/Resources"))
    try fm.createSymbolicLink(atPath: sl.appendingPathComponent("Contents/Resources").path, withDestinationPath: outside.path)
    expectBundleError("bundle: symlinked Resources dir rejected", sl, .configNotRegularFile)
    // only dotfile / non-executable in MacOS
    let dot = makeFakeBundle(execs: false)
    fm.createFile(atPath: dot.appendingPathComponent("Contents/MacOS/.DS_Store").path, contents: Data("x".utf8))
    expectBundleError("bundle: dotfile-only MacOS rejected", dot, .missingExecutable)

    let cfgB = try CakeConfig.parse(spirit.replacingOccurrences(of: "127.0.0.1", with: "glc.example"))
    let profile = Profile(name: "glc", config: cfgB)

    // running = true refuses, leaves everything untouched
    let r1 = try BundleLocator.validate(makeFakeBundle())
    expectWriterError("writer: running game refused", .gameRunning) { try CfgWriter(bundle: r1, isGameRunning: { true }).apply(profile) }
    let r1dir = r1.cfgURL.deletingLastPathComponent()
    check("writer: refused leaves cfg + no backup", try String(contentsOf: r1.cfgURL, encoding: .utf8) == spirit
        && !fm.fileExists(atPath: r1dir.appendingPathComponent("cake.cfg.orig").path))

    // running = false: write lands byte-exact, backup holds original
    let w1 = CfgWriter(bundle: r1, isGameRunning: { false })
    try w1.apply(profile)
    check("writer: write byte-exact", try Data(contentsOf: r1.cfgURL) == Data(cfgB.serialize().utf8))
    let orig = r1dir.appendingPathComponent("cake.cfg.orig")
    check("writer: backup holds original", (try? String(contentsOf: orig, encoding: .utf8)) == spirit)
    check("writer: round-trip parse == profile.config", (try? CakeConfig.parse(String(contentsOf: r1.cfgURL, encoding: .utf8))) == cfgB)

    var bst = stat(); lstat(orig.path, &bst)
    check("writer: backup mode 0600", (bst.st_mode & 0o777) == 0o600)
    // second apply: backup not overwritten
    var cfgC = cfgB; cfgC.hostname = "other.example"
    try w1.apply(Profile(name: "c", config: cfgC))
    check("writer: backup not overwritten", (try? String(contentsOf: orig, encoding: .utf8)) == spirit)
    check("writer: no temp left on success", ((try? fm.contentsOfDirectory(atPath: r1dir.path)) ?? ["x.tmp"]).allSatisfy { !$0.hasSuffix(".tmp") })

    // invalid config: nothing written, no backup
    let r2 = try BundleLocator.validate(makeFakeBundle())
    var bad = cfgB; bad.hostname = "x\nhostname=evil"
    do { try CfgWriter(bundle: r2, isGameRunning: { false }).apply(Profile(name: "bad", config: bad)); check("writer: invalid config rejected", false, "no error") }
    catch { check("writer: invalid config rejected", error is CakeConfigError, "\(error)") }
    let r2dir = r2.cfgURL.deletingLastPathComponent()
    check("writer: invalid config leaves cfg, no backup, no temp",
          (try? String(contentsOf: r2.cfgURL, encoding: .utf8)) == spirit
          && ((try? fm.contentsOfDirectory(atPath: r2dir.path))?.sorted() ?? []) == ["cake.cfg"])

    // mode preserved
    let r3 = try BundleLocator.validate(makeFakeBundle())
    chmod(r3.cfgURL.path, 0o640)
    try CfgWriter(bundle: r3, isGameRunning: { false }).apply(profile)
    let mode = (try fm.attributesOfItem(atPath: r3.cfgURL.path)[.posixPermissions] as? NSNumber)?.intValue
    check("writer: file mode preserved", mode == 0o640, "mode \(String(describing: mode))")

    // permission denied maps to appManagementDenied
    let r4 = try BundleLocator.validate(makeFakeBundle())
    let r4dir = r4.cfgURL.deletingLastPathComponent()
    if geteuid() == 0 {
        print("SKIP  writer: permission denied mapped (running as root, directory permissions do not apply)")
    } else {
        chmod(r4dir.path, 0o555)
        expectWriterError("writer: permission denied mapped", .appManagementDenied) { try CfgWriter(bundle: r4, isGameRunning: { false }).apply(profile) }
        chmod(r4dir.path, 0o755)
        check("writer: denied leaves cfg untouched", (try? String(contentsOf: r4.cfgURL, encoding: .utf8)) == spirit)
        check("writer: denied leaves no temp file", ((try? fm.contentsOfDirectory(atPath: r4dir.path)) ?? ["x.tmp"]).allSatisfy { !$0.hasSuffix(".tmp") })
    }
} catch { check("bundle/writer: setup", false, "\(error)") }

// MARK: GameLauncher

final class FakeOpener: AppOpening, @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: [URL] = []
    private var _cfgAtOpen: [String?] = []
    let cfgURL: URL
    let failWith: Error?
    init(cfgURL: URL, failWith: Error? = nil) { self.cfgURL = cfgURL; self.failWith = failWith }
    var opened: [URL] { lock.lock(); defer { lock.unlock() }; return _opened }
    var cfgAtOpen: [String?] { lock.lock(); defer { lock.unlock() }; return _cfgAtOpen }
    private func record(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        _opened.append(url); _cfgAtOpen.append(try? String(contentsOf: cfgURL, encoding: .utf8))
    }
    func open(_ bundleURL: URL) async throws {
        record(bundleURL)
        if let failWith { throw failWith }
    }
}
struct OpenerBoom: Error {}
final class RunningFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var value: Bool { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
}

do {
    var cfgL = sampleCfg; cfgL.hostname = "launch.example"
    let prof = Profile(name: "l", config: cfgL)

    // success: cfg written before open, opener called once with bundle root
    let b1 = try BundleLocator.validate(makeFakeBundle())
    let f1 = FakeOpener(cfgURL: b1.cfgURL)
    let g1 = GameLauncher(bundle: b1, writer: CfgWriter(bundle: b1, isGameRunning: { false }), opener: f1)
    let res = try await g1.play(prof)
    check("launcher: opener called once with bundle root", f1.opened == [b1.root], "\(f1.opened)")
    check("launcher: cfg byte-exact after play", (try? String(contentsOf: b1.cfgURL, encoding: .utf8)) == cfgL.serialize())
    check("launcher: cfg written before open", f1.cfgAtOpen == [cfgL.serialize()], "\(f1.cfgAtOpen)")
    check("launcher: firstLaunchHint true", res.firstLaunchHint)

    // game running: not launched
    let b2 = try BundleLocator.validate(makeFakeBundle())
    let f2 = FakeOpener(cfgURL: b2.cfgURL)
    let g2 = GameLauncher(bundle: b2, writer: CfgWriter(bundle: b2, isGameRunning: { true }), opener: f2)
    do { _ = try await g2.play(prof); check("launcher: running -> applyFailed(.gameRunning)", false, "no error") }
    catch { check("launcher: running -> applyFailed(.gameRunning)", (error as? LaunchError) == .applyFailed(.gameRunning), "\(error)") }
    check("launcher: running -> opener not called", f2.opened.isEmpty)

    // invalid config: not launched
    let b3 = try BundleLocator.validate(makeFakeBundle())
    let f3 = FakeOpener(cfgURL: b3.cfgURL)
    let g3 = GameLauncher(bundle: b3, writer: CfgWriter(bundle: b3, isGameRunning: { false }), opener: f3)
    var badL = cfgL; badL.hostname = "x\nhostname=evil"
    do { _ = try await g3.play(Profile(name: "bad", config: badL)); check("launcher: invalid config -> error", false, "no error") }
    catch { check("launcher: invalid config -> error", error is LaunchError, "\(error)") }
    check("launcher: invalid config -> opener not called", f3.opened.isEmpty)
    check("launcher: invalid config -> cfg untouched", (try? String(contentsOf: b3.cfgURL, encoding: .utf8)) == spirit)

    // opener throws: launchFailed, cfg stays written
    let b4 = try BundleLocator.validate(makeFakeBundle())
    let f4 = FakeOpener(cfgURL: b4.cfgURL, failWith: OpenerBoom())
    let g4 = GameLauncher(bundle: b4, writer: CfgWriter(bundle: b4, isGameRunning: { false }), opener: f4)
    do { _ = try await g4.play(prof); check("launcher: opener throws -> launchFailed", false, "no error") }
    catch { if case .launchFailed = (error as? LaunchError) { check("launcher: opener throws -> launchFailed", true) } else { check("launcher: opener throws -> launchFailed", false, "\(error)") } }
    check("launcher: opener throws -> cfg stays written", (try? String(contentsOf: b4.cfgURL, encoding: .utf8)) == cfgL.serialize())
} catch { check("launcher: setup", false, "\(error)") }

// MARK: UI logic (Task 6)

let uiCfg = try! CakeConfig.parse(spirit)

// 1. validation
do {
    check("validation: valid -> no issues", ProfileValidation.issues(name: "A", config: uiCfg, otherNames: []).isEmpty)
    var c = uiCfg; c.hostname = ""
    check("validation: empty -> required", ProfileValidation.issues(name: "A", config: c, otherNames: [])[.hostname] == .required)
    c = uiCfg; c.assetURL = "http://x/\n"
    check("validation: newline -> singleLine", ProfileValidation.issues(name: "A", config: c, otherNames: [])[.assetURL] == .singleLine)
    c = uiCfg; c.versionURL = "a\rb"
    check("validation: CR -> singleLine", ProfileValidation.issues(name: "A", config: c, otherNames: [])[.versionURL] == .singleLine)
    check("validation: blank name -> required", ProfileValidation.issues(name: "  ", config: uiCfg, otherNames: [])[.name] == .required)
    check("validation: duplicate name (case-insens) -> duplicateName",
          ProfileValidation.issues(name: "glc", config: uiCfg, otherNames: ["GLC"])[.name] == .duplicateName)
    check("validation: '=' in value is fine", { var d = uiCfg; d.hostname = "abc=="; return ProfileValidation.issues(name: "A", config: d, otherNames: []).isEmpty }())
}

// 2. play gate
do {
    let b = try BundleLocator.validate(makeFakeBundle())
    let p = Profile(name: "A", config: uiCfg)
    check("gate: all good -> nil", PlayGate.blocker(bundle: b, profile: p, gameRunning: false) == nil)
    check("gate: no bundle", PlayGate.blocker(bundle: nil, profile: p, gameRunning: false) == .noBundle)
    check("gate: no profile", PlayGate.blocker(bundle: b, profile: nil, gameRunning: false) == .noProfile)
    var bad = p; bad.config.hostname = ""
    check("gate: invalid profile", PlayGate.blocker(bundle: b, profile: bad, gameRunning: false) == .invalidProfile)
    check("gate: game running", PlayGate.blocker(bundle: b, profile: p, gameRunning: true) == .gameRunning)
} catch { check("gate: setup", false, "\(error)") }

// 3/4. naming + selection helpers
do {
    check("ops: default name", ProfileOps.newName(existing: []) == "New profile")
    check("ops: default name unique", ProfileOps.newName(existing: ["New profile", "new profile 2"]) == "New profile 3")
    check("ops: duplicate name", ProfileOps.copyName(of: "GLC", existing: ["GLC"]) == "GLC copy")
    check("ops: duplicate name unique", ProfileOps.copyName(of: "GLC", existing: ["GLC", "GLC copy"]) == "GLC copy 2")
    let ids = [UUID(), UUID(), UUID()]
    check("ops: delete middle -> same index", ProfileOps.selectionAfterDeleting(ids[1], from: ids) == ids[2])
    check("ops: delete last -> previous", ProfileOps.selectionAfterDeleting(ids[2], from: ids) == ids[1])
    check("ops: delete only -> nil", ProfileOps.selectionAfterDeleting(ids[0], from: [ids[0]]) == nil)
}

// 5. status mapping
do {
    check("status: appManagementDenied offers settings",
          StatusMessages.launch(.applyFailed(.appManagementDenied)).offersAppManagementSettings)
    check("status: appManagementDenied is error", StatusMessages.launch(.applyFailed(.appManagementDenied)).kind == .error)
    check("status: gameRunning text", StatusMessages.launch(.applyFailed(.gameRunning)).text.contains("running"))
    check("status: io text", StatusMessages.launch(.applyFailed(.io)).text.contains("cake.cfg"))
    check("status: launchFailed carries detail", StatusMessages.launch(.launchFailed("boom 7")).text.contains("boom 7"))
    check("status: invalidProfile names key", StatusMessages.launch(.invalidProfile(.emptyValue("hostname"))).text.contains("hostname"))
    check("status: bundle notFound", StatusMessages.bundle(.notFound).text.contains("not found"))
    check("status: bundle missingConfig", StatusMessages.bundle(.missingConfig).text.contains("cake.cfg"))
    check("status: idle carries hint", StatusMessages.idle.text.contains("re-downloads"))
}

// 7. settings persistence
do {
    let d = tempDir()
    let s = SettingsStore(directory: d)
    check("settings: default path", s.bundleURL == BundleLocator.defaultURL)
    try s.setBundleURL(URL(fileURLWithPath: "/tmp/Other.app"))
    check("settings: path survives reload", SettingsStore(directory: d).bundleURL.path == "/tmp/Other.app")
    try Data("{nope".utf8).write(to: d.appendingPathComponent("settings.json"))
    check("settings: corrupt -> default", SettingsStore(directory: d).bundleURL == BundleLocator.defaultURL)
} catch { check("settings: setup", false, "\(error)") }

// model: store, edit, play, corrupt banner, bundle
do {
    let dir = tempDir()
    let bundleURL = makeFakeBundle()
    let opener = FakeOpener(cfgURL: bundleURL.appendingPathComponent("Contents/Resources/cake.cfg"))
    let running = RunningFlag()
    let m = await LauncherModel(directory: dir, opener: opener, isGameRunning: { _ in running.value })
    await m.load()
    await MainActor.run {
        check("model: empty store -> no profiles", m.profiles.isEmpty && m.selectedID == nil && m.banner == nil)
        m.setBundleURL(bundleURL)
        check("model: valid bundle accepted", m.bundle != nil && m.bundleError == nil)
        check("model: play blocked, no profile", m.playBlocker == .noProfile)
        m.addProfile()
        check("model: add selects unsaved draft", m.selectedID != nil && m.profiles.count == 1)
        check("model: new draft invalid and locked", !m.issues.isEmpty && m.playBlocker == .editing && m.isEditing)
        check("model: draft not persisted", ((try? ProfileStore(directory: dir).list()) ?? [Profile(name: "x", config: uiCfg)]).isEmpty)
        check("model: valid draft saves", saveEdit(m) { $0.name = "Spirit"; $0.config = uiCfg })
        check("model: valid edit clears issues", m.issues.isEmpty)
        let saved = (try? ProfileStore(directory: dir).list()) ?? []
        check("model: valid draft persisted", saved.count == 1 && saved[0].name == "Spirit" && saved[0].config == uiCfg)
        check("model: selection follows persisted id", m.selectedID == saved.first?.id && m.profiles.count == 1)
        check("model: play enabled", m.playBlocker == nil)
        m.duplicateSelected()
        check("model: duplicate persisted + selected", m.profiles.count == 2 && m.selectedProfile?.name == "Spirit copy"
              && ((try? ProfileStore(directory: dir).list().count) ?? 0) == 2)
        m.beginEditing()
        m.updateDraft { $0.config.hostname = "" }
        check("model: invalid edit reports issue", m.issues[.hostname] == .required)
        check("model: invalid edit not persisted", ((try? ProfileStore(directory: dir).list().first { $0.name == "Spirit copy" }?.config.hostname) ?? "") == "127.0.0.1")
        m.updateDraft { $0.config.hostname = "127.0.0.1"; $0.name = "Spirit" }
        check("model: duplicate name flagged", m.issues[.name] == .duplicateName)
        check("model: duplicate name cannot be saved", !m.commitEdit() && m.isEditing)
        m.cancelEdit()
        m.deleteSelected()
        check("model: delete removes + reselects", m.profiles.count == 1 && m.selectedID == m.profiles.first?.id)
    }
    await m.play()
    await MainActor.run {
        check("model: play -> opener called once", opener.opened.count == 1)
        check("model: play -> cfg written before open", opener.cfgAtOpen.first == uiCfg.serialize())
        check("model: play -> lastApplied is the launched profile", m.lastAppliedID == m.selectedID && m.lastAppliedID != nil)
        check("model: play -> info status", m.status.kind == .info && m.status.text.contains("Spirit"))
    }
    running.value = true
    await MainActor.run {
        m.refreshRunning()
        check("model: running -> blocker gameRunning", m.playBlocker == .gameRunning && m.status.text.contains("running"))
    }
    await m.play()
    await MainActor.run { check("model: play while running -> no second launch", opener.opened.count == 1) }
    running.value = false
    await MainActor.run {
        m.refreshRunning()
        check("model: running cleared -> playable", m.playBlocker == nil)
        m.setBundleURL(URL(fileURLWithPath: "/nonexistent/Nope.app"))
        check("model: bad bundle -> Play blocked + status", m.bundle == nil && m.bundleError == .notFound && m.playBlocker == .noBundle
              && m.status.kind == .error)
    }
} catch { check("model: setup", false, "\(error)") }

// 6. corrupt store
do {
    let dir = tempDir()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("profiles.json")
    try Data("{broken".utf8).write(to: file)
    let m = await LauncherModel(directory: dir, opener: FakeOpener(cfgURL: file), isGameRunning: { _ in false })
    await m.load()
    await MainActor.run {
        check("model: corrupt store -> banner", m.banner?.contains("unreadable") == true)
        m.addProfile()
        m.updateDraft { $0.name = "X"; $0.config = uiCfg }
        m.commitEdit()
    }
    check("model: corrupt store left untouched", (try? Data(contentsOf: file)) == Data("{broken".utf8))
} catch { check("model: corrupt setup", false, "\(error)") }

await runServerProbeChecks()
await runClientVersionChecks()
await runFollowUpChecks()
await runLaunchStatusChecks()
await runNetworkTransportChecks()
await runModelStatusChecks()
runProfileImportChecks()
runDropSecretsChecks()
await runEditSessionChecks()
await runProfileFetchChecks()
await runProfileURLImportChecks()
await runHostnameDefaultChecks()
runListingParserChecks()
await runListingFetcherChecks()
try runListingStoreChecks()
runListingDocChecks()
await runListingBrowserChecks()
await runListingModelChecks()
runAppInfoChecks()
runWatermarkLayoutChecks()
runDocsChecks()
runInstallerDocsChecks()
await runClientVariantChecks()
runClientPatchCardChecks()
await runClientPatchModelChecks()
await runClientPatchSheetChecks()
runClientPatchStatusChecks()
await runUpdateCheckChecks()
runBumpVersionChecks()
runTestServerChecks()
runZipReaderChecks()
do { try runCfgWriterHardeningChecks() } catch { check("writer hardening: setup", false, "\(error)") }
do { try runCfgWriterSharedOpenChecks() } catch { check("writer shared open: setup", false, "\(error)") }
runRealZipChecks()
await runStoreHygieneChecks()
await runRealBundleChecks()

print("\n\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
