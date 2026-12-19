import Foundation
import LauncherCore

/// Per-URL scripted transport. A URL in `held` blocks until `release`. Records every GET.
final class ScriptedTransport: ProbeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String: (Int, Data)] = [:]
    private var held: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var log: [String] = []

    func set(_ url: String, status: Int = 200, _ body: Data) { lock.withLock { replies[url] = (status, body) } }
    func hold(_ url: String) { lock.withLock { _ = held.insert(url) } }
    var requests: [String] { lock.withLock { log } }
    func count(_ url: String) -> Int { lock.withLock { log.filter { $0 == url }.count } }

    func release(_ url: String) {
        let ws = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            held.remove(url)
            return waiters.removeValue(forKey: url) ?? []
        }
        ws.forEach { $0.resume() }
    }

    func get(_ url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> ProbeHTTPResponse {
        let key = url.absoluteString
        lock.withLock { log.append(key) }
        if lock.withLock({ held.contains(key) }) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let still = lock.withLock { () -> Bool in
                    if held.contains(key) { waiters[key, default: []].append(c); return true }
                    return false
                }
                if !still { c.resume() }
            }
        }
        guard let (status, body) = lock.withLock({ replies[key] }) else { throw URLError(.cannotConnectToHost) }
        return ProbeHTTPResponse(statusCode: status, body: body, finalURL: url, elapsedMs: 1)
    }
    func tcpConnect(host: String, port: Int, timeout: TimeInterval) async -> Bool { false }
}

/// Prober that tracks how many probes run at once.
final class CountingProber: ServerProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private(set) var maxRunning = 0
    private var log: [String] = []
    private var gate: [CheckedContinuation<Void, Never>] = []
    private var gated = false

    var calls: [String] { lock.withLock { log } }
    func gateAll() { lock.withLock { gated = true } }
    var waiting: Int { lock.withLock { gate.count } }
    /// Lets the oldest waiting probe finish.
    func releaseOne() { let c = lock.withLock { gate.isEmpty ? nil : gate.removeFirst() }; c?.resume() }
    func releaseAll() {
        let cs = lock.withLock { () -> [CheckedContinuation<Void, Never>] in gated = false; let g = gate; gate = []; return g }
        cs.forEach { $0.resume() }
    }

    func probe(versionURL: String, hostname: String) async -> ServerStatus {
        lock.withLock { running += 1; maxRunning = max(maxRunning, running); log.append(versionURL) }
        if lock.withLock({ gated }) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let wait = lock.withLock { () -> Bool in if gated { gate.append(c); return true }; return false }
                if !wait { c.resume() }
            }
        }
        lock.withLock { running -= 1 }
        return ServerStatus(state: .online, latencyMs: 7)
    }
}

private func entryJSON(_ n: Int) -> String {
    #"{"name":"Server \#(n)","hostname":"h\#(n).example","versionURL":"https://h\#(n).example/","assetURL":"https://a\#(n).example/"}"#
}
private func listingData(name: String = "Alpha", count: Int = 2) -> Data {
    Data(#"{"name":"\#(name)","servers":[\#((1...max(count, 1)).prefix(count).map { entryJSON($0) }.joined(separator: ","))]}"#.utf8)
}

private let urlA = "https://dir.example/a.json"
private let urlB = "https://dir.example/b.json"

@MainActor
private func makeBrowser(_ transport: ScriptedTransport, _ prober: ServerProbing) -> ListingBrowser {
    ListingBrowser(fetcher: ListingFetcher(transport: transport), prober: prober)
}

// MARK: plan item 5: ListingBrowser

@MainActor
func runListingBrowserChecks() async {
    // transitions idle -> fetching -> loaded, name from the JSON, entries probed once
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData()); t.hold(urlA)
        let p = FakeProber()
        for n in 1...2 { p.set("https://h\(n).example/", ServerStatus(state: .online, latencyMs: n)) }
        let b = makeBrowser(t, p)
        check("browser: starts idle with nothing selected", b.phase == .idle && b.selectedURL == nil)
        b.select(urlA)
        check("browser: select -> fetching", b.phase == .fetching && b.selectedURL == urlA)
        t.release(urlA)
        await b.waitForIdle()
        if case .loaded(let l) = b.phase { check("browser: loaded with the listing", l.name == "Alpha" && l.servers.count == 2) } else { check("browser: loaded", false, "\(b.phase)") }
        check("browser: display name comes from the JSON", b.displayName(for: urlA) == "Alpha", b.displayName(for: urlA))
        check("browser: outcome dot is loaded", b.outcomes[urlA] == true)
        check("browser: entry statuses filled", b.statuses[0]?.latencyMs == 1 && b.statuses[1]?.latencyMs == 2, "\(b.statuses)")
        check("browser: each entry probed exactly once", p.count("https://h1.example/") == 1 && p.count("https://h2.example/") == 1)
        await Task.yield()
        check("browser: no timer, no further probes", p.calls.count == 2 && t.count(urlA) == 1)
    }

    // before the first fetch the list shows the host; failure -> failed phase, retry works
    do {
        let t = ScriptedTransport()
        let b = makeBrowser(t, FakeProber())
        check("browser: before any fetch the name is the URL host", b.displayName(for: urlA) == "dir.example", b.displayName(for: urlA))
        b.select(urlA)
        await b.waitForIdle()
        check("browser: failed fetch -> failed phase and failed dot", b.phase == .failed(.unreachable) && b.outcomes[urlA] == false, "\(b.phase)")
        check("browser: failed listing shows no entries", b.statuses.isEmpty)
        t.set(urlA, listingData())
        b.refresh()
        await b.waitForIdle()
        if case .loaded = b.phase { check("browser: retry after failure loads", b.outcomes[urlA] == true) } else { check("browser: retry loads", false, "\(b.phase)") }
    }

    // a failed listing does not affect another listing; invalid listing is a failure too
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData(name: "Alpha")); t.set(urlB, Data("{}".utf8))
        let b = makeBrowser(t, FakeProber())
        b.select(urlA); await b.waitForIdle()
        b.select(urlB); await b.waitForIdle()
        check("browser: invalid listing fails with not-a-listing", b.phase == .failed(.invalidListing(.notListing)), "\(b.phase)")
        check("browser: other listing's outcome and name unaffected", b.outcomes[urlA] == true && b.displayName(for: urlA) == "Alpha")
    }

    // refresh while fetching is ignored; same-URL select while fetching is ignored; refresh refetches and reprobes
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData()); t.hold(urlA)
        let p = FakeProber()
        let b = makeBrowser(t, p)
        b.select(urlA); b.refresh(); b.select(urlA)
        while t.count(urlA) < 1 { await Task.yield() }
        for _ in 0..<10 { await Task.yield() }
        check("browser: refresh and re-select while fetching are ignored", t.count(urlA) == 1)
        t.release(urlA); await b.waitForIdle()
        b.refresh(); await b.waitForIdle()
        check("browser: manual refresh refetches and reprobes", t.count(urlA) == 2 && p.count("https://h1.example/") == 2, "\(t.count(urlA)) / \(p.count("https://h1.example/"))")
    }

    // switching listing cancels: a late result from the first is dropped
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData(name: "Alpha")); t.hold(urlA); t.set(urlB, listingData(name: "Beta"))
        let b = makeBrowser(t, FakeProber())
        b.select(urlA)
        b.select(urlB); await b.waitForIdle()
        t.release(urlA)
        await Task.yield(); await Task.yield()
        if case .loaded(let l) = b.phase { check("browser: switching drops the superseded fetch", l.name == "Beta" && b.selectedURL == urlB && b.outcomes[urlA] == nil) } else { check("browser: switching", false, "\(b.phase)") }
    }

    // leaving the tab (select nil) cancels fetch and probes, applies nothing late
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData()); t.hold(urlA)
        let b = makeBrowser(t, FakeProber())
        b.select(urlA)
        b.select(nil)
        t.release(urlA)
        await b.waitForIdle(); await Task.yield()
        check("browser: leaving cancels and leaves no draft or result", b.phase == .idle && b.selectedURL == nil && b.outcomes.isEmpty && b.statuses.isEmpty, "\(b.phase)")
    }
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData(count: 3))
        let p = CountingProber(); p.gateAll()
        let b = makeBrowser(t, p)
        b.select(urlA)
        while p.waiting < 3 { await Task.yield() }
        b.select(nil)
        p.releaseAll()
        await b.waitForIdle(); await Task.yield()
        check("browser: probes finishing after leaving apply nothing", b.statuses.isEmpty && b.phase == .idle, "\(b.statuses)")
    }

    // concurrency limit 8; the 9th waits for a free slot; slow probe does not delay the others
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData(count: 12))
        let p = CountingProber(); p.gateAll()
        let b = makeBrowser(t, p)
        b.select(urlA)
        while p.waiting < 8 { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        check("browser: at most 8 probes at once, the 9th waits", p.waiting == 8 && p.calls.count == 8, "waiting \(p.waiting) calls \(p.calls.count)")
        p.releaseOne()
        while p.calls.count < 9 { await Task.yield() }
        check("browser: a finished probe frees a slot for the next", p.calls.count == 9)
        check("browser: one finished status shows before the rest", b.statuses.count == 1, "\(b.statuses.count)")
        p.releaseAll()
        await b.waitForIdle()
        check("browser: all 12 probed, never above 8 at once", p.calls.count == 12 && p.maxRunning <= 8 && b.statuses.count == 12, "calls \(p.calls.count) max \(p.maxRunning)")
    }

    // L1 (review): leaving while 8 probes are held starts no 9th probe
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData(count: 12))
        let p = CountingProber(); p.gateAll()
        let b = makeBrowser(t, p)
        b.select(urlA)
        while p.waiting < 8 { await Task.yield() }
        b.select(nil)
        p.releaseAll()
        await b.waitForIdle()
        for _ in 0..<20 { await Task.yield() }
        check("browser: leaving starts no further probes", p.calls.count == 8, "calls \(p.calls.count)")
    }

    // nothing is fetched or probed for a listing that is not selected
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData()); t.set(urlB, listingData())
        let p = FakeProber()
        let b = makeBrowser(t, p)
        b.select(urlA); await b.waitForIdle()
        check("browser: only the selected listing is fetched and probed", t.count(urlB) == 0 && p.calls.count == 2)
    }

    // add entry -> draft with the entry's values, unique name, not hostname-defaulted
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData())
        let b = makeBrowser(t, FakeProber())
        b.select(urlA); await b.waitForIdle()
        guard case .loaded(let l) = b.phase else { check("browser: draft setup", false); return }
        let d = b.draft(for: l.servers[0], existingNames: [])
        check("browser: draft carries the four values", d.name == "Server 1" && d.config == l.servers[0].config && !d.hostnameDefaulted && !d.wasRenamed)
        let d2 = b.draft(for: l.servers[0], existingNames: ["server 1"])
        check("browser: draft name made unique, flagged renamed", d2.name == "Server 1 2" && d2.wasRenamed, d2.name)
    }

    // forget: removing the selected listing cancels it and drops its state
    do {
        let t = ScriptedTransport(); t.set(urlA, listingData())
        let b = makeBrowser(t, FakeProber())
        b.select(urlA); await b.waitForIdle()
        b.forget(urlA)
        check("browser: forget clears selection, phase and listing state", b.selectedURL == nil && b.phase == .idle && b.outcomes[urlA] == nil && b.displayName(for: urlA) == "dir.example")
    }
}

// MARK: plan item 6: model wiring

private struct ListingNoopOpener: AppOpening { func open(_ bundleURL: URL) async throws {} }

@MainActor
func runListingModelChecks() async {
    let dir = tempDir()
    let t = ScriptedTransport(); t.set(urlA, listingData(name: "Alpha"))
    func model(_ dir: URL, _ transport: ScriptedTransport, _ prober: ServerProbing = FakeProber()) -> LauncherModel {
        let m = LauncherModel(directory: dir, opener: ListingNoopOpener(), isGameRunning: { _ in false }, prober: prober, listingTransport: transport)
        m.load()
        return m
    }
    let probe = FakeProber()
    let m = model(dir, t, probe)
    check("listing model: starts with no listings", m.listingURLs.isEmpty)
    check("listing model: add listing", m.addListing(urlA) == .added && m.listingURLs == [urlA])
    check("listing model: adding selects and fetches it", m.listings.selectedURL == urlA && m.listings.phase == .fetching)
    await m.listings.waitForIdle()
    check("listing model: listing loads under its JSON name", m.listings.displayName(for: urlA) == "Alpha")
    check("listing model: duplicate and invalid are refused", m.addListing(urlA) == .duplicate && m.addListing("http://example.com/x") == .invalid(.httpsRequired) && m.listingURLs.count == 1)

    let m2 = model(dir, t)
    check("listing model: listings persist across a fresh model", m2.listingURLs == [urlA])

    // add entry
    guard case .loaded(let l) = m.listings.phase else { check("listing model: loaded for add", false); return }
    check("listing model: Add creates a normal profile, selects it",
          { if case .saved(let id) = m.addFromListing(l.servers[0]) { return m.profiles.contains { $0.id == id && $0.name == "Server 1" && $0.config == l.servers[0].config } && m.selectedID == id } else { return false } }())
    let again = m.addFromListing(l.servers[0])
    if case .saved(let id) = again { check("listing model: second Add gets a unique name", m.profiles.first { $0.id == id }?.name == "Server 1 2", "\(m.profiles.map(\.name))") } else { check("listing model: second Add", false, "\(again)") }
    check("listing model: Add survives a reload", model(dir, t).profiles.count == 2)

    // blocked while editing
    m.beginEditing()
    let before = m.profiles.count
    check("listing model: Add while editing is blocked", m.addFromListing(l.servers[0]) == .failed && m.profiles.count == before && m.canAddFromListing == false)
    m.cancelEdit()
    check("listing model: Add allowed again after editing", m.canAddFromListing)

    // L7: the added profile is probed
    await m.waitForProbes()
    check("listing model: Add probes the new profile", probe.count(l.servers[0].config.versionURL) >= 1, "\(probe.calls)")
    // remove while the fetch is still running cancels it
    do {
        let t2 = ScriptedTransport(); t2.set(urlA, listingData()); t2.hold(urlA)
        let m3 = model(tempDir(), t2)
        _ = m3.addListing(urlA)
        while t2.count(urlA) < 1 { await Task.yield() }
        m3.removeListing(urlA)
        t2.release(urlA)
        await m3.listings.waitForIdle()
        for _ in 0..<10 { await Task.yield() }
        check("listing model: removing a listing mid-fetch cancels it, no late result",
              m3.listings.phase == .idle && m3.listings.selectedURL == nil && m3.listings.outcomes.isEmpty && m3.listingURLs.isEmpty, "\(m3.listings.phase)")
    }

    // remove
    m.listings.select(urlA)
    m.removeListing(urlA)
    check("listing model: remove drops the URL, the selection and the persisted entry",
          m.listingURLs.isEmpty && m.listings.selectedURL == nil && model(dir, t).listingURLs.isEmpty)

    // #84: a failed write keeps the listing and tells the user. (Skipped as root: a read-only directory is still writable.)
    if getuid() != 0 {
        let d = tempDir()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path) }
        let m4 = model(d, t)
        _ = m4.addListing(urlA)
        m4.listings.select(urlA)
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: d.path)
        let ok = m4.removeListing(urlA)
        check("listing model #84: failed remove returns false, keeps the listing and selection, sets an error status",
              !ok && m4.listingURLs == [urlA] && m4.listings.selectedURL == urlA && m4.status.kind == .error && !m4.status.text.isEmpty, "\(m4.status)")
    }
}
