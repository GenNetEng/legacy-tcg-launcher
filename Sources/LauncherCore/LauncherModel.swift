import Foundation
import Observation

/// State and actions behind the window. UI-framework free so CoreChecks can drive it.
@MainActor @Observable
public final class LauncherModel {
    public private(set) var profiles: [Profile] = []
    public private(set) var selectedID: UUID?
    public private(set) var issues: [ProfileField: FieldIssue] = [:]
    public private(set) var status = StatusMessages.idle {
        // Any assignment other than `setBundleStatus` means the current text no longer comes from a bundle error (#60).
        didSet { statusIsBundleError = false }
    }
    /// True while `status` is the message for `bundleError`. Typed, so no text matching decides what gets cleared.
    private var statusIsBundleError = false
    public private(set) var banner: String?
    public private(set) var bundle: GameBundle?
    public private(set) var bundleError: BundleError?
    /// Build number of the installed game, nil when unknown. Re-read on bundle change and each status refresh.
    public private(set) var installedBuild: Int?
    public private(set) var bundleURL: URL
    public private(set) var gameRunning = false
    public private(set) var isLaunching = false
    /// Last profile applied this session (in memory only).
    public private(set) var lastAppliedID: UUID?
    /// Latest probe result per profile id. Absent = never probed or invalidated.
    public private(set) var statuses: [UUID: ServerStatus] = [:]
    /// When each status was stored (injectable clock).
    public private(set) var checkedAt: [UUID: Date] = [:]
    /// Working copy while the Edit tab is unlocked. nil = not editing.
    public private(set) var draft: Profile?
    public var isEditing: Bool { draft != nil }
    /// Saved listing URLs (Directory view), in the order added.
    public private(set) var listingURLs: [String] = []
    /// State of the Directory view: the open listing, its entries and their status.
    public let listings: ListingBrowser
    /// A newer release of the launcher, once one is known (automatic or manual check). Never blocks Play.
    public private(set) var availableUpdate: AvailableUpdate?
    /// Result of the last manual check, for the alert. Automatic checks never set it.
    public private(set) var manualUpdateResult: UpdateResult?
    public var isCheckingForUpdates: Bool { inFlightUpdate != nil }
    /// The update to show in the banner: a known newer release the user has not put off with Later this session.
    public var bannerUpdate: AvailableUpdate? {
        guard let u = availableUpdate else { return nil }
        // Hidden when this release was put off with Later (this session only).
        if let d = dismissedUpdate.flatMap(SemVer.parse), let v = SemVer.parse(u.version), v <= d { return nil }
        return u
    }

    private let store: ProfileStore
    private let settings: SettingsStore
    private let opener: AppOpening
    private let isGameRunning: @Sendable (GameBundle) -> Bool
    private let prober: ServerProbing
    private let clientStore: ClientVariantStore
    /// Test seam (#146): adjust the swapper the model builds, for example to inject a fault.
    package var swapperHook: (@Sendable (inout ClientSwapper) -> Void)?
    private let patchService: ClientPatchService
    private let updateChecker: UpdateChecker
    private let installedVersion: String?
    private var dismissedUpdate: String?
    /// The one automatic update check, started the first time the window is active. No timer.
    private var launchUpdateTask: Task<Void, Never>?
    private var inFlightUpdate: Task<UpdateResult, Never>?
    /// The one automatic probe of every profile, done the first time the window is active. No timer.
    private var launchProbeTask: Task<Void, Never>?
    /// Test seams (#53, #60): the launch probe task, and a way to set an arbitrary status.
    package var launchProbeTaskForChecks: Task<Void, Never>? { launchProbeTask }
    package func setErrorStatusForChecks(_ text: String) { status = Status(text: text, kind: .error) }
    private var probeTasks: [UUID: Task<Void, Never>] = [:]
    private var probeTokens: [UUID: UUID] = [:]
    /// False while the window is inactive; edit-triggered probes wait until it is active again.
    private var isActive = true
    private var refreshGeneration = 0
    /// Refresh runs that have not been cancelled, by generation. A cancelled run still drains its probes but no longer counts.
    private var liveRefreshes: [Int: RefreshFlag] = [:]
    /// Bumped when a run is cancelled, so views reading `isRefreshing` update.
    private var refreshEpoch = 0
    /// True while a refresh that has not been cancelled is running (drives the Refresh button).
    public var isRefreshing: Bool { _ = refreshEpoch; return liveRefreshes.values.contains { !$0.isCancelled } }
    /// Selection to restore when a new-profile draft is cancelled.
    private var returnSelection: UUID?
    /// Name a new draft started with; if it is still that at first save, the server's name may replace it.
    private var pristineName: String?
    /// Saved profiles whose default name may still be replaced by the server's name (once).
    private var suggestable: Set<UUID> = []
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date
    /// Drafts not yet saved (invalid, or never valid). Persisted on the first valid edit.
    private var unsaved: Set<UUID> = []

    public init(directory: URL,
                opener: AppOpening = NSWorkspaceOpener(),
                isGameRunning: @escaping @Sendable (GameBundle) -> Bool = { BundleLocator.isRunning($0) },
                prober: ServerProbing = ServerProbe(transport: NetworkProbeTransport()),
                listingTransport: ProbeTransport = NetworkProbeTransport(),
                clientDirectory: URL? = nil,
                updateTransport: UpdateTransport = NetworkProbeTransport(),
                installedVersion: String? = AppVersion.current(info: Bundle.main.infoDictionary),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
        store = ProfileStore(directory: directory)
        clientStore = ClientVariantStore(directory: clientDirectory ?? directory.appendingPathComponent("clients"))
        patchService = ClientPatchService(store: clientStore, profiles: store, fetcher: PatchFetcher(transport: listingTransport))
        settings = SettingsStore(directory: directory)
        self.opener = opener
        self.isGameRunning = isGameRunning
        self.prober = prober
        self.sleep = sleep
        updateChecker = UpdateChecker(transport: updateTransport)
        self.installedVersion = installedVersion
        bundleURL = settings.bundleURL
        listingURLs = settings.listingURLs
        listings = ListingBrowser(fetcher: ListingFetcher(transport: listingTransport), prober: prober)
    }

    public var selectedProfile: Profile? { profiles.first { $0.id == selectedID } }

    public var playBlocker: PlayBlocker? {
        if isEditing { return .editing }
        let base = PlayGate.blocker(bundle: bundle, profile: selectedProfile, gameRunning: gameRunning)
        // Name problems (blank/duplicate) also block Play: the in-memory profile differs from what is saved.
        if base == nil || base == .gameRunning, !issues.isEmpty, bundle != nil, selectedProfile != nil { return .invalidProfile }
        return base
    }

    // MARK: lifecycle

    public func load() {
        draft = nil; unsaved = []; returnSelection = nil; pristineName = nil; suggestable = []
        do { profiles = try store.list(); banner = nil }
        catch ProfileStoreError.corruptStore { profiles = []; banner = StatusMessages.corruptStoreBanner }
        catch { profiles = []; status = StatusMessages.store(error as? ProfileStoreError ?? .io) }
        selectedID = profiles.first?.id
        revalidate()
        applyBundle()
        recoverClient()
    }

    /// Roll back a client swap that was interrupted (crash, power loss). Never while the game is running.
    private func recoverClient() {
        guard let bundle, !gameRunning else { return }
        do { try ClientSwapper(bundle: bundle, store: clientStore, isGameRunning: { [isGameRunning] in isGameRunning(bundle) }).recoverIfNeeded() }
        catch ClientSwapError.busy { status = StatusMessages.clientBusy }
        catch { status = StatusMessages.clientRecoveryFailed }
        readInstalledBuild()
    }

    /// Binds an owner-approved server patch to a profile and replaces the cached copy so Play never uses a stale one.
    @discardableResult
    public func approvePatch(_ offer: PatchOffer, for id: UUID) -> Bool {
        do {
            let updated = try patchService.approve(offer, for: id)
            if let i = profiles.firstIndex(where: { $0.id == id }) { profiles[i] = updated }
            return true
        } catch {
            status = Status(text: "Couldn't save the server patch approval.", kind: .error)
            return false
        }
    }

    // MARK: client patching (U1 to U4)

    /// The offer the consent dialog is showing. Holding one stores and binds nothing.
    public private(set) var pendingOffer: PatchOffer?
    public private(set) var isFetchingOffer = false
    public private(set) var isPatching = false
    /// Last swap failure, shown on the card until the next attempt or `dismissPatchError`.
    public private(set) var patchError: ClientSwapError?
    private var stalenessByProfile: [UUID: PatchStaleness] = [:]
    /// Profiles already checked this session: the check downloads the patch zip, so it runs once unless forced.
    private var stalenessChecked: Set<UUID> = []
    private var patchFailedOnRestore = false

    public var patchStaleness: PatchStaleness? { selectedID.flatMap { stalenessByProfile[$0] } }

    /// The card the Play tab shows for the selected profile.
    public var patchCard: ClientPatchCard {
        let profile = selectedProfile
        let st = profile.flatMap { statuses[$0.id] }
        let origin = profile.flatMap { ClientPlanner.origin(of: $0.config.versionURL) }
        let binding = profile?.clientBinding.flatMap { origin != nil && $0.serverHost.lowercased() == origin ? $0 : nil }
        return ClientPatchCard(comparison: ClientVersion.compare(server: st?.serverClientBuild, installed: installedBuild),
                               patchPublished: st?.patchPublished ?? false, binding: binding,
                               marker: bundle.flatMap { ClientMarker.read($0) }, staleness: patchStaleness,
                               swapError: patchError, busy: isPatching, failedWhileRestoring: patchFailedOnRestore)
    }

    /// Files a restore would put back: the selected profile's stored patch; nil when its record is unknown (the sheet then shows no number).
    public var restoreFileCount: Int? {
        selectedProfile?.clientBinding.flatMap { clientStore.record(sha256: $0.zipSHA256)?.files.count }
    }

    public func dismissPatchError() { patchError = nil; patchFailedOnRestore = false }

    /// Try again after a failure: a failed restore restores again; a failed apply fetches a fresh offer for consent.
    public func retryPatch() async {
        if patchFailedOnRestore { await restoreOriginalClient() } else { await requestPatchOffer() }
    }
    public func cancelPatch() { pendingOffer = nil }

    /// Fetches and verifies the server's patch. No side effects: nothing is stored, bound or written.
    public func requestPatchOffer() async {
        guard let profile = selectedProfile, !isPatching, !isFetchingOffer, !isLaunching else { return }
        patchError = nil; patchFailedOnRestore = false
        isFetchingOffer = true
        defer { isFetchingOffer = false }
        do { pendingOffer = try await patchService.offer(versionURL: profile.config.versionURL) }
        catch {
            pendingOffer = nil
            status = Status(text: "Couldn't get the server's client patch: \(Self.reason(error)).", kind: .error)
        }
    }

    /// The owner approved the pending offer: bind it to the profile and install it. Failure leaves nothing bound.
    public func confirmPatch() async {
        guard let offer = pendingOffer, let profile = selectedProfile, let bundle, !isPatching, !isLaunching else { return }
        patchError = nil; patchFailedOnRestore = false
        if isGameRunning(bundle) { patchError = .gameRunning; status = StatusMessages.gameRunning; return }
        pendingOffer = nil // the consent was given for this attempt only; Try again asks again
        let previous = profile.clientBinding
        let sha = offer.patch.zipSHA256
        let storedBefore = clientStore.record(sha256: sha) != nil
        isPatching = true
        defer { isPatching = false; readInstalledBuild() }
        do {
            let updated = try patchService.approve(offer, for: profile.id)
            if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = updated }
        } catch {
            dropOrphanVariant(sha, storedBefore: storedBefore)
            status = Status(text: "Couldn't save the server patch approval.", kind: .error)
            return
        }
        let running = isGameRunning
        let swapper = makeSwapper(bundle, running: running)
        do {
            try await Task.detached { try swapper.install(sha256: sha) }.value
            stalenessByProfile[profile.id] = nil; stalenessChecked.remove(profile.id)
            status = Status(text: "Client patch installed (build \(offer.build)).", kind: .info)
        } catch {
            setBinding(previous, for: profile.id) // a failed Review keeps the patch that was already working
            dropOrphanVariant(sha, storedBefore: storedBefore)
            patchError = error as? ClientSwapError ?? .io
        }
    }

    /// Puts the stock game files back and clears the selected profile's binding.
    public func restoreOriginalClient() async {
        guard let profile = selectedProfile, let bundle, !isPatching, !isLaunching else { return }
        patchError = nil; patchFailedOnRestore = false
        if isGameRunning(bundle) { patchError = .gameRunning; patchFailedOnRestore = true; status = StatusMessages.gameRunning; return }
        isPatching = true
        defer { isPatching = false; readInstalledBuild() }
        let running = isGameRunning
        let swapper = makeSwapper(bundle, running: running)
        do {
            if ClientMarker.read(bundle) != nil { try await Task.detached { try swapper.restoreOriginal() }.value }
            setBinding(nil, for: profile.id)
            stalenessByProfile[profile.id] = nil; stalenessChecked.remove(profile.id)
            pendingOffer = nil
            status = Status(text: "Original game files restored.", kind: .info)
        } catch { patchError = error as? ClientSwapError ?? .io; patchFailedOnRestore = true }
    }

    /// Bound profiles only: one fetch, capped at 5 s, never throws and never blocks Play. No result leaves it unknown.
    public func checkPatchStaleness(force: Bool = false) async {
        guard let profile = selectedProfile, let binding = profile.clientBinding, force || !stalenessChecked.contains(profile.id) else { return }
        stalenessChecked.insert(profile.id)
        let service = patchService, url = profile.config.versionURL, sleeper = sleep
        // The approved zip's size plus 1 MiB: a longer answer cannot have the approved hash, so it reads as changed (#145).
        // No stored zip: Play reports the missing patch itself, so there is nothing to compare and nothing to download.
        guard let cap = clientStore.zipSize(sha256: binding.zipSHA256).map({ $0 + (1 << 20) }) else { return }
        let tooBig = StalenessBox()
        let offer: PatchOffer? = await withTaskGroup(of: PatchOffer?.self) { group in
            group.addTask {
                do { return try await service.offer(versionURL: url, maxZipBytes: cap) }
                catch PatchFetchError.tooLarge { tooBig.set(); return nil }
                catch { return nil }
            }
            group.addTask { try? await sleeper(.seconds(5)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        // A confirm or restore may have finished while the fetch ran: only write for the binding the check started with.
        if offer == nil, tooBig.isSet, profiles.first(where: { $0.id == profile.id })?.clientBinding?.zipSHA256 == binding.zipSHA256 {
            stalenessByProfile[profile.id] = .hashChanged
            return
        }
        guard let offer, profiles.first(where: { $0.id == profile.id })?.clientBinding?.zipSHA256 == binding.zipSHA256 else { return }
        stalenessByProfile[profile.id] = PatchStaleness.evaluate(binding: binding, serverBuild: offer.build, zipSHA256: offer.patch.zipSHA256)
    }

    /// #149: drop the variant a failed attempt stored, unless it was there before or any profile still names it.
    private func dropOrphanVariant(_ sha: String, storedBefore: Bool) {
        if !storedBefore, !profiles.contains(where: { $0.clientBinding?.zipSHA256 == sha }) { try? clientStore.remove(sha256: sha) }
    }

    private func makeSwapper(_ bundle: GameBundle, running: @escaping @Sendable (GameBundle) -> Bool) -> ClientSwapper {
        var swapper = ClientSwapper(bundle: bundle, store: clientStore, isGameRunning: { running(bundle) })
        swapperHook?(&swapper)
        return swapper
    }

    private func setBinding(_ binding: ClientBinding?, for id: UUID) {
        guard var p = try? store.get(id) else { return }
        p.clientBinding = binding
        try? store.update(p)
        if let i = profiles.firstIndex(where: { $0.id == id }) { profiles[i].clientBinding = binding }
    }

    private static func reason(_ error: Error) -> String {
        switch error as? PatchFetchError {
        case .noManifest?: return "the server's manifest isn't readable"
        case .noPatchLink?: return "the server publishes no patch"
        case .insecureURL?: return "the patch link isn't HTTPS"
        case .hostMismatch?: return "the patch link points to a different host"
        case .network?: return "the download failed"
        case .badStatus(let n)?: return "the server answered HTTP \(n)"
        case .tooLarge?: return "the file is too large"
        case .invalid?: return "the file failed verification"
        case nil: return "unexpected error"
        }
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

    private static func serverHost(_ p: Profile) -> String {
        ClientPlanner.origin(of: p.config.versionURL) ?? p.config.versionURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func key(_ p: Profile) -> ProbeKey? {
        let url = p.config.versionURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = p.config.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty || host.isEmpty ? nil : ProbeKey(versionURL: url, hostname: host)
    }

    /// Probes every probeable profile concurrently and stores the results. A profile that changed or was
    /// deleted while its probe was in flight keeps no result from the old values. Cancellation applies nothing.
    public func refreshStatuses() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let flag = RefreshFlag()
        liveRefreshes[generation] = flag
        defer { liveRefreshes[generation] = nil }
        let bump: @Sendable @MainActor () -> Void = { [weak self] in self?.refreshEpoch += 1 }
        await withTaskCancellationHandler {
            await runRefresh(generation: generation)
        } onCancel: {
            flag.cancel()
            Task { @MainActor in bump() }
        }
    }

    private func runRefresh(generation: Int) async {
        readInstalledBuild()
        let targets = profiles.compactMap { p in unsaved.contains(p.id) ? nil : Self.key(p).map { (p.id, $0) } }
        for (id, _) in targets where statuses[id] == nil { statuses[id] = ServerStatus(state: .checking) }
        let prober = self.prober
        // Results are applied as each probe finishes, so a slow server never delays the others.
        await withTaskGroup(of: (UUID, ProbeKey, ServerStatus).self) { group in
            for (id, key) in targets {
                group.addTask { (id, key, await prober.probe(versionURL: key.versionURL, hostname: key.hostname)) }
            }
            for await (id, key, status) in group {
                // A cancelled run only clears a checking mark if no newer run has started since.
                if Task.isCancelled { if generation == refreshGeneration, statuses[id]?.state == .checking { statuses[id] = nil } }
                else { apply(status, to: id, key: key) }
            }
        }
    }

    /// The Refresh button: does nothing while a live (not cancelled) refresh is in flight.
    public func manualRefresh() async {
        guard !isRefreshing else { return }
        await refreshStatuses()
    }

    private func apply(_ status: ServerStatus, to id: UUID, key: ProbeKey) {
        guard let p = profiles.first(where: { $0.id == id }), Self.key(p) == key else { return }
        statuses[id] = status
        if status.state != .checking { checkedAt[id] = now() }
        suggestName(for: id, from: status)
    }

    private func clearStatus(_ id: UUID) {
        statuses[id] = nil
        checkedAt[id] = nil
    }

    /// A freshly created profile that still has its default name takes the server's name, once, if it is free.
    private func suggestName(for id: UUID, from status: ServerStatus) {
        guard suggestable.contains(id), draft?.id != id, let name = status.derivedName, !name.isEmpty,
              let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        suggestable.remove(id)
        guard !profiles.contains(where: { $0.name == name }) else { return }
        var renamed = profiles[i]
        renamed.name = name
        do { try store.update(renamed); profiles[i] = renamed; revalidate() } catch { report(error) }
    }

    private func probeOne(_ id: UUID, token: UUID) async {
        guard !unsaved.contains(id), let p = profiles.first(where: { $0.id == id }), let key = Self.key(p) else { return }
        if statuses[id] == nil { statuses[id] = ServerStatus(state: .checking) }
        let status = await prober.probe(versionURL: key.versionURL, hostname: key.hostname)
        guard !Task.isCancelled else {
            // A newer probe for this profile (re-edit) owns the checking mark now; only clear it when none does.
            let newer = probeTokens[id].map { $0 != token } ?? false
            if !newer, statuses[id]?.state == .checking { statuses[id] = nil }
            return
        }
        apply(status, to: id, key: key)
    }

    /// Tracks window activity. The first time the window is active, every profile is probed once. There is no
    /// timer: every probe sends requests that servers log, so later probes are the Refresh button, and
    /// saving a changed profile (while active). Edit-triggered probes wait while the window is inactive.
    public func setActive(_ active: Bool) {
        isActive = active
        guard active, launchProbeTask == nil else { return }
        launchProbeTask = Task { [weak self] in await self?.refreshStatuses() }
        launchUpdateTask = Task { [weak self] in await self?.runUpdateCheck(manual: false) }
    }

    // MARK: launcher update check (0.8.0)

    /// Check for Updates...: always runs and always reports. Ignored while a check is in flight.
    public func checkForUpdates() async { await runUpdateCheck(manual: true) }

    public func clearManualUpdateResult() { manualUpdateResult = nil }

    /// Later: hides the banner for this session only. It is not stored, so it shows again at the next launch.
    public func dismissUpdate() {
        guard let u = availableUpdate else { return }
        dismissedUpdate = u.version
    }

    /// Waits for the automatic check (for tests).
    public func waitForUpdateCheck() async { await launchUpdateTask?.value }

    /// One request at a time. A caller that arrives while one is running waits for it and uses its result, so a manual check always reports.
    private func runUpdateCheck(manual: Bool) async {
        let task: Task<UpdateResult, Never>
        let owner: Bool
        if let running = inFlightUpdate { task = running; owner = false }
        else {
            let checker = updateChecker, installed = installedVersion
            task = Task { await checker.check(installed: installed) }
            inFlightUpdate = task; owner = true
        }
        let result = await task.value
        if owner { inFlightUpdate = nil }
        if !owner && !manual { return }
        if manual { manualUpdateResult = result }
        switch result {
        case .available(let version, let url):
            availableUpdate = AvailableUpdate(version: version, url: url)
            if manual { dismissedUpdate = nil }
        case .upToDate: availableUpdate = nil
        case .skipped, .failed: break // an automatic failure is silent; a manual one is in manualUpdateResult
        }
    }

    /// Waits for probes started by saving a profile (for tests).
    public func waitForProbes() async {
        for task in Array(probeTasks.values) { await task.value }
    }

    /// Number of edit-triggered probe tasks still running (for tests).
    public var pendingProbeCount: Int { probeTasks.count }

    private func startProbe(_ id: UUID) {
        probeTasks[id]?.cancel()
        probeTokens[id] = nil
        // Inactive window: no probe now; Refresh probes it.
        guard isActive else { probeTasks[id] = nil; return }
        let token = UUID()
        probeTokens[id] = token
        probeTasks[id] = Task { [weak self] in
            await self?.probeOne(id, token: token)
            self?.finishProbe(id, token)
        }
    }

    private func finishProbe(_ id: UUID, _ token: UUID) {
        guard probeTokens[id] == token else { return }
        probeTasks[id] = nil
        probeTokens[id] = nil
    }

    // MARK: bundle

    public func setBundleURL(_ url: URL) {
        bundleURL = url
        let saveFailed = (try? settings.setBundleURL(url)) == nil
        applyBundle()
        if saveFailed { status = Status(text: "Couldn't save the bundle path (I/O error).", kind: .error) }
    }

    private func readInstalledBuild() {
        installedBuild = bundle.flatMap { ClientVersion.installedBuild(bundle: $0.root) }
    }

    private func setBundleStatus(_ e: BundleError) {
        status = StatusMessages.bundle(e)
        statusIsBundleError = true
    }

    private func applyBundle() {
        defer { readInstalledBuild() }
        do {
            bundle = try BundleLocator.validate(bundleURL); bundleError = nil
            if statusIsBundleError { status = StatusMessages.idle }
            refreshRunning()
        } catch let e as BundleError {
            bundle = nil; bundleError = e; gameRunning = false; setBundleStatus(e)
        } catch { bundle = nil; bundleError = .notFound; setBundleStatus(.notFound) }
    }

    // MARK: edit session

    /// Unlocks the form for the selected profile. The draft is a copy: nothing is saved until `commitEdit`.
    public func beginEditing() {
        guard !isEditing, let p = selectedProfile else { return }
        draft = p
        revalidate()
    }

    public func updateDraft(_ change: (inout Profile) -> Void) {
        guard draft != nil else { return }
        change(&draft!)
        revalidate()
    }

    /// Validates and saves the draft. Returns false (and stays in edit mode) when invalid or the save failed.
    @discardableResult
    public func commitEdit() -> Bool {
        guard let d = draft, let i = profiles.firstIndex(where: { $0.id == d.id }) else { return false }
        guard validNow(d) else { revalidate(); return false }
        let old = profiles[i]
        let id: UUID
        do {
            if unsaved.contains(d.id) {
                let made = try store.create(name: d.name, config: d.config)
                profiles[i] = made
                unsaved.remove(d.id)
                id = made.id
                if selectedID == d.id { selectedID = made.id }
                if d.name == pristineName { suggestable.insert(made.id) }
                pristineName = nil
                clearStatus(id)
                startProbe(id)
            } else {
                // A binding is created only by `approvePatch`; an edit keeps it unless the server changed.
                var saved = d
                saved.clientBinding = Self.serverHost(d) == Self.serverHost(old) ? old.clientBinding : nil
                try store.update(saved)
                profiles[i] = saved
                id = d.id
                if d.name != old.name { suggestable.remove(id) }
                if Self.key(d) != Self.key(old) {
                    clearStatus(id)
                    startProbe(id)
                }
            }
        } catch { report(error); return false }
        draft = nil
        returnSelection = nil
        revalidate()
        return true
    }

    /// Drops the draft. A never-saved new profile is removed and the previous selection restored.
    public func cancelEdit() {
        guard let d = draft else { return }
        if unsaved.contains(d.id) {
            unsaved.remove(d.id)
            profiles.removeAll { $0.id == d.id }
            if selectedID == d.id { selectedID = returnSelection }
            pristineName = nil
        }
        draft = nil
        returnSelection = nil
        revalidate()
    }

    /// Saves a reviewed import as a new profile, selects it and probes it. Not allowed while editing.
    public func saveImport(_ imported: ImportDraft) -> ImportSaveResult {
        guard !isEditing else { return .failed }
        let found = ProfileValidation.issues(name: imported.name, config: imported.config, otherNames: profiles.map(\.name))
        guard found.isEmpty else { return .invalid(found) }
        do {
            let made = try store.create(name: imported.name, config: imported.config)
            profiles.append(made)
            selectedID = made.id
            revalidate()
            startProbe(made.id)
            return .saved(made.id)
        } catch { report(error); return .failed }
    }

    // MARK: listings (Directory view)

    /// Saves a listing URL (same rules as URL import) and opens it. The UI shows the trust warning before calling.
    @discardableResult
    public func addListing(_ text: String) -> ListingAddResult {
        let result = settings.addListingURL(text)
        guard result == .added else { return result }
        listingURLs = settings.listingURLs
        if let url = listingURLs.last { listings.select(url) }
        return result
    }

    /// Returns false, with an error status, when the change could not be saved; the listing then stays.
    @discardableResult
    public func removeListing(_ url: String) -> Bool {
        guard settings.removeListingURL(url) else {
            status = Status(text: "Couldn't remove the listing (I/O error).", kind: .error)
            return false
        }
        listingURLs = settings.listingURLs
        listings.forget(url)
        return true
    }

    /// Adding a server from a listing is blocked while a profile is being edited, like import.
    public var canAddFromListing: Bool { !isEditing }

    /// Adds a listing entry as a normal profile (unique name, selected, probed). Same path and rules as import.
    public func addFromListing(_ entry: ListingServer) -> ImportSaveResult {
        saveImport(listings.draft(for: entry, existingNames: profiles.map(\.name)))
    }

    // MARK: profiles

    public func select(_ id: UUID?) {
        guard !isEditing else { return }
        selectedID = id
        pendingOffer = nil; patchError = nil; patchFailedOnRestore = false // an offer or failure belongs to the profile it was made for
        revalidate()
    }

    public func addProfile() {
        guard !isEditing else { return }
        let blank = CakeConfig(hostname: "", versionURL: "", assetURL: "")
        let p = Profile(name: ProfileOps.newName(existing: profiles.map(\.name)), config: blank)
        profiles.append(p)
        unsaved.insert(p.id)
        returnSelection = selectedID
        pristineName = p.name
        selectedID = p.id
        draft = p
        revalidate()
    }

    public func duplicateSelected() {
        guard !isEditing, let src = selectedProfile else { return }
        do {
            let made = try store.create(name: ProfileOps.copyName(of: src.name, existing: profiles.map(\.name)),
                                        config: src.config)
            profiles.append(made)
            selectedID = made.id
            revalidate()
        } catch { report(error) }
    }

    public func deleteSelected() {
        guard !isEditing, let id = selectedID else { return }
        if !unsaved.contains(id) {
            do { try store.delete(id) } catch { report(error); return }
        }
        unsaved.remove(id)
        clearStatus(id)
        suggestable.remove(id)
        probeTasks.removeValue(forKey: id)?.cancel()
        probeTokens[id] = nil
        let next = ProfileOps.selectionAfterDeleting(id, from: profiles.map(\.id))
        profiles.removeAll { $0.id == id }
        selectedID = next
        revalidate()
    }

    private func validNow(_ p: Profile) -> Bool {
        ProfileValidation.issues(name: p.name, config: p.config,
                                 otherNames: profiles.filter { $0.id != p.id }.map(\.name)).isEmpty
    }

    private func revalidate() {
        guard let p = draft ?? selectedProfile else { issues = [:]; return }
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
        guard !isPatching else { return } // never swap the client under a patch install or restore
        if let blocker = playBlocker {
            switch blocker {
            case .gameRunning: status = StatusMessages.gameRunning
            case .noBundle: if let e = bundleError { setBundleStatus(e) }
            case .invalidProfile: status = Status(text: "Fix the highlighted fields first.", kind: .error)
            case .noProfile, .editing: break
            }
            return
        }
        guard let bundle, let profile = selectedProfile else { return }
        isLaunching = true
        status = Status(text: "Applying…", kind: .info)
        let running = isGameRunning
        let swapper = makeSwapper(bundle, running: running)
        let launcher = GameLauncher(bundle: bundle,
                                    writer: CfgWriter(bundle: bundle, isGameRunning: { running(bundle) }),
                                    opener: opener,
                                    client: ClientSwapperAdapter(swapper: swapper))
        defer { readInstalledBuild() }
        do {
            let result = try await launcher.play(profile)
            lastAppliedID = profile.id
            if !gameRunning { // the poll may have seen the game start during the await
                status = StatusMessages.launched(profile.name, note: result.clientNote, firstLaunchHint: result.firstLaunchHint)
            }
            if profile.clientBinding != nil { Task { await checkPatchStaleness() } } // after launch; never delays Play
        } catch let e as LaunchError {
            status = StatusMessages.launch(e)
        } catch {
            status = Status(text: "Launch failed.", kind: .error)
        }
        isLaunching = false
    }
}

/// Set synchronously from a task's cancellation handler, readable from the main actor.
private final class RefreshFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// Set by the staleness fetch when the server's zip outgrew the cap.
private final class StalenessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
