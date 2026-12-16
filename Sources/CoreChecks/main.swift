import Foundation
import LauncherCore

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
IOSAppSecret=ios-secret
AndroidAppSecret=android-secret
WindowsAppSecret=windows-secret
MacAppSecret=mac-secret
"""

// MARK: CakeConfig

do {
    let cfg = try CakeConfig.parse(spirit)
    check("spirit: round-trip byte-identical", cfg.serialize() == spirit)
    check("spirit: all 7 fields parsed", cfg == CakeConfig(
        hostname: "127.0.0.1", versionURL: "http://127.0.0.1:8000/", assetURL: "http://127.0.0.1:8000/",
        iosAppSecret: "ios-secret", androidAppSecret: "android-secret",
        windowsAppSecret: "windows-secret", macAppSecret: "mac-secret"))
} catch { check("spirit: parses", false, "\(error)") }

// The real file is a git-ignored fixture. Missing = FAIL unless explicitly skipped.
let realPath = ProcessInfo.processInfo.environment["CORECHECKS_REAL_CFG"]
    ?? "app-bundle/macos/Contents/Resources/cake.cfg"
if let data = FileManager.default.contents(atPath: realPath), let text = String(data: data, encoding: .utf8) {
    do {
        let cfg = try CakeConfig.parse(text)
        check("real cake.cfg: round-trip byte-identical", Data(cfg.serialize().utf8) == data)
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
expectError("malformed line rejected", spirit + "\nnoequals", .malformedLine(number: 8, text: "noequals"))
expectError("trailing newline rejected (strict)", spirit + "\n", .malformedLine(number: 8, text: ""))
expectError("CRLF rejected", spirit.replacingOccurrences(of: "\n", with: "\r\n"), .malformedLine(number: 1, text: "hostname=127.0.0.1\r"))
expectError("empty value rejected", spirit.replacingOccurrences(of: "hostname=127.0.0.1", with: "hostname="), .emptyValue("hostname"))
do {
    let cfg = try CakeConfig.parse(spirit.replacingOccurrences(of: "ios-secret", with: "a=b=c"))
    check("value containing '=' kept", cfg.iosAppSecret == "a=b=c" && cfg.serialize() == spirit.replacingOccurrences(of: "ios-secret", with: "a=b=c"))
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
    let garbage = Data("{not json \(sampleCfg.macAppSecret)".utf8)
    try garbage.write(to: file)
    let store = ProfileStore(directory: dir)
    expectStoreError("corrupt: list throws", .corruptStore) { _ = try store.list() }
    expectStoreError("corrupt: create throws", .corruptStore) { _ = try store.create(name: "x", config: sampleCfg) }
    expectStoreError("corrupt: update throws", .corruptStore) { try store.update(Profile(name: "x", config: sampleCfg)) }
    expectStoreError("corrupt: delete throws", .corruptStore) { try store.delete(UUID()) }
    check("corrupt: file bytes untouched", try Data(contentsOf: file) == garbage)
    let desc = "\(ProfileStoreError.corruptStore) \(ProfileStoreError.io) \(ProfileStoreError.duplicateName)"
    check("errors carry no secrets", !desc.contains(sampleCfg.macAppSecret))
    try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
} catch { check("corrupt: setup", false, "\(error)") }

do {
    let p = Profile(name: "rt", config: sampleCfg)
    let back = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(p))
    check("profile: JSON round-trip all fields", back == p)
} catch { check("profile: JSON round-trip", false, "\(error)") }

print("\n\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
