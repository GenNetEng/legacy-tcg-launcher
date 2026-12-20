import Foundation
import CryptoKit
import Darwin

public struct VariantFile: Codable, Equatable, Sendable {
    public let path: String
    public let sha256: String
}

public struct VariantRecord: Codable, Equatable, Sendable {
    public let build: Int
    public let zipSHA256: String
    public let serverHost: String
    public let sourceURL: String
    public let files: [VariantFile]
    public let created: Date
}

public struct OriginalFile: Equatable, Sendable {
    public let path: String
    public let data: Data
    public let mode: UInt16
    public let sha256: String
}

public enum VariantStoreError: Error, Equatable, Sendable { case badHash, unsafePath, io, mismatch, notFound }

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// On-disk home for approved patch zips and the stock files they replace.
/// `<dir>/<zip sha256>/{variant.json,patch.zip}` and `<dir>/originals/<bundleID>/{originals.json,<path>}`.
/// Keyed by zip hash, so a re-uploaded zip never overwrites an approved one.
public struct ClientVariantStore: Sendable {
    public let directory: URL
    static let maxZipBytes = 50 << 20
    static let maxOriginalBytes = 256 << 20

    public init(directory: URL) { self.directory = directory }

    static func isHash(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    private func variantDir(_ sha: String) throws -> URL {
        guard Self.isHash(sha) else { throw VariantStoreError.badHash }
        return directory.appendingPathComponent(sha)
    }

    private func makeDir(_ url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw VariantStoreError.io }
        chmod(url.path, 0o700)
    }

    // MARK: variants

    @discardableResult
    public func save(_ offer: PatchOffer, serverHost: String) throws -> VariantRecord {
        let sha = offer.patch.zipSHA256
        let dir = try variantDir(sha)
        if let existing = record(sha256: sha), (try? patchFiles(sha256: sha)) != nil { return existing }
        try makeDir(dir)
        let rec = VariantRecord(build: offer.build, zipSHA256: sha, serverHost: serverHost, sourceURL: offer.sourceURL.absoluteString,
                                files: offer.patch.files.map { VariantFile(path: $0.path, sha256: sha256Hex($0.data)) },
                                created: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        do {
            try atomicWrite(offer.patch.zipData, to: dir.appendingPathComponent("patch.zip"), mode: 0o600)
            try atomicWrite(try enc.encode(rec), to: dir.appendingPathComponent("variant.json"), mode: 0o600)
        } catch { throw VariantStoreError.io }
        return rec
    }

    /// Deletes one variant folder. Never touches the originals. A missing variant is not an error.
    public func remove(sha256 sha: String) throws {
        let dir = try variantDir(sha)
        do { try FileManager.default.removeItem(at: dir) } catch CocoaError.fileNoSuchFile { return } catch { throw VariantStoreError.io }
    }

    /// Size in bytes of the stored zip, nil when it is not there.
    public func zipSize(sha256 sha: String) -> Int? {
        guard let dir = try? variantDir(sha),
              let attrs = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("patch.zip").path),
              let n = attrs[.size] as? Int else { return nil }
        return n
    }

    public func record(sha256 sha: String) -> VariantRecord? {
        guard let dir = try? variantDir(sha), let data = readRegularFile(dir.appendingPathComponent("variant.json"), maxBytes: 1 << 20) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let rec = try? dec.decode(VariantRecord.self, from: data), rec.zipSHA256 == sha else { return nil }
        return rec
    }

    public func allRecords() -> [VariantRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter(Self.isHash).sorted().compactMap { record(sha256: $0) }
    }

    /// Re-verifies the stored zip; throws if it was altered, replaced or no longer verifies.
    public func patchFiles(sha256 sha: String) throws -> [PatchFile] {
        let dir = try variantDir(sha)
        guard let zip = readRegularFile(dir.appendingPathComponent("patch.zip"), maxBytes: Self.maxZipBytes) else { throw VariantStoreError.notFound }
        guard sha256Hex(zip) == sha else { throw VariantStoreError.mismatch }
        do { return try ClientPatch.verify(zip: zip).files } catch { throw VariantStoreError.mismatch }
    }

    // MARK: originals

    private struct OriginalsManifest: Codable {
        struct Entry: Codable { let path: String; let sha256: String; let mode: UInt16 }
        var files: [Entry]
    }

    /// Identity of one installed game: real path plus the `Info.plist` build. Names the originals folder.
    public func bundleID(_ bundle: GameBundle) -> String {
        let real = bundle.root.resolvingSymlinksInPath().standardizedFileURL.path
        let plist = readRegularFile(bundle.root.appendingPathComponent("Contents/Info.plist"), maxBytes: 1 << 20)
        let info = plist.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
        let build = (info?["CFBundleVersion"] as? String) ?? ""
        return sha256Hex(Data("\(real)\n\(build)".utf8))
    }

    private func checkedPath(_ path: String) throws -> String {
        guard (try? ClientPatch.relativePath("X.app/Contents/" + path)) == path else { throw VariantStoreError.unsafePath }
        return path
    }

    private func originalsDir(_ bundle: GameBundle) -> URL {
        directory.appendingPathComponent("originals").appendingPathComponent(bundleID(bundle))
    }

    private func loadManifest(_ dir: URL) -> OriginalsManifest? {
        guard let d = readRegularFile(dir.appendingPathComponent("originals.json"), maxBytes: 1 << 20) else { return nil }
        return try? JSONDecoder().decode(OriginalsManifest.self, from: d)
    }

    /// Copies the bundle's current files into the store. A path that already has a saved original is left alone.
    public func saveOriginals(from bundle: GameBundle, paths: [String]) throws {
        let dir = originalsDir(bundle)
        var manifest = loadManifest(dir) ?? OriginalsManifest(files: [])
        let checked = try paths.map(checkedPath)
        try makeDir(dir)
        for path in checked where !manifest.files.contains(where: { $0.path == path }) {
            let src = bundle.root.appendingPathComponent("Contents").appendingPathComponent(path)
            guard let data = readRegularFile(src, maxBytes: Self.maxOriginalBytes) else { throw VariantStoreError.io }
            var st = stat()
            guard lstat(src.path, &st) == 0 else { throw VariantStoreError.io }
            let dest = dir.appendingPathComponent(path)
            try makeDir(dest.deletingLastPathComponent())
            do { try atomicWrite(data, to: dest, mode: 0o600) } catch { throw VariantStoreError.io }
            manifest.files.append(.init(path: path, sha256: sha256Hex(data), mode: UInt16(st.st_mode & 0o7777)))
        }
        do { try atomicWrite(try JSONEncoder().encode(manifest), to: dir.appendingPathComponent("originals.json"), mode: 0o600) }
        catch { throw VariantStoreError.io }
    }

    /// Nil when nothing was saved for this bundle. Throws when a saved file no longer matches its hash.
    public func originals(for bundle: GameBundle) throws -> [OriginalFile]? {
        let dir = originalsDir(bundle)
        guard let manifest = loadManifest(dir) else { return nil }
        return try manifest.files.map { e in
            let path = try checkedPath(e.path)
            guard let data = readRegularFile(dir.appendingPathComponent(path), maxBytes: Self.maxOriginalBytes), sha256Hex(data) == e.sha256
            else { throw VariantStoreError.mismatch }
            return OriginalFile(path: path, data: data, mode: e.mode, sha256: e.sha256)
        }
    }
}
