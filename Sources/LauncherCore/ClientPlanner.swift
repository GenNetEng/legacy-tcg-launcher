import Foundation

public enum ClientAction: Equatable, Sendable {
    case none
    case install(sha256: String)
    case restoreOriginal
    case missingVariant
}

/// How the server's current patch compares with what a profile approved.
public enum PatchStaleness: Equatable, Sendable {
    case current
    case newBuild(Int)
    case hashChanged
    case serverOlder(Int)
    case unknown

    public static func evaluate(binding: ClientBinding, serverBuild: Int?, zipSHA256: String?) -> PatchStaleness {
        guard let serverBuild else { return .unknown }
        if serverBuild > binding.build { return .newBuild(serverBuild) }
        if serverBuild < binding.build { return .serverOlder(serverBuild) }
        if let zipSHA256, zipSHA256 != binding.zipSHA256 { return .hashChanged }
        return .current
    }
}

/// Pure decision for Play: what, if anything, to do to the bundle's client files first.
public enum ClientPlanner {
    public static func decide(binding: ClientBinding?, versionURL: String, marker: ClientMarker?, hasVariant: (String) -> Bool) -> ClientAction {
        // A binding only counts for the server (https origin: host and port) it was approved on.
        let origin = Self.origin(of: versionURL)
        let effective = binding.flatMap { b in origin != nil && b.serverHost.lowercased() == origin ? b : nil }
        guard let effective else { return marker == nil ? .none : .restoreOriginal }
        guard ClientVariantStore.isHash(effective.zipSHA256) else { return .missingVariant }
        if marker?.zipSHA256 == effective.zipSHA256 { return .none }
        return hasVariant(effective.zipSHA256) ? .install(sha256: effective.zipSHA256) : .missingVariant
    }

    /// `host` or `host:port` (non-default port) of an https `versionURL`, lowercased. Nil for anything else.
    public static func origin(of versionURL: String) -> String? {
        guard let base = ServerProbe.allowedBase(versionURL), base.scheme == "https", let host = base.host?.lowercased() else { return nil }
        let port = base.port ?? 443
        return port == 443 ? host : "\(host):\(port)"
    }
}
