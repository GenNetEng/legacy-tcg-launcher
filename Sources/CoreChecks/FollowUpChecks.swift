import Foundation
import LauncherCore
import Observation

private let readyBody = #"{"status":"ok","ready":true}"#
private let urlA = "http://127.0.0.1:8001/"
private let urlNew = "http://127.0.0.1:8009/"

private func cfg(_ url: String) -> CakeConfig {
    CakeConfig(hostname: "127.0.0.1", versionURL: url, assetURL: url)
}

private struct Rig {
    var m: LauncherModel
    var a: UUID
    var prober: FakeProber
    var sleeper: FakeSleeper
}

@MainActor
private func rig() throws -> Rig {
    let dir = tempDir()
    let a = try ProfileStore(directory: dir).create(name: "A", config: cfg(urlA))
    let prober = FakeProber(), sleeper = FakeSleeper()
    prober.set(urlA, ServerStatus(state: .online, latencyMs: 5)); prober.set(urlNew, ServerStatus(state: .online, latencyMs: 5))
    let m = LauncherModel(directory: dir, opener: FollowUpNoopOpener(), isGameRunning: { _ in false }, prober: prober,
                          sleep: { try await sleeper.sleep($0) })
    m.load(); m.select(a.id)
    return Rig(m: m, a: a.id, prober: prober, sleeper: sleeper)
}

private struct FollowUpNoopOpener: AppOpening { func open(_ bundleURL: URL) async throws {} }

func runFollowUpChecks() async {
    await runAllowedBaseChecks()
    runImportFollowUpChecks()
    await runModelFollowUpChecks()
}

// MARK: #22 allowedBase with a file segment

private func requestedHealth(_ versionURL: String) async -> [String] {
    let t = FakeProbeTransport(routes: ["/health": .reply(status: 200, body: readyBody)])
    _ = await ServerProbe(transport: t).probe(versionURL: versionURL, hostname: "127.0.0.1")
    return t.requested.map(\.absoluteString).filter { $0.hasSuffix("/health") }
}

private func runAllowedBaseChecks() async {
    let cases: [(String, String)] = [
        ("http://127.0.0.1:8000/version.json", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/a/b.json?x=1#f", "http://127.0.0.1:8000/a/health"),
        ("http://127.0.0.1:8000/spirit", "http://127.0.0.1:8000/spirit/health"),
        ("http://127.0.0.1:8000/spirit/", "http://127.0.0.1:8000/spirit/health"),
        ("http://127.0.0.1:8000", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/v1.2/", "http://127.0.0.1:8000/v1.2/health"),
        ("http://127.0.0.1:8000/spirit.v2", "http://127.0.0.1:8000/spirit.v2/health"), // #58: dotted directory, no extension
        ("http://127.0.0.1:8000/a/index.html", "http://127.0.0.1:8000/a/health"),
        ("http://127.0.0.1:8000/a/VERSION.JSON", "http://127.0.0.1:8000/a/health"), // extension match ignores case
        // #160 (tests 10 to 12): the known list grows, a trailing dot is dropped, dotted directories stay directories.
        ("http://127.0.0.1:8000/index.php", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/a/version.yaml", "http://127.0.0.1:8000/a/health"),
        ("http://127.0.0.1:8000/a/version.yml", "http://127.0.0.1:8000/a/health"),
        ("http://127.0.0.1:8000/app.js", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/x.cgi", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/x.asp", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/x.aspx", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/x.jsp", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/x.py", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/INDEX.PHP", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/version.json.", "http://127.0.0.1:8000/health"),
        ("http://127.0.0.1:8000/a/version.json.", "http://127.0.0.1:8000/a/health"),
        ("http://127.0.0.1:8000/app.v1.2", "http://127.0.0.1:8000/app.v1.2/health"),
        ("http://127.0.0.1:8000/api/", "http://127.0.0.1:8000/api/health"),
    ]
    for (input, expected) in cases {
        let got = await requestedHealth(input)
        check("allowedBase: \(input) -> \(expected)", got == [expected], "got \(got)")
    }
}

// MARK: #23 / #27 import

private func runImportFollowUpChecks() {
    let text = """
    hostname=127.0.0.1
    versionURL=http://127.0.0.1:8000/
    assetURL=http://127.0.0.1:8000/
    """
    func draft(_ name: String?, existing: [String] = []) -> ImportDraft? {
        try? ProfileImport.draft(from: text, existingNames: existing, suggestedName: name)
    }
    check("import: bidi controls stripped from name", draft("Evil\u{202E}name\u{200E}\u{2066}x\u{2069}")?.name == "Evilnamex",
          "got \(String(describing: draft("Evil\u{202E}name")?.name))")
    check("import: ordinary non-ASCII name kept", draft("Café ポケモン")?.name == "Café ポケモン")
    check("import: name made only of bidi controls falls back to hostname", draft("\u{202E}\u{200F}")?.name == "127.0.0.1")
    check("import: wasRenamed false for a free name", draft("Spirit")?.wasRenamed == false)
    check("import: wasRenamed true when the name is taken", draft("Spirit", existing: ["Spirit"]) .map { $0.wasRenamed && $0.name != "Spirit" } == true,
          "got \(String(describing: draft("Spirit", existing: ["Spirit"])))")
    check("import: wasRenamed false when hostname is the name", draft(nil)?.wasRenamed == false)
    check("import: wasRenamed true when hostname name is taken", draft(nil, existing: ["127.0.0.1"])?.wasRenamed == true)
    check("import: wasRenamed false for a multi-line suggested name", draft("Two\nLines")?.wasRenamed == false)
}

// MARK: #23 / #27 model

private func runModelFollowUpChecks() async {
    // Edit-triggered probes wait for the window to be active.
    do {
        let r = try await MainActor.run { try rig() }
        await MainActor.run {
            r.m.setActive(false)
            r.m.beginEditing()
            r.m.updateDraft { $0.config = cfg(urlNew) }
            check("inactive: commit saves", r.m.commitEdit())
        }
        await r.m.waitForProbes()
        check("inactive: save while inactive starts no probe", r.prober.count(urlNew) == 0, "calls \(r.prober.calls)")
        await MainActor.run { r.m.setActive(true) }
        check("inactive: becoming active probes the edited profile", await until { r.prober.count(urlNew) >= 1 })
        await MainActor.run { r.m.setActive(false) }
    } catch { check("inactive: setup", false, "\(error)") }

    do {
        let r = try await MainActor.run { try rig() }
        await MainActor.run {
            r.m.beginEditing()
            r.m.updateDraft { $0.config = cfg(urlNew) }
            _ = r.m.commitEdit()
        }
        await r.m.waitForProbes()
        check("active: save by default still probes", r.prober.count(urlNew) == 1, "calls \(r.prober.calls)")
        check("prune: finished probe task removed", await until { await MainActor.run { r.m.pendingProbeCount } == 0 })
    } catch { check("active: setup", false, "\(error)") }

    // Cancelled refresh must not clear the checking mark a newer refresh set.
    do {
        let r = try await MainActor.run { try rig() }
        r.prober.hold(urlA)
        let t1 = Task { await r.m.refreshStatuses() }
        check("generation: first refresh in flight", await until { r.prober.count(urlA) == 1 })
        t1.cancel()
        let t2 = Task { await r.m.refreshStatuses() }
        check("generation: second refresh in flight", await until { r.prober.count(urlA) == 2 })
        r.prober.releaseOne(urlA)
        await t1.value
        let st = await MainActor.run { r.m.statuses[r.a]?.state }
        check("generation: cancelled run leaves the newer run's checking mark", st == .checking, "got \(String(describing: st))")
        r.prober.release(urlA)
        await t2.value
        let end = await MainActor.run { r.m.statuses[r.a]?.state }
        check("generation: newer run result applied", end == .online, "got \(String(describing: end))")
    } catch { check("generation: setup", false, "\(error)") }

    // Manual refresh is skipped while one is in flight.
    do {
        let r = try await MainActor.run { try rig() }
        r.prober.hold(urlA)
        let t1 = Task { await r.m.refreshStatuses() }
        check("manual: refresh in flight", await until { r.prober.count(urlA) == 1 })
        await r.m.manualRefresh()
        check("manual: skipped while a refresh is in flight", r.prober.count(urlA) == 1, "count \(r.prober.count(urlA))")
        r.prober.release(urlA)
        await t1.value
        await r.m.manualRefresh()
        check("manual: runs when idle", r.prober.count(urlA) == 2, "count \(r.prober.count(urlA))")
    } catch { check("manual: setup", false, "\(error)") }

    // #57: a cancelled refresh that is still draining must not block the Refresh button.
    do {
        let r = try await MainActor.run { try rig() }
        r.prober.hold(urlA)
        let t1 = Task { await r.m.refreshStatuses() }
        check("manual-cancel: refresh in flight", await until { r.prober.count(urlA) == 1 })
        t1.cancel()
        let t2 = Task { await r.m.manualRefresh() }
        check("manual-cancel: manual refresh runs while the cancelled one drains", await until { r.prober.count(urlA) == 2 }, "count \(r.prober.count(urlA))")
        let busy = await MainActor.run { r.m.isRefreshing }
        check("manual-cancel: isRefreshing is true while the new run is in flight", busy)
        r.prober.release(urlA)
        await t1.value; await t2.value
        let idle = await MainActor.run { r.m.isRefreshing }
        check("manual-cancel: isRefreshing is false when all runs end", !idle)
    } catch { check("manual-cancel: setup", false, "\(error)") }

    // #161 (test 17): a view-style observer of isRefreshing is told when a run is cancelled.
    do {
        let r = try await MainActor.run { try rig() }
        r.prober.hold(urlA)
        let t1 = Task { await r.m.refreshStatuses() }
        check("observe-cancel: refresh in flight", await until { r.prober.count(urlA) == 1 })
        let notified = ObservedFlag()
        await MainActor.run {
            withObservationTracking { _ = r.m.isRefreshing } onChange: { notified.set() }
        }
        check("observe-cancel: not notified before the cancel", !notified.value)
        t1.cancel()
        check("observe-cancel: observer of isRefreshing is notified on cancel", await until { notified.value })
        r.prober.release(urlA)
        await t1.value
    } catch { check("observe-cancel: setup", false, "\(error)") }

    // #56 (test 16): a re-edit cancels the old probe; the old probe must not clear the new probe's checking mark.
    do {
        let r = try await MainActor.run { try rig() }
        r.prober.hold(urlA); r.prober.hold(urlNew)
        await MainActor.run {
            r.m.beginEditing(); r.m.updateDraft { $0.config = cfg(urlNew) }; _ = r.m.commitEdit()
        }
        check("edit-cancel: first edit probe in flight", await until { r.prober.count(urlNew) == 1 })
        await MainActor.run {
            r.m.beginEditing(); r.m.updateDraft { $0.config = cfg(urlA) }; _ = r.m.commitEdit()
        }
        let baseA = r.prober.count(urlA)
        check("edit-cancel: second edit probe in flight", await until { r.prober.count(urlA) > baseA })
        r.prober.releaseOne(urlNew) // the cancelled probe returns now
        try? await Task.sleep(for: .milliseconds(50))
        let st = await MainActor.run { r.m.statuses[r.a]?.state }
        check("edit-cancel: cancelled probe leaves the new probe's checking mark", st == .checking, "got \(String(describing: st))")
        r.prober.release(urlA)
        await r.m.waitForProbes()
        let end = await MainActor.run { r.m.statuses[r.a]?.state }
        check("edit-cancel: the new result lands", end == .online, "got \(String(describing: end))")
        r.prober.release(urlNew)
    } catch { check("edit-cancel: setup", false, "\(error)") }

    // #184 (test 2): deleting a profile while its edit probe is in flight leaves no mark and no task behind.
    do {
        let r = try await MainActor.run { try rig() }
        r.prober.hold(urlNew)
        await MainActor.run {
            r.m.beginEditing(); r.m.updateDraft { $0.config = cfg(urlNew) }; _ = r.m.commitEdit()
        }
        check("delete-cancel: edit probe in flight", await until { r.prober.count(urlNew) == 1 })
        await MainActor.run { r.m.deleteSelected() }
        r.prober.release(urlNew)
        try? await Task.sleep(for: .milliseconds(100)) // let the cancelled probe return and finish; a stale write would land now
        let left = await MainActor.run { (r.m.pendingProbeCount, r.m.statuses[r.a]) }
        check("delete-cancel: no probe task and no status entry for the deleted profile", left.0 == 0 && left.1 == nil, "got \(left)")
    } catch { check("delete-cancel: setup", false, "\(error)") }

    // #184 (test 3): an edit probe cancelled by a re-edit while the window is inactive does not leave a stuck checking mark.
    do {
        let r = try await MainActor.run { try rig() }
        r.prober.hold(urlNew)
        await MainActor.run {
            r.m.beginEditing(); r.m.updateDraft { $0.config = cfg(urlNew) }; _ = r.m.commitEdit()
        }
        check("inactive-cancel: edit probe in flight", await until { r.prober.count(urlNew) == 1 })
        await MainActor.run {
            r.m.setActive(false)
            r.m.beginEditing(); r.m.updateDraft { $0.config = cfg(urlA) }; _ = r.m.commitEdit()
        }
        r.prober.release(urlNew)
        try? await Task.sleep(for: .milliseconds(100)) // let the cancelled probe return; a stuck mark or a stale result would show now
        let st = await MainActor.run { r.m.statuses[r.a]?.state }
        check("inactive-cancel: no status entry once the cancelled probe has returned (no stuck checking mark)", st == nil, "got \(String(describing: st))")
    } catch { check("inactive-cancel: setup", false, "\(error)") }
}

private final class ObservedFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    func set() { lock.withLock { v = true } }
    var value: Bool { lock.withLock { v } }
}
