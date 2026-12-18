import Foundation
import LauncherCore

// #42: the four app secrets leave the model, the stored profiles and the written cake.cfg.
// These checks use only API that exists before and after the change, so they fail for the
// right reason (behaviour) before the implementation.

private let three = """
hostname=game.example
versionURL=https://game.example/
assetURL=https://assets.example/
"""
private let secretKeys = ["IOSAppSecret", "AndroidAppSecret", "WindowsAppSecret", "MacAppSecret"]
private let seven = three + "\n" + secretKeys.map { "\($0)=sekrit-\($0)" }.joined(separator: "\n")

private func parseErr(_ text: String) -> CakeConfigError? {
    do { _ = try CakeConfig.parse(text); return nil } catch let e as CakeConfigError { return e } catch { return nil }
}

func runDropSecretsChecks() {
    let fm = FileManager.default

    // MARK: parser (D1)
    check("secrets: 3-line snippet parses", parseErr(three) == nil && (try? CakeConfig.parse(three)) != nil)
    check("secrets: 7-line file parses", (try? CakeConfig.parse(seven)) != nil)
    var subsetsOK = true
    for mask in 0..<16 {
        let extra = secretKeys.enumerated().filter { mask & (1 << $0.offset) != 0 }.map { "\($0.element)=v" }
        if (try? CakeConfig.parse(([three] + extra).joined(separator: "\n"))) == nil { subsetsOK = false }
    }
    check("secrets: any subset of the four secret keys accepted", subsetsOK)
    check("secrets: empty secret value accepted and ignored", (try? CakeConfig.parse(three + "\nIOSAppSecret=")) != nil)
    check("secrets: secret key twice is duplicateKey", parseErr(three + "\nIOSAppSecret=a\nIOSAppSecret=b") == .duplicateKey("IOSAppSecret"))
    check("secrets: unknown key still rejected", parseErr(three + "\nextra=1") == .unknownKey("extra"))
    for key in ["hostname", "versionURL", "assetURL"] {
        let without = three.split(separator: "\n").filter { !$0.hasPrefix(key + "=") }.joined(separator: "\n")
        check("secrets: missing \(key) still missingKey", parseErr(without) == .missingKey(key))
    }

    // MARK: serialize (D2)
    if let cfg = try? CakeConfig.parse(seven) {
        let out = cfg.serialize()
        check("secrets: serialize of 7-line file is exactly the 3 lines, no trailing newline", out == three, "\(out.split(separator: "\n").count) lines")
        check("secrets: no secret text survives serialize", !out.contains("sekrit") && !out.contains("Secret"))
    } else { check("secrets: serialize of 7-line file", false, "did not parse") }
    if let cfg = try? CakeConfig.parse(three) { check("secrets: 3-line round-trip byte-identical", cfg.serialize() == three) }

    // MARK: real bundle cfg keeps its 3 URL keys
    let realPath = ProcessInfo.processInfo.environment["CORECHECKS_REAL_CFG"] ?? "app-bundle/macos/Contents/Resources/cake.cfg"
    if let data = fm.contents(atPath: realPath), let text = String(data: data, encoding: .utf8) {
        let want = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(3).joined(separator: "\n")
        let got = (try? CakeConfig.parse(text))?.serialize()
        check("secrets: real cake.cfg parses and its 3 URL keys survive", got == want)
    }

    // MARK: import (trailing newline tolerated, errors carry no values)
    for (label, text) in [("no trailing newline", three), ("trailing newline", three + "\n")] {
        check("secrets: import takes 3-line snippet, \(label)", (try? ProfileImport.draft(from: text, existingNames: [])) != nil)
    }
    do { _ = try ProfileImport.draft(from: three + "\nhunter2-sekrit", existingNames: [])
        check("secrets: malformed line still redacted", false, "no error")
    } catch let e as CakeConfigError {
        check("secrets: malformed line still redacted", e == .malformedLine(number: 4, text: ""))
    } catch { check("secrets: malformed line still redacted", false, "wrong error") }

    // MARK: store (D4): a 0.3.0 profiles.json (7 keys) loads; any write drops the secrets
    do {
        let dir = tempDir()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = dir.appendingPathComponent("profiles.json")
        let id = UUID().uuidString
        let legacy = """
        [{"id":"\(id)","name":"Old","config":{"hostname":"game.example","versionURL":"https://game.example/",\
        "assetURL":"https://assets.example/","iosAppSecret":"sekrit-i","androidAppSecret":"sekrit-a",\
        "windowsAppSecret":"sekrit-w","macAppSecret":"sekrit-m"}}]
        """
        try Data(legacy.utf8).write(to: file)
        let store = ProfileStore(directory: dir)
        let loaded = try store.list()
        check("secrets: 0.3.0 profiles.json (7 keys) loads", loaded.count == 1 && loaded[0].name == "Old")
        check("secrets: load does not rewrite the file (D4)", (try? String(contentsOf: file, encoding: .utf8))?.contains("sekrit-i") == true)
        _ = try store.create(name: "New", config: try CakeConfig.parse(three))
        let after = try String(contentsOf: file, encoding: .utf8)
        check("secrets: after a write the file has no secret keys or values", !after.contains("sekrit") && !after.lowercased().contains("secret"))
        check("secrets: file stays 0600 in a 0700 dir", mode(file) == 0o600 && mode(dir) == 0o700)
        check("secrets: both profiles survive the rewrite", try store.list().map(\.name) == ["Old", "New"])
        let again = try ProfileStore(directory: dir).list()
        check("secrets: 3-key file round-trips", again.count == 2 && again[1].config.hostname == "game.example")
        try? fm.removeItem(at: dir.deletingLastPathComponent())
    } catch { check("secrets: store legacy load", false, "\(error)") }

    // MARK: CfgWriter on a bundle copy
    do {
        let b = try BundleLocator.validate(makeFakeBundle(cfg: seven))
        let profile = Profile(name: "p", config: try CakeConfig.parse(seven))
        try CfgWriter(bundle: b, isGameRunning: { false }).apply(profile)
        let written = try String(contentsOf: b.cfgURL, encoding: .utf8)
        check("secrets: writer leaves a 3-line cake.cfg", written == three, "\(written.split(separator: "\n").count) lines")
        let orig = b.cfgURL.deletingLastPathComponent().appendingPathComponent("cake.cfg.orig")
        check("secrets: cake.cfg.orig still holds the original 7 lines", (try? String(contentsOf: orig, encoding: .utf8)) == seven)
        check("secrets: cake.cfg.orig stays 0600", mode(orig) == 0o600)
    } catch { check("secrets: writer", false, "\(error)") }

    // MARK: PlayGate / validation on three keys
    if let cfg = try? CakeConfig.parse(three) {
        check("secrets: 3 non-empty keys is playable",
              PlayGate.blocker(bundle: (try? BundleLocator.validate(makeFakeBundle())), profile: Profile(name: "p", config: cfg), gameRunning: false) == nil)
        var blank = cfg; blank.hostname = ""
        check("secrets: blank hostname is invalid",
              PlayGate.blocker(bundle: (try? BundleLocator.validate(makeFakeBundle())), profile: Profile(name: "p", config: blank), gameRunning: false) == .invalidProfile)
        check("secrets: validation flags only the three keys",
              ProfileValidation.issues(name: "A", config: blank, otherNames: []).keys.allSatisfy { [.hostname, .versionURL, .assetURL, .name].contains($0) })
        check("secrets: ProfileField has no secret fields", ProfileField.allCases.map(\.rawValue) == ["name", "hostname", "versionURL", "assetURL"],
              "\(ProfileField.allCases.map(\.rawValue))")
    }
}
