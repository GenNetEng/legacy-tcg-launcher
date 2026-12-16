import Foundation

public enum CfgWriterError: Error, Equatable, Sendable {
    case gameRunning
    /// macOS blocked the write. Fix: System Settings > Privacy & Security > App Management.
    case appManagementDenied
    case io
}

/// Rewrites a bundle's `cake.cfg` in place. First apply saves `cake.cfg.orig`.
public struct CfgWriter: Sendable {
    public let bundle: GameBundle
    private let isGameRunning: @Sendable () -> Bool

    public init(bundle: GameBundle, isGameRunning: (@Sendable () -> Bool)? = nil) {
        self.bundle = bundle
        self.isGameRunning = isGameRunning ?? { BundleLocator.isRunning(bundle) }
    }

    public func apply(_ profile: Profile) throws {
        try profile.config.validate()
        guard !isGameRunning() else { throw CfgWriterError.gameRunning }
        let data = Data(profile.config.serialize().utf8)
        let dir = bundle.cfgURL.deletingLastPathComponent()
        let cfg = bundle.cfgURL.path

        var info = stat()
        guard lstat(cfg, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw CfgWriterError.io }
        let mode = info.st_mode & 0o777

        try backupOnce(cfg, to: dir.appendingPathComponent("cake.cfg.orig").path, mode: mode)

        let temp = dir.appendingPathComponent(".cake-\(UUID().uuidString).tmp").path
        try writeNew(temp, data: data, mode: mode)
        // Re-check just before the swap: the game may have started meanwhile.
        guard !isGameRunning() else { unlink(temp); throw CfgWriterError.gameRunning }
        guard rename(temp, cfg) == 0 else {
            let code = errno
            unlink(temp)
            throw Self.map(code)
        }
    }

    private static func map(_ code: Int32) -> CfgWriterError {
        (code == EACCES || code == EPERM) ? .appManagementDenied : .io
    }

    /// Creates `path` exclusively with `mode`, writes all of `data`, fsyncs.
    private func writeNew(_ path: String, data: Data, mode: mode_t) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw Self.map(errno) }
        var ok = fchmod(fd, mode) == 0
        if ok {
            ok = data.withUnsafeBytes { buf in
                var off = 0
                while off < buf.count {
                    let n = write(fd, buf.baseAddress! + off, buf.count - off)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return false }
                    off += n
                }
                return true
            }
        }
        ok = ok && fsync(fd) == 0
        ok = (close(fd) == 0) && ok
        guard ok else { unlink(path); throw CfgWriterError.io }
    }

    /// Backup is written to a temp file, fsynced, then hard-linked into place, so a
    /// crash can never leave a truncated `cake.cfg.orig`. Mode 0600 (holds secrets).
    private func backupOnce(_ source: String, to backup: String, mode: mode_t) throws {
        var existing = stat()
        if lstat(backup, &existing) == 0 { return }  // keep the first backup
        guard let original = FileManager.default.contents(atPath: source) else { throw CfgWriterError.io }
        let temp = bundle.cfgURL.deletingLastPathComponent().appendingPathComponent(".cake-bak-\(UUID().uuidString).tmp").path
        try writeNew(temp, data: original, mode: 0o600)
        defer { unlink(temp) }
        if link(temp, backup) != 0 && errno != EEXIST { throw Self.map(errno) }
    }
}
