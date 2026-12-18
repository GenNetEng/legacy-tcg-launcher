import Foundation
import LauncherCore

private let manifestOK = #"{"LatestMacClientVersion": 5815, "LatestWindowsClientVersion": 5815}"#
private let readyBody = #"{"status":"ok","ready":true}"#

private func probeStatus(_ routes: [String: FakeProbeTransport.Route], tcpOpen: Bool = true,
                         versionURL: String = "http://127.0.0.1:8000/") async -> (ServerStatus, FakeProbeTransport) {
    let t = FakeProbeTransport(routes: routes, tcpOpen: tcpOpen)
    return (await ServerProbe(transport: t).probe(versionURL: versionURL, hostname: "127.0.0.1"), t)
}

func runClientVersionChecks() async {
    // MARK: manifest parsing (item 1)
    check("manifest: valid build", ClientVersion.serverBuild(fromManifest: Data(manifestOK.utf8)) == 5815)
    for (name, body) in [
        ("missing key", #"{"LatestWindowsClientVersion": 5815}"#),
        ("string value", #"{"LatestMacClientVersion": "5815"}"#),
        ("float value", #"{"LatestMacClientVersion": 5815.5}"#),
        ("bool value", #"{"LatestMacClientVersion": true}"#),
        ("negative", #"{"LatestMacClientVersion": -1}"#),
        ("zero", #"{"LatestMacClientVersion": 0}"#),
        ("huge", #"{"LatestMacClientVersion": 99999999999999999999}"#),
        ("array root", #"[5815]"#),
        ("garbage", "<html>captive portal</html>"),
        ("empty", ""),
    ] {
        check("manifest: \(name) -> nil", ClientVersion.serverBuild(fromManifest: Data(body.utf8)) == nil)
    }

    // MARK: comparison
    check("compare: equal -> match", ClientVersion.compare(server: 5815, installed: 5815) == .match)
    check("compare: differ -> mismatch", ClientVersion.compare(server: 5815, installed: 5800) == .mismatch(server: 5815, installed: 5800))
    check("compare: server unknown -> unknown", ClientVersion.compare(server: nil, installed: 5815) == .unknown)
    check("compare: installed unknown -> unknown", ClientVersion.compare(server: 5815, installed: nil) == .unknown)
    check("compare: both unknown -> unknown", ClientVersion.compare(server: nil, installed: nil) == .unknown)

    // MARK: installed build (item 2)
    check("installed: 2.95.0.5815 -> 5815", ClientVersion.installedBuild(bundleVersion: "2.95.0.5815") == 5815)
    check("installed: padded", ClientVersion.installedBuild(bundleVersion: " 2.95.0.5815\n") == 5815)
    for v in [nil, "", "2.95.0.abc", "2.95.0.", "5815x", "2.95.0.-3", "2.95.0.0"] as [String?] {
        check("installed: \(String(describing: v)) -> nil", ClientVersion.installedBuild(bundleVersion: v) == nil)
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cvchk-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    func makeBundle(_ name: String, plist: [String: Any]?) -> URL {
        let b = dir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: b.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        if let plist, let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? d.write(to: b.appendingPathComponent("Contents/Info.plist"))
        }
        return b
    }
    check("installed: bundle plist read", ClientVersion.installedBuild(bundle: makeBundle("a.app", plist: ["CFBundleVersion": "2.95.0.5815"])) == 5815)
    check("installed: bundle without key", ClientVersion.installedBuild(bundle: makeBundle("b.app", plist: ["Other": "x"])) == nil)
    check("installed: bundle without plist", ClientVersion.installedBuild(bundle: makeBundle("c.app", plist: nil)) == nil)
    check("installed: missing bundle", ClientVersion.installedBuild(bundle: dir.appendingPathComponent("nope.app")) == nil)

    // MARK: probe integration (item 3)
    do {
        let (s, t) = await probeStatus(["/health": .reply(status: 200, body: readyBody),
                                        "/patch/manifest.json": .reply(status: 200, body: manifestOK), "/motd.json": .fail])
        check("probe: manifest build carried on status", s.state == .online && s.serverClientBuild == 5815, "got \(s)")
        check("probe: manifest requested at /patch/manifest.json", t.requested.contains { $0.absoluteString == "http://127.0.0.1:8000/patch/manifest.json" })
    }
    for (name, route) in [("timeout", FakeProbeTransport.Route.fail),
                          ("404", .reply(status: 404, body: "")),
                          ("500", .reply(status: 500, body: manifestOK)),
                          ("garbage", .reply(status: 200, body: "<html>")),
                          ("oversize", .rawReply(status: 200, body: Data(repeating: 0x20, count: ServerProbe.maxBytes + 1)))] {
        let (s, _) = await probeStatus(["/health": .reply(status: 200, body: readyBody), "/patch/manifest.json": route, "/motd.json": .fail])
        check("probe: manifest \(name) keeps online, no build", s.state == .online && s.serverClientBuild == nil, "got \(s)")
    }
    do {
        let (s, _) = await probeStatus(["/health": .reply(status: 200, body: readyBody),
                                        "/patch/manifest.json": .reply(status: 200, body: manifestOK, finalURL: URL(string: "http://evil.example/patch/manifest.json")!),
                                        "/motd.json": .fail])
        check("probe: cross-host manifest redirect ignored", s.state == .online && s.serverClientBuild == nil, "got \(s)")
    }
    do {
        let (s, _) = await probeStatus(["/health": .fail, "/patch/manifest.json": .reply(status: 200, body: manifestOK), "/motd.json": .fail])
        check("probe: offline health drops build", s.state == .offline && s.serverClientBuild == nil, "got \(s)")
    }
    do {
        let (s, _) = await probeStatus(["/health": .reply(status: 503, body: "{}"),
                                        "/patch/manifest.json": .reply(status: 200, body: manifestOK), "/motd.json": .fail])
        check("probe: starting keeps build", s.state == .starting && s.serverClientBuild == 5815, "got \(s)")
    }
    do {
        let (s, t) = await probeStatus(["/health": .reply(status: 200, body: readyBody), "/patch/manifest.json": .reply(status: 200, body: manifestOK)], versionURL: "http://evil.com/")
        check("probe: blocked URL makes no manifest request", s.state == .offline && t.requested.isEmpty)
    }
}
