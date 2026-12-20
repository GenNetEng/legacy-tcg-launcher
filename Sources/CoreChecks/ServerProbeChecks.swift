import Foundation
import LauncherCore

/// Scripted transport. Routes are matched on the request URL's path (e.g. "/health").
final class FakeProbeTransport: ProbeTransport, @unchecked Sendable {
    enum Route {
        case reply(status: Int, body: String, finalURL: URL? = nil, elapsedMs: Int = 7)
        case rawReply(status: Int, body: Data)
        case fail
    }
    private let lock = NSLock()
    private var routes: [String: Route]
    private var tcpOpen: Bool
    private(set) var requested: [URL] = []
    private(set) var requestedMaxBytes: [String: Int] = [:]
    private(set) var tcpCalls: [(host: String, port: Int)] = []

    func setRoutes(_ r: [String: Route]) { lock.withLock { routes = r } }
    func clearRequests() { lock.withLock { requested = [] } }

    init(routes: [String: Route], tcpOpen: Bool = true) {
        self.routes = routes
        self.tcpOpen = tcpOpen
    }

    func get(_ url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> ProbeHTTPResponse {
        let route = lock.withLock { () -> Route? in requested.append(url); requestedMaxBytes[url.path] = maxBytes; return routes[url.path] }
        switch route {
        case .reply(let status, let body, let finalURL, let ms)?:
            return ProbeHTTPResponse(statusCode: status, body: Data(body.utf8), finalURL: finalURL ?? url, elapsedMs: ms)
        case .rawReply(let status, let body)?:
            return ProbeHTTPResponse(statusCode: status, body: body, finalURL: url, elapsedMs: 7)
        case .fail?, nil:
            throw URLError(.timedOut)
        }
    }

    func tcpConnect(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        return lock.withLock { tcpCalls.append((host, port)); return tcpOpen }
    }
}

private let readyBody = #"{"status":"ok","ready":true}"#
private let motdBody = #"{"message":{"en":"Welcome to Brandon's PTCGO Private Server!"},"urgency":"High"}"#

private func probe(
    _ routes: [String: FakeProbeTransport.Route],
    tcpOpen: Bool = true,
    versionURL: String = "http://127.0.0.1:8000/",
    hostname: String = "127.0.0.1"
) async -> (ServerStatus, FakeProbeTransport) {
    let t = FakeProbeTransport(routes: routes, tcpOpen: tcpOpen)
    let status = await ServerProbe(transport: t).probe(versionURL: versionURL, hostname: hostname)
    return (status, t)
}

func runServerProbeChecks() async {
    // MARK: state mapping
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody, elapsedMs: 42), "/motd.json": .fail])
        check("probe: ready + port open -> online", s.state == .online, "got \(s.state)")
        check("probe: latency = health round trip", s.latencyMs == 42, "got \(String(describing: s.latencyMs))")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 503, body: "{}"), "/motd.json": .fail])
        check("probe: health 503 -> starting", s.state == .starting, "got \(s.state)")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: #"{"ready":false}"#), "/motd.json": .fail])
        check("probe: ready:false -> starting", s.state == .starting, "got \(s.state)")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 404, body: "not found"), "/motd.json": .fail])
        check("probe: health 404 + port open -> online (plain Spirit)", s.state == .online, "got \(s.state)")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .fail], tcpOpen: false)
        check("probe: health ok + port closed -> partial", s.state == .partial, "got \(s.state)")
    }
    do {
        let (s, _) = await probe(["/health": .fail, "/motd.json": .fail])
        check("probe: health timeout -> offline", s.state == .offline, "got \(s.state)")
        check("probe: offline has no latency", s.latencyMs == nil, "got \(String(describing: s.latencyMs))")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 500, body: "boom"), "/motd.json": .fail])
        check("probe: health 500 -> offline", s.state == .offline, "got \(s.state)")
    }

    // MARK: limits and URL rules
    do {
        let big = Data(repeating: 0x20, count: ServerProbe.maxBytes + 1)
        let (s, _) = await probe(["/health": .rawReply(status: 200, body: big), "/motd.json": .fail])
        check("probe: body over 64 KB -> offline", s.state == .offline, "got \(s.state)")
    }
    do {
        let evil = URL(string: "http://evil.example/health")!
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody, finalURL: evil), "/motd.json": .fail])
        check("probe: cross-host redirect -> offline", s.state == .offline, "got \(s.state)")
    }
    do {
        let (s, t) = await probe(["/health": .reply(status: 200, body: readyBody)],
                                 versionURL: "http://example.com/", hostname: "example.com")
        check("probe: http non-loopback blocked", s.state == .blocked && s.reason == "blocked URL", "got \(s.state) \(String(describing: s.reason))")
        check("probe: blocked URL makes no requests", t.requested.isEmpty && t.tcpCalls.isEmpty)
    }
    for host in ["127.0.0.1", "localhost", "[::1]"] {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .fail],
                                 versionURL: "http://\(host):8000/", hostname: host)
        check("probe: http loopback allowed (\(host))", s.state == .online, "got \(s.state)")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .fail],
                                 versionURL: "https://example.com/", hostname: "example.com")
        check("probe: https non-loopback allowed", s.state == .online, "got \(s.state)")
    }
    do {
        let (s, t) = await probe([:], versionURL: "not a url", hostname: "example.com")
        check("probe: malformed versionURL -> blocked, no requests",
              s.state == .blocked && t.requested.isEmpty, "got \(s.state)")
    }
    do {
        let (_, t) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .fail],
                                 versionURL: "http://127.0.0.1:8000")
        check("probe: versionURL without trailing slash still hits /health",
              t.requested.contains { $0.absoluteString == "http://127.0.0.1:8000/health" },
              "requested \(t.requested.map(\.absoluteString))")
    }
    do {
        let (_, t) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .fail], hostname: "game.local")
        check("probe: TCP uses profile hostname and port 39389",
              t.tcpCalls.count == 1 && t.tcpCalls[0].host == "game.local" && t.tcpCalls[0].port == 39389,
              "calls \(t.tcpCalls)")
    }
    do {
        let (_, t) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .fail])
        check("probe: only GETs health and motd.json",
              Set(t.requested.map(\.path)) == ["/health", "/motd.json", "/patch/manifest.json"], "requested \(t.requested.map(\.path))")
    }

    // MARK: banner and name
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .reply(status: 200, body: motdBody)])
        check("probe: motd -> banner", s.banner == "Welcome to Brandon's PTCGO Private Server!", "got \(String(describing: s.banner))")
        check("probe: motd -> derived name", s.derivedName == "Brandon's PTCGO Private Server", "got \(String(describing: s.derivedName))")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .reply(status: 404, body: "")])
        check("probe: motd 404 keeps state, no banner", s.state == .online && s.banner == nil && s.derivedName == nil, "got \(s)")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .reply(status: 200, body: "{not json")])
        check("probe: malformed motd keeps state, no banner", s.state == .online && s.banner == nil, "got \(s)")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .reply(status: 200, body: #"{"message":{"fr":"Bonjour"}}"#)])
        check("probe: motd without en message -> no banner", s.state == .online && s.banner == nil, "got \(s)")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .reply(status: 200, body: motdBody)],
                                 tcpOpen: false)
        check("probe: partial still carries banner", s.state == .partial && s.banner != nil, "got \(s)")
    }

    // MARK: deriveName
    check("deriveName: strips Welcome to and trailing !",
          ServerProbe.deriveName(fromBanner: "Welcome to Foo Server!") == "Foo Server")
    check("deriveName: no prefix kept as is",
          ServerProbe.deriveName(fromBanner: "Foo Server") == "Foo Server")
    check("deriveName: trims whitespace",
          ServerProbe.deriveName(fromBanner: "  Welcome to Foo!  ") == "Foo")
    check("deriveName: empty -> nil", ServerProbe.deriveName(fromBanner: "") == nil)
    check("deriveName: only prefix -> nil", ServerProbe.deriveName(fromBanner: "Welcome to !") == nil)

    // MARK: review follow-ups
    do {
        let (s, _) = await probe(["/health": .reply(status: 200, body: "<html>captive portal</html>"), "/motd.json": .fail])
        check("probe: 200 HTML (no ready flag) -> offline, not online", s.state == .offline && s.reason == "health unrecognized", "got \(s)")
        let (s2, _) = await probe(["/health": .reply(status: 200, body: #"{"status":"ok"}"#), "/motd.json": .fail])
        check("probe: 200 JSON without ready -> offline", s2.state == .offline, "got \(s2.state)")
    }
    do {
        let (s, _) = await probe(["/health": .reply(status: 404, body: ""), "/motd.json": .fail], tcpOpen: false)
        check("probe: health 404 + port closed -> partial", s.state == .partial, "got \(s.state)")
    }
    do {
        let big = Data(repeating: 0x20, count: ServerProbe.maxBytes + 1)
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .rawReply(status: 200, body: big)])
        check("probe: oversize motd keeps state, drops banner", s.state == .online && s.banner == nil, "got \(s)")
    }
    do {
        let httpsURL = URL(string: "https://127.0.0.1:8000/health")!
        let (s, _) = await probe(["/health": .reply(status: 200, body: readyBody, finalURL: httpsURL), "/motd.json": .fail])
        check("probe: scheme-changing redirect -> offline", s.state == .offline, "got \(s.state)")
    }
    // URL rules, table-driven. Blocked = state blocked, reason "blocked URL", and no request made.
    let blocked = ["http://localhost./", "http://127.0.0.1.evil.com/", "http://2130706433/", "http://0x7f.0.0.1/",
                   "http://user@127.0.0.1/", "https://user:pw@example.com/", "ftp://example.com/", "file:///etc/passwd",
                   "javascript:alert(1)", "http://evil.com/", "//example.com/", ""]
    for u in blocked {
        let (s, t) = await probe(["/health": .reply(status: 200, body: readyBody)], versionURL: u)
        check("probe: blocked URL \(u.debugDescription)", s.state == .blocked && t.requested.isEmpty && t.tcpCalls.isEmpty, "got \(s) requested \(t.requested)")
    }
    for u in ["HTTP://LOCALHOST:8000/", "http://127.0.0.1:8000/", "https://Example.COM/", "  http://127.0.0.1:8000/  "] {
        let (s, t) = await probe(["/health": .reply(status: 200, body: readyBody), "/motd.json": .fail], versionURL: u)
        check("probe: allowed URL \(u.debugDescription)", s.state == .online && !t.requested.isEmpty, "got \(s)")
    }
}
