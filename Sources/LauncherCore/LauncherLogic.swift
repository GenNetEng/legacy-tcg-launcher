import Foundation

/// Editable fields of a profile, in display order.
public enum ProfileField: String, CaseIterable, Sendable {
    case name, hostname, versionURL, assetURL
    case iosAppSecret, androidAppSecret, windowsAppSecret, macAppSecret

    /// Label shown in the editor: the cake.cfg key name.
    public var displayName: String {
        switch self {
        case .name: "Name"
        case .iosAppSecret: "IOSAppSecret"
        case .androidAppSecret: "AndroidAppSecret"
        case .windowsAppSecret: "WindowsAppSecret"
        case .macAppSecret: "MacAppSecret"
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
            (.iosAppSecret, config.iosAppSecret), (.androidAppSecret, config.androidAppSecret),
            (.windowsAppSecret, config.windowsAppSecret), (.macAppSecret, config.macAppSecret),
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

/// Launcher settings (just the global bundle path). Not secret; corrupt file falls back to the default.
public struct SettingsStore: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    private struct Stored: Codable { var bundlePath: String? }
    private var fileURL: URL { directory.appendingPathComponent("settings.json") }

    public var bundleURL: URL {
        guard let data = try? Data(contentsOf: fileURL),
              let s = try? JSONDecoder().decode(Stored.self, from: data),
              let p = s.bundlePath, !p.isEmpty else { return BundleLocator.defaultURL }
        return URL(fileURLWithPath: p)
    }

    public func setBundleURL(_ url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(Stored(bundlePath: url.path))
        try data.write(to: fileURL, options: .atomic)
    }
}
