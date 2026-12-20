import Foundation
import LauncherCore

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_000_000)
    var date: Date { lock.withLock { t } }
    func advance(_ s: TimeInterval) { lock.withLock { t = t.addingTimeInterval(s) } }
}

private func cfg(_ url: String, host: String = "127.0.0.1") -> CakeConfig {
    CakeConfig(hostname: host, versionURL: url, assetURL: url)
}
private let urlA = "http://127.0.0.1:8001/"
private let urlB = "http://127.0.0.1:8002/"
private let urlC = "http://127.0.0.1:8003/"
private let online = ServerStatus(state: .online, latencyMs: 5)
/// Test helper: open (if needed), change and save the selected profile.
@MainActor @discardableResult
func saveEdit(_ m: LauncherModel, _ change: (inout Profile) -> Void) -> Bool {
    if !m.isEditing { m.beginEditing() }
    m.updateDraft(change)
    return m.commitEdit()
}

private struct Noop: AppOpening { func open(_ bundleURL: URL) async throws {} }

private struct Rig {
    var m: LauncherModel
    var a: UUID
    var b: UUID
    var dir: URL
    var prober: FakeProber
    var sleeper: FakeSleeper
    var clock: FakeClock
    var profilesFile: URL { dir.appendingPathComponent("profiles.json") }
    func storeBytes() -> Data? { try? Data(contentsOf: profilesFile) }
}

@MainActor
private func rig(opener: AppOpening = Noop()) throws -> Rig {
    let dir = tempDir()
    let store = ProfileStore(directory: dir)
    let a = try store.create(name: "A", config: cfg(urlA))
    let b = try store.create(name: "B", config: cfg(urlB))
    let prober = FakeProber(), sleeper = FakeSleeper(), clock = FakeClock()
    prober.set(urlA, online); prober.set(urlB, online); prober.set(urlC, online)
    let m = LauncherModel(directory: dir, opener: opener, isGameRunning: { _ in false }, prober: prober,
                          sleep: { try await sleeper.sleep($0) }, now: { clock.date })
    m.load()
    m.select(a.id)
    return Rig(m: m, a: a.id, b: b.id, dir: dir, prober: prober, sleeper: sleeper, clock: clock)
}

func runEditSessionChecks() async {
    do { // begin / draft isolation / cancel
        let r = try await MainActor.run { try rig() }
        await r.m.refreshStatuses()
        let before = r.storeBytes()
        await MainActor.run {
            check("edit: not editing by default", !r.m.isEditing && r.m.draft == nil)
            r.m.beginEditing()
            check("edit: begin copies the selected profile into the draft", r.m.isEditing && r.m.draft == r.m.selectedProfile)
            r.m.updateDraft { $0.name = "Changed"; $0.config.versionURL = urlC }
            check("edit: draft change leaves profiles untouched", r.m.profiles.first { $0.id == r.a }?.name == "A")
            check("edit: draft change leaves the store file untouched", r.storeBytes() == before)
            check("edit: draft change leaves status untouched", r.m.statuses[r.a] == online)
            r.m.cancelEdit()
            check("edit: cancel drops the draft", !r.m.isEditing && r.m.draft == nil)
            check("edit: cancel leaves profile, store and status unchanged",
                  r.m.profiles.first { $0.id == r.a }?.name == "A" && r.storeBytes() == before && r.m.statuses[r.a] == online
                  && r.m.issues.isEmpty)
        }
    } catch { check("edit: setup", false, "\(error)") }

    do { // commit valid: URL change -> immediate probe, no debounce
        let r = try await MainActor.run { try rig() }
        await r.m.refreshStatuses()
        r.prober.hold(urlC)
        let ok = await MainActor.run { () -> Bool in
            r.m.beginEditing()
            r.m.updateDraft { $0.config.versionURL = urlC; $0.config.assetURL = urlC }
            return r.m.commitEdit()
        }
        let stillEditing = await MainActor.run { r.m.isEditing }
        check("commit: valid draft returns true and ends editing", ok && !stillEditing)
        let stored = (try? ProfileStore(directory: r.dir).list().first { $0.id == r.a })?.config.versionURL
        check("commit: valid draft persisted", stored == urlC, "got \(String(describing: stored))")
        let sawChecking = await until { await MainActor.run { r.m.statuses[r.a]?.state == .checking } }
        check("commit: URL change clears status and starts a probe at once", sawChecking && r.sleeper.durations.isEmpty,
              "sleeps \(r.sleeper.durations)")
        let cleared = await MainActor.run { r.m.checkedAt[r.a] == nil }
        check("commit: URL change clears checkedAt", cleared)
        r.prober.release(urlC)
        await r.m.waitForProbes()
        await MainActor.run {
            check("commit: probe result lands", r.m.statuses[r.a] == online && r.prober.count(urlC) == 1)
            check("commit: checkedAt recorded from the clock", r.m.checkedAt[r.a] == r.clock.date)
        }
    } catch { check("commit: setup", false, "\(error)") }

    do { // name-only commit keeps status, no probe
        let r = try await MainActor.run { try rig() }
        await r.m.refreshStatuses()
        let calls = r.prober.calls.count
        await MainActor.run {
            r.m.beginEditing()
            r.m.updateDraft { $0.name = "Renamed" }
            check("commit: name-only returns true", r.m.commitEdit())
        }
        await r.m.waitForProbes()
        await MainActor.run {
            check("commit: name-only keeps status and starts no probe",
                  r.m.statuses[r.a] == online && r.prober.calls.count == calls && r.m.profiles.first { $0.id == r.a }?.name == "Renamed")
        }
    } catch { check("commit name: setup", false, "\(error)") }

    do { // invalid commits
        let r = try await MainActor.run { try rig() }
        let before = r.storeBytes()
        await MainActor.run {
            r.m.beginEditing()
            r.m.updateDraft { $0.name = "  " }
            check("invalid: blank name reported live, before commit", r.m.issues[.name] == .required)
            check("invalid: blank name commit returns false and stays editing", !r.m.commitEdit() && r.m.isEditing)
            r.m.updateDraft { $0.name = "B" }
            check("invalid: duplicate name flagged on the draft", r.m.issues[.name] == .duplicateName)
            check("invalid: duplicate commit refused", !r.m.commitEdit())
            r.m.updateDraft { $0.name = "A"; $0.config.hostname = "" }
            check("invalid: bad field flagged live", r.m.issues[.hostname] == .required)
            check("invalid: bad field commit refused", !r.m.commitEdit())
            check("invalid: nothing was saved", r.storeBytes() == before && r.m.profiles.first { $0.id == r.a }?.config.hostname == "127.0.0.1")
            r.m.cancelEdit()
            check("invalid: cancel clears the issues", r.m.issues.isEmpty)
        }
    } catch { check("invalid: setup", false, "\(error)") }

    do { // play blocked while editing; navigation refused
        let bundle = makeFakeBundle()
        let opener = FakeOpener(cfgURL: bundle.appendingPathComponent("Contents/Resources/cake.cfg"))
        let r = try await MainActor.run { try rig(opener: opener) }
        await MainActor.run {
            r.m.setBundleURL(bundle)
            check("lock: Play is available before editing", r.m.playBlocker == nil)
            r.m.beginEditing()
            check("lock: Play blocked while editing", r.m.playBlocker == .editing)
        }
        await r.m.play()
        await MainActor.run {
            check("lock: play() does nothing while editing", opener.opened.isEmpty)
            r.m.select(r.b)
            check("lock: select refused while editing", r.m.selectedID == r.a)
            r.m.deleteSelected()
            check("lock: delete refused while editing", r.m.profiles.count == 2)
            r.m.duplicateSelected()
            check("lock: duplicate refused while editing", r.m.profiles.count == 2)
            r.m.addProfile()
            check("lock: add refused while editing", r.m.profiles.count == 2 && r.m.selectedID == r.a)
            r.m.cancelEdit()
            r.m.select(r.b)
            check("lock: select works again after cancel", r.m.selectedID == r.b)
        }
    } catch { check("lock: setup", false, "\(error)") }

    do { // new profile flow
        let r = try await MainActor.run { try rig() }
        let draftID = await MainActor.run { () -> UUID in
            r.m.addProfile()
            return r.m.selectedID!
        }
        await MainActor.run {
            check("new: add opens an unsaved draft in edit mode", r.m.isEditing && r.m.draft?.id == draftID && r.m.profiles.count == 3)
            r.m.cancelEdit()
            check("new: cancel removes the draft and restores the old selection",
                  r.m.profiles.count == 2 && r.m.selectedID == r.a && !r.m.isEditing)
            check("new: cancelled draft never reached the store", ((try? ProfileStore(directory: r.dir).list().count) ?? 0) == 2)
        }
        let newID = await MainActor.run { () -> UUID in
            r.m.addProfile()
            r.m.updateDraft { $0.name = "Fresh"; $0.config = cfg(urlC) }
            check("new: commit saves", r.m.commitEdit())
            return r.m.selectedID!
        }
        await r.m.waitForProbes()
        await MainActor.run {
            check("new: saved profile gets a new id and is selected", newID != draftID && r.m.profiles.count == 3
                  && ((try? ProfileStore(directory: r.dir).list().count) ?? 0) == 3)
            check("new: saved profile is probed", r.m.statuses[newID] == online && r.m.statuses[draftID] == nil)
        }
    } catch { check("new: setup", false, "\(error)") }

    do { // name suggestion
        let r = try await MainActor.run { try rig() }
        r.prober.set(urlC, ServerStatus(state: .online, latencyMs: 4, derivedName: "Local test"))
        let id = await MainActor.run { () -> UUID in
            r.m.addProfile()
            r.m.updateDraft { $0.config = cfg(urlC) } // name untouched
            _ = r.m.commitEdit()
            return r.m.selectedID!
        }
        await r.m.waitForProbes()
        await MainActor.run {
            check("suggest: untouched default name takes the server's name", r.m.profiles.first { $0.id == id }?.name == "Local test")
            check("suggest: suggestion is persisted", (try? ProfileStore(directory: r.dir).list().first { $0.id == id })?.name == "Local test")
        }
        r.prober.set(urlC, ServerStatus(state: .online, latencyMs: 4, derivedName: "Other"))
        await r.m.refreshStatuses()
        await MainActor.run { check("suggest: only applied once", r.m.profiles.first { $0.id == id }?.name == "Local test") }

        let r2 = try await MainActor.run { try rig() }
        r2.prober.set(urlC, ServerStatus(state: .online, latencyMs: 4, derivedName: "Local test"))
        let id2 = await MainActor.run { () -> UUID in
            r2.m.addProfile()
            r2.m.updateDraft { $0.name = "Mine"; $0.config = cfg(urlC) }
            _ = r2.m.commitEdit()
            return r2.m.selectedID!
        }
        await r2.m.waitForProbes()
        await MainActor.run { check("suggest: a name the user typed is never overwritten", r2.m.profiles.first { $0.id == id2 }?.name == "Mine") }

        let r3 = try await MainActor.run { try rig() }
        r3.prober.set(urlC, ServerStatus(state: .online, latencyMs: 4, derivedName: "A"))
        let id3 = await MainActor.run { () -> UUID in
            r3.m.addProfile()
            r3.m.updateDraft { $0.config = cfg(urlC) }
            _ = r3.m.commitEdit()
            return r3.m.selectedID!
        }
        await r3.m.waitForProbes()
        await MainActor.run {
            check("suggest: a name already taken is skipped",
                  r3.m.profiles.first { $0.id == id3 }?.name == "New profile"
                  && (try? ProfileStore(directory: r3.dir).list().first { $0.id == id3 }?.name) == "New profile")
        }
    } catch { check("suggest: setup", false, "\(error)") }

    do { // suggestion skipped while that profile's draft is open; cancel with no prior selection; load resets session
        let r = try await MainActor.run { try rig() }
        r.prober.set(urlC, ServerStatus(state: .online, latencyMs: 4, derivedName: "Local test"))
        r.prober.hold(urlC)
        let id = await MainActor.run { () -> UUID in
            r.m.addProfile()
            r.m.updateDraft { $0.config = cfg(urlC) }
            _ = r.m.commitEdit()
            return r.m.selectedID!
        }
        _ = await until { r.prober.count(urlC) == 1 }
        await MainActor.run { r.m.beginEditing() } // user opens the new profile before the probe lands
        r.prober.release(urlC)
        await r.m.waitForProbes()
        await MainActor.run {
            check("suggest: skipped while that profile is being edited", r.m.profiles.first { $0.id == id }?.name == "New profile",
                  "name \(String(describing: r.m.profiles.first { $0.id == id }?.name))")
            r.m.cancelEdit()
        }

        let dir = tempDir()
        let empty = await LauncherModel(directory: dir, opener: Noop(), isGameRunning: { _ in false })
        await MainActor.run {
            empty.load()
            empty.addProfile()
            empty.cancelEdit()
            check("new: cancelling the first-ever draft leaves nothing selected", empty.selectedID == nil && empty.profiles.isEmpty && !empty.isEditing)
        }
        let r2 = try await MainActor.run { try rig() }
        await MainActor.run {
            r2.m.beginEditing()
            r2.m.load()
            check("load: reloading clears a stale draft and its issues", !r2.m.isEditing && r2.m.draft == nil && r2.m.issues.isEmpty)
        }
    } catch { check("session extras: setup", false, "\(error)") }

    do { // corrupt store
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("profiles.json")
        try Data("{broken".utf8).write(to: file)
        let m = await LauncherModel(directory: dir, opener: Noop(), isGameRunning: { _ in false })
        await MainActor.run {
            m.load()
            m.addProfile()
            m.updateDraft { $0.name = "X"; $0.config = cfg(urlC) }
            check("corrupt: commit refused", !m.commitEdit() && m.isEditing)
        }
        check("corrupt: store file untouched", (try? Data(contentsOf: file)) == Data("{broken".utf8))
    } catch { check("corrupt: setup", false, "\(error)") }

    do { // clock stamps
        let r = try await MainActor.run { try rig() }
        await r.m.refreshStatuses()
        await MainActor.run { check("clock: refresh stamps checkedAt", r.m.checkedAt[r.a] == r.clock.date && r.m.checkedAt[r.b] == r.clock.date) }
        r.clock.advance(30)
        await r.m.refreshStatuses()
        await MainActor.run { check("clock: next refresh restamps", r.m.checkedAt[r.a] == r.clock.date) }
    } catch { check("clock: setup", false, "\(error)") }

    do { // import save
        let r = try await MainActor.run { try rig() }
        let good = ImportDraft(name: "Imported", config: cfg(urlC))
        let result = await MainActor.run { r.m.saveImport(good) }
        await r.m.waitForProbes()
        var savedID: UUID?
        if case .saved(let id) = result { savedID = id }
        check("import: valid draft saved", savedID != nil, "got \(result)")
        await MainActor.run {
            check("import: saved profile is selected and in the store",
                  r.m.selectedID == savedID && ((try? ProfileStore(directory: r.dir).list().first { $0.id == savedID })?.config == good.config))
            check("import: saved profile is probed", savedID.map { r.m.statuses[$0] == online } ?? false)
        }

        let count = await MainActor.run { r.m.profiles.count }
        let blank = await MainActor.run { r.m.saveImport(ImportDraft(name: " ", config: cfg(urlC))) }
        check("import: blank name rejected", blank == .invalid([.name: .required]), "got \(blank)")
        let dup = await MainActor.run { r.m.saveImport(ImportDraft(name: "A", config: cfg(urlC))) }
        check("import: duplicate name rejected", dup == .invalid([.name: .duplicateName]), "got \(dup)")
        await MainActor.run {
            check("import: rejected drafts save nothing", r.m.profiles.count == count)
            r.m.beginEditing()
            check("import: refused while editing", r.m.saveImport(ImportDraft(name: "Z", config: cfg(urlC))) == .failed)
        }
    } catch { check("import: setup", false, "\(error)") }

    check("version: label from short version string", AppVersion.label(info: ["CFBundleShortVersionString": "0.2.0"]) == "v0.2.0")
    check("version: no bundle info -> dev", AppVersion.label(info: nil) == "dev" && AppVersion.label(info: [:]) == "dev")
    check("version: blank or non-string -> dev", AppVersion.label(info: ["CFBundleShortVersionString": "  "]) == "dev"
          && AppVersion.label(info: ["CFBundleShortVersionString": 2]) == "dev")

    runPresentationChecks()
}

private func runPresentationChecks() {
    let now = Date(timeIntervalSince1970: 2_000_000)
    func pres(_ s: ServerStatus?, host: String = "127.0.0.1", ago: TimeInterval? = 12) -> ServerStatusPresentation {
        ServerStatusPresentation(status: s, hostname: host, checkedAt: ago.map { now.addingTimeInterval(-$0) }, now: now)
    }
    let on = pres(ServerStatus(state: .online, latencyMs: 42, banner: "Welcome to Local test!"))
    check("present: online label/symbol/tint", on.label == "Online" && on.symbol == .circle && on.tint == .online)
    check("present: online latency + port + host", on.latencyText == "42 ms" && on.portText == "39389 · open" && on.hostText == "127.0.0.1")
    check("present: online accessibility", on.accessibilityLabel == "Server online, 42 milliseconds", on.accessibilityLabel)
    check("present: last checked + banner", on.lastCheckedText == "12 s ago" && on.bannerText == "Welcome to Local test!", on.lastCheckedText)

    let st = pres(ServerStatus(state: .starting, latencyMs: 9))
    check("present: starting", st.label == "Starting" && st.symbol == .halfCircle && st.tint == .warning && st.portText == "unknown"
          && st.latencyText == "9 ms" && st.accessibilityLabel == "Server starting")
    let pa = pres(ServerStatus(state: .partial, latencyMs: 7))
    check("present: partial uses a diamond and says port closed", pa.label == "No game port" && pa.symbol == .diamond
          && pa.tint == .warning && pa.portText == "39389 · closed" && pa.accessibilityLabel == "Server reachable, game port closed")
    let off = pres(ServerStatus(state: .offline, reason: "Timed out after 2 s"))
    check("present: offline with reason", off.label == "Offline" && off.symbol == .cross && off.tint == .offline && off.latencyText == "—"
          && off.portText == "unknown" && off.reasonText == "Timed out after 2 s"
          && off.accessibilityLabel == "Server offline, timed out after 2 s", off.accessibilityLabel)
    check("present: online has no reason", on.reasonText == nil)
    check("present: reason is capitalized for display", pres(ServerStatus(state: .offline, reason: "unreachable")).reasonText == "Unreachable"
          && pres(ServerStatus(state: .offline, reason: "blocked URL")).reasonText == "Blocked URL")
    // #154: a policy-blocked URL is "Not checked", not Offline.
    do {
        let bl = pres(ServerStatus(state: .blocked, reason: "blocked URL"))
        check("present: blocked is Not checked, neutral, with accurate reason",
              bl.label == "Not checked" && bl.tint == .neutral && bl.portText == "unknown"
              && bl.reasonText == "This URL isn't probed (https, or http to this Mac only). Play still works.", "got \(bl.label) \(bl.tint) \(String(describing: bl.reasonText))")
        // Owner screenshot 2026-12-20: the blocked box also said "The server did not answer" and "Last checked: just now".
        check("present: blocked has no 'server did not answer' note and was never checked",
              bl.reasonNote == nil && bl.lastCheckedText == "—" && !bl.reasonIsError, "note \(String(describing: bl.reasonNote)) checked \(bl.lastCheckedText)")
        check("present: offline keeps the 'server did not answer' note and the error style",
              off.reasonNote == "The server did not answer. Check the URL on the Edit tab, or Refresh." && off.reasonIsError)
        // Same dot as a never-checked server (precedent); a new symbol would need a layout approval.
        let never = pres(nil, ago: nil)
        check("present: blocked shows the never-checked dot, not an offline one",
              bl.symbol == never.symbol && bl.tint == never.tint && bl.symbol != off.symbol && bl.tint != off.tint)
    }
    check("present: every state has its own symbol",
          Set([on.symbol, st.symbol, pa.symbol, off.symbol, pres(ServerStatus(state: .checking)).symbol]).count == 5)
    let ch = pres(ServerStatus(state: .checking))
    check("present: checking is hollow", ch.label == "Checking…" && ch.symbol == .hollow && ch.tint == .neutral
          && ch.accessibilityLabel == "Checking server")
    let none = pres(nil, ago: nil)
    check("present: never checked", none.label == "Not checked" && none.symbol == .hollow && none.lastCheckedText == "—"
          && none.latencyText == "—" && none.accessibilityLabel == "Server not checked")
    check("present: host trimmed, empty -> dash", pres(online, host: "  h.example ").hostText == "h.example" && pres(online, host: " ").hostText == "—")
    check("present: blank banner -> nil, real banner trimmed", pres(ServerStatus(state: .online, banner: "  ")).bannerText == nil
          && pres(ServerStatus(state: .online, banner: " Hi ")).bannerText == "Hi")
    check("present: relative time buckets",
          pres(online, ago: 3).lastCheckedText == "just now" && pres(online, ago: 59).lastCheckedText == "59 s ago"
          && pres(online, ago: 120).lastCheckedText == "2 min ago" && pres(online, ago: 7200).lastCheckedText == "2 h ago"
          && pres(online, ago: -5).lastCheckedText == "just now")
}
