import Foundation
import Darwin

/// Small file inside the game bundle that says which server patch is installed.
/// Lives at `Contents/Resources/.sparklab-client`. Read as untrusted: size-capped, regular files only.
public struct ClientMarker: Codable, Equatable, Sendable {
    public static let fileName = ".sparklab-client"
    static let maxBytes = 4096
    static let buildRange = 1...1_000_000_000

    public let build: Int
    public let zipSHA256: String

    public init(build: Int, zipSHA256: String) {
        self.build = min(max(build, Self.buildRange.lowerBound), Self.buildRange.upperBound)
        self.zipSHA256 = zipSHA256
    }

    private enum Keys: String, CodingKey { case build, zipSHA256 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(build: try c.decode(Int.self, forKey: .build), zipSHA256: try c.decode(String.self, forKey: .zipSHA256))
    }

    static func url(_ bundle: GameBundle) -> URL {
        bundle.root.appendingPathComponent("Contents/Resources").appendingPathComponent(fileName)
    }

    /// Nil when absent, unreadable, a symlink, over 4 KiB or not valid JSON.
    public static func read(_ bundle: GameBundle) -> ClientMarker? {
        guard let data = readRegularFile(url(bundle), maxBytes: maxBytes) else { return nil }
        return try? JSONDecoder().decode(ClientMarker.self, from: data)
    }

    public static func write(_ marker: ClientMarker, to bundle: GameBundle) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try atomicWrite(try enc.encode(marker), to: url(bundle), mode: 0o644)
    }

    public static func remove(from bundle: GameBundle) throws {
        if unlink(url(bundle).path) != 0 && errno != ENOENT { throw ClientFileError.io }
    }
}

public enum ClientFileError: Error, Equatable, Sendable { case io }

/// Reads a regular file without following a final symlink. Nil on any problem or when larger than `maxBytes`.
func readRegularFile(_ url: URL, maxBytes: Int) -> Data? {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0, Int(st.st_size) <= maxBytes else { return nil }
    var out = Data(count: Int(st.st_size))
    var off = 0
    let total = out.count
    let ok = out.withUnsafeMutableBytes { buf -> Bool in
        while off < total {
            let n = read(fd, buf.baseAddress! + off, total - off)
            if n <= 0 { return false }
            off += n
        }
        return true
    }
    return ok ? out : nil
}

/// Write to a temp file in the same directory (created 0600, then set to `mode`), fsync, rename over `url`.
func atomicWrite(_ data: Data, to url: URL, mode: mode_t) throws {
    let temp = url.deletingLastPathComponent().appendingPathComponent(".sparklab-tmp-\(UUID().uuidString)").path
    let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw ClientFileError.io }
    var ok = fchmod(fd, mode) == 0
    if ok {
        ok = data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = write(fd, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }
    ok = ok && fsync(fd) == 0
    ok = (close(fd) == 0) && ok
    guard ok, rename(temp, url.path) == 0 else {
        unlink(temp)
        throw ClientFileError.io
    }
}
