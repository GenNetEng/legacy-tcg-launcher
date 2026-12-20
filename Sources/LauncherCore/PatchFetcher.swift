import Foundation

public struct PatchOffer: Equatable, Sendable {
    public let build: Int
    public let sourceURL: URL
    public let patch: VerifiedPatch
}

public enum PatchFetchError: Error, Equatable, Sendable {
    case noManifest, noPatchLink, insecureURL, hostMismatch, network, badStatus(Int), tooLarge, invalid(PatchError)
}

public struct PatchFetcher: Sendable {
    public static let maxZipBytes = 50 << 20
    private let transport: ProbeTransport
    public init(transport: ProbeTransport) { self.transport = transport }

    /// A response must come from the server's own https origin, with no userinfo, after any redirects.
    private static func sameOrigin(_ u: URL, base: URL, host: String) -> Bool {
        u.scheme?.lowercased() == "https" && u.host?.lowercased() == host && (u.port ?? 443) == (base.port ?? 443) && u.user == nil && u.password == nil
    }

    /// - maxZipBytes: a smaller cap than the default 50 MiB, for the staleness check (#145); a longer answer throws `.tooLarge`.
    public func offer(versionURL: String, maxZipBytes: Int? = nil) async throws -> PatchOffer {
        let cap = min(maxZipBytes ?? Self.maxZipBytes, Self.maxZipBytes)
        guard let base = ServerProbe.allowedBase(versionURL), base.scheme == "https", let host = base.host?.lowercased() else {
            throw PatchFetchError.insecureURL
        }
        let manifestURL = base.appendingPathComponent("patch/manifest.json")
        let m: ProbeHTTPResponse
        do { m = try await transport.get(manifestURL, timeout: 8, maxBytes: 64 << 10) } catch { throw PatchFetchError.noManifest }
        guard m.statusCode == 200, let build = ClientVersion.serverBuild(fromManifest: m.body) else { throw PatchFetchError.noManifest }
        guard Self.sameOrigin(m.finalURL, base: base, host: host) else { throw PatchFetchError.hostMismatch }
        guard let obj = (try? JSONSerialization.jsonObject(with: m.body)) as? [String: Any],
              let link = obj["MacClientDownloadLink"] as? String, let url = URL(string: link) else { throw PatchFetchError.noPatchLink }
        guard url.scheme?.lowercased() == "https" else { throw PatchFetchError.insecureURL }
        guard url.user == nil, url.password == nil else { throw PatchFetchError.insecureURL }
        guard url.host?.lowercased() == host, (url.port ?? 443) == (base.port ?? 443) else { throw PatchFetchError.hostMismatch }
        let z: ProbeHTTPResponse
        do { z = try await transport.get(url, timeout: 30, maxBytes: cap + 1) } catch { throw PatchFetchError.network }
        guard Self.sameOrigin(z.finalURL, base: base, host: host) else { throw PatchFetchError.hostMismatch }
        guard z.statusCode == 200 else { throw PatchFetchError.badStatus(z.statusCode) }
        guard z.body.count <= cap else { throw PatchFetchError.tooLarge }
        do { return PatchOffer(build: build, sourceURL: url, patch: try ClientPatch.verify(zip: z.body)) }
        catch let e as PatchError { throw PatchFetchError.invalid(e) }
    }
}
