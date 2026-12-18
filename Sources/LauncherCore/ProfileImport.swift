import Foundation

/// A profile ready to save, produced from imported `cake.cfg` text. Not yet persisted.
public struct ImportDraft: Equatable, Sendable {
    public var name: String
    public var config: CakeConfig
    /// True when the wanted name was taken and a numbered variant was chosen instead.
    public var wasRenamed: Bool

    public init(name: String, config: CakeConfig, wasRenamed: Bool = false) {
        self.name = name
        self.config = config
        self.wasRenamed = wasRenamed
    }
}

/// Turns pasted or file `cake.cfg` text into a draft profile. No I/O, no network.
/// Leniency over `CakeConfig.parse`: any line ending (LF, CRLF, CR), whitespace around lines,
/// and blank lines before/after the content. Blank lines inside the content stay an error.
public enum ProfileImport {
    public static let maxNameLength = 100
    /// Bidirectional formatting characters (category Cf, not Cc): they can reorder the displayed name.
    private static let bidiControls: Set<Unicode.Scalar> = {
        var set: Set<Unicode.Scalar> = ["\u{061C}", "\u{200E}", "\u{200F}"]
        for v in 0x202A...0x202E { set.insert(Unicode.Scalar(v)!) }
        for v in 0x2066...0x2069 { set.insert(Unicode.Scalar(v)!) }
        return set
    }()

    /// Throws the existing `CakeConfigError`s. `malformedLine.text` is always redacted to "" (the line may hold a secret).
    public static func draft(from text: String, existingNames: [String], suggestedName: String? = nil) throws -> ImportDraft {
        let config: CakeConfig
        do { config = try CakeConfig.parse(normalize(text)) }
        catch CakeConfigError.malformedLine(let number, _) {
            // The offending line may be a pasted secret: keep the line number, drop the text.
            throw CakeConfigError.malformedLine(number: number, text: "")
        }
        try config.validate()
        let base = singleLine(suggestedName) ?? singleLine(config.hostname) ?? "Imported profile"
        let name = ProfileOps.uniqueName(base, existing: existingNames)
        return ImportDraft(name: name, config: config, wasRenamed: name != base)
    }

    private static func normalize(_ text: String) -> String {
        var text = text
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() } // UTF-8 BOM from some editors
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = unified.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Collapses line breaks to spaces; nil when nothing is left.
    private static func singleLine(_ s: String?) -> String? {
        guard let s else { return nil }
        let parts = s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var joined = parts.joined(separator: " ").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !bidiControls.contains($0) }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
        if joined.count > maxNameLength { joined = String(joined.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces) }
        return joined.isEmpty ? nil : joined
    }
}
