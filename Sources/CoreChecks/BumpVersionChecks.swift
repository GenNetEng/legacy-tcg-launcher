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

    // 18 + the shipped files: the repo's own files must be bumpable, and the docs name the tool.
    let shippedScript = read("build-app.sh") ?? ""
    let shippedFeed = read("latest.json") ?? ""
    check("bump: the repo's own build-app.sh and latest.json can be read by the tool",
          VersionBump.readVersion(script: shippedScript) != nil && (try? VersionBump.parseFeed(shippedFeed).get()) != nil)
    let releasing = read("docs/releasing.md") ?? ""
    check("docs: releasing.md names the bump tool and no longer says a script is planned",
          releasing.contains("swift run BumpVersion") && !releasing.contains("is planned"))
}
