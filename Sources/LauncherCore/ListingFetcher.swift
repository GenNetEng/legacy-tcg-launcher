import Foundation

public enum ListingFetchError: Error, Equatable, Sendable {
    case invalidURL
    case httpsRequired
    case unreachable
    case httpStatus(Int)
    case tooLarge
    case notText
    case invalidListing(ListingParseError)

    /// One short reason. Never carries a response body or any value from the listing.
    public var message: String {
        switch self {
        case .invalidURL: return ProfileFetchError.invalidURL.message
        case .httpsRequired: return ProfileFetchError.httpsRequired.message
        case .unreachable: return ProfileFetchError.unreachable.message
        case .httpStatus(let n): return ProfileFetchError.httpStatus(n).message
        case .tooLarge: return ListingParseError.tooLarge.message
        case .notText: return ProfileFetchError.notText.message
        case .invalidListing(let e): return e.message
        }
    }
}

/// Fetches a listing from a URL the user added. Same rules as `ProfileFetcher`: one GET through the shared
/// `ProbeTransport` seam (redirects refused), https only (plain http for loopback), no userinfo, 10 s, 64 KB,
/// status 200. Nothing from any profile is sent. The body is parsed as data, never executed.
public struct ListingFetcher: Sendable {
    public static let timeout: TimeInterval = ProfileFetcher.timeout
    public static let maxBytes = ServerListing.maxBytes

    private let transport: ProbeTransport

    public init(transport: ProbeTransport) { self.transport = transport }

    public func fetch(urlText: String) async -> Result<ServerListing, ListingFetchError> {
        let url: URL
        switch ProfileFetcher.validateURL(urlText) {
        case .success(let u): url = u
        case .failure(.httpsRequired): return .failure(.httpsRequired)
        case .failure: return .failure(.invalidURL)
        }
        let response: ProbeHTTPResponse
        do { response = try await transport.get(url, timeout: Self.timeout, maxBytes: Self.maxBytes) }
        catch { return .failure(.unreachable) }
        guard response.statusCode == 200 else { return .failure(.httpStatus(response.statusCode)) }
        guard response.body.count <= Self.maxBytes else { return .failure(.tooLarge) }
        guard String(data: response.body, encoding: .utf8) != nil else { return .failure(.notText) }
        do { return .success(try ServerListing.parse(response.body)) }
        catch ListingParseError.tooLarge { return .failure(.tooLarge) }
        catch let e as ListingParseError { return .failure(.invalidListing(e)) }
        catch { return .failure(.invalidListing(.notListing)) }
    }
}
