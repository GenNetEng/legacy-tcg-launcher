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

/// The seven keys of PTCGO's `Contents/Resources/cake.cfg`.
///
/// Format: `key=value` lines separated by `\n`, no trailing newline.
/// `serialize()` always emits keys in the canonical order, which matches the
/// shipped file, so `parse` then `serialize` is byte-identical for it.
public struct CakeConfig: Codable, Equatable, Sendable {
    public var hostname: String
    public var versionURL: String
    public var assetURL: String
    public var iosAppSecret: String
    public var androidAppSecret: String
    public var windowsAppSecret: String
    public var macAppSecret: String

    public init(
        hostname: String, versionURL: String, assetURL: String,
        iosAppSecret: String, androidAppSecret: String,
        windowsAppSecret: String, macAppSecret: String
    ) {
        self.hostname = hostname
        self.versionURL = versionURL
        self.assetURL = assetURL
        self.iosAppSecret = iosAppSecret
        self.androidAppSecret = androidAppSecret
        self.windowsAppSecret = windowsAppSecret
        self.macAppSecret = macAppSecret
    }

    static let keyOrder = [
        "hostname", "versionURL", "assetURL",
        "IOSAppSecret", "AndroidAppSecret", "WindowsAppSecret", "MacAppSecret",
    ]

    public static func parse(_ text: String) throws -> CakeConfig {
        var values: [String: String] = [:]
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
            guard keyOrder.contains(key) else { throw CakeConfigError.unknownKey(key) }
            guard values[key] == nil else { throw CakeConfigError.duplicateKey(key) }
            guard !value.isEmpty else { throw CakeConfigError.emptyValue(key) }
            values[key] = value
        }
        for key in keyOrder where values[key] == nil {
            throw CakeConfigError.missingKey(key)
        }
        return CakeConfig(
            hostname: values["hostname"]!, versionURL: values["versionURL"]!,
            assetURL: values["assetURL"]!, iosAppSecret: values["IOSAppSecret"]!,
            androidAppSecret: values["AndroidAppSecret"]!,
            windowsAppSecret: values["WindowsAppSecret"]!, macAppSecret: values["MacAppSecret"]!
        )
    }

    /// Same value rules as `parse`: non-empty, no line breaks. Call on configs
    /// that did not come through `parse` (e.g. decoded JSON, UI input).
    public func validate() throws {
        let pairs = [
            ("hostname", hostname), ("versionURL", versionURL), ("assetURL", assetURL),
            ("IOSAppSecret", iosAppSecret), ("AndroidAppSecret", androidAppSecret),
            ("WindowsAppSecret", windowsAppSecret), ("MacAppSecret", macAppSecret),
        ]
        for (key, value) in pairs {
            guard !value.isEmpty else { throw CakeConfigError.emptyValue(key) }
            guard !value.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) else {
                throw CakeConfigError.invalidValue(key)
            }
        }
    }

    public func serialize() -> String {
        [
            "hostname=\(hostname)", "versionURL=\(versionURL)", "assetURL=\(assetURL)",
            "IOSAppSecret=\(iosAppSecret)", "AndroidAppSecret=\(androidAppSecret)",
            "WindowsAppSecret=\(windowsAppSecret)", "MacAppSecret=\(macAppSecret)",
        ].joined(separator: "\n")
    }
}
