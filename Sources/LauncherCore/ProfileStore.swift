import Foundation
import Darwin

/// Payload-free on purpose: profile values are the user's server config (and 0.3.0 files may hold legacy secrets), so errors never carry values.
public enum ProfileStoreError: Error, Equatable, Sendable {
    case corruptStore
    case notFound(UUID)
    case duplicateName
    case emptyName
    case invalidConfig
    case io
}

/// JSON profile store: one `profiles.json` in an injectable directory.
///
/// The file may hold server details (and legacy secrets until the next write), so: dir 0700, file 0600 from creation (temp file
/// is created 0600, then renamed over the target), corrupt files are never
/// overwritten. No caching: every call reads the file. Single-process use.
public struct ProfileStore: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }
    /// Test seam (#71): returns true to make `save` fail after the temp file is written, before the rename.
    package var writeFailure: (@Sendable () -> Bool)?

    private var fileURL: URL { directory.appendingPathComponent("profiles.json") }

    public func list() throws -> [Profile] { try load() }

    public func get(_ id: UUID) throws -> Profile {
        guard let p = try load().first(where: { $0.id == id }) else { throw ProfileStoreError.notFound(id) }
        return p
    }

    public func create(name: String, config: CakeConfig) throws -> Profile {
        try checkConfig(config)
        var all = try load()
        let profile = Profile(name: try validated(name, in: all, excluding: nil), config: config)
        all.append(profile)
        try save(all)
        return profile
    }

    public func update(_ profile: Profile) throws {
        try checkConfig(profile.config)
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == profile.id }) else {
            throw ProfileStoreError.notFound(profile.id)
        }
        var updated = profile
        updated.name = try validated(profile.name, in: all, excluding: profile.id)
        all[index] = updated
        try save(all)
    }

    public func delete(_ id: UUID) throws {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == id }) else { throw ProfileStoreError.notFound(id) }
        all.remove(at: index)
        try save(all)
    }

    // MARK: private

    private func validated(_ name: String, in all: [Profile], excluding id: UUID?) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProfileStoreError.emptyName }
        let clash = all.contains { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        guard !clash else { throw ProfileStoreError.duplicateName }
        return trimmed
    }

    private func checkConfig(_ config: CakeConfig) throws {
        do { try config.validate() } catch { throw ProfileStoreError.invalidConfig }
    }

    /// lstat without following symlinks.
    private func lstatInfo(_ path: String) -> stat? {
        var st = stat()
        return lstat(path, &st) == 0 ? st : nil
    }

    private func load() throws -> [Profile] {
        guard let st = lstatInfo(fileURL.path) else { return [] }
        // Symlink, device, etc.: refuse. Never read through a link.
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else { throw ProfileStoreError.io }
        if (st.st_mode & 0o777) != 0o600, chmod(fileURL.path, 0o600) != 0 { throw ProfileStoreError.io }
        let data: Data
        do { data = try Data(contentsOf: fileURL) } catch { throw ProfileStoreError.io }
        let profiles: [Profile]
        do { profiles = try JSONDecoder().decode([Profile].self, from: data) }
        catch { throw ProfileStoreError.corruptStore }
        // Hand-edited duplicates or invalid configs: treat as corrupt, never guess.
        var ids = Set<UUID>(), names = Set<String>()
        for p in profiles {
            guard ids.insert(p.id).inserted,
                  names.insert(p.name.lowercased()).inserted,
                  (try? p.config.validate()) != nil else { throw ProfileStoreError.corruptStore }
        }
        return profiles
    }

    private func prepareDirectory() throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } catch { throw ProfileStoreError.io }
        // Pre-existing dir: must be a real dir we own; tighten to 0700.
        guard let st = lstatInfo(directory.path), (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid(),
              (st.st_mode & 0o777) == 0o700 || chmod(directory.path, 0o700) == 0
        else { throw ProfileStoreError.io }
    }

    private func save(_ profiles: [Profile]) throws {
        let fm = FileManager.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do { data = try encoder.encode(profiles) } catch { throw ProfileStoreError.io }
        try prepareDirectory()
        // Remove temp files left by a crash (they hold secrets).
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(".profiles-") {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
        let temp = directory.appendingPathComponent(".profiles-\(UUID().uuidString).tmp").path
        // 0600 at creation: no window where the secrets are readable by others.
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ProfileStoreError.io }
        var ok = fchmod(fd, 0o600) == 0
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
        if ok, writeFailure?() == true { ok = false }
        ok = (close(fd) == 0) && ok
        guard ok, rename(temp, fileURL.path) == 0 else {
            unlink(temp)
            throw ProfileStoreError.io
        }
    }
}
