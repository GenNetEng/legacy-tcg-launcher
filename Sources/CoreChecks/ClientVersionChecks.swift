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

    runVersionWarningChecks()
    await runModelInstalledBuildChecks()
}

// MARK: presentation + model (PR B)

private func runVersionWarningChecks() {
    let now = Date(timeIntervalSince1970: 2_000_000)
    func pres(_ build: Int?, installed: Int?, state: ServerState = .online) -> ServerStatusPresentation {
        ServerStatusPresentation(status: ServerStatus(state: state, latencyMs: 5, serverClientBuild: build), hostname: "h",
                                 checkedAt: now, now: now, installedBuild: installed)
    }
    let w = pres(5815, installed: 5800).versionWarning
    check("warning: mismatch title", w?.title == "Client version mismatch", "got \(String(describing: w))")
    check("warning: mismatch text names both builds", w?.summary == "Server expects build 5815, you have 5800.", "got \(String(describing: w?.summary))")
    check("warning: mismatch says play still works", w?.note == "Play still works; the game may not run.")
    check("warning: accessibility reads full sentence",
          w?.accessibilityLabel == "Warning: client version mismatch. Server expects build 5815, you have 5800. Play still works; the game may not run.",
          "got \(String(describing: w?.accessibilityLabel))")
    check("warning: match -> none", pres(5815, installed: 5815).versionWarning == nil)
    check("warning: server build unknown -> none", pres(nil, installed: 5800).versionWarning == nil)
    check("warning: installed unknown -> none", pres(5815, installed: nil).versionWarning == nil)
    check("warning: default init has none", ServerStatusPresentation(status: ServerStatus(state: .online, serverClientBuild: 5815),
          hostname: "h", checkedAt: nil, now: now).versionWarning == nil)
    check("warning: starting server still warns", pres(5815, installed: 5800, state: .starting).versionWarning != nil)
    let offline = ServerStatusPresentation(status: ServerStatus(state: .offline, reason: "unreachable"), hostname: "h", checkedAt: now, now: now, installedBuild: 5800)
    check("warning: offline (no build) -> none", offline.versionWarning == nil)
    check("warning: nil status -> none", ServerStatusPresentation(status: nil, hostname: "h", checkedAt: nil, now: now, installedBuild: 5800).versionWarning == nil)
    check("warning: does not change state/label", pres(5815, installed: 5800).label == "Online" && pres(5815, installed: 5800).tint == .online)
}

@MainActor
private func modelInstalledBuild(plist: [String: Any]?) -> Int? {
    let root = makeFakeBundle()
    if let plist, let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
        try? d.write(to: root.appendingPathComponent("Contents/Info.plist"))
    }
    let m = LauncherModel(directory: tempDir(), opener: ModelNoopOpener(), isGameRunning: { _ in false })
    m.setBundleURL(root)
    return m.installedBuild
}

private struct ModelNoopOpener: AppOpening { func open(_ bundleURL: URL) async throws {} }

private func runModelInstalledBuildChecks() async {
    let ok = await MainActor.run { modelInstalledBuild(plist: ["CFBundleVersion": "2.95.0.5815"]) }
    check("model: installedBuild read from the chosen bundle", ok == 5815, "got \(String(describing: ok))")
    let none = await MainActor.run { modelInstalledBuild(plist: nil) }
    check("model: no Info.plist -> installedBuild nil", none == nil)
    let bad = await MainActor.run { () -> Int? in
        let m = LauncherModel(directory: tempDir(), opener: ModelNoopOpener(), isGameRunning: { _ in false })
        m.setBundleURL(FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).app"))
        return m.installedBuild
    }
    check("model: invalid bundle -> installedBuild nil", bad == nil)
    await runPlayStaysEnabledCheck()
}

/// A mismatch is advisory: Play must stay available.
private func runPlayStaysEnabledCheck() async {
    let url = "http://127.0.0.1:8001/"
    let dir = tempDir()
    let c = CakeConfig(hostname: "127.0.0.1", versionURL: url, assetURL: url, iosAppSecret: "a", androidAppSecret: "b",
                       windowsAppSecret: "c", macAppSecret: "d")
    guard (try? ProfileStore(directory: dir).create(name: "A", config: c)) != nil else { check("play-enabled: setup", false); return }
    let root = makeFakeBundle()
    if let d = try? PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "2.95.0.5800"], format: .xml, options: 0) {
        try? d.write(to: root.appendingPathComponent("Contents/Info.plist"))
    }
    let prober = FakeProber()
    prober.set(url, ServerStatus(state: .online, latencyMs: 5, serverClientBuild: 5815))
    let result = await MainActor.run { () -> LauncherModel in
        let m = LauncherModel(directory: dir, opener: ModelNoopOpener(), isGameRunning: { _ in false }, prober: prober)
        m.load(); m.setBundleURL(root)
        return m
    }
    await result.refreshStatuses()
    await MainActor.run {
        let pres = ServerStatusPresentation(status: result.statuses[result.selectedProfile!.id], hostname: "127.0.0.1",
                                            checkedAt: Date(), now: Date(), installedBuild: result.installedBuild)
        check("play-enabled: mismatch shown", pres.versionWarning != nil, "installed \(String(describing: result.installedBuild))")
        check("play-enabled: mismatch does not block Play", result.playBlocker == nil, "got \(String(describing: result.playBlocker))")
    }
}
