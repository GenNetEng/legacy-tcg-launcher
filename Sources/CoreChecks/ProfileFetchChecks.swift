import Foundation
import LauncherCore

/// Scripted single-URL transport that records what the fetcher asked for.
final class RecordingTransport: ProbeTransport, @unchecked Sendable {
    enum Reply { case body(status: Int, Data), fail }
    private let lock = NSLock()
    private let reply: Reply
    private(set) var requested: [URL] = []
    private(set) var timeouts: [TimeInterval] = []
    private(set) var caps: [Int] = []
    init(_ reply: Reply) { self.reply = reply }

    func get(_ url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> ProbeHTTPResponse {
        lock.withLock { requested.append(url); timeouts.append(timeout); caps.append(maxBytes) }
        switch reply {
        case .body(let status, let data): return ProbeHTTPResponse(statusCode: status, body: data, finalURL: url, elapsedMs: 5)
        case .fail: throw URLError(.timedOut)
        }
    }
    func tcpConnect(host: String, port: Int, timeout: TimeInterval) async -> Bool { false }
}

private let fetchCfg = """
hostname=game.example
versionURL=https://game.example/
assetURL=https://assets.example/
"""

private func urlOK(_ name: String, _ input: String, _ expected: String) {
    switch ProfileFetcher.validateURL(input) {
    case .success(let u): check(name, u.absoluteString == expected, "got \(u.absoluteString)")
    case .failure(let e): check(name, false, "got \(e)")
    }
}

private func urlBad(_ name: String, _ input: String, _ expected: ProfileFetchError) {
    switch ProfileFetcher.validateURL(input) {
    case .success(let u): check(name, false, "accepted \(u.absoluteString)")
    case .failure(let e): check(name, e == expected, "got \(e)")
    }
}

private func run(_ reply: RecordingTransport.Reply) async -> (Result<ImportDraft, ProfileFetchError>, RecordingTransport) {
    let t = RecordingTransport(reply)
    let r = await ProfileFetcher(transport: t).fetch(urlText: "https://game.example/cake.cfg", existingNames: [])
    return (r, t)
}

func runProfileFetchChecks() async {
    // Plan item 1: URL validation.
    urlOK("fetch url: https accepted", "https://host.example/path/cake.cfg", "https://host.example/path/cake.cfg")
    urlOK("fetch url: loopback ip http accepted", "http://127.0.0.1:8080/x", "http://127.0.0.1:8080/x")
    urlOK("fetch url: localhost http accepted", "http://localhost/x", "http://localhost/x")
    urlOK("fetch url: surrounding whitespace trimmed", "  \thttps://h.example/c\n ", "https://h.example/c")
    urlBad("fetch url: remote http rejected", "http://example.com", .httpsRequired)
    urlBad("fetch url: ftp rejected", "ftp://example.com/c", .invalidURL)
    urlBad("fetch url: empty rejected", "", .invalidURL)
    urlBad("fetch url: whitespace only rejected", "   \n", .invalidURL)
    urlBad("fetch url: no host rejected", "https:///path", .invalidURL)
    urlBad("fetch url: userinfo rejected", "https://a:b@h.example/", .invalidURL)
    urlBad("fetch url: user only rejected", "https://a@h.example/", .invalidURL)
    urlBad("fetch url: plain text rejected", "not a url", .invalidURL)

    // Plan item 2: fetcher.
    let (ok, okT) = await run(.body(status: 200, Data(fetchCfg.utf8)))
    if case .success(let d) = ok {
        check("fetch: 200 valid cfg gives draft", d.config.hostname == "game.example" && d.name == "game.example")
    } else { check("fetch: 200 valid cfg gives draft", false, "\(ok)") }
    for (label, body) in [("no trailing newline", fetchCfg), ("trailing newline", fetchCfg + "\n")] {
        if case .success(let d) = await run(.body(status: 200, Data(body.utf8))).0 {
            check("fetch: 3-line snippet, \(label)", d.config.assetURL == "https://assets.example/")
        } else { check("fetch: 3-line snippet, \(label)", false) }
    }
    check("fetch: timeout and cap passed to transport",
          okT.timeouts == [ProfileFetcher.timeout] && okT.caps == [ProfileFetcher.maxBytes]
          && ProfileFetcher.timeout == 10 && ProfileFetcher.maxBytes == 64 * 1024)
    check("fetch: exactly one request", okT.requested.count == 1)

    let (nf, _) = await run(.body(status: 404, Data("nope".utf8)))
    check("fetch: 404 gives status error", nf == .failure(.httpStatus(404)), "\(nf)")
    let (se, _) = await run(.body(status: 500, Data()))
    check("fetch: 500 gives status error", se == .failure(.httpStatus(500)), "\(se)")
    let (rd, rdT) = await run(.body(status: 302, Data(fetchCfg.utf8)))
    check("fetch: 3xx gives status error, no second request", rd == .failure(.httpStatus(302)) && rdT.requested.count == 1, "\(rd)")

    let (big, _) = await run(.body(status: 200, Data(repeating: 65, count: ProfileFetcher.maxBytes + 1)))
    check("fetch: body over cap gives too-large", big == .failure(.tooLarge), "\(big)")
    let atCap = Data(fetchCfg.utf8) + Data(repeating: 0x20, count: ProfileFetcher.maxBytes - fetchCfg.utf8.count)
    let (cap, _) = await run(.body(status: 200, atCap))
    if case .success = cap { check("fetch: body exactly at cap accepted", true) } else { check("fetch: body exactly at cap accepted", false, "\(cap)") }

    let (down, _) = await run(.fail)
    check("fetch: transport throw gives unreachable", down == .failure(.unreachable), "\(down)")
    let (bin, _) = await run(.body(status: 200, Data([0xFF, 0xFE, 0x00, 0xC3, 0x28])))
    check("fetch: non-UTF-8 gives not-text", bin == .failure(.notText), "\(bin)")

    for (label, body) in [("JSON", "{}"), ("JSON array", "[1]"), ("HTML", "<!doctype html><html>secret-CCC</html>"), ("padded JSON", "\n  {\"a\":1}")] {
        let (r, _) = await run(.body(status: 200, Data(body.utf8)))
        check("fetch: \(label) body gives not-a-cfg", r == .failure(.notCfg), "\(r)")
        if case .failure(let e) = r { check("fetch: not-a-cfg message names the problem, no body", e.message.contains("cake.cfg") && !e.message.contains("secret-CCC")) }
    }
    let (kv, _) = await run(.body(status: 200, Data("not a cfg line".utf8)))
    check("fetch: plain bad text keeps the line-number error", kv == .failure(.invalidConfig(.malformedLine(number: 1, text: ""))), "\(kv)")

    let bad = fetchCfg.replacingOccurrences(of: "assetURL=https://assets.example/", with: "this-line-holds-ios-secret-AAA")
    let (mal, _) = await run(.body(status: 200, Data(bad.utf8)))
    check("fetch: malformed cfg names the line, not the value",
          mal == .failure(.invalidConfig(.malformedLine(number: 3, text: ""))), "\(mal)")

    // Secrets never appear in any error message, whatever the failure.
    let withSecrets = Data((fetchCfg + "\nextra-ios-secret-AAA").utf8)
    let cases: [Result<ImportDraft, ProfileFetchError>] = [
        mal, down, bin, big, nf, rd,
        await run(.body(status: 200, withSecrets)).0,
        await run(.body(status: 200, Data(fetchCfg.replacingOccurrences(of: "\nassetURL=https://assets.example/", with: "").utf8))).0,
    ]
    var leaked = false
    var failuresSeen = 0
    for c in cases {
        guard case .failure(let e) = c else { continue }
        failuresSeen += 1
        let text = e.message + " " + String(describing: e)
        if text.contains("secret-AAA") || text.contains("secret-BBB") || text.contains("nope") { leaked = true }
    }
    check("fetch: no error string contains a secret or body", !leaked && failuresSeen == cases.count, "failures \(failuresSeen)/\(cases.count)")
    check("fetch: error messages are short and non-empty",
          [ProfileFetchError.invalidURL, .httpsRequired, .unreachable, .httpStatus(404), .tooLarge, .notText, .notCfg,
           .invalidConfig(.missingKey("hostname"))].allSatisfy { !$0.message.isEmpty && $0.message.count < 80 })
    let longKey = String(repeating: "k", count: 5000)
    check("fetch: hostile key name is truncated in messages",
          ProfileFetchError.invalidConfig(.unknownKey(longKey)).message.count < 80
          && ProfileFetchError.invalidConfig(.duplicateKey(longKey)).message.count < 80)
    check("fetch: status message names the code", ProfileFetchError.httpStatus(404).message.contains("404"))
    check("fetch: invalid url never reaches transport", await {
        let t = RecordingTransport(.fail)
        _ = await ProfileFetcher(transport: t).fetch(urlText: "http://example.com", existingNames: [])
        return t.requested.isEmpty
    }())
    let (dup, _) = await {
        let t = RecordingTransport(.body(status: 200, Data(fetchCfg.utf8)))
        return (await ProfileFetcher(transport: t).fetch(urlText: "https://game.example/cake.cfg", existingNames: ["game.example"]), t)
    }()
    if case .success(let d) = dup { check("fetch: taken name made unique with wasRenamed", d.wasRenamed && d.name != "game.example") }
    else { check("fetch: taken name made unique with wasRenamed", false, "\(dup)") }
}

/// Holds every GET until `release()`; counts requests. Honors task cancellation.
final class GatedTransport: ProbeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var _calls = 0
    private let reply: Data
    var calls: Int { lock.withLock { _calls } }
    init(reply: String) { self.reply = Data(reply.utf8) }
    func release() { lock.withLock { open = true } }

    func get(_ url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> ProbeHTTPResponse {
        lock.withLock { _calls += 1 }
        while !lock.withLock({ open }) { try await Task.sleep(for: .milliseconds(5)) }
        return ProbeHTTPResponse(statusCode: 200, body: reply, finalURL: url, elapsedMs: 5)
    }
    func tcpConnect(host: String, port: Int, timeout: TimeInterval) async -> Bool { false }
}

private func waitUntil(_ cond: @MainActor () -> Bool) async {
    for _ in 0..<400 { if await MainActor.run(body: cond) { return }; try? await Task.sleep(for: .milliseconds(5)) }
}

/// Plan item 3: sheet state, UI-framework-free.
func runProfileURLImportChecks() async {
    let goodURL = "https://game.example/cake.cfg"

    // idle -> fetching -> loaded
    let gate = GatedTransport(reply: fetchCfg)
    let s = await MainActor.run { ProfileURLImport(fetcher: ProfileFetcher(transport: gate)) }
    await MainActor.run {
        check("url import: starts idle, cannot fetch empty", s.phase == .idle && !s.canFetch)
        s.urlText = "   "
        check("url import: whitespace-only cannot fetch", !s.canFetch)
        s.urlText = goodURL
        check("url import: non-empty can fetch", s.canFetch)
    }
    let first = Task { await s.fetch(existingNames: []) }
    await waitUntil { s.phase == .fetching }
    await MainActor.run { check("url import: fetching state, fetch disabled", s.phase == .fetching && !s.canFetch) }
    await s.fetch(existingNames: [])
    check("url import: second fetch while in flight ignored", gate.calls == 1, "calls \(gate.calls)")
    gate.release()
    await first.value
    await MainActor.run {
        if case .loaded(let d) = s.phase { check("url import: success holds draft", d.config.hostname == "game.example") }
        else { check("url import: success holds draft", false, "\(s.phase)") }
    }

    // failure keeps URL text and allows retry
    let bad = await MainActor.run { ProfileURLImport(fetcher: ProfileFetcher(transport: RecordingTransport(.body(status: 404, Data())))) }
    await MainActor.run { bad.urlText = goodURL }
    await bad.fetch(existingNames: [])
    await MainActor.run {
        check("url import: failure state with reason", bad.phase == .failed(.httpStatus(404)), "\(bad.phase)")
        check("url import: failure keeps URL text and re-enables fetch", bad.urlText == goodURL && bad.canFetch)
    }

    // invalid URL fails without a request
    let t = RecordingTransport(.fail)
    let inv = await MainActor.run { ProfileURLImport(fetcher: ProfileFetcher(transport: t)) }
    await MainActor.run { inv.urlText = "http://example.com" }
    await inv.fetch(existingNames: [])
    await MainActor.run { check("url import: bad URL fails fast, no request", inv.phase == .failed(.httpsRequired) && t.requested.isEmpty) }

    // cancel (sheet dismissed) mid-flight leaves no draft, even when the response arrives later
    let gate2 = GatedTransport(reply: fetchCfg)
    let c = await MainActor.run { ProfileURLImport(fetcher: ProfileFetcher(transport: gate2)) }
    await MainActor.run { c.urlText = goodURL }
    let inflight = Task { await c.fetch(existingNames: []) }
    await waitUntil { c.phase == .fetching }
    await MainActor.run { c.cancel() }
    gate2.release()
    await inflight.value
    await MainActor.run { check("url import: cancel mid-flight leaves idle, no draft", c.phase == .idle, "\(c.phase)") }

    // task cancelled without session.cancel(): must not stay stuck in fetching
    let gate3 = GatedTransport(reply: fetchCfg)
    let k = await MainActor.run { ProfileURLImport(fetcher: ProfileFetcher(transport: gate3)) }
    await MainActor.run { k.urlText = goodURL }
    let doomed = Task { await k.fetch(existingNames: []) }
    await waitUntil { k.phase == .fetching }
    doomed.cancel()
    await doomed.value
    await MainActor.run { check("url import: cancelled task does not leave fetching stuck", k.phase == .idle && k.canFetch, "\(k.phase)") }

    // retry after failure, then success; names passed through for uniqueness
    let again = await MainActor.run { ProfileURLImport(fetcher: ProfileFetcher(transport: RecordingTransport(.body(status: 200, Data(fetchCfg.utf8))))) }
    await MainActor.run { again.urlText = goodURL }
    await again.fetch(existingNames: ["game.example"])
    await MainActor.run {
        if case .loaded(let d) = again.phase { check("url import: taken name uniquified with wasRenamed hint", d.wasRenamed && d.name != "game.example") }
        else { check("url import: taken name uniquified with wasRenamed hint", false, "\(again.phase)") }
    }
    await MainActor.run {
        again.urlText = "https://other.example/x"
        check("url import: editing the URL after success drops the draft", again.phase == .idle, "\(again.phase)")
    }
}
