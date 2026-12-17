import Foundation

/// A profile ready to save, produced from imported `cake.cfg` text. Not yet persisted.
public struct ImportDraft: Equatable, Sendable {
    public var name: String
    public var config: CakeConfig
}

/// Turns pasted or file `cake.cfg` text into a draft profile. No I/O, no network.
/// Leniency over `CakeConfig.parse`: any line ending (LF, CRLF, CR), whitespace around lines,
/// and blank lines before/after the content. Blank lines inside the content stay an error.
public enum ProfileImport {
    /// Throws the existing `CakeConfigError`s. Their `text` payload can contain a secret: do not display it.
    public static func draft(from text: String, existingNames: [String], suggestedName: String? = nil) throws -> ImportDraft {
        let config = try CakeConfig.parse(normalize(text))
        try config.validate()
        let base = singleLine(suggestedName) ?? singleLine(config.hostname) ?? "Imported profile"
        return ImportDraft(name: ProfileOps.uniqueName(base, existing: existingNames), config: config)
    }

    private static func normalize(_ text: String) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = unified.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Collapses line breaks to spaces; nil when nothing is left.
    private static func singleLine(_ s: String?) -> String? {
        guard let s else { return nil }
        let parts = s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let joined = parts.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }
}
