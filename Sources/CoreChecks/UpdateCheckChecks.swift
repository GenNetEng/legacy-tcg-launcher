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

/// A latest.json body with one entry, under the channel the version belongs to (or `channel`).
private func latest(_ version: String, channel: String? = nil, url: String? = nil) -> Data {
    let key = channel ?? (SemVer.parse(version).map { UpdateChannel.of($0).rawValue } ?? "stable")
    return Data(#"{"\#(key)":{"version":"\#(version)","url":"\#(url ?? repoReleases + "/tag/v" + version)"}}"#.utf8)
}
private func entry(_ key: String, _ version: String) -> String { #""\#(key)":{"version":"\#(version)","url":"\#(repoReleases)/tag/v\#(version)"}"# }
private func file(_ entries: String...) -> Data { Data(("{" + entries.joined(separator: ",") + "}").utf8) }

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
    func ver(_ d: Data, installed: String = "0.7.0") -> String? { ReleaseFeed.latest(from: d, installed: v(installed)!).map { $0.version.description } }
    check("latest.json: version and url read", ver(latest("0.8.0")) == "0.8.0"
          && ReleaseFeed.latest(from: latest("0.8.0"), installed: v("0.7.0")!)?.url.absoluteString == repoReleases + "/tag/v0.8.0")
    check("latest.json: extra fields and channels ignored", ver(Data(#"{"stable":{"version":"0.8.0","url":"\#(repoReleases)/tag/v0.8.0","notes":"x"},"beta":{}}"#.utf8)) == "0.8.0")

    // channels: a build follows its own channel and every more settled one
    let all = file(entry("stable", "0.8.0"), entry("rc", "0.9.0-rc.1"), entry("dev", "0.9.0-dev.4"))
    check("channel of: stable, rc, dev, other pre-release", UpdateChannel.of(v("0.8.0")!) == .stable && UpdateChannel.of(v("0.9.0-rc.2")!) == .rc
          && UpdateChannel.of(v("0.9.0-dev.1")!) == .dev && UpdateChannel.of(v("0.9.0-beta.1")!) == .dev)
    check("channels: stable build sees stable only", ver(all, installed: "0.7.0") == "0.8.0")
    check("channels: rc build sees rc and stable, highest wins", ver(all, installed: "0.8.0-rc.1") == "0.9.0-rc.1")
    check("channels: dev build sees all, highest wins (rc sorts above dev of the same version)", ver(all, installed: "0.8.0-dev.2") == "0.9.0-rc.1")
    check("channels: dev build gets a dev release when it is the highest", ver(file(entry("stable", "0.8.0"), entry("dev", "0.10.0-dev.1")), installed: "0.9.0-dev.2") == "0.10.0-dev.1")
    check("channels: rc user is moved to the final release", ver(file(entry("stable", "0.9.0"), entry("rc", "0.9.0-rc.3")), installed: "0.9.0-rc.1") == "0.9.0")
    check("channels: dev entry never shown to a stable build", ver(file(entry("dev", "0.9.0-dev.1")), installed: "0.8.0") == nil)
    check("channels: rc entry never shown to a stable build", ver(file(entry("rc", "0.9.0-rc.1")), installed: "0.8.0") == nil)
    check("release(in:): reads one channel regardless of the installed version",
          ReleaseFeed.release(in: all, channel: .rc)?.version.description == "0.9.0-rc.1" && ReleaseFeed.release(in: all, channel: .dev)?.version.description == "0.9.0-dev.4"
          && ReleaseFeed.release(in: file(entry("stable", "0.8.0")), channel: .rc) == nil)
    check("channels: a bad entry does not hide a good one",
          ver(file(entry("stable", "0.8.0"), #""rc":{"version":"nope","url":"x"}"#), installed: "0.8.0-rc.1") == "0.8.0")
    check("channels: version listed under the wrong channel rejected", ver(latest("0.9.0-rc.1", channel: "stable")) == nil && ver(latest("0.9.0", channel: "rc"), installed: "0.8.0-rc.1") == nil)
    check("channels: stable entry with a pre-release version rejected", ver(latest("0.9.0-dev.1", channel: "stable")) == nil)

    check("latest.json: url outside this repo rejected", ver(latest("9.0.0", url: "https://evil.example/releases/tag/v9.0.0")) == nil)
    check("latest.json: other github repo rejected", ver(latest("9.0.0", url: "https://github.com/someone/else/releases/tag/v9.0.0")) == nil)
    check("latest.json: http url rejected", ver(latest("9.0.0", url: "http://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v9.0.0")) == nil)
    check("latest.json: lookalike prefix rejected", ver(latest("9.0.0", url: "https://github.com/GenNetEng/legacy-tcg-launcher-evil/releases/tag/v9.0.0")) == nil)
    check("latest.json: url with userinfo rejected", ver(latest("9.0.0", url: "https://x@github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v9.0.0")) == nil)
    check("latest.json: url for another tag rejected", ver(latest("9.0.0", url: repoReleases + "/tag/v0.1.0")) == nil)
    check("latest.json: url without a tag rejected", ver(latest("9.0.0", url: repoReleases)) == nil)
    check("latest.json: leading v in version refused", ver(Data(#"{"stable":{"version":"v0.8.0","url":"\#(repoReleases)/tag/v0.8.0"}}"#.utf8)) == nil)
    check("latest.json: unparseable version refused", ver(latest("banana", channel: "stable", url: repoReleases + "/tag/vbanana")) == nil)
    check("latest.json: array instead of object -> none", ver(Data(#"[{"version":"0.8.0"}]"#.utf8)) == nil)
    check("latest.json: old single-entry shape -> none", ver(Data(#"{"version":"0.8.0","url":"\#(repoReleases)/tag/v0.8.0"}"#.utf8)) == nil)
    check("latest.json: error body -> none", ver(Data(#"{"message":"Not Found"}"#.utf8)) == nil)
    check("latest.json: garbage / empty -> none", ver(Data("not json".utf8)) == nil && ver(Data()) == nil)
    check("latest.json: missing fields -> none", ver(Data(#"{"stable":{"version":"0.8.0"}}"#.utf8)) == nil && ver(Data(#"{"stable":{"url":"x"}}"#.utf8)) == nil)
    check("latest.json: wrong types -> none", ver(Data(#"{"stable":{"version":8,"url":null}}"#.utf8)) == nil && ver(Data(#"{"stable":"0.8.0"}"#.utf8)) == nil)
    check("latest.json: release prefix and feed URL derive from the Help links repo",
          ReleaseFeed.releasesURLPrefix == HelpLinks.repo + "/releases/"
          && UpdateChecker.feedURL.absoluteString == "https://raw.githubusercontent.com/GenNetEng/legacy-tcg-launcher/main/latest.json"
          && HelpLinks.repo.hasPrefix("https://github.com/GenNetEng/"))
    for (name, u) in [("dot segments", "/../../../attacker/repo/releases"), ("percent-encoded dots", "/%2e%2e/%2e%2e/x"), ("backslash", "\\..\\x"),
                      ("trailing path", "/tag/v9.0.0/../../../x"), ("query", "/tag/v9.0.0?next=evil"), ("fragment", "/tag/v9.0.0#x")] {
        check("latest.json: rejects url with \(name)", ver(latest("9.0.0", url: repoReleases + u)) == nil)
    }
    // The file shipped in the repo must itself be valid and move together with the app's version (both change in the release PR).
    let script = (try? String(contentsOfFile: "build-app.sh", encoding: .utf8)) ?? ""
    let appVersion = script.split(separator: "\n").first { $0.hasPrefix("VERSION=\"") }.flatMap { SemVer.parse(String($0.dropFirst(9).dropLast())) }
    let shipped = (try? Data(contentsOf: URL(fileURLWithPath: "latest.json"))) ?? Data()
    // VERSION may be an rc or dev build: only the entry of VERSION's own channel counts. It may lag VERSION (the feed is updated after the release is published) but never be above it.
    check("latest.json in the repo: VERSION's own channel entry is not above VERSION",
          appVersion.map { VersionBump.feedIsNotAbove(version: $0, feed: String(decoding: shipped, as: UTF8.self)) } ?? false)
}

// MARK: item 3 checker

func runUpdateCheckerChecks() async {
    let ok = FakeUpdateTransport(.ok(status: 200, body: latest("0.8.0")))
    let c = UpdateChecker(transport: ok)
    if case .available(let ver, let url) = await c.check(installed: "0.7.1") {
        check("checker: newer release -> available", ver == "0.8.0" && url.absoluteString == repoReleases + "/tag/v0.8.0")
    } else { check("checker: newer release -> available", false) }
    let r = ok.requests[0]
    check("checker: request is latest.json on main, https, raw GitHub host",
          r.url.absoluteString == "https://raw.githubusercontent.com/GenNetEng/legacy-tcg-launcher/main/latest.json" && r.url.scheme == "https")
    check("checker: 5 s timeout, 256 KB cap", r.timeout == 5 && r.maxBytes == 256 * 1024)
    check("checker: User-Agent only", r.headers == ["User-Agent": "SparkLabLauncher"], "\(r.headers)")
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
    await fail("checker: empty object -> unexpected", .ok(status: 200, body: Data("{}".utf8)), .unexpectedReply)
    await fail("checker: oversize body -> unexpected", .ok(status: 200, body: Data(repeating: 0x20, count: 256 * 1024 + 1)), .unexpectedReply)
    await fail("checker: redirected final URL -> unexpected",
               .ok(status: 200, body: latest("9.0.0"), finalURL: URL(string: "https://evil.example/latest.json")!), .unexpectedReply)
    check("checker: failure text never empty", UpdateFailure.allCases.allSatisfy { !$0.message.isEmpty })
}

// MARK: item 5 settings

func runUpdateSettingsChecks() throws {
    // 0.8.0 has no update settings: no toggle, no stored dismissal. Leftover keys from an earlier build are ignored and dropped on the next write.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("update-settings-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(#"{"checkForUpdates":false,"dismissedUpdateVersion":"0.8.0","bundlePath":"/tmp/Y.app","listingURLs":["https://dir.example/a.json"]}"#.utf8).write(to: dir.appendingPathComponent("settings.json"))
    let s = SettingsStore(directory: dir)
    check("update settings: leftover keys do not affect other settings", s.bundleURL.path == "/tmp/Y.app" && s.listingURLs == ["https://dir.example/a.json"])
    _ = s.addListingURL("https://dir.example/b.json")
    let raw = (try? String(contentsOf: dir.appendingPathComponent("settings.json"), encoding: .utf8)) ?? ""
    check("update settings: leftover keys dropped on next write, others kept", !raw.contains("checkForUpdates") && !raw.contains("dismissedUpdateVersion") && s.listingURLs.count == 2)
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
    let banner: String?, available: String?, manual: UpdateResult?, checking: Bool, blocker: PlayBlocker?
    init(_ m: LauncherModel) {
        banner = m.bannerUpdate?.version; available = m.availableUpdate?.version; manual = m.manualUpdateResult
        checking = m.isCheckingForUpdates; blocker = m.playBlocker
    }
}
@MainActor private func snap(_ m: LauncherModel) -> Snap { Snap(m) }

func runUpdateModelChecks() async {
    func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("update-model-\(UUID().uuidString)") }
    let newer = FakeUpdateTransport.Reply.ok(status: 200, body: latest("0.8.0"))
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
    do { // manual check, Later is session only
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = FakeUpdateTransport(newer)
        let m = await makeModel(t, dir: dir)
        await MainActor.run { m.load(); m.setActive(true) }
        await m.waitForUpdateCheck()
        await MainActor.run { m.dismissUpdate() }
        let a = await snap(m)
        check("model: Later hides the banner but keeps the update known", a.banner == nil && a.available == "0.8.0")
        let m2 = await makeModel(t, dir: dir)
        await MainActor.run { m2.load(); m2.setActive(true) }
        await m2.waitForUpdateCheck()
        check("model: Later does not survive a relaunch", await snap(m2).banner == "0.8.0")
        check("model: nothing about Later is written to disk", !((try? String(contentsOf: dir.appendingPathComponent("settings.json"), encoding: .utf8)) ?? "").contains("ismiss"))
        await m.checkForUpdates()
        let b = await snap(m)
        check("model: manual check brings a put-off banner back", b.banner == "0.8.0")
        check("model: manual result is available", b.manual == .available(version: "0.8.0", url: newerURL))
        await MainActor.run { m.clearManualUpdateResult() }
        check("model: result cleared", await snap(m).manual == nil)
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
        check("model: playBlocker identical before, with banner and after Later",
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

func runUpdateTextChecks() {
    let u = URL(string: repoReleases + "/tag/v0.9.0")!
    check("alert text: up to date names the installed version", UpdateResult.upToDate(installed: "0.8.0").alertText.message.contains("v0.8.0"))
    check("alert text: available names the version", UpdateResult.available(version: "0.9.0", url: u).alertText.title == "Version 0.9.0 is available")
    check("alert text: every failure gives a non-empty sentence ending in a period",
          UpdateFailure.allCases.allSatisfy { let t = UpdateResult.failed($0).alertText; return t.title == "Couldn't check for updates" && t.message.hasSuffix(".") && t.message.first!.isUppercase })
    check("alert text: dev build says why nothing was checked", !UpdateResult.skipped.alertText.message.isEmpty)
    check("popover text: says what is sent and that nothing is installed",
          UpdateInfo.whySent.contains("raw.githubusercontent.com") && UpdateInfo.whySent.contains("never downloads or installs") && UpdateInfo.whyReason.contains("good neighbor"))
    let guide = (try? String(contentsOfFile: "docs/user-guide.md", encoding: .utf8)) ?? ""
    let readme = (try? String(contentsOfFile: "README.md", encoding: .utf8)) ?? ""
    check("docs: user guide has an Updates section (the popover link target)", guide.contains("\n## Updates\n"))
    check("docs: Updates section says what is sent, that it always checks, and that Later is per session",
          ["raw.githubusercontent.com", "every launch", "Later", "never downloads", "Check for Updates"].allSatisfy(guide.contains))
    check("docs: README discloses the update check and links the guide section", readme.contains("raw.githubusercontent.com") && readme.contains("user-guide.md#updates"))
    check("help link: updates points at the guide's Updates section", HelpLinks.url("updates")?.absoluteString == HelpLinks.repo + "/blob/main/docs/user-guide.md#updates")
}

func runUpdateCheckChecks() async {
    runUpdateTextChecks()
    runSemVerChecks()
    runReleaseFeedChecks()
    await runUpdateCheckerChecks()
    do { try runUpdateSettingsChecks() } catch { check("update settings: checks ran", false, "\(error)") }
    runAppVersionCurrentChecks()
    await runUpdateModelChecks()
}
