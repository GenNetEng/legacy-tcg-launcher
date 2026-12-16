import Foundation

/// A named `cake.cfg` configuration the launcher can apply.
public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var config: CakeConfig

    public init(id: UUID = UUID(), name: String, config: CakeConfig) {
        self.id = id
        self.name = name
        self.config = config
    }
}
