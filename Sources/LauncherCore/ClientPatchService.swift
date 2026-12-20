import Foundation

/// Fetches a server patch offer and, only when the owner approves it, binds it to a profile.
/// `approve` is the one way a `ClientBinding` is created.
public struct ClientPatchService: Sendable {
    private let store: ClientVariantStore
    private let profiles: ProfileStore
    private let fetcher: PatchFetcher

    public init(store: ClientVariantStore, profiles: ProfileStore, fetcher: PatchFetcher) {
        self.store = store
        self.profiles = profiles
        self.fetcher = fetcher
    }

    /// No side effects: nothing is stored or bound.
    public func offer(versionURL: String, maxZipBytes: Int? = nil) async throws -> PatchOffer {
        try await fetcher.offer(versionURL: versionURL, maxZipBytes: maxZipBytes)
    }

    /// Saves the variant, binds it to the profile and returns the updated profile.
    /// Refuses a patch whose source is not the profile's own server (scheme, host and port).
    public func approve(_ offer: PatchOffer, for profileID: UUID) throws -> Profile {
        var profile = try profiles.get(profileID)
        guard let base = ServerProbe.allowedBase(profile.config.versionURL), base.scheme == "https", let host = base.host?.lowercased(),
              let origin = ClientPlanner.origin(of: profile.config.versionURL) else {
            throw PatchFetchError.insecureURL
        }
        let src = offer.sourceURL
        guard src.scheme?.lowercased() == "https", src.user == nil, src.password == nil,
              src.host?.lowercased() == host, (src.port ?? 443) == (base.port ?? 443) else { throw PatchFetchError.hostMismatch }
        try store.save(offer, serverHost: origin)
        profile.clientBinding = ClientBinding(build: offer.build, zipSHA256: offer.patch.zipSHA256, serverHost: origin)
        try profiles.update(profile)
        return try profiles.get(profileID)
    }
}
