import Foundation
import Darwin

public enum ClientSwapError: Error, Equatable, Sendable {
    case gameRunning, missingVariant, originalsUnknown, journalUnreadable, io, verifyFailed, busy
}

/// Swaps a few files inside the game bundle for an approved server patch, or back to stock.
///
/// Every swap stages the new files next to their targets, writes a journal, renames each target into an
/// undo folder and the staged file into place, verifies, writes the marker, and deletes the journal (the
/// commit point). A crash before the commit is rolled back by `recoverIfNeeded()`.
public struct ClientSwapper: Sendable {
    public let bundle: GameBundle
    public let store: ClientVariantStore
    private let isGameRunning: @Sendable () -> Bool

    /// Test seams: throw after N file swaps and roll back (`faultAfterRenames`), or throw without rolling
    /// back to simulate a crash (`abandonAfterRenames`, `abandonAfterMarker`).
    package var faultAfterRenames: Int?
    package var abandonAfterRenames: Int?
    package var abandonAfterMarker = false
    /// Runs with the target's path after it was checked and right before its rename pair (#127): lets a check
    /// swap a folder for a symlink in that window.
    package var afterWalk: (@Sendable (String) -> Void)?
    /// Runs once the stage files and the journal are written, before the first rename (#143).
    package var afterStage: (@Sendable () -> Void)?

    public init(bundle: GameBundle, store: ClientVariantStore, isGameRunning: (@Sendable () -> Bool)? = nil) {
        self.bundle = bundle
        self.store = store
        self.isGameRunning = isGameRunning ?? { BundleLocator.isRunning(bundle) }
    }

    // MARK: public operations

    /// Capture stock files if needed (D2), swap the variant's files in, write the marker.
    public func install(sha256 sha: String) throws {
        try withLock { fd in try installLocked(sha256: sha, fd: fd) }
    }

    private func installLocked(sha256 sha: String, fd: Int32) throws {
        if isGameRunning() {
            // Nothing to change while the game runs; files that already match the marker are fine to launch with.
            var st = stat()
            let noJournal = lstat(contentsURL.appendingPathComponent(Self.journalName).path, &st) != 0 && errno == ENOENT
            if noJournal, ClientMarker.read(bundle)?.zipSHA256 == sha, markerIntact(sha256: sha) { return }
            throw ClientSwapError.gameRunning
        }
        try recoverLocked(fd: fd)
        guard store.record(sha256: sha) != nil else { throw ClientSwapError.missingVariant }
        // The marker is a claim; only matching files make it true (#130). Intact files need no stored zip to launch.
        if ClientMarker.read(bundle)?.zipSHA256 == sha, markerIntact(sha256: sha) { return }
        let files: [PatchFile]
        do { files = try store.patchFiles(sha256: sha) }
        catch VariantStoreError.notFound { throw ClientSwapError.missingVariant }
        catch VariantStoreError.mismatch { throw ClientSwapError.verifyFailed }
        catch { throw ClientSwapError.io }
        let oldMarker = ClientMarker.read(bundle)
        let newMarker = ClientMarker(build: store.record(sha256: sha)?.build ?? 1, zipSHA256: sha)
        let newPaths = files.map(\.path)
        // Refuse a symlinked folder before anything is captured or changed (#127).
        for p in newPaths { close(try openParent(fd, p, requireFile: oldMarker?.zipSHA256 != sha).dir) }

        let originals: [OriginalFile]?
        do { originals = try store.originals(for: bundle) } catch { throw ClientSwapError.io }

        var entries = files.map { SwapEntry(path: $0.path, data: $0.data, mode: $0.mode) }
        if oldMarker == nil {
            if let originals {
                // Stock copies exist, but a path they lack may already be patched in the bundle (#132): capturing it
                // would record patched bytes as stock.
                let toCapture = newPaths.filter { p in !originals.contains { $0.path == p } }
                if !toCapture.isEmpty, store.allRecords().contains(where: { r in
                       matchesBundle(r) && toCapture.contains(where: { p in r.files.contains { $0.path == p } }) }) { throw ClientSwapError.originalsUnknown }
                try capture(toCapture)
            } else if let held = heldVariant(preferring: sha) {
                // D2: the bundle already holds a stored variant and has no marker. Never capture patched files as stock.
                if held == sha { try writeMarkerOnly(newMarker); return }
            } else {
                try capture(newPaths)
            }
        } else if let originals {
            let old = ClientMarker.read(bundle).flatMap { store.record(sha256: $0.zipSHA256) }
            var toCapture = newPaths
            if let old { toCapture.removeAll { p in old.files.contains { $0.path == p } } }
            else {
                toCapture.removeAll { p in originals.contains { $0.path == p } }
                if !toCapture.isEmpty { throw ClientSwapError.originalsUnknown }
            }
            try capture(toCapture)
            // Paths the previous variant changed and the new one does not go back to stock.
            for o in originals where !newPaths.contains(o.path) { entries.append(SwapEntry(path: o.path, data: o.data, mode: o.mode)) }
        } else if let oldMarker {
            // Marker but no stock copies (adopted bundle, moved game, edited marker): only files the marker's variant
            // already replaced may be overwritten; anything else would lose its stock bytes for good.
            // The reverse also holds (#131): a path the old variant changed and the new one does not would stay patched.
            guard let old = store.record(sha256: oldMarker.zipSHA256),
                  newPaths.allSatisfy({ p in old.files.contains { $0.path == p } }),
                  old.files.allSatisfy({ f in newPaths.contains(f.path) }) else { throw ClientSwapError.originalsUnknown }
        }
        // A patch file deleted under a marker that already names this variant is recreated by the reinstall (#168).
        try perform(entries, marker: newMarker, fd: fd, allowMissing: oldMarker?.zipSHA256 == sha)
    }

    /// Put the stock files back and remove the marker. No marker means nothing to do.
    public func restoreOriginal() throws {
        try withLock { fd in try restoreLocked(fd: fd) }
    }

    private func restoreLocked(fd: Int32) throws {
        guard !isGameRunning() else { throw ClientSwapError.gameRunning }
        try recoverLocked(fd: fd)
        guard ClientMarker.read(bundle) != nil else { return }
        let originals: [OriginalFile]?
        do { originals = try store.originals(for: bundle) } catch { throw ClientSwapError.io }
        guard let originals else { throw ClientSwapError.originalsUnknown }
        try perform(originals.map { SwapEntry(path: $0.path, data: $0.data, mode: $0.mode) }, marker: nil, fd: fd)
    }

    /// Roll back an interrupted swap and sweep leftovers. Throws `.journalUnreadable` for a journal it cannot trust.
    public func recoverIfNeeded() throws {
        var st = stat()
        if lstat(contentsURL.path, &st) != 0 && errno == ENOENT { return } // no game files, nothing to recover
        try withLock { fd in try recoverLocked(fd: fd) }
    }

    /// Runs `body` with `Contents` open and exclusively locked, so two launchers never swap at once.
    /// The lock belongs to the open file, so it is released on any exit, including a crash.
    private func withLock<T>(_ body: (Int32) throws -> T) throws -> T {
        let fd = try openContents()
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw errno == EWOULDBLOCK ? ClientSwapError.busy : ClientSwapError.io }
        return try body(fd)
    }

    private func recoverLocked(fd: Int32) throws {
        let contents = contentsURL
        let journalURL = contents.appendingPathComponent(Self.journalName)
        var st = stat()
        if lstat(journalURL.path, &st) == 0 {
            guard !isGameRunning() else { throw ClientSwapError.gameRunning }
            guard let data = readRegularFile(journalURL, maxBytes: 1 << 20),
                  let journal = try? JSONDecoder().decode(Journal.self, from: data), journal.isValid
            else { throw ClientSwapError.journalUnreadable }
            try rollback(journal, fd: fd)
        } else if errno != ENOENT {
            throw ClientSwapError.journalUnreadable
        }
        sweep()
    }

    // MARK: internals

    static let journalName = ".sparklab-journal.json"
    private var contentsURL: URL { bundle.root.appendingPathComponent("Contents") }

    private struct SwapEntry { let path: String; let data: Data; let mode: UInt16 }

    private struct Journal: Codable {
        struct Entry: Codable { let path: String; let stage: String; let undo: String }
        var previousMarker: ClientMarker?
        var stageDir: String
        var undoDir: String
        var entries: [Entry]

        static func isDirName(_ s: String, prefix: String) -> Bool {
            s.hasPrefix(prefix) && UUID(uuidString: String(s.dropFirst(prefix.count))) != nil
        }
        static func isSlot(_ s: String, dir: String) -> Bool {
            guard s.hasPrefix(dir + "/") else { return false }
            let tail = s.dropFirst(dir.count + 1)
            return !tail.isEmpty && tail.count <= 6 && tail.allSatisfy(\.isASCII) && tail.allSatisfy(\.isNumber)
        }
        var isValid: Bool {
            guard Self.isDirName(stageDir, prefix: ".sparklab-stage-"), Self.isDirName(undoDir, prefix: ".sparklab-undo-") else { return false }
            return entries.allSatisfy { e in
                Self.isSlot(e.stage, dir: stageDir) && Self.isSlot(e.undo, dir: undoDir)
                    && (try? ClientPatch.relativePath("X.app/Contents/" + e.path)) == e.path
            }
        }
    }

    private struct AbandonSignal: Error {}

    private func openContents() throws -> Int32 {
        let fd = open(contentsURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ClientSwapError.io }
        return fd
    }

    /// Walks `path`'s folders from the `Contents` fd, each with `openat(O_NOFOLLOW)`, so a symlinked folder is refused and the
    /// returned fd is the very folder that was checked (#127). Returns an owned fd for the parent folder and the leaf name.
    /// When `requireFile` the leaf must be a regular file, not a link.
    private func openParent(_ fd: Int32, _ path: String, requireFile: Bool) throws -> (dir: Int32, leaf: String) {
        guard (try? ClientPatch.relativePath("X.app/Contents/" + path)) == path else { throw ClientSwapError.io }
        var parts = path.split(separator: "/").map(String.init)
        guard let leaf = parts.popLast() else { throw ClientSwapError.io }
        var cur = dup(fd)
        guard cur >= 0 else { throw ClientSwapError.io }
        for part in parts {
            let next = openat(cur, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(cur)
            guard next >= 0 else { throw ClientSwapError.io }
            cur = next
        }
        if requireFile {
            var st = stat()
            guard fstatat(cur, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0, (st.st_mode & S_IFMT) == S_IFREG else { close(cur); throw ClientSwapError.io }
        }
        return (cur, leaf)
    }

    /// Reads a regular file by name inside an open folder, never following a link.
    private func readLeaf(_ dir: Int32, _ leaf: String, maxBytes: Int) -> Data? {
        let f = openat(dir, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard f >= 0 else { return nil }
        defer { close(f) }
        var st = stat()
        guard fstat(f, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0, Int(st.st_size) <= maxBytes else { return nil }
        var out = Data(count: Int(st.st_size))
        let total = out.count
        var off = 0
        let ok = out.withUnsafeMutableBytes { buf -> Bool in
            while off < total {
                let n = read(f, buf.baseAddress! + off, total - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
        return ok ? out : nil
    }

    private func writeFile(_ fd: Int32, _ rel: String, _ data: Data, mode: UInt16) throws {
        let f = openat(fd, rel, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard f >= 0 else { throw ClientSwapError.io }
        var ok = fchmod(f, mode_t(mode)) == 0
        if ok {
            ok = data.withUnsafeBytes { buf in
                var off = 0
                while off < buf.count {
                    let n = write(f, buf.baseAddress! + off, buf.count - off)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return false }
                    off += n
                }
                return true
            }
        }
        ok = ok && fsync(f) == 0
        ok = (close(f) == 0) && ok
        guard ok else { unlinkat(fd, rel, 0); throw ClientSwapError.io }
    }

    private func capture(_ paths: [String]) throws {
        guard !paths.isEmpty else { return }
        do { try store.saveOriginals(from: bundle, paths: paths) } catch { throw ClientSwapError.io }
    }

    private func writeMarkerOnly(_ marker: ClientMarker) throws {
        do { try ClientMarker.write(marker, to: bundle) } catch { throw ClientSwapError.io }
    }

    private func matchesBundle(_ r: VariantRecord) -> Bool {
        !r.files.isEmpty && r.files.allSatisfy { f in
            guard (try? ClientPatch.relativePath("X.app/Contents/" + f.path)) == f.path,
                  let d = readRegularFile(contentsURL.appendingPathComponent(f.path), maxBytes: 256 << 20) else { return false }
            return sha256Hex(d) == f.sha256
        }
    }

    /// True when every file of the stored variant is byte-identical to the bundle's.
    public func markerIntact(sha256 sha: String) -> Bool {
        store.record(sha256: sha).map(matchesBundle) ?? false
    }

    /// A stored variant whose every file is byte-identical to the bundle's (target preferred).
    private func heldVariant(preferring sha: String) -> String? {
        let records = store.allRecords()
        if let r = records.first(where: { $0.zipSHA256 == sha }), matchesBundle(r) { return sha }
        return records.first(where: matchesBundle)?.zipSHA256
    }

    private func perform(_ entries: [SwapEntry], marker newMarker: ClientMarker?, fd: Int32, allowMissing: Bool = false) throws {
        // Walk every target once; these folder fds stay open, so the rename and the verify act on the folders that were checked.
        var parents: [(dir: Int32, leaf: String)] = []
        defer { for p in parents { close(p.dir) } }
        var missing: [(dir: Int32, leaf: String)] = []
        for e in entries {
            let p = try openParent(fd, e.path, requireFile: !allowMissing)
            parents.append(p)
            guard allowMissing else { continue }
            var st = stat()
            if fstatat(p.dir, p.leaf, &st, AT_SYMLINK_NOFOLLOW) == 0 { guard (st.st_mode & S_IFMT) == S_IFREG else { throw ClientSwapError.io } }
            else if errno == ENOENT { missing.append(p) }
            else { throw ClientSwapError.io }
        }
        // Every folder checked out: now give each deleted file an empty stand-in, so the swap below is an ordinary one
        // (the journal and rollback keep their format; a failed reinstall leaves the empty file, and the next Play repairs it).
        for p in missing {
            let f = openat(p.dir, p.leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard f >= 0 else { throw ClientSwapError.io }
            close(f)
        }
        let id = UUID().uuidString
        var journal = Journal(previousMarker: ClientMarker.read(bundle), stageDir: ".sparklab-stage-\(id)", undoDir: ".sparklab-undo-\(id)", entries: [])
        var journalWritten = false
        do {
            guard mkdirat(fd, journal.stageDir, 0o700) == 0, mkdirat(fd, journal.undoDir, 0o700) == 0 else { throw ClientSwapError.io }
            for (i, e) in entries.enumerated() {
                let stage = "\(journal.stageDir)/\(i)"
                try writeFile(fd, stage, e.data, mode: e.mode)
                journal.entries.append(.init(path: e.path, stage: stage, undo: "\(journal.undoDir)/\(i)"))
            }
            try writeJournal(journal, fd: fd)
            journalWritten = true
            afterStage?()
            var done = 0
            for (je, parent) in zip(journal.entries, parents) {
                // The game may start while files are moving (#126): check again before every file, roll back if it did.
                guard !isGameRunning() else { throw ClientSwapError.gameRunning }
                afterWalk?(je.path)
                guard renameat(parent.dir, parent.leaf, fd, je.undo) == 0 else { throw ClientSwapError.io }
                guard renameat(fd, je.stage, parent.dir, parent.leaf) == 0 else { throw ClientSwapError.io }
                done += 1
                if abandonAfterRenames == done { throw AbandonSignal() }
                if faultAfterRenames == done { throw ClientSwapError.io }
            }
            for (parent, e) in zip(parents, entries) {
                guard let now = readLeaf(parent.dir, parent.leaf, maxBytes: e.data.count), now == e.data
                else { throw ClientSwapError.verifyFailed }
            }
            if let newMarker { try writeMarkerOnly(newMarker) }
            else { do { try ClientMarker.remove(from: bundle) } catch { throw ClientSwapError.io } }
            if abandonAfterMarker { throw AbandonSignal() }
            unlinkat(fd, Self.journalName, 0)
            fsync(fd)
            try? FileManager.default.removeItem(at: contentsURL.appendingPathComponent(journal.stageDir))
            try? FileManager.default.removeItem(at: contentsURL.appendingPathComponent(journal.undoDir))
        } catch is AbandonSignal {
            throw ClientSwapError.io
        } catch {
            if journalWritten { try? rollback(journal, fd: fd, parents: parents) }
            else {
                try? FileManager.default.removeItem(at: contentsURL.appendingPathComponent(journal.stageDir))
                try? FileManager.default.removeItem(at: contentsURL.appendingPathComponent(journal.undoDir))
            }
            throw (error as? ClientSwapError) ?? ClientSwapError.io
        }
    }

    private func writeJournal(_ j: Journal, fd: Int32) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        do { try atomicWrite(try enc.encode(j), to: contentsURL.appendingPathComponent(Self.journalName), mode: 0o600) }
        catch { throw ClientSwapError.io }
        fsync(fd)
    }

    /// Undo files go back over their targets (reverse order), the previous marker is restored, then the journal and folders go.
    /// `parents` (the folder handles of an in-process swap, one per journal entry) are used when given; crash recovery walks again.
    private func rollback(_ j: Journal, fd: Int32, parents: [(dir: Int32, leaf: String)]? = nil) throws {
        for (i, e) in j.entries.enumerated().reversed() {
            var st = stat()
            guard fstatat(fd, e.undo, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let walked = parents == nil ? try openParent(fd, e.path, requireFile: false) : nil
            defer { if let walked { close(walked.dir) } }
            guard let parent = walked ?? parents?[i] else { throw ClientSwapError.io }
            guard renameat(fd, e.undo, parent.dir, parent.leaf) == 0 else { throw ClientSwapError.io }
        }
        if let m = j.previousMarker { try writeMarkerOnly(m) }
        else { do { try ClientMarker.remove(from: bundle) } catch { throw ClientSwapError.io } }
        unlinkat(fd, Self.journalName, 0)
        fsync(fd)
        try? FileManager.default.removeItem(at: contentsURL.appendingPathComponent(j.stageDir))
        try? FileManager.default.removeItem(at: contentsURL.appendingPathComponent(j.undoDir))
    }

    /// Without a journal (the caller holds the lock, so no swap is running): stage folders and temp files are junk, and so
    /// are undo folders named like ours (they hold the old files of a swap that already committed). Any other undo-named
    /// folder goes only when empty.
    private func sweep() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: contentsURL.path)) ?? [] {
            let url = contentsURL.appendingPathComponent(name)
            if name.hasPrefix(".sparklab-stage-") || name.hasPrefix(".sparklab-tmp-") || Journal.isDirName(name, prefix: ".sparklab-undo-") {
                try? fm.removeItem(at: url)
            } else if name.hasPrefix(".sparklab-undo-"), ((try? fm.contentsOfDirectory(atPath: url.path)) ?? ["x"]).isEmpty {
                try? fm.removeItem(at: url)
            }
        }
        // An interrupted marker write leaves its temp file next to the marker.
        let resources = contentsURL.appendingPathComponent("Resources")
        for name in (try? fm.contentsOfDirectory(atPath: resources.path)) ?? [] where name.hasPrefix(".sparklab-tmp-") {
            try? fm.removeItem(at: resources.appendingPathComponent(name))
        }
    }
}

/// Play's view of the swapper: recover, ask the planner, then install or restore.
public struct ClientSwapperAdapter: ClientSwapping {
    private let swapper: ClientSwapper
    public init(swapper: ClientSwapper) { self.swapper = swapper }

    public func prepare(for profile: Profile) throws -> ClientPrepareNote? {
        try swapper.recoverIfNeeded()
        let store = swapper.store
        let action = ClientPlanner.decide(binding: profile.clientBinding, versionURL: profile.config.versionURL,
                                          marker: ClientMarker.read(swapper.bundle), hasVariant: { store.record(sha256: $0) != nil })
        switch action {
        case .none:
            // A matching marker is verified against the files (#130); a changed file reinstalls the variant.
            if let m = ClientMarker.read(swapper.bundle), store.record(sha256: m.zipSHA256) != nil {
                try swapper.install(sha256: m.zipSHA256)
            }
            return nil
        case .missingVariant: return .missingVariant
        case .install(let sha):
            try swapper.install(sha256: sha)
            return nil
        case .restoreOriginal:
            do { try swapper.restoreOriginal() } catch ClientSwapError.originalsUnknown { return .originalsUnknown }
            return nil
        }
    }
}
