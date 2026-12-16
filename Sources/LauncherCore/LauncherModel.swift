import Foundation
import Observation

/// State and actions behind the window. UI-framework free so CoreChecks can drive it.
@MainActor @Observable
public final class LauncherModel {
    public private(set) var profiles: [Profile] = []
    public var selectedID: UUID?
    public private(set) var issues: [ProfileField: FieldIssue] = [:]
    public private(set) var status = StatusMessages.idle
    public private(set) var banner: String?
    public private(set) var bundle: GameBundle?
    public private(set) var bundleError: BundleError?
    public private(set) var bundleURL: URL
    public private(set) var gameRunning = false
    public private(set) var isLaunching = false
    /// Last profile applied this session (in memory only).
    public private(set) var lastAppliedID: UUID?

    private let store: ProfileStore
    private let settings: SettingsStore
    private let opener: AppOpening
    private let isGameRunning: @Sendable (GameBundle) -> Bool
    /// Drafts not yet saved (invalid, or never valid). Persisted on the first valid edit.
    private var unsaved: Set<UUID> = []

    public init(directory: URL,
                opener: AppOpening = NSWorkspaceOpener(),
                isGameRunning: @escaping @Sendable (GameBundle) -> Bool = { BundleLocator.isRunning($0) }) {
        store = ProfileStore(directory: directory)
        settings = SettingsStore(directory: directory)
        self.opener = opener
        self.isGameRunning = isGameRunning
        bundleURL = settings.bundleURL
    }

    public var selectedProfile: Profile? { profiles.first { $0.id == selectedID } }

    public var playBlocker: PlayBlocker? {
        let base = PlayGate.blocker(bundle: bundle, profile: selectedProfile, gameRunning: gameRunning)
        // Name problems (blank/duplicate) also block Play: the in-memory profile differs from what is saved.
        if base == nil || base == .gameRunning, !issues.isEmpty, bundle != nil, selectedProfile != nil { return .invalidProfile }
        return base
    }

    // MARK: lifecycle

    public func load() {
        do { profiles = try store.list(); banner = nil }
        catch ProfileStoreError.corruptStore { profiles = []; banner = StatusMessages.corruptStoreBanner }
        catch { profiles = []; status = StatusMessages.store(error as? ProfileStoreError ?? .io) }
        selectedID = profiles.first?.id
        revalidate()
        applyBundle()
    }

    public func refreshRunning() {
        guard let bundle else { gameRunning = false; return }
        let now = isGameRunning(bundle)
        guard now != gameRunning else { return }
        gameRunning = now
        if now { status = StatusMessages.gameRunning }
        else if status == StatusMessages.gameRunning { status = StatusMessages.idle }
    }

    // MARK: bundle

    public func setBundleURL(_ url: URL) {
        bundleURL = url
        let saveFailed = (try? settings.setBundleURL(url)) == nil
        applyBundle()
        if saveFailed { status = Status(text: "Couldn't save the bundle path (I/O error).", kind: .error) }
    }

    private func applyBundle() {
        do {
            bundle = try BundleLocator.validate(bundleURL); bundleError = nil
            if status.kind == .error, status.text.hasPrefix("Bundle") || status.text.hasPrefix("Not a PTCGO")
                || status.text.hasPrefix("cake.cfg") || status.text.hasPrefix("No executable") { status = StatusMessages.idle }
            refreshRunning()
        } catch let e as BundleError {
            bundle = nil; bundleError = e; gameRunning = false; status = StatusMessages.bundle(e)
        } catch { bundle = nil; bundleError = .notFound; status = StatusMessages.bundle(.notFound) }
    }

    // MARK: profiles

    public func select(_ id: UUID?) {
        selectedID = id
        revalidate()
    }

    public func addProfile() {
        let blank = CakeConfig(hostname: "", versionURL: "", assetURL: "", iosAppSecret: "",
                               androidAppSecret: "", windowsAppSecret: "", macAppSecret: "")
        let p = Profile(name: ProfileOps.newName(existing: profiles.map(\.name)), config: blank)
        profiles.append(p)
        unsaved.insert(p.id)
        selectedID = p.id
        revalidate()
    }

    public func duplicateSelected() {
        guard let src = selectedProfile else { return }
        do {
            let made = try store.create(name: ProfileOps.copyName(of: src.name, existing: profiles.map(\.name)),
                                        config: src.config)
            profiles.append(made)
            selectedID = made.id
            revalidate()
        } catch { report(error) }
    }

    public func deleteSelected() {
        guard let id = selectedID else { return }
        if !unsaved.contains(id) {
            do { try store.delete(id) } catch { report(error); return }
        }
        unsaved.remove(id)
        let next = ProfileOps.selectionAfterDeleting(id, from: profiles.map(\.id))
        profiles.removeAll { $0.id == id }
        selectedID = next
        revalidate()
    }

    /// Applies an edit in memory and autosaves when the result is valid.
    public func edit(_ id: UUID, _ change: (inout Profile) -> Void) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        change(&profiles[i])
        let p = profiles[i]
        revalidate()
        guard validNow(p) else { return }
        do {
            if unsaved.contains(id) {
                let made = try store.create(name: p.name, config: p.config)
                profiles[i].id = made.id
                unsaved.remove(id)
                if selectedID == id { selectedID = made.id }
            } else {
                try store.update(p)
            }
        } catch { report(error) }
    }

    private func validNow(_ p: Profile) -> Bool {
        ProfileValidation.issues(name: p.name, config: p.config,
                                 otherNames: profiles.filter { $0.id != p.id }.map(\.name)).isEmpty
    }

    private func revalidate() {
        guard let p = selectedProfile else { issues = [:]; return }
        issues = ProfileValidation.issues(name: p.name, config: p.config,
                                          otherNames: profiles.filter { $0.id != p.id }.map(\.name))
    }

    private func report(_ error: Error) {
        let e = error as? ProfileStoreError ?? .io
        if e == .corruptStore { banner = StatusMessages.corruptStoreBanner }
        status = StatusMessages.store(e)
    }

    // MARK: play

    public func play() async {
        if let blocker = playBlocker {
            switch blocker {
            case .gameRunning: status = StatusMessages.gameRunning
            case .noBundle: if let e = bundleError { status = StatusMessages.bundle(e) }
            case .invalidProfile: status = Status(text: "Fix the highlighted fields first.", kind: .error)
            case .noProfile: break
            }
            return
        }
        guard let bundle, let profile = selectedProfile else { return }
        isLaunching = true
        status = Status(text: "Applying…", kind: .info)
        let running = isGameRunning
        let launcher = GameLauncher(bundle: bundle,
                                    writer: CfgWriter(bundle: bundle, isGameRunning: { running(bundle) }),
                                    opener: opener)
        do {
            _ = try await launcher.play(profile)
            lastAppliedID = profile.id
            status = StatusMessages.launched(profile.name)
        } catch let e as LaunchError {
            status = StatusMessages.launch(e)
        } catch {
            status = Status(text: "Launch failed.", kind: .error)
        }
        isLaunching = false
    }
}
