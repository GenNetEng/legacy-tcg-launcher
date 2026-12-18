import Foundation

public enum ProfileFetchError: Error, Equatable, Sendable {
    case invalidURL
    case httpsRequired
    case unreachable
    case httpStatus(Int)
    case tooLarge
    case notText
    case notCfg
    case invalidConfig(CakeConfigError)

    private static func short(_ key: String) -> String { key.count > 40 ? String(key.prefix(40)) + "…" : key }

    /// One short reason. Never carries a response body or any config value.
    public var message: String {
        switch self {
        case .invalidURL: return "That isn't a valid URL."
        case .httpsRequired: return "Use an https:// URL (http only works for localhost)."
        case .unreachable: return "Timed out or couldn't reach the server."
        case .httpStatus(let n): return "The server answered HTTP \(n)."
        case .tooLarge: return "The file is too large (max 64 KB)."
        case .notText: return "The response isn't text."
        case .notCfg: return "That URL didn't return a cake.cfg (it looks like JSON or a web page)."
        case .invalidConfig(let e):
            switch e {
            case .malformedLine(let n, _): return "Line \(n): expected “key = value”."
            // Key names come from a remote body: cap their length.
            case .missingKey(let k): return "Missing key: \(Self.short(k))."
            case .duplicateKey(let k): return "Duplicate key: \(Self.short(k))."
            case .unknownKey(let k): return "Unknown key: \(Self.short(k))."
            case .emptyValue(let k), .invalidValue(let k): return "Invalid value for \(Self.short(k))."
            }
        }
    }
}

/// Fetches a plain-text `cake.cfg` from a URL the user typed and turns it into an `ImportDraft`.
/// One GET through the shared `ProbeTransport` seam (which refuses redirects). Nothing from any profile is
/// sent. The body is parsed as data only, never executed.
public struct ProfileFetcher: Sendable {
    public static let timeout: TimeInterval = 10
    public static let maxBytes = 64 * 1024

    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]
    private let transport: ProbeTransport

    public init(transport: ProbeTransport) { self.transport = transport }

    /// https always; http only for loopback; no userinfo; surrounding whitespace trimmed.
    public static func validateURL(_ text: String) -> Result<URL, ProfileFetchError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty,
              comps.user == nil, comps.password == nil, let url = comps.url
        else { return .failure(.invalidURL) }
        switch scheme {
        case "https": return .success(url)
        case "http": return loopbackHosts.contains(host) ? .success(url) : .failure(.httpsRequired)
        default: return .failure(.invalidURL)
        }
    }

    public func fetch(urlText: String, existingNames: [String]) async -> Result<ImportDraft, ProfileFetchError> {
        let url: URL
        switch Self.validateURL(urlText) {
        case .success(let u): url = u
        case .failure(let e): return .failure(e)
        }
        let response: ProbeHTTPResponse
        do { response = try await transport.get(url, timeout: Self.timeout, maxBytes: Self.maxBytes) }
        catch { return .failure(.unreachable) }
        guard response.statusCode == 200 else { return .failure(.httpStatus(response.statusCode)) }
        guard response.body.count <= Self.maxBytes else { return .failure(.tooLarge) }
        guard let text = String(data: response.body, encoding: .utf8) else { return .failure(.notText) }
        // JSON or HTML (e.g. a server that answers 200 `{}` for any path): say so instead of "Line 1".
        if let first = text.drop(while: { $0.isWhitespace }).first, "{[<".contains(first) { return .failure(.notCfg) }
        do { return .success(try ProfileImport.draft(from: text, existingNames: existingNames)) }
        catch let e as CakeConfigError { return .failure(.invalidConfig(e)) }
        catch { return .failure(.notText) }
    }
}
