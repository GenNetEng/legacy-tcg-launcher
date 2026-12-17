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
    /// Latest probe result per profile id. Absent = never probed or invalidated.
    public private(set) var statuses: [UUID: ServerStatus] = [:]

    private let store: ProfileStore
    private let settings: SettingsStore
    private let opener: AppOpening
    private let isGameRunning: @Sendable (GameBundle) -> Bool
    private let prober: ServerProbing
    private var pollTask: Task<Void, Never>?
    private var editProbes: [UUID: Task<Void, Never>] = [:]
    private let sleep: @Sendable (Duration) async throws -> Void
    public let pollInterval: Duration
    public nonisolated static let editDebounce: Duration = .milliseconds(600)
    /// Drafts not yet saved (invalid, or never valid). Persisted on the first valid edit.
    private var unsaved: Set<UUID> = []

    public init(directory: URL,
                opener: AppOpening = NSWorkspaceOpener(),
                isGameRunning: @escaping @Sendable (GameBundle) -> Bool = { BundleLocator.isRunning($0) },
                prober: ServerProbing = ServerProbe(transport: NetworkProbeTransport()),
                pollInterval: Duration = .seconds(30),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        store = ProfileStore(directory: directory)
        settings = SettingsStore(directory: directory)
        self.opener = opener
        self.isGameRunning = isGameRunning
        self.prober = prober
        self.pollInterval = pollInterval
        self.sleep = sleep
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

    // MARK: server status

    private struct ProbeKey: Equatable, Sendable { var versionURL: String; var hostname: String }

    private static func key(_ p: Profile) -> ProbeKey? {
        let url = p.config.versionURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = p.config.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty || host.isEmpty ? nil : ProbeKey(versionURL: url, hostname: host)
    }

    /// Probes every probeable profile concurrently and stores the results. A profile that changed or was
    /// deleted while its probe was in flight keeps no result from the old values. Cancellation applies nothing.
    public func refreshStatuses() async {
        let targets = profiles.compactMap { p in unsaved.contains(p.id) ? nil : Self.key(p).map { (p.id, $0) } }
        for (id, _) in targets where statuses[id] == nil { statuses[id] = ServerStatus(state: .checking) }
        let prober = self.prober
        // Results are applied as each probe finishes, so a slow server never delays the others.
        await withTaskGroup(of: (UUID, ProbeKey, ServerStatus).self) { group in
            for (id, key) in targets {
                group.addTask { (id, key, await prober.probe(versionURL: key.versionURL, hostname: key.hostname)) }
            }
            for await (id, key, status) in group {
                if Task.isCancelled { if statuses[id]?.state == .checking { statuses[id] = nil } }
                else { apply(status, to: id, key: key) }
            }
        }
    }

    private func apply(_ status: ServerStatus, to id: UUID, key: ProbeKey) {
        guard let p = profiles.first(where: { $0.id == id }), Self.key(p) == key else { return }
        statuses[id] = status
    }

    private func probeOne(_ id: UUID) async {
        guard !unsaved.contains(id), let p = profiles.first(where: { $0.id == id }), let key = Self.key(p) else { return }
        if statuses[id] == nil { statuses[id] = ServerStatus(state: .checking) }
        let status = await prober.probe(versionURL: key.versionURL, hostname: key.hostname)
        guard !Task.isCancelled else { if statuses[id]?.state == .checking { statuses[id] = nil }; return }
        apply(status, to: id, key: key)
    }

    /// Start (window active) or stop (inactive) the poll loop: probe now, then every `pollInterval`.
    public func setActive(_ active: Bool) {
        if active {
            guard pollTask == nil else { return }
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.refreshStatuses()
                    let sleep = self.sleep, interval = self.pollInterval
                    do { try await sleep(interval) } catch { return }
                }
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    /// Waits for debounced edit-triggered probes (for tests).
    public func waitForProbes() async {
        for task in Array(editProbes.values) { await task.value }
    }

    private func scheduleProbe(_ id: UUID) {
        editProbes[id]?.cancel()
        editProbes[id] = Task { [weak self] in
            guard let self else { return }
            let sleep = self.sleep
            do { try await sleep(Self.editDebounce) } catch { return }
            await self.probeOne(id)
        }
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
        statuses[id] = nil
        editProbes.removeValue(forKey: id)?.cancel()
        let next = ProfileOps.selectionAfterDeleting(id, from: profiles.map(\.id))
        profiles.removeAll { $0.id == id }
        selectedID = next
        revalidate()
    }

    /// Applies an edit in memory and autosaves when the result is valid.
    public func edit(_ id: UUID, _ change: (inout Profile) -> Void) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        let before = Self.key(profiles[i])
        change(&profiles[i])
        defer {
            let finalID = profiles[i].id
            let keyChanged = Self.key(profiles[i]) != before
            let moved = statuses[id]
            if finalID != id {
                // First save of a draft assigns a new id: carry the status and pending probe over.
                statuses[id] = nil
                editProbes.removeValue(forKey: id)?.cancel()
            }
            if keyChanged {
                // URL or host changed: the old result no longer describes this profile.
                statuses[finalID] = nil
                scheduleProbe(finalID)
            } else if finalID != id {
                // An in-flight probe for the old id is dropped, so a carried "checking" would stick.
                statuses[finalID] = moved?.state == .checking ? nil : moved
                if statuses[finalID] == nil { scheduleProbe(finalID) }
            }
        }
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
