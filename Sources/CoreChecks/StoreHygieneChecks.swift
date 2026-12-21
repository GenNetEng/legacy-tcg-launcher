import Foundation
import Darwin
import LauncherCore

private struct QuietOpener: AppOpening { func open(_ bundleURL: URL) async throws {} }

/// MVP 0.12.0 plan items 11 to 15 (#62, #59, #71, #60, #63, #53, #55): settings mode, invisible characters, failed-save cleanup,
/// typed bundle-error flag, and model checks.
func runStoreHygieneChecks() async {
    let fm = FileManager.default

    // 18: #62 settings.json is 0600
    do {
        let dir = tempDir()
        let s = SettingsStore(directory: dir)
        try s.setBundleURL(URL(fileURLWithPath: "/tmp/A.app"))
        let file = dir.appendingPathComponent("settings.json")
        check("settings: written 0600", mode(file) == 0o600, "mode \(String(describing: mode(file)).description)")
        chmod(file.path, 0o644)
        try s.setBundleURL(URL(fileURLWithPath: "/tmp/B.app"))
        check("settings: an existing 0644 file is tightened on the next write", mode(file) == 0o600, "mode \(String(describing: mode(file)))")
        check("settings: value kept", s.bundleURL.path == "/tmp/B.app")
    } catch { check("settings: #62 setup", false, "\(error)") }

    // 19, 20: #59 invisible characters in imported names
    do {
        let cfgText = spirit
        func name(_ n: String) throws -> String { try ProfileImport.draft(from: cfgText, existingNames: [], suggestedName: n).name }
        let dirty = "A\u{200B}B\u{FEFF}C\u{2060}D\u{206A}E\u{206F}F"
        let cleaned = try name(dirty)
        check("import name: U+200B, U+FEFF, U+2060, U+206A to U+206F are removed", cleaned == "ABCDEF", "got \(cleaned.unicodeScalars.map { String($0.value, radix: 16) })")
        check("import name: only invisible characters falls back to the host", try name("\u{200B}\u{2060}") == "127.0.0.1")
        // Joiners are format characters too: import strips them (owner decision 2026-12-20, #59). The listing parser keeps emoji joiners.
        let family = "\u{1F468}\u{200D}\u{1F469}"
        check("import name: U+200D and U+200C are stripped, as for every other format character",
              try name("Fam \(family)") == "Fam \u{1F468}\u{1F469}" && name("a\u{200C}b") == "ab")
        let json = #"{"name":"L\u200bX\ufeffY","servers":[{"name":"Z\u200bW","hostname":"h.example","versionURL":"https://h.example/","assetURL":"https://h.example/"}]}"#
        let listing = try ServerListing.parse(Data(json.utf8))
        check("listing name: invisible characters are removed too", listing.name == "LXY" && listing.servers.first?.name == "ZW", "got \(listing.name) \(listing.servers.first?.name ?? "")")
    } catch { check("import name: #59 setup", false, "\(error)") }

    // 21: #71 failed save leaves no temp file and the old file
    do {
        let dir = tempDir()
        var store = ProfileStore(directory: dir)
        _ = try store.create(name: "Keep", config: sampleCfg)
        let before = try Data(contentsOf: dir.appendingPathComponent("profiles.json"))
        store.writeFailure = { true }
        expectStoreError("save: a write failure is .io", .io) { _ = try store.create(name: "Other", config: sampleCfg) }
        let temps = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(".profiles-") }
        check("save: a failed save leaves no temp file", temps.isEmpty, "\(temps)")
        check("save: a failed save leaves profiles.json unchanged", (try? Data(contentsOf: dir.appendingPathComponent("profiles.json"))) == before)
    } catch { check("save: #71 setup", false, "\(error)") }

    // 22, 23: #60 typed bundle-error flag
    do {
        let dir = tempDir()
        let good = makeFixtureBundle("Typed.app", build: "2.95.0.5815")
        let m = await MainActor.run { () -> LauncherModel in
            let m = LauncherModel(directory: dir, opener: QuietOpener(), isGameRunning: { _ in false }, prober: FakeProber())
            m.load(); return m
        }
        await MainActor.run { m.setBundleURL(URL(fileURLWithPath: "/nonexistent/Missing.app")) }
        let err = await MainActor.run { m.status }
        check("bundle status: a missing bundle shows the bundle error", err == StatusMessages.bundle(.notFound), "got \(err.text)")
        await MainActor.run { m.setBundleURL(good.root) }
        let cleared = await MainActor.run { m.status }
        check("bundle status: cleared when the bundle becomes valid", cleared == StatusMessages.idle, "got \(cleared.text)")

        let unrelatedText = "Bundle export failed for an unrelated reason."
        await MainActor.run { m.setErrorStatusForChecks(unrelatedText); m.setBundleURL(good.root) }
        let kept = await MainActor.run { m.status }
        check("bundle status: an unrelated error that begins with Bundle is not cleared", kept.text == unrelatedText, "got \(kept.text)")
    }

    // 24: #63 selection changes while Play is in flight
    do {
        let dir = tempDir()
        let store = ProfileStore(directory: dir)
        var c2 = sampleCfg; c2.hostname = "other.example"
        let a = try store.create(name: "A", config: sampleCfg), b = try store.create(name: "B", config: c2)
        let fixture = makeFixtureBundle("Sel63.app", build: "2.95.0.5815")
        let held = HeldOpener()
        let m = await MainActor.run { () -> LauncherModel in
            let m = LauncherModel(directory: dir, opener: held, isGameRunning: { _ in false }, prober: FakeProber())
            m.load(); m.setBundleURL(fixture.root); m.select(a.id); return m
        }
        let task = Task { await m.play() }
        var waited = 0
        while !held.isOpening && waited < 300 { try? await Task.sleep(for: .milliseconds(10)); waited += 1 }
        await MainActor.run { m.select(b.id) }
        held.release()
        await task.value
        let applied = await MainActor.run { m.lastAppliedID }
        check("play: selection changed in flight leaves lastAppliedID on the applied profile", applied == a.id, "got \(String(describing: applied))")
    } catch { check("play: #63 setup", false, "\(error)") }

    // 25, 26: #53 CFBundleVersion shapes
    do {
        func build(_ value: Any) -> Int? {
            let b = makeFixtureBundle("V53.app", build: "x")
            let plist = try! PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": value], format: .xml, options: 0)
            try! plist.write(to: b.root.appendingPathComponent("Contents/Info.plist"))
            return ClientVersion.installedBuild(bundle: b.root)
        }
        check("installedBuild: a CFBundleVersion that is not a String reads as no build", build(5815) == nil)
        check("installedBuild: a dotless CFBundleVersion 5815 reads as 5815", build("5815") == 5815)
    }
}
