import Foundation

/// One server in a listing. `id` is its position (1st entry is 0), stable for one fetch.
public struct ListingServer: Equatable, Identifiable, Sendable {
    public var id: Int
    public var name: String
    public var config: CakeConfig

    public init(id: Int, name: String, config: CakeConfig) {
        self.id = id
        self.name = name
        self.config = config
    }
}

public enum ListingParseError: Error, Equatable, Sendable {
    case tooLarge
    /// Not JSON, not an object, or no `name`/`servers` of the right shape (a web page, `{}`, a cake.cfg).
    case notListing
    case invalidName
    case tooManyServers
    /// `number` is 1-based. `field` is one of the four fixed key names, never a value.
    case invalidEntry(number: Int, field: String)

    /// One short reason. Never carries a value from the listing.
    public var message: String {
        switch self {
        case .tooLarge: return "The listing is too large (max 64 KB)."
        case .notListing: return "That isn't a server listing (expected JSON with a name and servers)."
        case .invalidName: return "The listing's name is missing or invalid."
        case .tooManyServers: return "The listing has more than \(ServerListing.maxServers) servers."
        case .invalidEntry(let n, let field): return "Server \(n): missing or invalid “\(field)”."
        }
    }
}

/// A server listing: a JSON object `{"name": ..., "servers": [{name, hostname, versionURL, assetURL}, ...]}`
/// that someone hosts. Parsed as data only. One bad entry fails the whole listing (D1). Unknown fields are ignored.
public struct ServerListing: Equatable, Sendable {
    public static let maxBytes = 64 * 1024
    public static let maxServers = 100
    public static let maxNameLength = 100
    public static let maxFieldLength = 2048

    public var name: String
    public var servers: [ListingServer]

    public init(name: String, servers: [ListingServer]) {
        self.name = name
        self.servers = servers
    }

    public static func parse(_ data: Data) throws -> ServerListing {
        guard data.count <= maxBytes else { throw ListingParseError.tooLarge }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawServers = root["servers"] as? [Any] else { throw ListingParseError.notListing }
        guard let name = cleanName(root["name"]) else { throw ListingParseError.invalidName }
        guard rawServers.count <= maxServers else { throw ListingParseError.tooManyServers }
        var servers: [ListingServer] = []
        for (index, raw) in rawServers.enumerated() {
            let number = index + 1
            let obj = raw as? [String: Any] ?? [:]
            guard let entryName = cleanName(obj["name"]) else { throw ListingParseError.invalidEntry(number: number, field: "name") }
            var fields: [String: String] = [:]
            for key in ["hostname", "versionURL", "assetURL"] {
                guard let value = field(obj[key]) else { throw ListingParseError.invalidEntry(number: number, field: key) }
                fields[key] = value
            }
            let config = CakeConfig(hostname: fields["hostname"]!, versionURL: fields["versionURL"]!, assetURL: fields["assetURL"]!)
            servers.append(ListingServer(id: index, name: entryName, config: config))
        }
        return ServerListing(name: name, servers: servers)
    }

    /// A non-empty single-line string within the length cap, or nil. Trimmed; no line breaks allowed.
    private static func field(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= maxFieldLength,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return trimmed
    }

    /// A real emoji symbol (not a digit, `#`, `*` or `©`-style text symbol alone: those also carry the emoji property).
    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool { scalar.value > 0x7F && scalar.properties.isEmoji }

    /// True when the scalar before `index` ends an emoji: an emoji shown as a picture, or a text-style emoji followed by the variation selector FE0F.
    private static func endsEmoji(_ scalars: [Unicode.Scalar], before index: Int) -> Bool {
        let prev = scalars[index - 1]
        if prev == "\u{FE0F}" { return index >= 2 && isEmoji(scalars[index - 2]) }
        return isEmoji(prev) && prev.properties.isEmojiPresentation
    }

    /// Display name: a line break refuses it; other control and bidi characters are stripped; trimmed; 1...100 characters.
    /// A zero-width joiner is kept only when it sits directly between two emoji (a variation selector may follow the first), so emoji sequences survive.
    private static func cleanName(_ value: Any?) -> String? {
        guard let s = value as? String, !s.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }) else { return nil }
        let scalars = Array(s.unicodeScalars)
        var out = String.UnicodeScalarView()
        for (i, scalar) in scalars.enumerated() {
            if scalar == "\u{200D}" {
                let joinsEmoji = i > 0 && i + 1 < scalars.count && endsEmoji(scalars, before: i) && isEmoji(scalars[i + 1])
                if joinsEmoji { out.append(scalar) }
            } else if !CharacterSet.controlCharacters.contains(scalar) && !ProfileImport.isBidiControl(scalar) {
                out.append(scalar)
            }
        }
        let cleaned = String(out).trimmingCharacters(in: .whitespaces)
        // Joined emoji count as one character, so the scalar count is capped too.
        return (1...maxNameLength).contains(cleaned.count) && cleaned.unicodeScalars.count <= 3 * maxNameLength ? cleaned : nil
    }
}
