import Foundation
import LauncherCore

/// Scripted prober. Results keyed by versionURL; URLs in `held` block until `release`.
final class FakeProber: ServerProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [String: ServerStatus] = [:]
    private var held: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var log: [String] = []

    func set(_ url: String, _ status: ServerStatus) { lock.withLock { results[url] = status } }
    func hold(_ url: String) { lock.withLock { _ = held.insert(url) } }
    var calls: [String] { lock.withLock { log } }
    func count(_ url: String) -> Int { lock.withLock { log.filter { $0 == url }.count } }

    func release(_ url: String) {
        let ws = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            held.remove(url)
            return waiters.removeValue(forKey: url) ?? []
        }
        ws.forEach { $0.resume() }
    }

    /// Releases only the oldest waiter on `url`; the URL stays held for later waiters.
    func releaseOne(_ url: String) {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard var list = waiters[url], !list.isEmpty else { return nil }
            let first = list.removeFirst(); waiters[url] = list; return first
        }
        w?.resume()
    }

    func probe(versionURL: String, hostname: String) async -> ServerStatus {
        lock.withLock { log.append(versionURL) }
        if lock.withLock({ held.contains(versionURL) }) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let stillHeld = lock.withLock { () -> Bool in
                    if held.contains(versionURL) { waiters[versionURL, default: []].append(c); return true }
                    return false
                }
                if !stillHeld { c.resume() }
            }
        }
        return lock.withLock { results[versionURL] } ?? ServerStatus(state: .offline)
    }
}

/// Sleep that suspends until `releaseAll`, and honors cancellation.
final class FakeSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [Int: CheckedContinuation<Void, Error>] = [:]
    private var next = 0
    private var asked: [Duration] = []

    var durations: [Duration] { lock.withLock { asked } }
    var pending: Int { lock.withLock { waiters.count } }

    func sleep(_ d: Duration) async throws {
        let id = lock.withLock { () -> Int in next += 1; asked.append(d); return next }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let cancelled = lock.withLock { () -> Bool in
                    if Task.isCancelled { return true }
                    waiters[id] = c
                    return false
                }
                if cancelled { c.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let c = lock.withLock { waiters.removeValue(forKey: id) }
            c?.resume(throwing: CancellationError())
        }
    }

    func releaseAll() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            let v = Array(waiters.values); waiters.removeAll(); return v
        }
        all.forEach { $0.resume() }
    }
}

/// Polls `cond` for up to 2 s.
func until(_ cond: @escaping @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await cond() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

private func cfg(_ url: String, host: String = "127.0.0.1") -> CakeConfig {
    CakeConfig(hostname: host, versionURL: url, assetURL: url, iosAppSecret: "i", androidAppSecret: "a",
               windowsAppSecret: "w", macAppSecret: "m")
}

private let urlA = "http://127.0.0.1:8001/"
private let urlB = "http://127.0.0.1:8002/"
private let urlC = "http://127.0.0.1:8003/"
private let online = ServerStatus(state: .online, latencyMs: 5)
private let starting = ServerStatus(state: .starting, latencyMs: 9)

/// Model with two saved profiles A and B (written to the store before load, so no edit-probes fire).
@MainActor
private func makeModel(prober: FakeProber, sleeper: FakeSleeper) throws -> (LauncherModel, UUID, UUID) {
    let dir = tempDir()
    let store = ProfileStore(directory: dir)
    let a = try store.create(name: "A", config: cfg(urlA))
    let b = try store.create(name: "B", config: cfg(urlB))
    let m = LauncherModel(directory: dir, opener: NoopOpener(), isGameRunning: { _ in false },
                          prober: prober, pollInterval: .seconds(30), sleep: { try await sleeper.sleep($0) })
    m.load()
    return (m, a.id, b.id)
}

private struct NoopOpener: AppOpening { func open(_ bundleURL: URL) async throws {} }

func runModelStatusChecks() async {
    do {
        // refresh stores a status per profile
        let prober = FakeProber(), sleeper = FakeSleeper()
        prober.set(urlA, online); prober.set(urlB, starting)
        let (m, a, b) = try await makeModel(prober: prober, sleeper: sleeper)
        await m.refreshStatuses()
        await MainActor.run {
            check("status: refresh stores each profile's result", m.statuses[a] == online && m.statuses[b] == starting, "got \(m.statuses)")
        }
        check("status: no probes without setActive/refresh", prober.calls.count == 2) // only the refresh above
    } catch { check("status: refresh setup", false, "\(error)") }

    do {
        // checking while in flight; one slow probe does not block the other
        let prober = FakeProber(), sleeper = FakeSleeper()
        prober.set(urlA, online); prober.set(urlB, starting); prober.hold(urlA)
        let (m, a, b) = try await makeModel(prober: prober, sleeper: sleeper)
        let task = Task { await m.refreshStatuses() }
        let sawChecking = await until { await MainActor.run { m.statuses[a]?.state == .checking } }
        check("status: in-flight profile shows checking", sawChecking)
        let bDone = await until { await MainActor.run { m.statuses[b] == starting } }
        check("status: slow probe does not block others", bDone)
        prober.release(urlA)
        await task.value
        await MainActor.run { check("status: held probe lands after release", m.statuses[a] == online, "got \(String(describing: m.statuses[a]))") }
    } catch { check("status: in-flight setup", false, "\(error)") }

    do {
        // polling: immediate, then every 30 s, only while active
        let prober = FakeProber(), sleeper = FakeSleeper()
        prober.set(urlA, online); prober.set(urlB, starting)
        let (m, _, _) = try await makeModel(prober: prober, sleeper: sleeper)
        try? await Task.sleep(for: .milliseconds(50))
        check("poll: inactive model makes no probes", prober.calls.isEmpty)
        await MainActor.run { m.setActive(true) }
        let first = await until { prober.calls.count == 2 && sleeper.pending == 1 }
        check("poll: active probes all profiles at once, then sleeps 30 s",
              first && sleeper.durations == [.seconds(30)], "calls \(prober.calls) sleeps \(sleeper.durations)")
        sleeper.releaseAll()
        let second = await until { prober.calls.count == 4 }
        check("poll: next interval probes again", second, "calls \(prober.calls.count)")
        await MainActor.run { m.setActive(false) }
        let stopped = await until { sleeper.pending == 0 }
        check("poll: going inactive cancels the sleep", stopped)
        sleeper.releaseAll()
        try? await Task.sleep(for: .milliseconds(80))
        check("poll: no probes after going inactive", prober.calls.count == 4, "calls \(prober.calls.count)")
        await MainActor.run { m.setActive(true); m.setActive(true) }
        let once = await until { prober.calls.count >= 6 }
        try? await Task.sleep(for: .milliseconds(80))
        check("poll: setActive(true) twice starts one loop", once && prober.calls.count == 6 && sleeper.pending == 1,
              "calls \(prober.calls.count) pending \(sleeper.pending)")
        await MainActor.run { m.setActive(false) }
    } catch { check("poll: setup", false, "\(error)") }

    do {
        // saving a changed URL/host clears status and re-probes at once; other edits do nothing
        let prober = FakeProber(), sleeper = FakeSleeper()
        prober.set(urlA, online); prober.set(urlB, starting); prober.set(urlC, online)
        let (m, a, _) = try await makeModel(prober: prober, sleeper: sleeper)
        await m.refreshStatuses()
        await MainActor.run { saveEdit(m) { $0.name = "Renamed" } }
        let statusKept = await MainActor.run { m.statuses[a] == online }
        check("save: name-only edit keeps status and starts no probe", statusKept && prober.calls.count == 2)
        await MainActor.run { saveEdit(m) { $0.config.versionURL = urlC } }
        await m.waitForProbes()
        await MainActor.run { check("save: URL change re-probes the new URL", m.statuses[a] == online && prober.count(urlC) == 1 && sleeper.durations.isEmpty) }
        await MainActor.run { saveEdit(m) { $0.config.hostname = "other.example" } }
        await m.waitForProbes()
        await MainActor.run { check("save: hostname change re-probes", prober.count(urlC) == 2) }
    } catch { check("save: setup", false, "\(error)") }

    do {
        // stale in-flight result for an edited profile is discarded
        let prober = FakeProber(), sleeper = FakeSleeper()
        prober.set(urlA, online); prober.set(urlB, starting); prober.set(urlC, starting); prober.hold(urlA)
        let (m, a, _) = try await makeModel(prober: prober, sleeper: sleeper)
        prober.hold(urlC)
        let task = Task { await m.refreshStatuses() }
        _ = await until { prober.count(urlA) == 1 }
        await MainActor.run { saveEdit(m) { $0.config.versionURL = urlC } }
        _ = await until { prober.count(urlC) == 1 }
        prober.release(urlA) // old-URL result arrives while the new probe is still in flight
        await task.value
        await MainActor.run {
            check("stale: old-URL result is discarded while the new probe is in flight",
                  m.statuses[a]?.state != .online, "got \(String(describing: m.statuses[a]))")
        }
        prober.release(urlC)
        await m.waitForProbes()
        await MainActor.run { check("stale: new-URL probe lands", m.statuses[a] == starting, "got \(String(describing: m.statuses[a]))") }
    } catch { check("stale: setup", false, "\(error)") }

    do {
        // delete drops status and an in-flight result does not resurrect it
        let prober = FakeProber(), sleeper = FakeSleeper()
        prober.set(urlA, online); prober.set(urlB, starting); prober.hold(urlA)
        let (m, a, b) = try await makeModel(prober: prober, sleeper: sleeper)
        let task = Task { await m.refreshStatuses() }
        _ = await until { prober.count(urlA) == 1 }
        await MainActor.run { m.select(a); m.deleteSelected() }
        prober.release(urlA)
        await task.value
        await MainActor.run {
            check("delete: status dropped, in-flight result not resurrected", m.statuses[a] == nil && m.statuses[b] == starting,
                  "got \(m.statuses)")
        }
    } catch { check("delete: setup", false, "\(error)") }

    do {
        // blank draft is never probed
        let prober = FakeProber(), sleeper = FakeSleeper()
        let (m, _, _) = try await makeModel(prober: prober, sleeper: sleeper)
        await MainActor.run { m.addProfile() }
        let draftID = await MainActor.run { m.selectedID! }
        await m.refreshStatuses()
        await MainActor.run {
            check("status: blank draft not probed and has no status", m.statuses[draftID] == nil && prober.calls.allSatisfy { !$0.isEmpty },
                  "calls \(prober.calls)")
        }
    } catch { check("draft: setup", false, "\(error)") }

    do {
        // unsaved invalid draft is never probed; first save puts the status on the new id
        let prober = FakeProber(), sleeper = FakeSleeper()
        prober.set(urlA, online); prober.set(urlB, starting); prober.set(urlC, starting)
        let (m, _, _) = try await makeModel(prober: prober, sleeper: sleeper)
        let draftID = await MainActor.run { () -> UUID in
            m.addProfile()
            m.updateDraft { $0.name = ""; $0.config = cfg(urlC) }
            return m.selectedID!
        }
        let refused = await MainActor.run { !m.commitEdit() }
        await m.refreshStatuses()
        check("draft: invalid unsaved draft is refused and never probed", refused && prober.count(urlC) == 0, "calls \(prober.count(urlC))")
        let saved = await MainActor.run { () -> UUID in
            m.updateDraft { $0.name = "Saved draft" }
            m.commitEdit()
            return m.selectedID!
        }
        check("draft: first save assigns a new id", saved != draftID)
        await m.waitForProbes()
        await MainActor.run {
            check("draft: status lands on the saved profile's id", m.statuses[saved] == starting && m.statuses[draftID] == nil,
                  "got \(m.statuses)")
        }
    } catch { check("draft2: setup", false, "\(error)") }
}
