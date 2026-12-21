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
        let original = FileIdentity(path: cfg, dev: info.st_dev, ino: info.st_ino)
        afterStat?()

        try backupOnce(original, to: dir.appendingPathComponent("cake.cfg.orig").path)

        let temp = dir.appendingPathComponent(".cake-\(UUID().uuidString).tmp").path
        try writeNew(temp, data: data, mode: mode, options: WriteOptions(full: true, attributesFrom: original))
        beforeRename?()
        // Re-check just before the swap: the game may have started meanwhile.
        guard !isGameRunning() else { unlink(temp); throw CfgWriterError.gameRunning }
        // The file we are about to replace must still be the one we read the mode from (#66).
        var now = stat()
        guard lstat(cfg, &now) == 0, (now.st_mode & S_IFMT) == S_IFREG, now.st_dev == original.dev, now.st_ino == original.ino else {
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
    private func copyAttributes(from source: FileIdentity, toFD dst: Int32) {
        guard let src = Self.openVerified(source) else { return }
        defer { close(src) }
        if let attributeCopier { _ = attributeCopier(src, dst); return }
        _ = fcopyfile(src, dst, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
    }

    private static func map(_ code: Int32) -> CfgWriterError {
        (code == EACCES || code == EPERM) ? .appManagementDenied : .io
    }

    /// The file `apply` statted: path plus device and inode, so a later open can tell it from a file swapped in meanwhile.
    private struct FileIdentity {
        let path: String
        let dev: dev_t
        let ino: ino_t
    }

    /// Extras for `writeNew`. `full` flushes with F_FULLFSYNC (the new config). `attributesFrom` copies xattrs and ACL from the old file.
    private struct WriteOptions {
        var full = false
        var attributesFrom: FileIdentity?
    }

    /// Opens the old file read-only without following a symlink or blocking on a FIFO, and returns the fd only if it is
    /// still a regular file with the statted device and inode. Otherwise nil, and nothing is left open.
    private static func openVerified(_ file: FileIdentity) -> Int32? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_dev == file.dev, st.st_ino == file.ino else {
            close(fd)
            return nil
        }
        return fd
    }

    /// Creates `path` exclusively with `mode`, writes all of `data`, fsyncs.
    private func writeNew(_ path: String, data: Data, mode: mode_t, options: WriteOptions = WriteOptions()) throws {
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
        if ok, let source = options.attributesFrom { copyAttributes(from: source, toFD: fd) }   // before the flush, so it is covered by it
        if ok && options.full {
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
    private func backupOnce(_ source: FileIdentity, to backup: String) throws {
        var existing = stat()
        if lstat(backup, &existing) == 0 { return }  // keep the first backup
        // Read the very file we statted: a file swapped in meanwhile must never become the first backup.
        guard let src = Self.openVerified(source) else { throw CfgWriterError.io }
        guard let original = try? FileHandle(fileDescriptor: src, closeOnDealloc: true).readToEnd() else { throw CfgWriterError.io }
        let temp = bundle.cfgURL.deletingLastPathComponent().appendingPathComponent(".cake-bak-\(UUID().uuidString).tmp").path
        try writeNew(temp, data: original, mode: 0o600)
        defer { unlink(temp) }
        if link(temp, backup) != 0 && errno != EEXIST { throw Self.map(errno) }
    }
}
