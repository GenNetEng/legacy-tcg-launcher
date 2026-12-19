import Foundation
import LauncherCore

// MARK: fakes

/// Scripted update transport: records every request, replies with one scripted result.
final class FakeUpdateTransport: UpdateTransport, @unchecked Sendable {
    enum Reply { case ok(status: Int, body: Data, finalURL: URL? = nil), fail(URLError.Code) }
    private let lock = NSLock()
    private var reply: Reply
    private(set) var requests: [(url: URL, timeout: TimeInterval, maxBytes: Int, headers: [String: String])] = []
    private var gate: CheckedContinuation<Void, Never>?
    private var held = false

    init(_ reply: Reply) { self.reply = reply }
    func set(_ r: Reply) { lock.withLock { reply = r } }
    var count: Int { lock.withLock { requests.count } }
    func hold() { lock.withLock { held = true } }
    func release() {
        let g = lock.withLock { () -> CheckedContinuation<Void, Never>? in held = false; let g = gate; gate = nil; return g }
        g?.resume()
    }

    func get(_ url: URL, timeout: TimeInterval, maxBytes: Int, headers: [String: String]) async throws -> ProbeHTTPResponse {
        lock.withLock { requests.append((url, timeout, maxBytes, headers)) }
        if lock.withLock({ held }) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let still = lock.withLock { () -> Bool in if held { gate = c; return true }; return false }
                if !still { c.resume() }
            }
        }
        switch lock.withLock({ reply }) {
        case .ok(let status, let body, let finalURL): return ProbeHTTPResponse(statusCode: status, body: body, finalURL: finalURL ?? url, elapsedMs: 5)
        case .fail(let code): throw URLError(code)
        }
    }
}

private let repoReleases = "https://github.com/GenNetEng/legacy-tcg-launcher/releases"

private func rel(_ tag: String, draft: Bool = false, pre: Bool = true, url: String? = nil) -> String {
    #"{"tag_name":"\#(tag)","draft":\#(draft),"prerelease":\#(pre),"html_url":"\#(url ?? repoReleases + "/tag/" + tag)"}"#
}
private func feed(_ items: String...) -> Data { Data(("[" + items.joined(separator: ",") + "]").utf8) }

private func v(_ s: String) -> SemVer? { SemVer.parse(s) }

// MARK: item 1 SemVer, item 2 feed

func runSemVerChecks() {
    check("semver: 0.7.1 < 0.8.0", v("0.7.1")! < v("0.8.0")!)
    check("semver: v prefix ignored", v("v0.8.0") == v("0.8.0"))
    check("semver: pre-release < release", v("0.8.0-rc.1")! < v("0.8.0")!)
    check("semver: rc.2 < rc.10 (numeric identifiers)", v("0.8.0-rc.2")! < v("0.8.0-rc.10")!)
    check("semver: 0.10.0 > 0.9.0 (numeric, not text)", v("0.10.0")! > v("0.9.0")!)
    check("semver: -5 is text, not a number (sorts after numeric)", v("1.0.0-5")! < v("1.0.0-alpha")!)
    check("semver: more identifiers sort higher", v("1.0.0-rc")! < v("1.0.0-rc.1")!)
    check("semver: equal versions equal", !(v("1.2.3")! < v("1.2.3")!) && !(v("1.2.3")! > v("1.2.3")!))
    check("semver: description drops the v", v("v1.2.3-rc.1")!.description == "1.2.3-rc.1")
    for bad in ["01.2.3", "1.02.3", "1.2.03", "1.2.3-01", "1.2.3-1234567890", "", "dev", "1.2", "1.2.3.4", "a.b.c", "1.2.x", "v", "1.2.3-", "1.2.3+build", "99999999999999999999.0.0", "1.2.3 ", "1..3", "-1.2.3",
                String(repeating: "1", count: 100) + ".0.0", "1.2.3-" + String(repeating: "a", count: 100)] {
        check("semver: rejects '\(bad.prefix(20))'", v(bad) == nil)
    }
}

func runReleaseFeedChecks() {
    func newest(_ d: Data) -> String? { ReleaseFeed.newest(from: d).map { $0.version.description } }
    check("feed: picks newest across pre-release and stable", newest(feed(rel("v0.7.1"), rel("v0.8.0", pre: false), rel("v0.8.0-rc.1"))) == "0.8.0")
    check("feed: order in the list does not matter", newest(feed(rel("v0.6.0"), rel("v0.7.1"), rel("v0.7.0"))) == "0.7.1")
    check("feed: drafts skipped", newest(feed(rel("v0.7.1"), rel("v0.9.0", draft: true))) == "0.7.1")
    check("feed: unparseable tags skipped", newest(feed(rel("nightly"), rel("v0.7.1"), rel("latest"))) == "0.7.1")
    check("feed: url kept", ReleaseFeed.newest(from: feed(rel("v0.7.1")))?.url.absoluteString == repoReleases + "/tag/v0.7.1")
    check("feed: url outside this repo rejected", newest(feed(rel("v9.0.0", url: "https://evil.example/releases/tag/v9.0.0"), rel("v0.7.1"))) == "0.7.1")
    check("feed: other github repo rejected", newest(feed(rel("v9.0.0", url: "https://github.com/someone/else/releases/tag/v9.0.0"))) == nil)
    check("feed: http url rejected", newest(feed(rel("v9.0.0", url: "http://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v9.0.0"))) == nil)
    check("feed: lookalike prefix rejected", newest(feed(rel("v9.0.0", url: "https://github.com/GenNetEng/legacy-tcg-launcher-evil/releases/tag/v9.0.0"))) == nil)
    check("feed: url with userinfo rejected", newest(feed(rel("v9.0.0", url: "https://x@github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v9.0.0"))) == nil)
    check("feed: empty array -> none", newest(Data("[]".utf8)) == nil)
    check("feed: object instead of array -> none", newest(Data(#"{"message":"rate limit"}"#.utf8)) == nil)
    check("feed: garbage -> none", newest(Data("not json".utf8)) == nil)
    check("feed: missing fields -> skipped", newest(Data(#"[{"tag_name":"v1.0.0"},{"html_url":"x"}]"#.utf8)) == nil)
    check("feed: wrong types -> skipped", newest(Data(#"[{"tag_name":5,"draft":"no","html_url":null}]"#.utf8)) == nil)
    check("feed: release prefix and feed URL derive from the Help links repo",
          ReleaseFeed.releasesURLPrefix == HelpLinks.repo + "/releases/"
          && UpdateChecker.feedURL.absoluteString == HelpLinks.repo.replacingOccurrences(of: "https://github.com/", with: "https://api.github.com/repos/") + "/releases"
          && HelpLinks.repo.hasPrefix("https://github.com/GenNetEng/"))
    for (name, u) in [("dot segments", "/../../../attacker/repo/releases"), ("percent-encoded dots", "/%2e%2e/%2e%2e/x"), ("backslash", "\\..\\x"),
                      ("other tag", "tag/v0.1.0"), ("trailing path", "tag/v9.0.0/../../../x"), ("query", "tag/v9.0.0?next=evil"), ("fragment", "tag/v9.0.0#x")] {
        check("feed: rejects url with \(name)", newest(feed(rel("v9.0.0", url: repoReleases + (u.hasPrefix("tag") ? "/" + u : u)))) == nil)
    }
    check("feed: url must be tag url for its own tag", newest(feed(rel("v9.0.0", url: repoReleases))) == nil)
}

// MARK: item 3 checker

func runUpdateCheckerChecks() async {
    let ok = FakeUpdateTransport(.ok(status: 200, body: feed(rel("v0.7.1"), rel("v0.8.0"))))
    let c = UpdateChecker(transport: ok)
    if case .available(let ver, let url) = await c.check(installed: "0.7.1") {
        check("checker: newer release -> available", ver == "0.8.0" && url.absoluteString == repoReleases + "/tag/v0.8.0")
    } else { check("checker: newer release -> available", false) }
    let r = ok.requests[0]
    check("checker: request is the releases list, https, GitHub host",
          r.url.absoluteString == "https://api.github.com/repos/GenNetEng/legacy-tcg-launcher/releases" && r.url.scheme == "https")
    check("checker: 5 s timeout, 256 KB cap", r.timeout == 5 && r.maxBytes == 256 * 1024)
    check("checker: Accept and User-Agent only", r.headers == ["Accept": "application/vnd.github+json", "User-Agent": "SparkLabLauncher"], "\(r.headers)")
    check("checker: exactly one request", ok.count == 1)

    check("checker: same version -> up to date", await c.check(installed: "0.8.0") == .upToDate(installed: "0.8.0"))
    check("checker: installed newer than feed -> up to date", await c.check(installed: "0.9.0") == .upToDate(installed: "0.9.0"))
    check("checker: v prefix on installed accepted", await c.check(installed: "v0.8.0") == .upToDate(installed: "0.8.0"))

    let before = ok.count
    check("checker: dev build -> skipped", await c.check(installed: nil) == .skipped)
    check("checker: unparseable installed -> skipped", await c.check(installed: "banana") == .skipped)
    check("checker: skipped makes no request", ok.count == before)

    func fail(_ name: String, _ reply: FakeUpdateTransport.Reply, _ expected: UpdateFailure, installed: String = "0.7.1") async {
        let got = await UpdateChecker(transport: FakeUpdateTransport(reply)).check(installed: installed)
        check(name, got == .failed(expected), "got \(got)")
    }
    await fail("checker: timeout -> timedOut", .fail(.timedOut), .timedOut)
    await fail("checker: no network -> offline", .fail(.notConnectedToInternet), .offline)
    await fail("checker: DNS failure -> offline", .fail(.cannotFindHost), .offline)
    await fail("checker: 403 -> rate limited", .ok(status: 403, body: Data()), .rateLimited)
    await fail("checker: 429 -> rate limited", .ok(status: 429, body: Data()), .rateLimited)
    await fail("checker: 500 -> unavailable", .ok(status: 500, body: Data()), .unavailable)
    await fail("checker: 404 -> unavailable", .ok(status: 404, body: Data()), .unavailable)
    await fail("checker: 302 -> unavailable", .ok(status: 302, body: Data()), .unavailable)
    await fail("checker: garbage body -> unexpected", .ok(status: 200, body: Data("<html>".utf8)), .unexpectedReply)
    await fail("checker: empty list -> unexpected", .ok(status: 200, body: Data("[]".utf8)), .unexpectedReply)
    await fail("checker: oversize body -> unexpected", .ok(status: 200, body: Data(repeating: 0x20, count: 256 * 1024 + 1)), .unexpectedReply)
    await fail("checker: redirected final URL -> unexpected",
               .ok(status: 200, body: feed(rel("v9.0.0")), finalURL: URL(string: "https://evil.example/releases")!), .unexpectedReply)
    check("checker: failure text never empty", UpdateFailure.allCases.allSatisfy { !$0.message.isEmpty })
}

// MARK: item 5 settings

func runUpdateSettingsChecks() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("update-settings-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = SettingsStore(directory: dir)
    check("update settings: defaults on, no dismissal", s.checkForUpdates && s.dismissedUpdateVersion == nil)
    check("update settings: toggle off persists", s.setCheckForUpdates(false) && !SettingsStore(directory: dir).checkForUpdates)
    check("update settings: toggle on persists", s.setCheckForUpdates(true) && SettingsStore(directory: dir).checkForUpdates)
    check("update settings: dismissal round trip", s.setDismissedUpdateVersion("0.8.0") && SettingsStore(directory: dir).dismissedUpdateVersion == "0.8.0")
    check("update settings: dismissal cleared", s.setDismissedUpdateVersion(nil) && SettingsStore(directory: dir).dismissedUpdateVersion == nil)
    check("update settings: non-version dismissal refused", !s.setDismissedUpdateVersion("<b>x</b>") && s.dismissedUpdateVersion == nil)
    _ = s.addListingURL("https://dir.example/a.json")
    _ = s.setCheckForUpdates(false)
    try s.setBundleURL(URL(fileURLWithPath: "/tmp/X.app"))
    check("update settings: existing keys untouched by new writes", s.listingURLs == ["https://dir.example/a.json"] && s.bundleURL.path == "/tmp/X.app" && !s.checkForUpdates)
    _ = s.addListingURL("https://dir.example/b.json")
    check("update settings: listing writes keep the new keys", !s.checkForUpdates)

    let bad = FileManager.default.temporaryDirectory.appendingPathComponent("update-bad-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: bad) }
    try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
    try Data("{broken".utf8).write(to: bad.appendingPathComponent("settings.json"))
    let b = SettingsStore(directory: bad)
    check("update settings: corrupt file keeps defaults", b.checkForUpdates && b.dismissedUpdateVersion == nil)
    try Data(#"{"checkForUpdates":"yes","dismissedUpdateVersion":5,"bundlePath":"/tmp/Y.app"}"#.utf8).write(to: bad.appendingPathComponent("settings.json"))
    check("update settings: wrong types cost only their key", b.checkForUpdates && b.dismissedUpdateVersion == nil && b.bundleURL.path == "/tmp/Y.app")
    try Data(#"{"dismissedUpdateVersion":"not a version"}"#.utf8).write(to: bad.appendingPathComponent("settings.json"))
    check("update settings: stored junk dismissal hidden", b.dismissedUpdateVersion == nil)
}

func runAppVersionCurrentChecks() {
    check("appversion: bundle version read", AppVersion.current(info: ["CFBundleShortVersionString": "0.8.0"]) == "0.8.0")
    check("appversion: no bundle info -> nil", AppVersion.current(info: nil) == nil)
    check("appversion: blank -> nil", AppVersion.current(info: ["CFBundleShortVersionString": "  "]) == nil)
}

// MARK: item 6 model

@MainActor private func makeModel(_ t: FakeUpdateTransport, installed: String? = "0.7.1", dir: URL) -> LauncherModel {
    LauncherModel(directory: dir, opener: UpdNoopOpener(), isGameRunning: { _ in false }, prober: UpdNoProber(),
                  updateTransport: t, installedVersion: installed)
}
private struct UpdNoProber: ServerProbing { func probe(versionURL: String, hostname: String) async -> ServerStatus { ServerStatus(state: .offline) } }
private final class UpdNoopOpener: AppOpening, @unchecked Sendable { func open(_ url: URL) throws {} }

@MainActor private struct Snap {
    let banner: String?, available: String?, manual: UpdateResult?, checking: Bool, enabled: Bool, blocker: PlayBlocker?
    init(_ m: LauncherModel) {
        banner = m.bannerUpdate?.version; available = m.availableUpdate?.version; manual = m.manualUpdateResult
        checking = m.isCheckingForUpdates; enabled = m.checkForUpdatesEnabled; blocker = m.playBlocker
    }
}
@MainActor private func snap(_ m: LauncherModel) -> Snap { Snap(m) }

func runUpdateModelChecks() async {
    func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("update-model-\(UUID().uuidString)") }
    let newer = FakeUpdateTransport.Reply.ok(status: 200, body: feed(rel("v0.8.0")))
    let newerURL = URL(string: repoReleases + "/tag/v0.8.0")!

    do { // auto check on first activity, once
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = FakeUpdateTransport(newer)
        let m = await makeModel(t, dir: dir)
        await MainActor.run { m.load(); m.setActive(true) }
        await m.waitForUpdateCheck()
        check("model: auto check ran once at launch", t.count == 1)
        check("model: available update exposed", await snap(m).banner == "0.8.0")
        await MainActor.run { m.setActive(false); m.setActive(true) }
        await m.waitForUpdateCheck()
        check("model: no second auto check on re-activation", t.count == 1)
        check("model: auto check shows no alert", await snap(m).manual == nil)
    }
    do { // toggle off
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = FakeUpdateTransport(newer)
        let m = await makeModel(t, dir: dir)
        await MainActor.run { _ = m.setCheckForUpdatesEnabled(false); m.load(); m.setActive(true) }
        await m.waitForUpdateCheck()
        let a = await snap(m)
        check("model: toggle off -> no request at launch", t.count == 0 && a.banner == nil)
        check("model: toggle reads back off", !a.enabled)
        let m2 = await makeModel(t, dir: dir)
        check("model: toggle off survives relaunch", await !snap(m2).enabled)
        await m.checkForUpdates()
        let b = await snap(m)
        check("model: manual check still runs when toggle is off", t.count == 1 && b.banner == "0.8.0")
        check("model: manual result is available", b.manual == .available(version: "0.8.0", url: newerURL))
        await MainActor.run { m.clearManualUpdateResult() }
        check("model: result cleared", await snap(m).manual == nil)
    }
    do { // dismissal
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = FakeUpdateTransport(newer)
        let m = await makeModel(t, dir: dir)
        await MainActor.run { m.load(); m.setActive(true) }
        await m.waitForUpdateCheck()
        await MainActor.run { m.dismissUpdate() }
        let a = await snap(m)
        check("model: dismiss hides the banner but keeps the update known", a.banner == nil && a.available == "0.8.0")
        t.set(.ok(status: 200, body: feed(rel("v0.7.5"))))
        let mLow = await makeModel(t, installed: "0.7.1", dir: dir)
        await MainActor.run { mLow.load(); mLow.setActive(true) }
        await mLow.waitForUpdateCheck()
        check("model: a lower release than the dismissed one stays hidden", await snap(mLow).banner == nil)
        t.set(newer)
        let m2 = await makeModel(t, dir: dir)
        await MainActor.run { m2.load(); m2.setActive(true) }
        await m2.waitForUpdateCheck()
        check("model: dismissal survives relaunch for the same version", await snap(m2).banner == nil)
        t.set(.ok(status: 200, body: feed(rel("v0.8.0"), rel("v0.9.0"))))
        let m3 = await makeModel(t, dir: dir)
        await MainActor.run { m3.load(); m3.setActive(true) }
        await m3.waitForUpdateCheck()
        check("model: newer version reappears after a dismissal", await snap(m3).banner == "0.9.0")
        t.set(newer)
        let m4 = await makeModel(t, dir: dir)
        await MainActor.run { m4.load() }
        await m4.checkForUpdates()
        check("model: manual check brings a dismissed version back", await snap(m4).banner == "0.8.0")
        check("model: manual check clears the stored dismissal", SettingsStore(directory: dir).dismissedUpdateVersion == nil)
    }
    do { // failures
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = FakeUpdateTransport(.fail(.notConnectedToInternet))
        let m = await makeModel(t, dir: dir)
        await MainActor.run { m.load(); m.setActive(true) }
        await m.waitForUpdateCheck()
        let a = await snap(m)
        check("model: failed auto check is silent", a.banner == nil && a.manual == nil)
        await m.checkForUpdates()
        check("model: failed manual check reports the reason", await snap(m).manual == .failed(.offline))
        t.set(newer)
        await m.checkForUpdates()
        t.set(.fail(.timedOut))
        await m.checkForUpdates()
        let b = await snap(m)
        check("model: failed manual check keeps a known available update", b.banner == "0.8.0" && b.manual == .failed(.timedOut))
    }
    do { // up to date, dev
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = FakeUpdateTransport(newer)
        let m = await makeModel(t, installed: "0.8.0", dir: dir)
        await MainActor.run { m.load() }
        await m.checkForUpdates()
        let a = await snap(m)
        check("model: up to date -> no banner, result says so", a.banner == nil && a.manual == .upToDate(installed: "0.8.0"))
        let dev = await makeModel(t, installed: nil, dir: dir)
        let n = t.count
        await dev.checkForUpdates()
        let devSnap = await snap(dev)
        check("model: dev build -> skipped, no request", t.count == n && devSnap.manual == .skipped)
        await MainActor.run { dev.setActive(true) }
        await dev.waitForUpdateCheck()
        check("model: dev build makes no automatic request either", t.count == n)
    }
    do { // Play gate identical in every update state
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = FakeUpdateTransport(newer)
        let m = await makeModel(t, dir: dir)
        await MainActor.run { m.load() }
        let before = await snap(m).blocker
        await m.checkForUpdates()
        let withBanner = await snap(m)
        await MainActor.run { m.dismissUpdate() }
        let dismissed = await snap(m)
        check("model: playBlocker identical before, with banner and dismissed",
              withBanner.banner == "0.8.0" && dismissed.banner == nil && before == withBanner.blocker && before == dismissed.blocker)
    }
    do { // in-flight guard
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = FakeUpdateTransport(newer)
        t.hold()
        let m = await makeModel(t, dir: dir)
        await MainActor.run { m.load(); m.setActive(true) }
        for _ in 0..<100 where t.count == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        check("model: auto check in flight", await snap(m).checking && t.count == 1)
        let manual = Task { await m.checkForUpdates() }
        try? await Task.sleep(for: .milliseconds(50))
        check("model: manual check while one is in flight starts nothing", t.count == 1)
        t.release()
        await manual.value
        await m.waitForUpdateCheck()
        check("model: that manual check still reports the shared result", await snap(m).manual == .available(version: "0.8.0", url: newerURL) && t.count == 1)
        check("model: in-flight flag clears", await !snap(m).checking)
    }
}

func runUpdateCheckChecks() async {
    runSemVerChecks()
    runReleaseFeedChecks()
    await runUpdateCheckerChecks()
    do { try runUpdateSettingsChecks() } catch { check("update settings: checks ran", false, "\(error)") }
    runAppVersionCurrentChecks()
    await runUpdateModelChecks()
}
