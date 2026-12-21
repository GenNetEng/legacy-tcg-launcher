import Foundation

/// Which kind of version the bump produces. `dev` and `rc` are the pre-release stages of `docs/releasing.md`; `stable` drops the suffix.
public enum BumpType: String, CaseIterable, Sendable {
    case dev, rc, stable
}

/// Why a bump was refused. Nothing is written when this is returned.
public struct BumpRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: String
    public var description: String { reason }
}

/// The result of a bump, computed without touching any file.
public struct BumpPlan: Equatable, Sendable {
    public let oldVersion: SemVer
    public let newVersion: SemVer
    /// The new text of `build-app.sh`.
    public let script: String
    /// The new text of `latest.json`.
    public let feed: String
    /// The tag to create for the release, `v<version>`.
    public let tag: String
    /// Human-readable list of what changes in `latest.json`.
    public let feedChanges: [String]
}

/// The result of the feed-only step, computed without touching any file.
public struct FeedPlan: Equatable, Sendable {
    public let version: SemVer
    /// The new text of `latest.json`.
    public let feed: String
    public let feedChanges: [String]
}

/// One `latest.json` channel entry as written in the file.
public struct FeedEntry: Equatable, Sendable {
    public let version: String
    public let url: String
}

/// Computes the next launcher version and the matching `build-app.sh` / `latest.json` text. Pure: no file access.
public enum VersionBump {
    private enum Stage { case stable, dev(Int), rc(Int) }

    private static func stage(_ v: SemVer) -> Stage? {
        if v.pre.isEmpty { return .stable }
        guard v.pre.count == 2, v.pre[0] == "dev" || v.pre[0] == "rc", v.pre[1].allSatisfy(\.isNumber), let n = Int(v.pre[1]) else { return nil }
        return v.pre[0] == "dev" ? .dev(n) : .rc(n)
    }

    private static func make(_ v: SemVer, pre: [String]) -> SemVer { SemVer(major: v.major, minor: v.minor, patch: v.patch, pre: pre) }

    /// The next version of `type` after `current`, per `~/.claude/docs/mvp-versioning.md`. Always strictly above `current`.
    /// `major` (dev only) starts the next major version from a stable release: 0.13.0 gives 1.0.0-dev.1.
    public static func next(from current: SemVer, type: BumpType, major: Bool = false) -> Result<SemVer, BumpRefusal> {
        func refuse(_ reason: String) -> Result<SemVer, BumpRefusal> { .failure(BumpRefusal(reason: reason)) }
        guard let stage = stage(current) else {
            return refuse("\(current) is not a stable, dev.N or rc.N version, so there is no defined next \(type.rawValue) version")
        }
        if major {
            guard type == .dev, case .stable = stage else {
                return refuse("--major starts a new major version from a stable release with dev; \(current) is not a stable release")
            }
            let result = SemVer(major: current.major + 1, minor: 0, patch: 0, pre: ["dev", "1"])
            return .success(result)
        }
        let result: SemVer
        switch (type, stage) {
        case (.dev, .stable): result = SemVer(major: current.major, minor: current.minor + 1, patch: 0, pre: ["dev", "1"])
        case (.dev, .dev(let n)): result = make(current, pre: ["dev", String(n + 1)])
        case (.dev, .rc): return refuse("\(current) is a release candidate: a dev build would sort below it. Use rc or stable")
        case (.rc, .stable): return refuse("\(current) is already released: start the next version with dev")
        case (.rc, .dev): result = make(current, pre: ["rc", "1"])
        case (.rc, .rc(let n)): result = make(current, pre: ["rc", String(n + 1)])
        case (.stable, .stable): return refuse("\(current) is already a stable release")
        case (.stable, .dev), (.stable, .rc): result = make(current, pre: [])
        }
        guard result > current else { return refuse("\(result) would not be above \(current)") }
        return .success(result)
    }

    /// The version in the one `VERSION="..."` line of build-app.sh. Nil when there is not exactly one such line or it is not canonical SemVer.
    public static func readVersion(script: String) -> SemVer? {
        guard case .success(let (_, text)) = versionLine(script), let v = SemVer.parse(text), v.description == text else { return nil }
        return v
    }

    private static func versionLine(_ script: String) -> Result<(index: Int, text: String), BumpRefusal> {
        let lines = script.components(separatedBy: "\n")
        let hits = lines.enumerated().filter { $0.element.hasPrefix("VERSION=") }
        guard hits.count == 1, let hit = hits.first else {
            return .failure(BumpRefusal(reason: "build-app.sh must contain exactly one line starting VERSION= (found \(hits.count))"))
        }
        let value = hit.element.dropFirst("VERSION=".count)
        guard value.count >= 2, value.first == "\"", value.last == "\"" else {
            return .failure(BumpRefusal(reason: "the VERSION line in build-app.sh must look like VERSION=\"1.2.3\""))
        }
        return .success((hit.offset, String(value.dropFirst().dropLast())))
    }

    /// Reads `latest.json`: an object whose keys are only `stable`, `rc` and `dev`, each `{"version": String, "url": String}`.
    /// Anything else is refused rather than silently dropped when the file is rewritten.
    public static func parseFeed(_ text: String) -> Result<[UpdateChannel: FeedEntry], BumpRefusal> {
        func bad(_ reason: String) -> Result<[UpdateChannel: FeedEntry], BumpRefusal> { .failure(BumpRefusal(reason: "latest.json: " + reason)) }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return bad("not a JSON object") }
        var entries: [UpdateChannel: FeedEntry] = [:]
        for (key, value) in object {
            guard let channel = UpdateChannel(rawValue: key) else { return bad("unknown key \"\(key)\" (only stable, rc and dev are supported)") }
            guard let e = value as? [String: Any], Set(e.keys) == ["version", "url"],
                  let version = e["version"] as? String, let url = e["url"] as? String else {
                return bad("\"\(key)\" must be an object with only string fields version and url")
            }
            entries[channel] = FeedEntry(version: version, url: url)
        }
        return .success(entries)
    }

    /// The repo-file rule: the entry of `version`'s own channel is not above `version`. It may lag (the feed is updated after the
    /// release is published) or be absent, but never name a release newer than the build. False when the feed cannot be read.
    public static func feedIsNotAbove(version: SemVer, feed: String) -> Bool {
        guard case .success(let entries) = parseFeed(feed) else { return false }
        guard let entry = entries[UpdateChannel.of(version)] else { return true }
        guard let listed = SemVer.parse(entry.version) else { return false }
        return listed <= version
    }

    private static func quoted(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return text
    }

    /// The file text: channels in the order stable, rc, dev, two-space indent, one trailing newline.
    static func render(_ entries: [UpdateChannel: FeedEntry]) -> String {
        let body = UpdateChannel.allCases.compactMap { channel in
            entries[channel].map { e in
                "  \(quoted(channel.rawValue)): {\n    \"version\": \(quoted(e.version)),\n    \"url\": \(quoted(e.url))\n  }"
            }
        }.joined(separator: ",\n")
        return body.isEmpty ? "{}\n" : "{\n\(body)\n}\n"
    }

    /// Sets the entry of `version`'s channel in the feed text. A stable version also drops the rc and dev entries that are not above it.
    private static func setFeedEntry(_ version: SemVer, in feed: String) -> Result<(text: String, changes: [String]), BumpRefusal> {
        var entries: [UpdateChannel: FeedEntry]
        switch parseFeed(feed) {
        case .success(let e): entries = e
        case .failure(let r): return .failure(r)
        }
        let channel = UpdateChannel.of(version)
        entries[channel] = FeedEntry(version: version.description, url: HelpLinks.repo + "/releases/tag/v" + version.description)
        var changes = ["\(channel.rawValue) entry set to \(version)"]
        if channel == .stable {
            // A settled release supersedes pre-release entries that are not above it.
            for stale in [UpdateChannel.rc, .dev] {
                guard let e = entries[stale] else { continue }
                if let v = SemVer.parse(e.version), v > version { continue }
                entries[stale] = nil
                changes.append("\(stale.rawValue) entry \(e.version) removed (not above \(version))")
            }
        }
        return .success((render(entries), changes))
    }

    /// The feed-only step run after a release is published: the new `latest.json` text for `version` (canonical, like the file the tool writes).
    /// Refused when `version` is not a canonical version, is not above the entry its channel already has, or (when `appVersion`, the
    /// `VERSION` in build-app.sh, is given) is above `appVersion`: the release PR has to merge first.
    public static func feedPlan(feed: String, version text: String, appVersion: SemVer? = nil) -> Result<FeedPlan, BumpRefusal> {
        guard let version = SemVer.parse(text), version.description == text else {
            return .failure(BumpRefusal(reason: "\"\(text)\" is not a canonical version like 1.2.3 or 1.2.3-rc.1"))
        }
        guard stage(version) != nil else {
            return .failure(BumpRefusal(reason: "\(version) is not a stable, dev.N or rc.N version"))
        }
        if let appVersion, version > appVersion {
            return .failure(BumpRefusal(reason: "\(version) is above VERSION \(appVersion) in build-app.sh: merge the release PR first"))
        }
        if case .success(let entries) = parseFeed(feed), let current = entries[UpdateChannel.of(version)] {
            guard let listed = SemVer.parse(current.version) else {
                return .failure(BumpRefusal(reason: "latest.json: the \(UpdateChannel.of(version).rawValue) entry \"\(current.version)\" is not a version; fix it by hand"))
            }
            guard version > listed else {
                return .failure(BumpRefusal(reason: "\(version) is not above the \(UpdateChannel.of(version).rawValue) entry \(listed) in latest.json"))
            }
        }
        switch setFeedEntry(version, in: feed) {
        case .success(let (newText, changes)): return .success(FeedPlan(version: version, feed: newText, feedChanges: changes))
        case .failure(let r): return .failure(r)
        }
    }

    /// The whole bump: next version, the rewritten `VERSION` line and the rewritten `latest.json`.
    /// With `skipFeed` the feed is not read and `BumpPlan.feed` is the input text unchanged (see `feedPlan` for the later step).
    public static func plan(script: String, feed: String, type: BumpType, skipFeed: Bool = false, major: Bool = false) -> Result<BumpPlan, BumpRefusal> {
        guard let current = readVersion(script: script) else {
            if case .failure(let r) = versionLine(script) { return .failure(r) }
            return .failure(BumpRefusal(reason: "the VERSION in build-app.sh is not a canonical version like 1.2.3 or 1.2.3-rc.1"))
        }
        let new: SemVer
        switch next(from: current, type: type, major: major) {
        case .success(let v): new = v
        case .failure(let r): return .failure(r)
        }
        var newFeed = feed
        var changes: [String] = []
        if !skipFeed {
            switch setFeedEntry(new, in: feed) {
            case .success(let (text, list)): newFeed = text; changes = list
            case .failure(let r): return .failure(r)
            }
        }

        guard case .success(let (index, _)) = versionLine(script) else { return .failure(BumpRefusal(reason: "VERSION line vanished")) }
        var lines = script.components(separatedBy: "\n")
        lines[index] = "VERSION=\"\(new)\""
        return .success(BumpPlan(oldVersion: current, newVersion: new, script: lines.joined(separator: "\n"),
                                 feed: newFeed, tag: "v" + new.description, feedChanges: changes))
    }
}

/// The command behind `swift run BumpVersion`: reads and writes `build-app.sh` and `latest.json` in `directory`.
/// `<dev|rc|stable>` bumps `build-app.sh` and, unless `--skip-feed`, `latest.json`. `feed <version>` updates only `latest.json`, after the release is published.
/// Exit status: 0 done, 1 refused or failed (nothing changed), 2 usage.
public enum BumpCommand {
    public static let usage = """
        usage: swift run BumpVersion <dev|rc|stable> [--skip-feed] [--dry-run]
               swift run BumpVersion dev --major [--skip-feed] [--dry-run]   (stable release to the next major version)
               swift run BumpVersion feed <version> [--dry-run]
        """

    public static func run(arguments: [String], directory: String,
                           replace: (URL, URL) throws -> Void = { _ = try FileManager.default.replaceItemAt($0, withItemAt: $1) }) -> (status: Int32, output: String) {
        if arguments.first == "feed" { return runFeed(arguments: Array(arguments.dropFirst()), directory: directory, replace: replace) }
        var type: BumpType?
        var dryRun = false, skipFeed = false, major = false
        for arg in arguments {
            if arg == "--dry-run" { dryRun = true }
            else if arg == "--skip-feed" { skipFeed = true }
            else if arg == "--major" { major = true }
            else if type == nil, let t = BumpType(rawValue: arg) { type = t }
            else { return (2, "unexpected argument \"\(arg)\"\n" + usage) }
        }
        guard let type else { return (2, usage) }
        if major && type != .dev { return (2, "--major goes with dev only\n" + usage) }

        let scriptPath = directory + "/build-app.sh", feedPath = directory + "/latest.json"
        guard let script = try? String(contentsOfFile: scriptPath, encoding: .utf8) else { return (1, "error: cannot read \(scriptPath)") }
        // With --skip-feed the feed is not touched, so it is not even read.
        var feed = ""
        if !skipFeed {
            guard let text = try? String(contentsOfFile: feedPath, encoding: .utf8) else { return (1, "error: cannot read \(feedPath)") }
            feed = text
        }

        let plan: BumpPlan
        switch VersionBump.plan(script: script, feed: feed, type: type, skipFeed: skipFeed, major: major) {
        case .success(let p): plan = p
        case .failure(let r): return (1, "refused: \(r.reason)")
        }

        var lines = ["build-app.sh: VERSION \(plan.oldVersion) -> \(plan.newVersion)"]
        lines += plan.feedChanges.map { "latest.json: " + $0 }
        if skipFeed { lines.append("latest.json: not changed (--skip-feed); after the release is published run: swift run BumpVersion feed \(plan.newVersion)") }
        if dryRun {
            lines.append("dry run: nothing written")
        } else if let failure = write(script: plan.script, to: scriptPath, original: script, feed: skipFeed ? nil : plan.feed, to: feedPath, replace: replace) {
            return (1, "error: \(failure)")
        }
        lines.append("tag: \(plan.tag)")
        return (0, lines.joined(separator: "\n"))
    }

    private static func runFeed(arguments: [String], directory: String, replace: (URL, URL) throws -> Void) -> (status: Int32, output: String) {
        var version: String?
        var dryRun = false
        for arg in arguments {
            if arg == "--dry-run" { dryRun = true }
            else if version == nil, !arg.hasPrefix("-") { version = arg }
            else { return (2, "unexpected argument \"\(arg)\"\n" + usage) }
        }
        guard let version else { return (2, usage) }

        let feedPath = directory + "/latest.json"
        guard let feed = try? String(contentsOfFile: feedPath, encoding: .utf8) else { return (1, "error: cannot read \(feedPath)") }
        // The release PR's VERSION bounds the feed. No build-app.sh to read: skip the comparison; one that cannot be parsed: refuse.
        var appVersion: SemVer?
        if let script = try? String(contentsOfFile: directory + "/build-app.sh", encoding: .utf8) {
            guard let v = VersionBump.readVersion(script: script) else {
                return (1, "refused: the VERSION in build-app.sh is not a canonical version, so \(version) cannot be compared with it")
            }
            appVersion = v
        }
        let plan: FeedPlan
        switch VersionBump.feedPlan(feed: feed, version: version, appVersion: appVersion) {
        case .success(let p): plan = p
        case .failure(let r): return (1, "refused: \(r.reason)")
        }
        var lines = plan.feedChanges.map { "latest.json: " + $0 }
        if dryRun {
            lines.append("dry run: nothing written")
        } else if let failure = writeFeed(plan.feed, to: feedPath, replace: replace) {
            return (1, "error: \(failure)")
        }
        return (0, lines.joined(separator: "\n"))
    }

    /// The feed alone: a temp file next to it, permissions kept, then swapped in.
    private static func writeFeed(_ feed: String, to feedPath: String, replace: (URL, URL) throws -> Void) -> String? {
        let fm = FileManager.default
        let tmp = feedPath + ".bump-tmp"
        defer { try? fm.removeItem(atPath: tmp) }
        do {
            try feed.write(toFile: tmp, atomically: false, encoding: .utf8)
            if let attrs = try? fm.attributesOfItem(atPath: feedPath), let mode = attrs[.posixPermissions] {
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: tmp)
            }
        } catch { return "cannot write a temporary file next to latest.json, nothing changed (\(error.localizedDescription))" }
        do { try replace(URL(fileURLWithPath: feedPath), URL(fileURLWithPath: tmp)) }
        catch { return "cannot replace latest.json, nothing changed (\(error.localizedDescription))" }
        return nil
    }

    /// Both new files (only the script with `--skip-feed`) go to temp files first, so a failure there changes nothing. Then each is swapped in; if the second swap fails the first is put back.
    private static func write(script: String, to scriptPath: String, original: String, feed: String?, to feedPath: String,
                              replace: (URL, URL) throws -> Void) -> String? {
        let fm = FileManager.default
        let scriptTmp = scriptPath + ".bump-tmp", feedTmp = feedPath + ".bump-tmp"
        defer { try? fm.removeItem(atPath: scriptTmp); try? fm.removeItem(atPath: feedTmp) }
        do {
            try script.write(toFile: scriptTmp, atomically: false, encoding: .utf8)
            try feed?.write(toFile: feedTmp, atomically: false, encoding: .utf8)
            // build-app.sh is executable: the replacement must keep the original's permissions.
            for (tmp, original) in [(scriptTmp, scriptPath)] + (feed == nil ? [] : [(feedTmp, feedPath)]) {
                if let attrs = try? fm.attributesOfItem(atPath: original), let mode = attrs[.posixPermissions] {
                    try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: tmp)
                }
            }
        } catch { return "cannot write temporary files next to the originals, nothing changed (\(error.localizedDescription))" }
        do {
            try replace(URL(fileURLWithPath: scriptPath), URL(fileURLWithPath: scriptTmp))
        } catch { return "cannot replace build-app.sh, nothing changed (\(error.localizedDescription))" }
        guard feed != nil else { return nil }
        do {
            try replace(URL(fileURLWithPath: feedPath), URL(fileURLWithPath: feedTmp))
        } catch {
            let restored = (try? original.write(toFile: scriptPath, atomically: true, encoding: .utf8)) != nil
            return "cannot replace latest.json (\(error.localizedDescription)); build-app.sh " + (restored ? "restored" : "NOT restored: fix VERSION by hand")
        }
        return nil
    }
}
