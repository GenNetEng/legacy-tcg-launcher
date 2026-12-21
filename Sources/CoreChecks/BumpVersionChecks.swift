import Foundation
import LauncherCore

// MARK: fixtures

private let bumpReleases = HelpLinks.repo + "/releases/tag/v"

private func bumpScript(_ version: String) -> String {
    "#!/usr/bin/env bash\nset -euo pipefail\nAPP_NAME=\"PTCGOLauncher\"\nVERSION=\"\(version)\"\nDISPLAY_NAME=\"x\"\n"
}

/// A latest.json in the exact format the tool writes: channels in order stable, rc, dev, two-space indent, trailing newline.
private func bumpFeed(_ entries: [(channel: String, version: String)]) -> String {
    let order = ["stable", "rc", "dev"]
    let body = order.compactMap { channel in
        entries.first { $0.channel == channel }.map { e in
            "  \"\(channel)\": {\n    \"version\": \"\(e.version)\",\n    \"url\": \"\(bumpReleases)\(e.version)\"\n  }"
        }
    }.joined(separator: ",\n")
    return "{\n\(body)\n}\n"
}

private func bumped(_ from: String, _ type: BumpType) -> String {
    guard let v = SemVer.parse(from) else { return "unparsable fixture" }
    switch VersionBump.next(from: v, type: type) {
    case .success(let next): return next.description
    case .failure(let r): return "refused: \(r.reason)"
    }
}

private func refused(_ from: String, _ type: BumpType) -> Bool { bumped(from, type).hasPrefix("refused:") }

private func bumpTempDir() -> String {
    let dir = NSTemporaryDirectory() + "bump-checks-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

func runBumpVersionChecks() {
    // 1-10: the bump table.
    check("bump: dev from stable 0.8.0 gives 0.9.0-dev.1", bumped("0.8.0", .dev) == "0.9.0-dev.1", bumped("0.8.0", .dev))
    check("bump: dev from 0.9.0-dev.1 gives 0.9.0-dev.2", bumped("0.9.0-dev.1", .dev) == "0.9.0-dev.2", bumped("0.9.0-dev.1", .dev))
    check("bump: dev from 0.9.0-rc.1 refused", refused("0.9.0-rc.1", .dev))
    check("bump: rc from 0.9.0-dev.4 gives 0.9.0-rc.1", bumped("0.9.0-dev.4", .rc) == "0.9.0-rc.1", bumped("0.9.0-dev.4", .rc))
    check("bump: rc from 0.9.0-rc.1 gives 0.9.0-rc.2", bumped("0.9.0-rc.1", .rc) == "0.9.0-rc.2", bumped("0.9.0-rc.1", .rc))
    check("bump: rc from stable refused", refused("0.8.0", .rc))
    check("bump: stable from 0.9.0-rc.2 gives 0.9.0", bumped("0.9.0-rc.2", .stable) == "0.9.0", bumped("0.9.0-rc.2", .stable))
    check("bump: stable from 0.9.0-dev.1 gives 0.9.0", bumped("0.9.0-dev.1", .stable) == "0.9.0", bumped("0.9.0-dev.1", .stable))
    check("bump: stable from stable refused", refused("0.8.0", .stable))
    check("bump: an unsupported pre-release (alpha) refused for every type",
          BumpType.allCases.allSatisfy { refused("0.9.0-alpha.1", $0) })
    check("bump: a refusal says why", bumped("0.8.0", .stable).contains("already"), bumped("0.8.0", .stable))
    check("bump: every accepted result is above its input by SemVer",
          [("0.8.0", BumpType.dev), ("0.9.0-dev.1", .dev), ("0.9.0-dev.4", .rc), ("0.9.0-rc.1", .rc), ("0.9.0-rc.2", .stable), ("0.9.0-dev.1", .stable)]
            .allSatisfy { from, type in
                guard let a = SemVer.parse(from), case .success(let b) = VersionBump.next(from: a, type: type) else { return false }
                return b > a
            })

    // 11-13: latest.json update.
    func plan(_ version: String, _ entries: [(channel: String, version: String)], _ type: BumpType) -> BumpPlan? {
        guard case .success(let p) = VersionBump.plan(script: bumpScript(version), feed: bumpFeed(entries), type: type) else { return nil }
        return p
    }
    func entry(_ p: BumpPlan?, _ channel: UpdateChannel) -> String? {
        p.flatMap { ReleaseFeed.release(in: Data($0.feed.utf8), channel: channel) }.map { $0.version.description }
    }

    let devPlan = plan("0.9.0-dev.1", [("stable", "0.8.0"), ("rc", "0.8.0-rc.2"), ("dev", "0.9.0-dev.1")], .dev)
    check("bump feed: dev sets the dev entry, stable and rc untouched",
          entry(devPlan, .dev) == "0.9.0-dev.2" && entry(devPlan, .stable) == "0.8.0" && entry(devPlan, .rc) == "0.8.0-rc.2")
    check("bump feed: script VERSION line replaced, other lines untouched",
          devPlan?.script == bumpScript("0.9.0-dev.2") && devPlan?.tag == "v0.9.0-dev.2"
          && devPlan?.oldVersion.description == "0.9.0-dev.1" && devPlan?.newVersion.description == "0.9.0-dev.2")
    let rcPlan = plan("0.9.0-dev.4", [("stable", "0.8.0")], .rc)
    check("bump feed: rc adds a missing rc entry, stable untouched", entry(rcPlan, .rc) == "0.9.0-rc.1" && entry(rcPlan, .stable) == "0.8.0")

    let stablePlan = plan("0.9.0-rc.2", [("stable", "0.8.0"), ("rc", "0.9.0-rc.2"), ("dev", "0.9.0-dev.4")], .stable)
    check("bump feed: stable sets stable and removes rc and dev not above it",
          entry(stablePlan, .stable) == "0.9.0" && entry(stablePlan, .rc) == nil && entry(stablePlan, .dev) == nil
          && !(stablePlan?.feed.contains("\"rc\"") ?? true) && !(stablePlan?.feed.contains("\"dev\"") ?? true))
    let keepPlan = plan("0.9.0-rc.2", [("stable", "0.8.0"), ("dev", "0.10.0-dev.1")], .stable)
    check("bump feed: stable keeps a dev entry that is above it", entry(keepPlan, .stable) == "0.9.0" && entry(keepPlan, .dev) == "0.10.0-dev.1")
    check("bump feed: output is canonical (matches the fixture format byte for byte)",
          stablePlan?.feed == bumpFeed([("stable", "0.9.0")]) && devPlan?.feed == bumpFeed([("stable", "0.8.0"), ("rc", "0.8.0-rc.2"), ("dev", "0.9.0-dev.2")]),
          stablePlan?.feed ?? "nil")

    // 13: the result passes the shipped-file rule (VERSION's own channel entry equals VERSION).
    let allPlans: [(BumpPlan?, String)] = [(devPlan, "dev"), (rcPlan, "rc"), (stablePlan, "stable"), (keepPlan, "keep")]
    check("bump feed: result passes the VERSION-channel check for every type",
          allPlans.allSatisfy { p, _ in
              guard let p else { return false }
              return ReleaseFeed.release(in: Data(p.feed.utf8), channel: UpdateChannel.of(p.newVersion))?.version == p.newVersion
          })

    // Bad inputs refuse in plan().
    func planFails(_ script: String, _ feed: String, _ type: BumpType) -> Bool {
        if case .failure = VersionBump.plan(script: script, feed: feed, type: type) { return true } else { return false }
    }
    let goodFeed = bumpFeed([("stable", "0.8.0")])
    check("bump plan: no VERSION line refused", planFails("echo hi\n", goodFeed, .dev))
    check("bump plan: two VERSION lines refused", planFails(bumpScript("0.8.0") + "VERSION=\"0.8.1\"\n", goodFeed, .dev))
    check("bump plan: unparsable VERSION refused", planFails(bumpScript("banana"), goodFeed, .dev))
    check("bump plan: malformed JSON refused", planFails(bumpScript("0.8.0"), "{not json", .dev))
    check("bump plan: JSON that is not an object refused", planFails(bumpScript("0.8.0"), "[]", .dev))
    check("bump plan: unknown top-level key refused (nothing silently dropped)",
          planFails(bumpScript("0.8.0"), "{\"stable\": {\"version\": \"0.8.0\", \"url\": \"\(bumpReleases)0.8.0\"}, \"beta\": {}}", .dev))
    check("bump plan: an entry that is not {version,url} strings refused",
          planFails(bumpScript("0.8.0"), "{\"stable\": {\"version\": 8, \"url\": \"x\"}}", .dev))

    // 14-17: the command, against temp copies of the two files.
    func setup(version: String, feed: String) -> String {
        let dir = bumpTempDir()
        try? bumpScript(version).write(toFile: dir + "/build-app.sh", atomically: true, encoding: .utf8)
        try? feed.write(toFile: dir + "/latest.json", atomically: true, encoding: .utf8)
        return dir
    }
    func files(_ dir: String) -> (String?, String?) { (read(dir + "/build-app.sh"), read(dir + "/latest.json")) }

    let startFeed = bumpFeed([("stable", "0.8.0")])
    let d1 = setup(version: "0.8.0", feed: startFeed)
    let dry = BumpCommand.run(arguments: ["dev", "--dry-run"], directory: d1)
    check("bump command: --dry-run succeeds and writes nothing", dry.status == 0 && files(d1) == (bumpScript("0.8.0"), startFeed), dry.output)
    check("bump command: --dry-run says old, new and files, and ends with the tag",
          dry.output.contains("0.8.0") && dry.output.contains("0.9.0-dev.1") && dry.output.contains("build-app.sh") && dry.output.contains("latest.json")
          && dry.output.split(separator: "\n").last == "tag: v0.9.0-dev.1", dry.output)

    let real = BumpCommand.run(arguments: ["dev"], directory: d1)
    check("bump command: dev writes both files and ends with the tag",
          real.status == 0 && files(d1) == (bumpScript("0.9.0-dev.1"), bumpFeed([("stable", "0.8.0"), ("dev", "0.9.0-dev.1")]))
          && real.output.split(separator: "\n").last == "tag: v0.9.0-dev.1", real.output)
    check("bump command: the next call continues from the written files",
          BumpCommand.run(arguments: ["rc"], directory: d1).status == 0 && files(d1).0 == bumpScript("0.9.0-rc.1"))

    // build-app.sh is run directly, so a bump must keep its executable bit.
    let dx = setup(version: "0.8.0", feed: startFeed)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dx + "/build-app.sh")
    _ = BumpCommand.run(arguments: ["dev"], directory: dx)
    let mode = (try? FileManager.default.attributesOfItem(atPath: dx + "/build-app.sh"))?[.posixPermissions] as? Int
    check("bump command: build-app.sh keeps its executable bit", mode == 0o755, "mode \(String(describing: mode))")
    try? FileManager.default.removeItem(atPath: dx)

    let d2 = setup(version: "0.8.0", feed: startFeed)
    let refusal = BumpCommand.run(arguments: ["rc"], directory: d2)
    check("bump command: a refusal exits non-zero, says why, leaves both files unchanged",
          refusal.status == 1 && !refusal.output.isEmpty && files(d2) == (bumpScript("0.8.0"), startFeed), refusal.output)

    let d3 = setup(version: "banana", feed: startFeed)
    let bad = BumpCommand.run(arguments: ["dev"], directory: d3)
    check("bump command: malformed VERSION exits non-zero, files unchanged", bad.status == 1 && files(d3) == (bumpScript("banana"), startFeed), bad.output)
    let d4 = setup(version: "0.8.0", feed: "{not json")
    check("bump command: malformed latest.json exits non-zero, files unchanged",
          BumpCommand.run(arguments: ["dev"], directory: d4).status == 1 && files(d4) == (bumpScript("0.8.0"), "{not json"))
    let d5 = bumpTempDir()
    check("bump command: missing files exit non-zero", BumpCommand.run(arguments: ["dev"], directory: d5).status == 1)

    check("bump command: no type, unknown type and extra arguments are usage errors (exit 2)",
          BumpCommand.run(arguments: [], directory: d2).status == 2
          && BumpCommand.run(arguments: ["major"], directory: d2).status == 2
          && BumpCommand.run(arguments: ["dev", "rc"], directory: d2).status == 2
          && BumpCommand.run(arguments: ["dev", "--bogus"], directory: d2).status == 2
          && files(d2) == (bumpScript("0.8.0"), startFeed))
    check("bump command: usage text names the three types", BumpCommand.run(arguments: [], directory: d2).output.contains("dev|rc|stable"))

    // Temp files cannot be created (read-only directory): nothing changes.
    let d6 = setup(version: "0.8.0", feed: startFeed)
    let feedPath = d6 + "/latest.json"
    try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: feedPath)
    try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: d6)
    let locked = BumpCommand.run(arguments: ["dev"], directory: d6)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d6)
    check("bump command: a failed write exits non-zero and leaves both files as they were",
          locked.status == 1 && files(d6) == (bumpScript("0.8.0"), startFeed), locked.output)

    // The second swap failing after the first succeeded: build-app.sh must be put back.
    struct SwapFailed: Error {}
    let d7 = setup(version: "0.8.0", feed: startFeed)
    var swaps = 0
    let half = BumpCommand.run(arguments: ["dev"], directory: d7) { target, tmp in
        swaps += 1
        if swaps == 2 { throw SwapFailed() }
        _ = try FileManager.default.replaceItemAt(target, withItemAt: tmp)
    }
    check("bump command: second swap failing restores build-app.sh and reports it",
          half.status == 1 && swaps == 2 && files(d7) == (bumpScript("0.8.0"), startFeed) && half.output.contains("restored"), half.output)

    for d in [d1, d2, d3, d4, d5, d6, d7] { try? FileManager.default.removeItem(atPath: d) }

    // MVP 0.13.0 items 7-8: the feed is updated after the release is published (--skip-feed, then `feed <version>`).
    let f0 = bumpFeed([("stable", "0.12.0")])
    let sk = setup(version: "0.12.0", feed: f0)
    let skipDry = BumpCommand.run(arguments: ["dev", "--skip-feed", "--dry-run"], directory: sk)
    check("skip-feed: dry run writes nothing", skipDry.status == 0 && files(sk) == (bumpScript("0.12.0"), f0), skipDry.output)
    let skip = BumpCommand.run(arguments: ["dev", "--skip-feed"], directory: sk)
    check("skip-feed: writes build-app.sh only, latest.json byte-identical",
          skip.status == 0 && files(sk) == (bumpScript("0.13.0-dev.1"), f0)
          && skip.output.split(separator: "\n").last == "tag: v0.13.0-dev.1", skip.output)
    let skBad = setup(version: "0.13.0-rc.1", feed: "{not json")
    let skStable = BumpCommand.run(arguments: ["--skip-feed", "stable"], directory: skBad)
    check("skip-feed: latest.json is not read, so even a broken one is left alone",
          skStable.status == 0 && files(skBad) == (bumpScript("0.13.0"), "{not json"), skStable.output)

    let fd = setup(version: "0.13.0", feed: f0)
    let feedDry = BumpCommand.run(arguments: ["feed", "0.13.0", "--dry-run"], directory: fd)
    check("feed: dry run writes nothing", feedDry.status == 0 && files(fd) == (bumpScript("0.13.0"), f0), feedDry.output)
    let feedRun = BumpCommand.run(arguments: ["feed", "0.13.0"], directory: fd)
    check("feed: 0.13.0 from stable 0.12.0 sets stable, canonical byte for byte, build-app.sh untouched",
          feedRun.status == 0 && files(fd) == (bumpScript("0.13.0"), bumpFeed([("stable", "0.13.0")])), feedRun.output)

    func feedResult(_ version: String, _ entries: [(channel: String, version: String)]) -> (status: Int32, feed: String?, script: String?) {
        let d = setup(version: "9.9.9", feed: bumpFeed(entries))
        defer { try? FileManager.default.removeItem(atPath: d) }
        let r = BumpCommand.run(arguments: ["feed", version], directory: d)
        return (r.status, read(d + "/latest.json"), read(d + "/build-app.sh"))
    }
    let devFeed = feedResult("0.14.0-dev.1", [("stable", "0.12.0"), ("dev", "0.13.0-dev.1")])
    check("feed: a dev version sets only the dev entry",
          devFeed.status == 0 && devFeed.feed == bumpFeed([("stable", "0.12.0"), ("dev", "0.14.0-dev.1")]), devFeed.feed ?? "nil")
    let rcFeed = feedResult("0.14.0-rc.1", [("stable", "0.12.0"), ("dev", "0.14.0-dev.3")])
    check("feed: an rc version sets only the rc entry",
          rcFeed.status == 0 && rcFeed.feed == bumpFeed([("stable", "0.12.0"), ("rc", "0.14.0-rc.1"), ("dev", "0.14.0-dev.3")]), rcFeed.feed ?? "nil")
    let stFeed = feedResult("0.13.0", [("stable", "0.12.0"), ("rc", "0.13.0-rc.1"), ("dev", "0.14.0-dev.1")])
    check("feed: a stable version drops rc and dev entries not above it, keeps one above",
          stFeed.status == 0 && stFeed.feed == bumpFeed([("stable", "0.13.0"), ("dev", "0.14.0-dev.1")]), stFeed.feed ?? "nil")
    check("feed: build-app.sh is never written", devFeed.script == bumpScript("9.9.9") && stFeed.script == bumpScript("9.9.9"))

    let refuseFeeds = [("0.12.0", "equal to the current entry"), ("0.11.0", "below the current entry"), ("banana", "not a version"),
                       ("v0.13.0", "leading v"), ("0.13", "two parts"), ("0.13.0-alpha.1", "unsupported pre-release")]
    for (version, why) in refuseFeeds {
        let d = setup(version: "0.13.0", feed: f0)
        let r = BumpCommand.run(arguments: ["feed", version], directory: d)
        check("feed: \(why) (\(version)) refused, nothing written", r.status == 1 && r.output.hasPrefix("refused") && files(d) == (bumpScript("0.13.0"), f0), r.output)
        try? FileManager.default.removeItem(atPath: d)
    }
    let fBad = setup(version: "0.13.0", feed: "{not json")
    check("feed: malformed latest.json refused, nothing written",
          BumpCommand.run(arguments: ["feed", "0.13.0"], directory: fBad).status == 1 && files(fBad) == (bumpScript("0.13.0"), "{not json"))
    check("feed: missing version, extra arguments and misplaced flags are usage errors (exit 2)",
          BumpCommand.run(arguments: ["feed"], directory: fd).status == 2
          && BumpCommand.run(arguments: ["feed", "0.14.0", "0.15.0"], directory: fd).status == 2
          && BumpCommand.run(arguments: ["feed", "0.14.0", "--skip-feed"], directory: fd).status == 2
          && BumpCommand.run(arguments: ["dev", "feed"], directory: fd).status == 2
          && files(fd) == (bumpScript("0.13.0"), bumpFeed([("stable", "0.13.0")])))
    check("feed: usage text names feed and --skip-feed",
          BumpCommand.run(arguments: [], directory: fd).output.contains("feed <version>") && BumpCommand.usage.contains("--skip-feed"))
    for d in [sk, skBad, fd, fBad] { try? FileManager.default.removeItem(atPath: d) }

    // PR 5 (#195): failure and cleanup paths of the feed-only and skip-feed writes.
    struct FeedSwapFailed: Error {}
    let g1 = setup(version: "0.13.0", feed: f0)
    let swapFail = BumpCommand.run(arguments: ["feed", "0.13.0"], directory: g1) { _, _ in throw FeedSwapFailed() }
    check("feed: a failed swap exits 1, says nothing changed, leaves latest.json and no temp file",
          swapFail.status == 1 && swapFail.output.contains("nothing changed") && files(g1) == (bumpScript("0.13.0"), f0)
          && !FileManager.default.fileExists(atPath: g1 + "/latest.json.bump-tmp"), swapFail.output)
    for mode in [0o644, 0o600] {
        let g = setup(version: "0.13.0", feed: f0)
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: g + "/latest.json")
        let ran = BumpCommand.run(arguments: ["feed", "0.13.0"], directory: g)
        let after = (try? FileManager.default.attributesOfItem(atPath: g + "/latest.json"))?[.posixPermissions] as? Int
        check("feed: latest.json keeps its permissions (\(String(mode, radix: 8)))", ran.status == 0 && after == mode, "mode \(String(describing: after))")
        try? FileManager.default.removeItem(atPath: g)
    }
    let g2 = setup(version: "0.12.0", feed: f0)
    _ = BumpCommand.run(arguments: ["dev", "--skip-feed"], directory: g2)
    let left = ((try? FileManager.default.contentsOfDirectory(atPath: g2)) ?? []).filter { $0.hasSuffix(".bump-tmp") }
    check("skip-feed: no temp file is left after a write", left.isEmpty && files(g2).0 == bumpScript("0.13.0-dev.1"), "\(left)")
    let g3 = setup(version: "0.13.0", feed: f0)
    check("feed: --dry-run alone and an unknown flag are usage errors (exit 2), nothing written",
          BumpCommand.run(arguments: ["feed", "--dry-run"], directory: g3).status == 2
          && BumpCommand.run(arguments: ["feed", "-x"], directory: g3).status == 2
          && BumpCommand.run(arguments: ["feed", "0.13.0", "-x"], directory: g3).status == 2
          && files(g3) == (bumpScript("0.13.0"), f0))
    for d in [g1, g2, g3] { try? FileManager.default.removeItem(atPath: d) }

    // PR 5 (#196): feed refuses a version above VERSION in build-app.sh (the release PR must merge first).
    func feedAgainst(_ appVersion: String?, _ version: String) -> (status: Int32, output: String, feed: String?) {
        let d = setup(version: appVersion ?? "0.0.0", feed: f0)
        if appVersion == nil { try? FileManager.default.removeItem(atPath: d + "/build-app.sh") }
        defer { try? FileManager.default.removeItem(atPath: d) }
        let r = BumpCommand.run(arguments: ["feed", version], directory: d)
        return (r.status, r.output, read(d + "/latest.json"))
    }
    let above = feedAgainst("0.13.0", "0.14.0")
    check("feed: a version above VERSION is refused, nothing written",
          above.status == 1 && above.output.hasPrefix("refused") && above.output.contains("VERSION") && above.feed == f0, above.output)
    let aboveDev = feedAgainst("0.13.0-dev.1", "0.13.0-dev.2")
    check("feed: a pre-release above VERSION is refused too", aboveDev.status == 1 && aboveDev.feed == f0, aboveDev.output)
    let below = feedAgainst("0.13.0", "0.12.1")
    check("feed: a version below VERSION is written (the feed may lag)", below.status == 0 && below.feed == bumpFeed([("stable", "0.12.1")]), below.output)
    let equal = feedAgainst("0.13.0", "0.13.0")
    check("feed: a version equal to VERSION is written", equal.status == 0 && equal.feed == bumpFeed([("stable", "0.13.0")]), equal.output)
    let noScript = feedAgainst(nil, "0.13.0")
    check("feed: an unreadable build-app.sh skips the VERSION comparison", noScript.status == 0 && noScript.feed == bumpFeed([("stable", "0.13.0")]), noScript.output)
    let badScript = feedAgainst("banana", "0.13.0")
    check("feed: an unparsable VERSION refuses (cannot compare), nothing written", badScript.status == 1 && badScript.feed == f0, badScript.output)

    // MVP 1.0.0 item 1: `dev --major` starts the next major version from a stable release.
    let m0 = bumpFeed([("stable", "0.13.0")])
    let mSkip = setup(version: "0.13.0", feed: m0)
    let majorDry = BumpCommand.run(arguments: ["dev", "--major", "--skip-feed", "--dry-run"], directory: mSkip)
    check("major: dry run writes nothing and names 1.0.0-dev.1", majorDry.status == 0 && majorDry.output.contains("1.0.0-dev.1") && files(mSkip) == (bumpScript("0.13.0"), m0), majorDry.output)
    let majorSkip = BumpCommand.run(arguments: ["dev", "--major", "--skip-feed"], directory: mSkip)
    check("major: dev --major from stable 0.13.0 gives 1.0.0-dev.1; with --skip-feed latest.json is untouched",
          majorSkip.status == 0 && files(mSkip) == (bumpScript("1.0.0-dev.1"), m0) && majorSkip.output.split(separator: "\n").last == "tag: v1.0.0-dev.1", majorSkip.output)
    let mFull = setup(version: "0.13.0", feed: m0)
    let majorFull = BumpCommand.run(arguments: ["--major", "dev"], directory: mFull)
    check("major: without --skip-feed the dev entry is set too",
          majorFull.status == 0 && files(mFull) == (bumpScript("1.0.0-dev.1"), bumpFeed([("stable", "0.13.0"), ("dev", "1.0.0-dev.1")])), majorFull.output)

    for from in ["0.13.0-dev.1", "1.0.0-rc.1", "1.0.0-dev.1"] {
        let d = setup(version: from, feed: m0)
        let r = BumpCommand.run(arguments: ["dev", "--major"], directory: d)
        check("major: dev --major from the pre-release \(from) is refused, nothing written",
              r.status == 1 && r.output.hasPrefix("refused") && files(d) == (bumpScript(from), m0), r.output)
        try? FileManager.default.removeItem(atPath: d)
    }
    let mUse = setup(version: "0.13.0", feed: m0)
    check("major: --major with rc, stable or feed is a usage error (exit 2), nothing written",
          BumpCommand.run(arguments: ["rc", "--major"], directory: mUse).status == 2
          && BumpCommand.run(arguments: ["stable", "--major"], directory: mUse).status == 2
          && BumpCommand.run(arguments: ["--major"], directory: mUse).status == 2
          && BumpCommand.run(arguments: ["feed", "0.14.0", "--major"], directory: mUse).status == 2
          && files(mUse) == (bumpScript("0.13.0"), m0))
    check("major: usage text names --major", BumpCommand.usage.contains("--major"))

    // 0.13.0 to 1.0.0 with the tool alone: dev --major, rc, stable.
    let mPath = setup(version: "0.13.0", feed: m0)
    let steps = [["dev", "--major"], ["rc"], ["stable"]].map { BumpCommand.run(arguments: $0, directory: mPath).status }
    check("major: dev --major, rc and stable end at 1.0.0 with a canonical feed that drops the rc and dev entries",
          steps == [0, 0, 0] && files(mPath) == (bumpScript("1.0.0"), bumpFeed([("stable", "1.0.0")])), "\(steps) \(files(mPath).0 ?? "nil")")
    let mLag = setup(version: "0.13.0", feed: m0)
    for args in [["dev", "--major", "--skip-feed"], ["rc", "--skip-feed"], ["stable", "--skip-feed"]] { _ = BumpCommand.run(arguments: args, directory: mLag) }
    check("major: the skip-feed path ends at 1.0.0 and the lagging feed passes the repo check, then feed 1.0.0 sets it",
          files(mLag) == (bumpScript("1.0.0"), m0) && SemVer.parse("1.0.0").map { VersionBump.feedIsNotAbove(version: $0, feed: m0) } == true
          && BumpCommand.run(arguments: ["feed", "1.0.0"], directory: mLag).status == 0 && files(mLag).1 == bumpFeed([("stable", "1.0.0")]))
    for d in [mSkip, mFull, mUse, mPath, mLag] { try? FileManager.default.removeItem(atPath: d) }

    // Item 8: the repo check allows a feed that lags VERSION (release not yet published) but never one that is ahead.
    func lagOK(_ version: String, _ entries: [(channel: String, version: String)]) -> Bool {
        guard let v = SemVer.parse(version) else { return false }
        return VersionBump.feedIsNotAbove(version: v, feed: bumpFeed(entries))
    }
    check("repo check: a feed entry below VERSION passes", lagOK("0.13.0", [("stable", "0.12.0")]) && lagOK("0.13.0-dev.2", [("stable", "0.12.0"), ("dev", "0.13.0-dev.1")]))
    check("repo check: a feed entry equal to VERSION passes", lagOK("0.13.0", [("stable", "0.13.0")]) && lagOK("0.13.0-rc.1", [("stable", "0.12.0"), ("rc", "0.13.0-rc.1")]))
    check("repo check: a feed entry above VERSION fails", !lagOK("0.13.0", [("stable", "0.14.0")]) && !lagOK("0.13.0-dev.1", [("stable", "0.12.0"), ("dev", "0.13.0-dev.2")]))
    check("repo check: only VERSION's own channel counts", lagOK("0.13.0-dev.1", [("stable", "0.12.0"), ("rc", "0.20.0-rc.1")]))
    check("repo check: an unparsable or unreadable feed fails", !lagOK("0.13.0", [("stable", "banana")]) && !(SemVer.parse("0.13.0").map { VersionBump.feedIsNotAbove(version: $0, feed: "{not json") } ?? true))

    // 18 + the shipped files: the repo's own files must be bumpable, and the docs name the tool.
    let shippedScript = read("build-app.sh") ?? ""
    let shippedFeed = read("latest.json") ?? ""
    check("bump: the repo's own build-app.sh and latest.json can be read by the tool",
          VersionBump.readVersion(script: shippedScript) != nil && (try? VersionBump.parseFeed(shippedFeed).get()) != nil)
    let releasing = read("docs/releasing.md") ?? ""
    check("docs: releasing.md names the bump tool and no longer says a script is planned",
          releasing.contains("swift run BumpVersion") && !releasing.contains("is planned"))
    check("docs: releasing.md names --skip-feed and BumpVersion feed, and drops the publish-promptly warning",
          releasing.contains("--skip-feed") && releasing.contains("BumpVersion feed") && !releasing.contains("Publish promptly"))
}
