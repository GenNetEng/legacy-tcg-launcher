import Foundation

/// The newest release, as published in the repository's `latest.json`.
public struct Release: Equatable, Sendable {
    public let version: SemVer
    public let url: URL
}

/// Release channels in latest.json, from most to least settled. A build follows its own channel and every more settled one.
public enum UpdateChannel: String, CaseIterable, Sendable {
    case stable, rc, dev

    /// The channel a version belongs to: no pre-release part = stable, `-rc...` = rc, anything else (`-dev...`, alpha, beta) = dev.
    public static func of(_ v: SemVer) -> UpdateChannel {
        guard let first = v.pre.first else { return .stable }
        return first == "rc" ? .rc : .dev
    }

    /// Channels an installed build of this channel looks at.
    var followed: [UpdateChannel] {
        switch self {
        case .stable: [.stable]
        case .rc: [.stable, .rc]
        case .dev: [.stable, .rc, .dev]
        }
    }
}

/// Parses `latest.json` as data. Shape: `{"stable": {"version": "0.8.0", "url": "<repo>/releases/tag/v0.8.0"}, "rc": {...}, "dev": {...}}`,
/// every channel optional. Only version and url of the followed channels are used, and both are validated per entry.
public enum ReleaseFeed {
    /// A release page must live under this prefix (https, this repository) before it is ever opened.
    public static let releasesURLPrefix = HelpLinks.repo + "/releases/"

    /// One entry: nil unless the version parses canonically (no leading v), belongs to the channel it is listed under,
    /// and the link is exactly this repository's page for tag `v<version>`.
    static func entry(_ raw: Any?, channel: UpdateChannel) -> Release? {
        guard let object = raw as? [String: Any],
              let text = object["version"] as? String, let version = SemVer.parse(text), text == version.description,
              UpdateChannel.of(version) == channel,
              let link = object["url"] as? String,
              let url = allowedURL(link, tag: "v" + version.description) else { return nil }
        return Release(version: version, url: url)
    }

    /// The valid entry of one channel, whatever the installed version (used by release checks).
    public static func release(in data: Data, channel: UpdateChannel) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return entry(object[channel.rawValue], channel: channel)
    }

    /// The highest valid release among the channels `installed` follows. A bad entry is skipped without hiding the others.
    public static func latest(from data: Data, installed: SemVer) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var best: Release?
        for channel in UpdateChannel.of(installed).followed {
            guard let r = entry(object[channel.rawValue], channel: channel) else { continue }
            if best == nil || r.version > best!.version { best = r }
        }
        return best
    }

    /// Only `<repo>/releases/tag/<tag>` for the release's own tag: no dot segments, escapes, backslashes, userinfo, port, query or fragment.
    static func allowedURL(_ text: String, tag: String) -> URL? {
        guard text.hasPrefix(releasesURLPrefix), text.utf8.count <= 300, !text.contains("%"), !text.contains("\\"),
              let url = URL(string: text), url.scheme == "https", url.host == "github.com",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              text == releasesURLPrefix + "tag/" + tag else { return nil }
        return url
    }
}

/// Network seam for the update check: a GET that can carry fixed headers. `NetworkProbeTransport` is the real one.
public protocol UpdateTransport: Sendable {
    func get(_ url: URL, timeout: TimeInterval, maxBytes: Int, headers: [String: String]) async throws -> ProbeHTTPResponse
}

public enum UpdateFailure: CaseIterable, Equatable, Sendable {
    case offline, timedOut, rateLimited, unavailable, unexpectedReply

    public var message: String {
        switch self {
        case .offline: "no network connection"
        case .timedOut: "the request timed out"
        case .rateLimited: "GitHub is limiting requests, try again later"
        case .unavailable: "GitHub is unavailable"
        case .unexpectedReply: "GitHub sent an unexpected reply"
        }
    }
}

public enum UpdateResult: Equatable, Sendable {
    case upToDate(installed: String)
    case available(version: String, url: URL)
    /// A development build (no usable version): nothing is requested.
    case skipped
    case failed(UpdateFailure)
}

/// Fetches `latest.json` once and compares it with the installed version. Never throws.
public struct UpdateChecker: Sendable {
    /// `latest.json` (channels stable, rc, dev) on the repository's main branch. It is updated when a release is published (see docs/releasing.md).
    public static let feedURL = URL(string: HelpLinks.repo.replacingOccurrences(of: "https://github.com/", with: "https://raw.githubusercontent.com/") + "/main/latest.json")!
    public static let timeout: TimeInterval = 5
    public static let maxBytes = 256 * 1024
    static let headers = ["User-Agent": "SparkLabLauncher"]

    private let transport: UpdateTransport
    public init(transport: UpdateTransport) { self.transport = transport }

    public func check(installed: String?) async -> UpdateResult {
        guard let installed, let current = SemVer.parse(installed) else { return .skipped }
        let response: ProbeHTTPResponse
        do { response = try await transport.get(Self.feedURL, timeout: Self.timeout, maxBytes: Self.maxBytes, headers: Self.headers) }
        catch let e as URLError { return .failed(e.code == .timedOut ? .timedOut : .offline) }
        catch { return .failed(.offline) }

        switch response.statusCode {
        case 200: break
        case 403, 429: return .failed(.rateLimited)
        default: return .failed(.unavailable)
        }
        guard response.finalURL == Self.feedURL, response.body.count <= Self.maxBytes,
              let latest = ReleaseFeed.latest(from: response.body, installed: current) else { return .failed(.unexpectedReply) }
        return latest.version > current
            ? .available(version: latest.version.description, url: latest.url)
            : .upToDate(installed: current.description)
    }
}

/// A newer release the banner can offer.
public struct AvailableUpdate: Equatable, Sendable {
    public let version: String
    public let url: URL
}

extension UpdateResult {
    /// Title and message of the alert after Check for Updates... (nil for nothing to say).
    public var alertText: (title: String, message: String) {
        switch self {
        case .upToDate(let installed): ("You're up to date", "SparkLab v\(installed) is the newest release.")
        case .available(let version, _): ("Version \(version) is available", "The banner at the top of the window has the link to the release page.")
        case .skipped: ("Update check is off in development builds", "This build has no version number, so there is nothing to compare.")
        case .failed(let why): ("Couldn't check for updates", why.message.prefix(1).uppercased() + why.message.dropFirst() + ".")
        }
    }
}
