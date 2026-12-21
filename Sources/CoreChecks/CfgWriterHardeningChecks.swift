import Foundation
import Darwin
import LauncherCore

/// MVP 0.12.0 plan items 1 to 4 (#66 to #69): inode check, durability, attribute copy, writer and locator test gaps.
func runCfgWriterHardeningChecks() throws {
    let fm = FileManager.default
    let original = spirit
    func fixture() throws -> GameBundle { try BundleLocator.validate(makeFakeBundle()) }
    func profile(_ host: String) throws -> Profile {
        Profile(name: host, config: try CakeConfig.parse(original.replacingOccurrences(of: "127.0.0.1", with: host)))
    }
    func tmpFiles(_ b: GameBundle) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: b.cfgURL.deletingLastPathComponent().path)) ?? []).filter { $0.hasSuffix(".tmp") }
    }
    func text(_ b: GameBundle) -> String? { try? String(contentsOf: b.cfgURL, encoding: .utf8) }
    let p = try profile("glc.example")

    // 1: #66 the file is swapped between the early lstat and the rename
    do {
        let b = try fixture()
        var w = CfgWriter(bundle: b, isGameRunning: { false })
        let cfg = b.cfgURL
        w.beforeRename = {
            let other = cfg.deletingLastPathComponent().appendingPathComponent("other.swap")
            try? Data("swapped-in\n".utf8).write(to: other)
            _ = rename(other.path, cfg.path)   // a different file (new inode) takes the name
        }
        do { try w.apply(p); check("writer: a swapped cake.cfg is refused", false, "no error") }
        catch { check("writer: a swapped cake.cfg is refused", (error as? CfgWriterError) == .io, "\(error)") }
        check("writer: the swapped-in file is left untouched and no temp remains", text(b) == "swapped-in\n" && tmpFiles(b).isEmpty, "\(String(describing: text(b))) \(tmpFiles(b))")
    }

    // 2: #67 flush the temp file fully, then rename, then sync the directory
    do {
        let b = try fixture()
        var w = CfgWriter(bundle: b, isGameRunning: { false })
        let log = Log()
        w.syncLog = { log.add($0) }
        try w.apply(p)
        check("writer: flush temp (full or fallback), rename, then sync the directory, in that order", (log.events == ["fullfsync", "rename", "sync-dir"] || log.events == ["fsync-fallback", "rename", "sync-dir"]), "\(log.events)")
    }

    // #66: the first backup is read from the file apply statted and holds its bytes
    do {
        let b = try fixture()
        try CfgWriter(bundle: b, isGameRunning: { false }).apply(p)
        let backup = b.cfgURL.deletingLastPathComponent().appendingPathComponent("cake.cfg.orig")
        check("writer: the first backup holds the file apply started from", (try? String(contentsOf: backup, encoding: .utf8)) == original)
    }

    // 3 and 4: #68 extended attributes and ACL survive the rename
    do {
        let b = try fixture()
        let path = b.cfgURL.path
        let value = Array("kept".utf8)
        let set = value.withUnsafeBytes { setxattr(path, "com.sparklab.check", $0.baseAddress, $0.count, 0, 0) }
        try CfgWriter(bundle: b, isGameRunning: { false }).apply(p)
        var buf = [UInt8](repeating: 0, count: 16)
        let n = getxattr(path, "com.sparklab.check", &buf, buf.count, 0, 0)
        check("writer: an extended attribute on cake.cfg survives apply", set == 0 && n == 4 && Array(buf[0..<4]) == value, "set \(set) get \(n)")
        check("writer: the new content landed", text(b) == p.config.serialize())
    }
    do {
        let b = try fixture()
        let chmodRun = Process(); chmodRun.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmodRun.arguments = ["+a", "everyone allow read", b.cfgURL.path]
        let ok = (try? chmodRun.run()) != nil
        if ok { chmodRun.waitUntilExit() }
        func hasACL(_ b: GameBundle) -> Bool {
            guard let acl = acl_get_file(b.cfgURL.path, ACL_TYPE_EXTENDED) else { return false }
            acl_free(UnsafeMutableRawPointer(acl)); return true
        }
        if ok, chmodRun.terminationStatus == 0, hasACL(b) {
            func aclText(_ b: GameBundle) -> String? {
                guard let acl = acl_get_file(b.cfgURL.path, ACL_TYPE_EXTENDED), let t = acl_to_text(acl, nil) else { return nil }
                defer { acl_free(UnsafeMutableRawPointer(acl)); acl_free(t) }
                return String(cString: t)
            }
            func perms(_ b: GameBundle) -> mode_t { var st = stat(); lstat(b.cfgURL.path, &st); return st.st_mode & 0o7777 }
            let before = (aclText(b), perms(b))
            try CfgWriter(bundle: b, isGameRunning: { false }).apply(p)
            check("writer: the same ACL entry and the same file mode survive apply", before.0 != nil && aclText(b) == before.0 && perms(b) == before.1, "\(String(describing: before)) -> \(String(describing: aclText(b))) \(perms(b))")
        } else { print("SKIP  writer: ACL (could not set an ACL on this volume)") }
        // a failing attribute copy never blocks the write
        let b2 = try fixture()
        var w = CfgWriter(bundle: b2, isGameRunning: { false })
        w.attributeCopier = { _, _ in -1 }
        do { try w.apply(p); check("writer: a failing attribute copy does not block apply", text(b2) == p.config.serialize()) }
        catch { check("writer: a failing attribute copy does not block apply", false, "\(error)") }
    }

    // 5: #69 isRunning
    do {
        let b = try fixture()
        check("locator: isRunning is false for a bundle nothing runs", !BundleLocator.isRunning(b))
        print("SKIP  locator: isRunning true case (a GameBundle cannot be built for a running app from a command-line tool)")
    }

    // 6: #69 failed temp write leaves nothing behind
    do {
        let b = try fixture()
        try CfgWriter(bundle: b, isGameRunning: { false }).apply(try profile("first.example"))   // backup now exists
        let before = text(b)
        var limit = rlimit(); getrlimit(RLIMIT_FSIZE, &limit)
        let old = signal(SIGXFSZ, SIG_IGN)
        var tiny = limit; tiny.rlim_cur = 1
        setrlimit(RLIMIT_FSIZE, &tiny)
        var err: Error?
        do { try CfgWriter(bundle: b, isGameRunning: { false }).apply(p) } catch { err = error }
        setrlimit(RLIMIT_FSIZE, &limit)
        signal(SIGXFSZ, old)
        check("writer: a failed temp write is reported as .io", (err as? CfgWriterError) == .io, "\(String(describing: err))")
        check("writer: a failed temp write leaves no temp file and the old config", tmpFiles(b).isEmpty && text(b) == before, "\(tmpFiles(b))")
    }

    // 7: #69 failed rename leaves nothing behind
    do {
        let b = try fixture()
        let before = text(b)
        chflags(b.cfgURL.path, UInt32(UF_IMMUTABLE))
        var err: Error?
        do { try CfgWriter(bundle: b, isGameRunning: { false }).apply(p) } catch { err = error }
        chflags(b.cfgURL.path, 0)
        check("writer: a failed rename is reported as denied (from the rename)", (err as? CfgWriterError) == .appManagementDenied, "\(String(describing: err))")
        check("writer: a failed rename leaves no temp file and the old config", tmpFiles(b).isEmpty && text(b) == before, "\(tmpFiles(b))")
    }

    // 8: #69 two applies at once never mix
    do {
        let b = try fixture()
        let pa = try profile("a.example"), pb = try profile("b.example")
        let failures = Counter(), refused = Counter()
        DispatchQueue.concurrentPerform(iterations: 40) { i in
            do { try CfgWriter(bundle: b, isGameRunning: { false }).apply(i % 2 == 0 ? pa : pb) }
            catch { if (error as? CfgWriterError) == .io { refused.add() } else { failures.add() } }
        }
        let final = text(b)
        check("writer: concurrent applies leave exactly one of the two configs", final == pa.config.serialize() || final == pb.config.serialize(), "\(String(describing: final))")
        check("writer: concurrent applies leave no temp file", tmpFiles(b).isEmpty, "\(tmpFiles(b))")
        // A writer that finds the file replaced under it (the other apply's rename) refuses with .io instead of overwriting blindly (#66).
        check("writer: concurrent applies either succeed or are refused with .io, and at least one succeeds", failures.value == 0 && refused.value < 40, "other errors \(failures.value), refused \(refused.value)")
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock(); private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var events: [String] { lock.withLock { items } }
}
private final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
