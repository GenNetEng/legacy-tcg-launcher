import Foundation

/// One release read from the GitHub releases list.
public struct Release: Equatable, Sendable {
    public let version: SemVer
    public let url: URL
}

/// Parses the GitHub releases list as data. Only the tag and the release page link are used, and both are validated.
public enum ReleaseFeed {
    /// A release page must live under this prefix (https, this repository) before it is ever opened.
    public static let releasesURLPrefix = HelpLinks.repo + "/releases/"

    private struct Item: Decodable {
        let tag_name: String
        let html_url: String
        let draft: Bool?
    }

    /// The newest non-draft release by version. Drafts, unparseable tags and links outside this repository are skipped.
    public static func newest(from data: Data) -> Release? {
        // Each element decodes on its own so one odd entry never hides the rest.
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        var best: Release?
        for element in array {
            guard let raw = try? JSONSerialization.data(withJSONObject: element),
                  let item = try? JSONDecoder().decode(Item.self, from: raw),
                  item.draft != true,
                  let version = SemVer.parse(item.tag_name),
                  let url = allowedURL(item.html_url, tag: item.tag_name) else { continue }
            if best == nil || version > best!.version { best = Release(version: version, url: url) }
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

/// Asks GitHub for the release list once and compares the newest release with the installed version. Never throws.
public struct UpdateChecker: Sendable {
    /// `https://api.github.com/repos/<owner>/<repo>/releases`, derived from the repository link the Help menu uses.
    public static let feedURL = URL(string: HelpLinks.repo.replacingOccurrences(of: "https://github.com/", with: "https://api.github.com/repos/") + "/releases")!
    public static let timeout: TimeInterval = 5
    public static let maxBytes = 256 * 1024
    static let headers = ["Accept": "application/vnd.github+json", "User-Agent": "SparkLabLauncher"]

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
              let latest = ReleaseFeed.newest(from: response.body) else { return .failed(.unexpectedReply) }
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
