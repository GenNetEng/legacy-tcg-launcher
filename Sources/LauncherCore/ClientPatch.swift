import Foundation
import CryptoKit

public struct PatchFile: Equatable, Sendable {
    public let path: String
    public let data: Data
    public var mode: UInt16 { path.hasPrefix("MacOS/") ? 0o755 : 0o644 }
}

public struct VerifiedPatch: Equatable, Sendable {
    public let zipSHA256: String
    public let files: [PatchFile]
    /// The verified archive bytes, kept so the variant store can persist exactly what was approved.
    public let zipData: Data
}

public enum PatchError: Error, Equatable, Sendable {
    case badArchive, missingPatchData, badPatchData
    case unlistedEntry(String), missingEntry(String), unsafePath(String), symlinkEntry(String), forbiddenPath(String), duplicatePath(String)
    /// Server-supplied names are cut to 256 characters before they go into an error.
    static func clip(_ s: String) -> String { String(s.prefix(256)) }
}

public enum ClientPatch {
    static let patchDataName = "PATCHDATA.M2H"

    /// Every non-directory entry must be listed in PATCHDATA.M2H and every listed path must exist.
    public static func verify(zip: Data) throws -> VerifiedPatch {
        let archive: ZipArchive
        do { archive = try ZipArchive(data: zip) } catch { throw PatchError.badArchive }
        guard let meta = archive.entries.first(where: { $0.name == patchDataName }) else { throw PatchError.missingPatchData }
        guard let metaData = try? archive.read(meta) else { throw PatchError.badArchive }
        let listed = try parsePatchData(metaData)
        let payload = archive.entries.filter { !$0.isDirectory && $0.name != patchDataName }
        let names = Set(payload.map(\.name))
        guard names.count == payload.count else { throw PatchError.badPatchData }
        var folded = Set<String>()
        for e in payload where !folded.insert(e.name.lowercased()).inserted { throw PatchError.duplicatePath(PatchError.clip(e.name)) }
        for e in payload where !listed.contains(e.name) { throw PatchError.unlistedEntry(PatchError.clip(e.name)) }
        for p in listed where !names.contains(p) { throw PatchError.missingEntry(PatchError.clip(p)) }
        var files: [PatchFile] = []
        for e in payload {
            if let m = e.unixMode, (m & 0o170000) == 0o120000 { throw PatchError.symlinkEntry(PatchError.clip(e.name)) }
            let rel = try relativePath(e.name)
            guard let data = try? archive.read(e) else { throw PatchError.badArchive }
            files.append(PatchFile(path: rel, data: data))
        }
        let sha = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        return VerifiedPatch(zipSHA256: sha, files: files, zipData: zip)
    }

    /// Lines of `N<path>`; `N` means replace. Any other op, an empty file or an empty path is rejected.
    public static func parsePatchData(_ data: Data) throws -> Set<String> {
        guard let text = String(data: data, encoding: .utf8) else { throw PatchError.badPatchData }
        var paths = Set<String>()
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.first == "N", line.count > 1, !line.unicodeScalars.contains(where: { $0.value < 0x20 }) else { throw PatchError.badPatchData }
            paths.insert(String(line.dropFirst()))
        }
        guard !paths.isEmpty else { throw PatchError.badPatchData }
        return paths
    }

    /// `<Name>.app/Contents/<rest>` gives `<rest>`. Rejects traversal, absolute paths, backslashes, control and
    /// non-ASCII characters (APFS case folding is wider than Swift's), wrong-case roots and the files the launcher owns.
    public static func relativePath(_ zipPath: String) throws -> String {
        let unsafe = PatchError.unsafePath(PatchError.clip(zipPath))
        let parts = zipPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, parts[0].hasSuffix(".app"), parts[0].count > 4, parts[1] == "Contents" else { throw unsafe }
        let rest = Array(parts[2...])
        for c in rest {
            if c.isEmpty || c == "." || c == ".." || c.contains("\\") || c.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value > 0x7e }) {
                throw unsafe
            }
        }
        let rel = rest.joined(separator: "/")
        let folded = rel.lowercased()
        if folded == "resources/cake.cfg" || folded == "resources/cake.cfg.orig" || rest.contains(where: { $0.lowercased().hasPrefix(".sparklab-") }) {
            throw PatchError.forbiddenPath(PatchError.clip(zipPath))
        }
        // Exact case: one spelling per file, so originals bookkeeping and file modes never disagree on case-insensitive APFS.
        guard rel.hasPrefix("MacOS/") || rel.hasPrefix("Resources/Data/Managed/") || rel.hasPrefix("_CodeSignature/") else { throw unsafe }
        return rel
    }
}
