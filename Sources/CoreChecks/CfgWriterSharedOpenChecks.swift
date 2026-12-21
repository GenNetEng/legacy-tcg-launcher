import Foundation
import Darwin
import LauncherCore

/// MVP 0.13.0 plan item 6 (#187), tests 9 and 10. Pins: they pass before and after the shared-open refactor.
/// The old file is swapped after apply's first lstat (the `afterStat` seam), so the open inside backup and attribute copy is what is tested.
func runCfgWriterSharedOpenChecks() throws {
    let fm = FileManager.default
    func fixture() throws -> GameBundle { try BundleLocator.validate(makeFakeBundle()) }
    let p = Profile(name: "shared", config: try CakeConfig.parse(spirit.replacingOccurrences(of: "127.0.0.1", with: "shared.example")))
    func dir(_ b: GameBundle) -> URL { b.cfgURL.deletingLastPathComponent() }
    func backup(_ b: GameBundle) -> URL { dir(b).appendingPathComponent("cake.cfg.orig") }
    func tmpFiles(_ b: GameBundle) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: dir(b).path)) ?? []).filter { $0.hasSuffix(".tmp") }
    }
    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func apply(_ b: GameBundle, swap: @escaping @Sendable () -> Void) -> CfgWriterError? {
        var w = CfgWriter(bundle: b, isGameRunning: { false })
        w.afterStat = swap
        do { try w.apply(p); return nil } catch { return error as? CfgWriterError }
    }

    // 9: the first backup is read from the statted file
    do {
        let b = try fixture()
        let err = apply(b) { }
        check("shared open: the first backup holds the statted file's bytes", err == nil && text(backup(b)) == spirit, "\(String(describing: err))")
    }
    // 9: a file swapped in after the stat is refused and never becomes the backup
    do {
        let b = try fixture()
        let cfg = b.cfgURL, other = dir(b).appendingPathComponent("other.swap")
        let err = apply(b) {
            try? Data("swapped-in\n".utf8).write(to: other)
            _ = rename(other.path, cfg.path)
        }
        check("shared open: a swapped-in file is refused with .io", err == .io, "\(String(describing: err))")
        check("shared open: the swapped-in file is not backed up, nothing is left over", !fm.fileExists(atPath: backup(b).path) && text(cfg) == "swapped-in\n" && tmpFiles(b).isEmpty, "\(tmpFiles(b))")
    }

    // 10: a symlink at cake.cfg is refused, never followed
    do {
        let b = try fixture()
        let cfg = b.cfgURL, target = dir(b).appendingPathComponent("target.txt")
        try Data("secret\n".utf8).write(to: target)
        let err = apply(b) { unlink(cfg.path); symlink(target.path, cfg.path) }
        check("shared open: a symlink at cake.cfg is refused with .io", err == .io, "\(String(describing: err))")
        check("shared open: a symlink's target is not read into a backup or changed", !fm.fileExists(atPath: backup(b).path) && text(target) == "secret\n" && tmpFiles(b).isEmpty, "\(tmpFiles(b))")
    }
    // 10: a FIFO at cake.cfg is refused without blocking, on the backup path (no backup yet) and the attribute-copy path (backup exists)
    for withBackup in [false, true] {
        let label = withBackup ? "attribute copy" : "backup"
        let b = try fixture()
        if withBackup { try CfgWriter(bundle: b, isGameRunning: { false }).apply(p) }
        let cfg = b.cfgURL
        let err = apply(b) { unlink(cfg.path); mkfifo(cfg.path, 0o600) }
        var st = stat()
        let isFifo = lstat(cfg.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFIFO
        check("shared open (\(label)): a FIFO at cake.cfg ends in .io and is never blocked on (a hang here means O_NONBLOCK was lost)", err == .io, "\(String(describing: err))")
        check("shared open (\(label)): the FIFO is left in place and no temp remains", isFifo && tmpFiles(b).isEmpty, "\(tmpFiles(b))")
    }
}
