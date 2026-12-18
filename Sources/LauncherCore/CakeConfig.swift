/// Errors raised while parsing a `cake.cfg`.
public enum CakeConfigError: Error, Equatable, Sendable {
    case missingKey(String)
    case duplicateKey(String)
    case unknownKey(String)
    /// `number` is 1-based.
    case malformedLine(number: Int, text: String)
    case emptyValue(String)
    /// Value contains a line break (would inject extra keys on serialize).
    case invalidValue(String)
}

/// The three keys of PTCGO's `Contents/Resources/cake.cfg` the launcher manages.
///
/// Format: `key=value` lines separated by `\n`, no trailing newline.
/// The shipped file also carries four app secrets (`IOSAppSecret`, `AndroidAppSecret`,
/// `WindowsAppSecret`, `MacAppSecret`). The client does not need them (#42), so `parse`
/// accepts and discards them, and `serialize()` never emits them. A parsed 7-line file
/// therefore serializes to the 3 canonical lines.
public struct CakeConfig: Codable, Equatable, Sendable {
    public var hostname: String
    public var versionURL: String
    public var assetURL: String

    public init(hostname: String, versionURL: String, assetURL: String) {
        self.hostname = hostname
        self.versionURL = versionURL
        self.assetURL = assetURL
    }

    static let keyOrder = ["hostname", "versionURL", "assetURL"]
    /// Accepted (each at most once, any value, even empty) and discarded.
    static let discardedKeys: Set<String> = ["IOSAppSecret", "AndroidAppSecret", "WindowsAppSecret", "MacAppSecret"]

    public static func parse(_ text: String) throws -> CakeConfig {
        var values: [String: String] = [:]
        var seenDiscarded = Set<String>()
        // Split on unicode scalars: Swift treats "\r\n" as one Character, so a
        // Character split would not break CRLF text.
        let lines = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, rawLine) in lines.enumerated() {
            let line = String(String.UnicodeScalarView(rawLine))
            guard !line.unicodeScalars.contains("\r") else {
                throw CakeConfigError.malformedLine(number: index + 1, text: line)
            }
            guard let eq = line.firstIndex(of: "="), eq != line.startIndex else {
                throw CakeConfigError.malformedLine(number: index + 1, text: line)
            }
            let key = String(line[..<eq])
            let value = String(line[line.index(after: eq)...])
            if discardedKeys.contains(key) {
                guard seenDiscarded.insert(key).inserted else { throw CakeConfigError.duplicateKey(key) }
                continue
            }
            guard keyOrder.contains(key) else { throw CakeConfigError.unknownKey(key) }
            guard values[key] == nil else { throw CakeConfigError.duplicateKey(key) }
            guard !value.isEmpty else { throw CakeConfigError.emptyValue(key) }
            values[key] = value
        }
        for key in keyOrder where values[key] == nil {
            throw CakeConfigError.missingKey(key)
        }
        return CakeConfig(hostname: values["hostname"]!, versionURL: values["versionURL"]!, assetURL: values["assetURL"]!)
    }

    /// Same value rules as `parse`: non-empty, no line breaks. Call on configs
    /// that did not come through `parse` (e.g. decoded JSON, UI input).
    public func validate() throws {
        let pairs = [("hostname", hostname), ("versionURL", versionURL), ("assetURL", assetURL)]
        for (key, value) in pairs {
            guard !value.isEmpty else { throw CakeConfigError.emptyValue(key) }
            guard !value.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) else {
                throw CakeConfigError.invalidValue(key)
            }
        }
    }

    public func serialize() -> String {
        ["hostname=\(hostname)", "versionURL=\(versionURL)", "assetURL=\(assetURL)"].joined(separator: "\n")
    }
}
