import Foundation
import LauncherCore

private let importCfg = """
hostname=game.example
versionURL=https://game.example/
assetURL=https://assets.example/
IOSAppSecret=ios-secret
AndroidAppSecret=android-secret
WindowsAppSecret=windows-secret
MacAppSecret=mac-secret
"""

private func importError(_ name: String, _ text: String, _ expected: CakeConfigError, existing: [String] = []) {
    do { _ = try ProfileImport.draft(from: text, existingNames: existing); check(name, false, "no error thrown") }
    catch let e as CakeConfigError { check(name, e == expected, "got \(e)") }
    catch { check(name, false, "wrong error type \(error)") }
}

func runProfileImportChecks() {
    let expected = try! CakeConfig.parse(importCfg)

    do {
        let d = try ProfileImport.draft(from: importCfg, existingNames: [])
        check("import: valid cfg -> config", d.config == expected)
        check("import: no suggestion -> name is hostname", d.name == "game.example", "got \(d.name)")
    } catch { check("import: valid cfg", false, "\(error)") }

    do {
        let d = try ProfileImport.draft(from: importCfg, existingNames: [], suggestedName: "Brandon's Server")
        check("import: suggested name used", d.name == "Brandon's Server", "got \(d.name)")
    } catch { check("import: suggested name", false, "\(error)") }

    do {
        let d = try ProfileImport.draft(from: importCfg, existingNames: [], suggestedName: "  \n ")
        check("import: blank suggestion falls back to hostname", d.name == "game.example", "got \(d.name)")
        let multi = try ProfileImport.draft(from: importCfg, existingNames: [], suggestedName: "Line one\nLine two\r")
        check("import: suggested name forced single line", !multi.name.contains("\n") && !multi.name.contains("\r") && !multi.name.isEmpty, "got \(multi.name.debugDescription)")
    } catch { check("import: name fallback", false, "\(error)") }

    do {
        let d = try ProfileImport.draft(from: importCfg + "\n", existingNames: [])
        check("import: trailing newline tolerated", d.config == expected)
        let crlf = try ProfileImport.draft(from: importCfg.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n", existingNames: [])
        check("import: CRLF tolerated", crlf.config == expected)
        let cr = try ProfileImport.draft(from: importCfg.replacingOccurrences(of: "\n", with: "\r"), existingNames: [])
        check("import: lone CR line endings tolerated", cr.config == expected)
        let padded = try ProfileImport.draft(from: "\n\n  " + importCfg.replacingOccurrences(of: "\n", with: "  \n  ") + "  \n\n", existingNames: [])
        check("import: surrounding whitespace and blank lines tolerated", padded.config == expected)
    } catch { check("import: whitespace tolerance", false, "\(error)") }

    do {
        let withEq = importCfg.replacingOccurrences(of: "ios-secret", with: "a=b=c")
        let d = try ProfileImport.draft(from: withEq, existingNames: [])
        check("import: value containing '=' kept", d.config.iosAppSecret == "a=b=c")
    } catch { check("import: '=' in value", false, "\(error)") }

    do {
        let reordered = importCfg.split(separator: "\n").reversed().joined(separator: "\n")
        let d = try ProfileImport.draft(from: reordered, existingNames: [])
        check("import: key order does not matter", d.config == expected)
    } catch { check("import: key order", false, "\(error)") }

    let lines = importCfg.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    importError("import: missing key rejected", lines.filter { !$0.hasPrefix("assetURL=") }.joined(separator: "\n"), .missingKey("assetURL"))
    importError("import: duplicate key rejected", importCfg + "\nhostname=other", .duplicateKey("hostname"))
    importError("import: unknown key rejected", importCfg + "\nextra=1", .unknownKey("extra"))
    importError("import: malformed line rejected", importCfg + "\nnoequals", .malformedLine(number: 8, text: ""))
    importError("import: malformed line text is redacted (may be a secret)", importCfg + "\nhunter2-secret", .malformedLine(number: 8, text: ""))
    importError("import: empty value rejected", importCfg.replacingOccurrences(of: "hostname=game.example", with: "hostname="), .emptyValue("hostname"))
    importError("import: interior blank line rejected with its line number",
                lines[0...2].joined(separator: "\n") + "\n\n" + lines[3...].joined(separator: "\n"),
                .malformedLine(number: 4, text: ""))
    do {
        _ = try ProfileImport.draft(from: "", existingNames: [])
        check("import: empty input rejected", false, "no error thrown")
    } catch { check("import: empty input rejected", error is CakeConfigError, "got \(error)") }
    do {
        _ = try ProfileImport.draft(from: " \n\r\n ", existingNames: [])
        check("import: whitespace-only input rejected", false, "no error thrown")
    } catch { check("import: whitespace-only input rejected", error is CakeConfigError, "got \(error)") }

    do {
        let d = try ProfileImport.draft(from: "\u{FEFF}" + importCfg, existingNames: [])
        check("import: UTF-8 BOM tolerated", d.config == expected)
        let long = try ProfileImport.draft(from: importCfg, existingNames: [], suggestedName: String(repeating: "x", count: 500))
        check("import: suggested name length capped", long.name.count == ProfileImport.maxNameLength, "got \(long.name.count)")
        let ctl = try ProfileImport.draft(from: importCfg, existingNames: [], suggestedName: "Fo\u{7}o\u{202E}")
        check("import: control characters stripped from name", !ctl.name.unicodeScalars.contains("\u{7}") && ctl.name.hasPrefix("Foo"), "got \(ctl.name.debugDescription)")
    } catch { check("import: BOM/length/control", false, "\(error)") }

    do {
        let d = try ProfileImport.draft(from: importCfg, existingNames: ["Game.Example"])
        check("import: duplicate name gets suffix (case-insensitive)", d.name == "game.example 2", "got \(d.name)")
        let s = try ProfileImport.draft(from: importCfg, existingNames: ["Brandon", "brandon 2"], suggestedName: "Brandon")
        check("import: duplicate suggested name -> next free suffix", s.name == "Brandon 3", "got \(s.name)")
    } catch { check("import: duplicate name", false, "\(error)") }
}
