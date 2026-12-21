import Foundation

public enum ServerState: String, CaseIterable, Equatable, Sendable {
    case online, starting, partial, offline, checking
    /// The URL was refused by policy (for example plain http to a non-loopback host), so nothing was sent.
    case blocked
}

public struct ServerStatus: Equatable, Sendable {
    public var state: ServerState
    public var latencyMs: Int?
    public var banner: String?
    public var derivedName: String?
    public var reason: String?
    /// The server's `LatestMacClientVersion`, when its manifest was readable.
    public var serverClientBuild: Int?
    /// The manifest links a client patch (`MacClientDownloadLink`, https). Says nothing about whether the patch is safe.
    public var patchPublished: Bool

    public init(state: ServerState, latencyMs: Int? = nil, banner: String? = nil,
                derivedName: String? = nil, reason: String? = nil, serverClientBuild: Int? = nil, patchPublished: Bool = false) {
        self.state = state
        self.latencyMs = latencyMs
        self.banner = banner
        self.derivedName = derivedName
        self.reason = reason
        self.serverClientBuild = serverClientBuild
        self.patchPublished = patchPublished
    }
}

/// Result of one HTTP GET. `finalURL` is the URL after any redirects; `body` may be longer than the cap
/// (the probe rejects oversize bodies).
public struct ProbeHTTPResponse: Sendable {
    public var statusCode: Int
    public var body: Data
    public var finalURL: URL
    public var elapsedMs: Int

    public init(statusCode: Int, body: Data, finalURL: URL, elapsedMs: Int) {
        self.statusCode = statusCode
        self.body = body
        self.finalURL = finalURL
        self.elapsedMs = elapsedMs
    }
}

/// Network seam. The real implementation does the I/O; tests use fakes. Throwing means timeout/unreachable.
public protocol ProbeTransport: Sendable {
    func get(_ url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> ProbeHTTPResponse
    func tcpConnect(host: String, port: Int, timeout: TimeInterval) async -> Bool
}

/// What the model needs from a prober; `ServerProbe` is the real one, tests use fakes.
public protocol ServerProbing: Sendable {
    func probe(versionURL: String, hostname: String) async -> ServerStatus
}

public struct ServerProbe: Sendable, ServerProbing {
    public static let gamePort = 39389
    public static let timeout: TimeInterval = 2
    public static let maxBytes = 64 * 1024

    private let transport: ProbeTransport

    public init(transport: ProbeTransport) {
        self.transport = transport
    }

    /// Probes one server. Never throws; every failure maps to a status. Sends nothing from the profile
    /// except the request itself. Responses are parsed as data only.
    public func probe(versionURL: String, hostname: String) async -> ServerStatus {
        guard let base = Self.allowedBase(versionURL) else {
            return ServerStatus(state: .blocked, reason: "blocked URL")
        }
        let healthURL = base.appendingPathComponent("health")
        let motdURL = base.appendingPathComponent("motd.json")
        let manifestURL = base.appendingPathComponent("patch/manifest.json")

        async let healthResult = fetch(healthURL)
        async let motdResult = fetch(motdURL)
        async let manifestResult = fetch(manifestURL)
        async let portOpen = transport.tcpConnect(host: hostname, port: Self.gamePort, timeout: Self.timeout)
        let (health, motd, manifest, open) = await (healthResult, motdResult, manifestResult, portOpen)

        let response: ProbeHTTPResponse
        switch health {
        case .failure(let reason): return ServerStatus(state: .offline, reason: reason)
        case .success(let r): response = r
        }

        let state: ServerState
        switch response.statusCode {
        case 503: state = .starting
        case 200:
            switch Self.readyFlag(response.body) {
            case true?: state = open ? .online : .partial
            case false?: state = .starting
            case nil: return ServerStatus(state: .offline, reason: "health unrecognized")
            }
        case 404: state = open ? .online : .partial
        default: return ServerStatus(state: .offline, reason: "health HTTP \(response.statusCode)")
        }

        var banner: String?
        if case .success(let m) = motd, m.statusCode == 200 { banner = Self.banner(from: m.body) }
        var build: Int?
        var published = false
        if case .success(let m) = manifest, m.statusCode == 200 {
            build = ClientVersion.serverBuild(fromManifest: m.body)
            published = ClientVersion.patchLinkPublished(inManifest: m.body)
        }
        return ServerStatus(state: state, latencyMs: response.elapsedMs, banner: banner,
                            derivedName: banner.flatMap(Self.deriveName(fromBanner:)), serverClientBuild: build, patchPublished: published)
    }

    /// "Welcome to Foo!" -> "Foo". Nil when nothing usable remains.
    public static func deriveName(fromBanner banner: String) -> String? {
        var name = banner.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasPrefix("welcome to ") { name = String(name.dropFirst("welcome to ".count)) }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasSuffix("!") { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    // MARK: internals

    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]

    private static let fileExtensions: Set<String> = ["json", "txt", "html", "htm", "xml", "php", "yaml", "yml", "js", "cgi", "asp", "aspx", "jsp", "py"]

    /// A last segment is a file only when it ends in a known file extension; "/spirit.v2" is a directory.
    /// One trailing dot ("version.json.") is ignored.
    private static func looksLikeFile(_ segment: String) -> Bool {
        let segment = segment.hasSuffix(".") ? String(segment.dropLast()) : segment
        guard let dot = segment.lastIndex(of: ".") else { return false }
        return fileExtensions.contains(segment[segment.index(after: dot)...].lowercased())
    }

    /// https always; http only for loopback. The returned URL has a trailing-slash path; a last segment with a known file extension is treated as a file and dropped.
    static func allowedBase(_ versionURL: String) -> URL? {
        guard var comps = URLComponents(string: versionURL.trimmingCharacters(in: .whitespaces)),
              let scheme = comps.scheme?.lowercased(), let host = comps.host?.lowercased(), !host.isEmpty,
              comps.user == nil, comps.password == nil
        else { return nil }
        switch scheme {
        case "https": break
        case "http": guard loopbackHosts.contains(host) else { return nil }
        default: return nil
        }
        comps.query = nil
        comps.fragment = nil
        // A trailing file segment ("/version.json") names a file in the base directory, not a directory.
        if !comps.path.hasSuffix("/") {
            let last = comps.path.split(separator: "/").last.map(String.init) ?? ""
            if Self.looksLikeFile(last) { comps.path = (comps.path as NSString).deletingLastPathComponent }
            if !comps.path.hasSuffix("/") { comps.path += "/" }
        }
        return comps.url
    }

    private enum Fetch { case success(ProbeHTTPResponse), failure(String) }

    private func fetch(_ url: URL) async -> Fetch {
        do {
            let r = try await transport.get(url, timeout: Self.timeout, maxBytes: Self.maxBytes)
            if r.body.count > Self.maxBytes { return .failure("response too large") }
            if r.finalURL.scheme?.lowercased() != url.scheme?.lowercased()
                || r.finalURL.host?.lowercased() != url.host?.lowercased() || r.finalURL.port != url.port {
                return .failure("redirected to another host")
            }
            return .success(r)
        } catch {
            return .failure("unreachable")
        }
    }

    /// The `ready` flag of a 200 health body; nil when the body is not JSON or has no boolean `ready`
    /// (an HTML catch-all or captive portal must not look like a PTCGO server).
    private static func readyFlag(_ body: Data) -> Bool? {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["ready"] as? Bool
    }

    private static func banner(from body: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let message = obj["message"] as? [String: Any],
              let en = message["en"] as? String else { return nil }
        let text = en.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
