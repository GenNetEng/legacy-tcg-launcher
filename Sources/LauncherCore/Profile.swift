import Foundation

/// A named `cake.cfg` configuration the launcher can apply.
public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var config: CakeConfig
    /// Server patch this profile has approved, if any. Nil for imports and for profiles made before 0.7.0.
    public var clientBinding: ClientBinding?

    public init(id: UUID = UUID(), name: String, config: CakeConfig, clientBinding: ClientBinding? = nil) {
        self.id = id
        self.name = name
        self.config = config
        self.clientBinding = clientBinding
    }
}

/// A profile's consent to one server patch: which build, which zip (by SHA-256) and which server host.
public struct ClientBinding: Codable, Equatable, Sendable {
    public var build: Int
    public var zipSHA256: String
    public var serverHost: String

    public init(build: Int, zipSHA256: String, serverHost: String) {
        self.build = build
        self.zipSHA256 = zipSHA256
        self.serverHost = serverHost
    }
}
