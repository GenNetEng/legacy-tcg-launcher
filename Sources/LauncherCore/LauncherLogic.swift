import Foundation

/// Editable fields of a profile, in display order.
public enum ProfileField: String, CaseIterable, Sendable {
    case name, hostname, versionURL, assetURL

    /// Label shown in the editor: the cake.cfg key name.
    public var displayName: String {
        switch self {
        case .name: "Name"
        default: rawValue
        }
    }
}

public enum FieldIssue: Equatable, Sendable {
    case required, singleLine, duplicateName

    public var message: String {
        switch self {
        case .required: "Required."
        case .singleLine: "Must be a single line."
        case .duplicateName: "Another profile already uses this name."
        }
    }
}

/// Pure validation of what the editor holds. Values are otherwise opaque.
public enum ProfileValidation {
    public static func issues(name: String, config: CakeConfig, otherNames: [String]) -> [ProfileField: FieldIssue] {
        var out: [ProfileField: FieldIssue] = [:]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { out[.name] = .required }
        else if hasBreak(name) { out[.name] = .singleLine }
        else if otherNames.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            out[.name] = .duplicateName
        }
        let values: [(ProfileField, String)] = [
            (.hostname, config.hostname), (.versionURL, config.versionURL), (.assetURL, config.assetURL),
        ]
        for (field, value) in values {
            if value.isEmpty { out[field] = .required }
            else if hasBreak(value) { out[field] = .singleLine }
        }
        return out
    }

    private static func hasBreak(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
    }
}

/// Why Play is disabled. `nil` from `PlayGate.blocker` means it is enabled.
public enum PlayBlocker: Equatable, Sendable {
    case noBundle, noProfile, invalidProfile, gameRunning, editing
}

public enum PlayGate {
    public static func blocker(bundle: GameBundle?, profile: Profile?, gameRunning: Bool) -> PlayBlocker? {
        guard bundle != nil else { return .noBundle }
        guard let profile else { return .noProfile }
        guard (try? profile.config.validate()) != nil else { return .invalidProfile }
        if gameRunning { return .gameRunning }
        return nil
    }
}

public enum ProfileOps {
    public static func newName(existing: [String]) -> String { unique("New profile", existing) }

    public static func copyName(of name: String, existing: [String]) -> String { unique("\(name) copy", existing) }

    /// Neighbour to select after removing `id`: same index, else the previous one.
    public static func selectionAfterDeleting(_ id: UUID, from ids: [UUID]) -> UUID? {
        guard let i = ids.firstIndex(of: id) else { return ids.first }
        var rest = ids; rest.remove(at: i)
        if rest.isEmpty { return nil }
        return rest[min(i, rest.count - 1)]
    }

    /// `base`, or `base 2`, `base 3`… when taken (case-insensitive).
    public static func uniqueName(_ base: String, existing: [String]) -> String { unique(base, existing) }

    private static func unique(_ base: String, _ existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }
}

/// One line for the status bar. `offersAppManagementSettings` adds the Settings button.
public struct Status: Equatable, Sendable {
    public enum Kind: Sendable { case info, error }
    public var text: String
    public var kind: Kind
    public var offersAppManagementSettings = false
}

public enum StatusMessages {
    public static let hint = "First launch after a server switch re-downloads game data."
    public static let idle = Status(text: "Ready. \(hint)", kind: .info)
    public static let gameRunning = Status(text: "Game is running. Quit it to switch profiles.", kind: .info)

    public static let clientRecoveryFailed = Status(text: "An interrupted game client change couldn't be undone. Reinstall the game to get its stock files back.", kind: .error)

    public static func launched(_ name: String) -> Status {
        Status(text: "Launched \(name). \(hint)", kind: .info)
    }

    public static func launch(_ error: LaunchError) -> Status {
        switch error {
        case .applyFailed(.gameRunning):
            return gameRunning
        case .applyFailed(.appManagementDenied):
            return Status(text: "Can't modify the game: allow App Management for this app.",
                          kind: .error, offersAppManagementSettings: true)
        case .applyFailed(.io):
            return Status(text: "Couldn't write cake.cfg (I/O error).", kind: .error)
        case .invalidProfile(let e):
            return Status(text: "Profile is invalid: \(describe(e)).", kind: .error)
        case .launchFailed(let detail):
            return Status(text: "Launch failed: \(detail)", kind: .error)
        case .clientSwapFailed(let e):
            switch e {
            case .gameRunning: return gameRunning
            case .io: return Status(text: "Couldn't switch the game client. Nothing was launched.", kind: .error)
            case .verifyFailed:
                return Status(text: "The client patch failed its safety check, so no game files were changed. Nothing was launched.", kind: .error)
            case .missingVariant:
                return Status(text: "This profile's client patch isn't saved on this Mac. Apply the server patch again. Nothing was launched.", kind: .error)
            case .originalsUnknown:
                return Status(text: "The original game files weren't saved, so the client patch can't be undone here. Reinstall the game to get them. Nothing was launched.", kind: .error)
            case .journalUnreadable:
                return Status(text: "An interrupted client change couldn't be read. Reinstall the game to get the stock files back. Nothing was launched.", kind: .error)
            }
        }
    }

    public static func launched(_ name: String, note: ClientPrepareNote?) -> Status {
        let base = launched(name)
        switch note {
        case nil: return base
        case .missingVariant?:
            return Status(text: "\(base.text) This profile's server patch isn't saved on this Mac, so the game client was left as it is.", kind: .info)
        case .originalsUnknown?:
            return Status(text: "\(base.text) The game still has a patched client; reinstall the game to get the stock files back.", kind: .info)
        }
    }

    public static func bundle(_ error: BundleError) -> Status {
        let text: String
        switch error {
        case .notFound: text = "Bundle not found. Choose your game app."
        case .notADirectory: text = "Bundle path is not an app folder."
        case .missingConfig: text = "Not a PTCGO app: missing Contents/Resources/cake.cfg."
        case .configNotRegularFile: text = "cake.cfg is not a regular file."
        case .missingExecutable: text = "No executable in Contents/MacOS."
        }
        return Status(text: text, kind: .error)
    }

    public static let corruptStoreBanner =
        "Profiles file is unreadable and was left untouched. Fix or remove ~/Library/Application Support/PTCGOLauncher/profiles.json."

    public static func store(_ error: ProfileStoreError) -> Status {
        switch error {
        case .corruptStore: Status(text: "Profiles file is unreadable; changes are not saved.", kind: .error)
        case .duplicateName: Status(text: "Another profile already uses this name.", kind: .error)
        case .emptyName: Status(text: "Profile name is required.", kind: .error)
        case .invalidConfig: Status(text: "Profile has invalid values.", kind: .error)
        case .notFound: Status(text: "Profile no longer exists.", kind: .error)
        case .io: Status(text: "Couldn't save profiles (I/O error).", kind: .error)
        }
    }

    private static func describe(_ e: CakeConfigError) -> String {
        switch e {
        case .emptyValue(let k), .invalidValue(let k), .missingKey(let k), .duplicateKey(let k), .unknownKey(let k): k
        case .malformedLine: "malformed line"
        }
    }
}

/// Outcome of `SettingsStore.addListingURL`.
public enum ListingAddResult: Equatable, Sendable {
    case added, duplicate, tooMany
    /// Valid, but `settings.json` could not be written.
    case saveFailed
    case invalid(ProfileFetchError)
}

/// Launcher settings: the global bundle path and the saved listing URLs. Not secret; corrupt file falls back to defaults.
public struct SettingsStore: Sendable {
    public static let maxListings = 20
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    /// Each key decodes on its own: a wrongly typed or future-shaped value costs only that key, never the other.
    private struct Stored: Codable {
        var bundlePath: String?
        var listingURLs: [String]?
        var checkForUpdates: Bool?
        var dismissedUpdateVersion: String?

        init(bundlePath: String?, listingURLs: [String]?) {
            self.bundlePath = bundlePath
            self.listingURLs = listingURLs
        }

        private enum Keys: String, CodingKey { case bundlePath, listingURLs, checkForUpdates, dismissedUpdateVersion }
        private struct Skip: Decodable {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            bundlePath = try? c.decodeIfPresent(String.self, forKey: .bundlePath)
            checkForUpdates = try? c.decodeIfPresent(Bool.self, forKey: .checkForUpdates)
            dismissedUpdateVersion = try? c.decodeIfPresent(String.self, forKey: .dismissedUpdateVersion)
            if var list = try? c.nestedUnkeyedContainer(forKey: .listingURLs) {
                var urls: [String] = []
                while !list.isAtEnd {
                    if let s = try? list.decode(String.self) { urls.append(s) } else { _ = try? list.decode(Skip.self) }
                }
                listingURLs = urls
            }
        }
    }
    private var fileURL: URL { directory.appendingPathComponent("settings.json") }

    private func read() -> Stored {
        guard let data = try? Data(contentsOf: fileURL), let s = try? JSONDecoder().decode(Stored.self, from: data) else {
            return Stored(bundlePath: nil, listingURLs: nil)
        }
        return s
    }

    private func write(_ stored: Stored) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(stored)
        try data.write(to: fileURL, options: .atomic)
    }

    public var bundleURL: URL {
        guard let p = read().bundlePath, !p.isEmpty else { return BundleLocator.defaultURL }
        return URL(fileURLWithPath: p)
    }

    /// The stored file for a write: values that fail the URL rules are dropped here, so they stop counting toward the cap (#83).
    private func readForWrite() -> Stored {
        var stored = read()
        if let urls = stored.listingURLs { stored.listingURLs = urls.filter(Self.isValidListingURL) }
        return stored
    }

    private static func isValidListingURL(_ text: String) -> Bool {
        if case .success = ProfileFetcher.validateURL(text) { return true } else { return false }
    }

    public func setBundleURL(_ url: URL) throws {
        var stored = readForWrite()
        stored.bundlePath = url.path
        try write(stored)
    }

    /// Whether the launcher checks for a new release at launch. On unless turned off.
    public var checkForUpdates: Bool { read().checkForUpdates ?? true }

    /// Returns false only when the file could not be written.
    @discardableResult
    public func setCheckForUpdates(_ on: Bool) -> Bool {
        var stored = readForWrite()
        stored.checkForUpdates = on
        do { try write(stored) } catch { return false }
        return true
    }

    /// The release version whose banner the user dismissed. A stored value that is not a valid version reads as nil.
    public var dismissedUpdateVersion: String? {
        read().dismissedUpdateVersion.flatMap { SemVer.parse($0)?.description }
    }

    /// Stores or (nil) clears the dismissed version. A value that is not a valid version is refused. False on refusal or write failure.
    @discardableResult
    public func setDismissedUpdateVersion(_ version: String?) -> Bool {
        var stored = readForWrite()
        if let version {
            guard let parsed = SemVer.parse(version) else { return false }
            stored.dismissedUpdateVersion = parsed.description
        } else {
            stored.dismissedUpdateVersion = nil
        }
        do { try write(stored) } catch { return false }
        return true
    }

    /// Saved listing URLs in the order added. A stored value that no longer passes the URL rules is hidden on read and dropped on the next write.
    public var listingURLs: [String] {
        (read().listingURLs ?? []).filter(Self.isValidListingURL)
    }

    /// Validates with the same rules as a fetch (https, loopback http, no userinfo), trims, ignores duplicates, caps at 20.
    @discardableResult
    public func addListingURL(_ text: String) -> ListingAddResult {
        let url: URL
        switch ProfileFetcher.validateURL(text) {
        case .success(let u): url = u
        case .failure(let e): return .invalid(e)
        }
        let value = url.absoluteString
        var stored = readForWrite()
        var urls = stored.listingURLs ?? []
        guard !urls.contains(value) else { return .duplicate }
        guard urls.count < Self.maxListings else { return .tooMany }
        urls.append(value)
        stored.listingURLs = urls
        do { try write(stored) } catch { return .saveFailed }
        return .added
    }

    /// Returns false only when the file could not be written; the listing is then still stored. An unknown URL is not a failure.
    @discardableResult
    public func removeListingURL(_ text: String) -> Bool {
        var stored = readForWrite()
        guard var urls = stored.listingURLs, let i = urls.firstIndex(of: text) else { return true }
        urls.remove(at: i)
        stored.listingURLs = urls
        do { try write(stored) } catch { return false }
        return true
    }
}
