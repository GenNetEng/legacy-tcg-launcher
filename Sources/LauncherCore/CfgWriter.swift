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

    /// Test seams. `beforeRename` runs after the temp file is ready and before the final check and rename (a check swaps the file here).
    /// `syncLog` receives "flush-temp", "rename" and "sync-dir" as they happen. `attributeCopier` replaces the xattr/ACL copy (src fd, dst fd) -> status.
    package var beforeRename: (@Sendable () -> Void)?
    package var syncLog: (@Sendable (String) -> Void)?
    package var attributeCopier: (@Sendable (Int32, Int32) -> Int32)?
    /// Runs right after the first lstat and before the old file is opened (a check swaps the file here).
    package var afterStat: (@Sendable () -> Void)?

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
        let (dev, ino) = (info.st_dev, info.st_ino)
        afterStat?()

        try backupOnce(cfg, to: dir.appendingPathComponent("cake.cfg.orig").path, dev: dev, ino: ino)

        let temp = dir.appendingPathComponent(".cake-\(UUID().uuidString).tmp").path
        try writeNew(temp, data: data, mode: mode, full: true, attributesFrom: (cfg, dev, ino))
        beforeRename?()
        // Re-check just before the swap: the game may have started meanwhile.
        guard !isGameRunning() else { unlink(temp); throw CfgWriterError.gameRunning }
        // The file we are about to replace must still be the one we read the mode from (#66).
        var now = stat()
        guard lstat(cfg, &now) == 0, (now.st_mode & S_IFMT) == S_IFREG, now.st_dev == dev, now.st_ino == ino else {
            unlink(temp); throw CfgWriterError.io
        }
        guard rename(temp, cfg) == 0 else {
            let code = errno
            unlink(temp)
            throw Self.map(code)
        }
        syncLog?("rename")
        syncDirectory(dir.path)
    }

    /// Makes the rename itself durable (#67). Best effort: the new config has already landed, so a failure here is not an error.
    private func syncDirectory(_ path: String) {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0 { _ = fsync(fd) }
        syncLog?("sync-dir")
    }

    /// Copies extended attributes and the ACL from the old file onto the open new file (#68). Best effort: the config write
    /// matters more. The source must still be the file we statted (and never a FIFO, hence O_NONBLOCK); otherwise nothing is
    /// copied. The owner is not copied: a user who can replace the file already owns it.
    private func copyAttributes(from source: (path: String, dev: dev_t, ino: ino_t), toFD dst: Int32) {
        let src = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard src >= 0 else { return }
        defer { close(src) }
        var st = stat()
        guard fstat(src, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_dev == source.dev, st.st_ino == source.ino else { return }
        if let attributeCopier { _ = attributeCopier(src, dst); return }
        _ = fcopyfile(src, dst, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
    }

    private static func map(_ code: Int32) -> CfgWriterError {
        (code == EACCES || code == EPERM) ? .appManagementDenied : .io
    }

    /// Creates `path` exclusively with `mode`, writes all of `data`, fsyncs.
    private func writeNew(_ path: String, data: Data, mode: mode_t, full: Bool = false, attributesFrom: (path: String, dev: dev_t, ino: ino_t)? = nil) throws {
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
        if ok, let attributesFrom { copyAttributes(from: attributesFrom, toFD: fd) }   // before the flush, so it is covered by it
        if ok && full {
            // F_FULLFSYNC flushes the disk's own cache too. Fall back to fsync only where the volume cannot do it (#67);
            // any other error (EIO) is a real failure and must not be hidden by a following fsync.
            if fcntl(fd, F_FULLFSYNC) == 0 { syncLog?("fullfsync") }
            else if errno == ENOTSUP || errno == EINVAL, fsync(fd) == 0 { syncLog?("fsync-fallback") }
            else { ok = false }
        } else {
            ok = ok && fsync(fd) == 0
        }
        ok = (close(fd) == 0) && ok
        guard ok else { unlink(path); throw CfgWriterError.io }
    }

    /// Backup is written to a temp file, fsynced, then hard-linked into place, so a
    /// crash can never leave a truncated `cake.cfg.orig`. Mode 0600 (holds secrets).
    private func backupOnce(_ source: String, to backup: String, dev: dev_t, ino: ino_t) throws {
        var existing = stat()
        if lstat(backup, &existing) == 0 { return }  // keep the first backup
        // Read the very file we statted: a file swapped in meanwhile must never become the first backup.
        let src = open(source, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard src >= 0 else { throw CfgWriterError.io }
        var st = stat()
        guard fstat(src, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_dev == dev, st.st_ino == ino else { close(src); throw CfgWriterError.io }
        guard let original = try? FileHandle(fileDescriptor: src, closeOnDealloc: true).readToEnd() else { throw CfgWriterError.io }
        let temp = bundle.cfgURL.deletingLastPathComponent().appendingPathComponent(".cake-bak-\(UUID().uuidString).tmp").path
        try writeNew(temp, data: original, mode: 0o600)
        defer { unlink(temp) }
        if link(temp, backup) != 0 && errno != EEXIST { throw Self.map(errno) }
    }
}
