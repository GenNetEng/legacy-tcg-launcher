import Foundation

/// Payload-free on purpose: profiles hold secrets, so errors never carry values.
public enum ProfileStoreError: Error, Equatable, Sendable {
    case corruptStore
    case notFound(UUID)
    case duplicateName
    case emptyName
    case io
}

/// JSON profile store: one `profiles.json` in an injectable directory.
///
/// Secrets live in the file, so: dir 0700, file 0600 from creation (temp file
/// is created 0600, then renamed over the target), corrupt files are never
/// overwritten. No caching: every call reads the file. Single-process use.
public struct ProfileStore: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    private var fileURL: URL { directory.appendingPathComponent("profiles.json") }

    public func list() throws -> [Profile] { try load() }

    public func get(_ id: UUID) throws -> Profile {
        guard let p = try load().first(where: { $0.id == id }) else { throw ProfileStoreError.notFound(id) }
        return p
    }

    public func create(name: String, config: CakeConfig) throws -> Profile {
        var all = try load()
        let profile = Profile(name: try validated(name, in: all, excluding: nil), config: config)
        all.append(profile)
        try save(all)
        return profile
    }

    public func update(_ profile: Profile) throws {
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

    private func load() throws -> [Profile] {
        let data: Data
        do { data = try Data(contentsOf: fileURL) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return [] }
        catch { throw ProfileStoreError.io }
        do { return try JSONDecoder().decode([Profile].self, from: data) }
        catch { throw ProfileStoreError.corruptStore }
    }

    private func save(_ profiles: [Profile]) throws {
        let fm = FileManager.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do { data = try encoder.encode(profiles) } catch { throw ProfileStoreError.io }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } catch { throw ProfileStoreError.io }
        let temp = directory.appendingPathComponent(".profiles-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw ProfileStoreError.io
        }
        guard rename(temp.path, fileURL.path) == 0 else {
            try? fm.removeItem(at: temp)
            throw ProfileStoreError.io
        }
    }
}
