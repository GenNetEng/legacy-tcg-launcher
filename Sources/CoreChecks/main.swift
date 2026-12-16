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

print("\n\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
