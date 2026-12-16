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
    check("spirit: fields parsed", cfg.hostname == "127.0.0.1" && cfg.versionURL == "http://127.0.0.1:8000/" && cfg.macAppSecret == "mac-secret")
} catch { check("spirit: parses", false, "\(error)") }

let realPath = "app-bundle/macos/Contents/Resources/cake.cfg"
if let data = FileManager.default.contents(atPath: realPath), let text = String(data: data, encoding: .utf8) {
    do {
        let cfg = try CakeConfig.parse(text)
        check("real cake.cfg: round-trip byte-identical", Data(cfg.serialize().utf8) == data)
    } catch { check("real cake.cfg: parses", false, "\(error)") }
} else {
    print("SKIP  real cake.cfg not found at \(realPath)")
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
expectError("empty value rejected", spirit.replacingOccurrences(of: "hostname=127.0.0.1", with: "hostname="), .emptyValue("hostname"))
do {
    let cfg = try CakeConfig.parse(spirit.replacingOccurrences(of: "ios-secret", with: "a=b=c"))
    check("value containing '=' kept", cfg.iosAppSecret == "a=b=c" && cfg.serialize().contains("IOSAppSecret=a=b=c"))
} catch { check("value containing '=' kept", false, "\(error)") }

print("\n\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
