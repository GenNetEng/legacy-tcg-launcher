import Foundation
import Observation

/// State behind the Directory view. UI-framework-free.
/// One listing is viewed at a time. Selecting (or refreshing) fetches it live and then probes each entry once,
/// at most `maxConcurrentProbes` at a time. No cache, no timer, no polling. Leaving or switching cancels everything
/// and drops late results. Adding a server goes through `draft(for:existingNames:)` and the import preview.
@MainActor @Observable
public final class ListingBrowser {
    public enum Phase: Equatable, Sendable {
        case idle, fetching
        case loaded(ServerListing)
        case failed(ListingFetchError)
    }

    public static let defaultMaxConcurrentProbes = 8

    public private(set) var selectedURL: String?
    public private(set) var phase: Phase = .idle
    /// Latest probe result per entry id of the loaded listing. Absent = not finished yet.
    public private(set) var statuses: [Int: ServerStatus] = [:]
    /// Last fetch outcome per listing URL, for the dot in the list: true loaded, false failed. Absent = never fetched.
    public private(set) var outcomes: [String: Bool] = [:]
    /// Display name from the last successful fetch per listing URL. Names only; entries are never kept.
    private var names: [String: String] = [:]

    private let fetcher: ListingFetcher
    private let prober: ServerProbing
    private let maxConcurrentProbes: Int
    private var task: Task<Void, Never>?
    private var generation = 0

    public init(fetcher: ListingFetcher, prober: ServerProbing, maxConcurrentProbes: Int = defaultMaxConcurrentProbes) {
        self.fetcher = fetcher
        self.prober = prober
        self.maxConcurrentProbes = max(1, maxConcurrentProbes)
    }

    /// The listing's JSON name once fetched, else the URL's host, else the URL.
    public func displayName(for url: String) -> String {
        names[url] ?? URLComponents(string: url)?.host ?? url
    }

    /// Opens a listing (nil = leave the Directory view). Cancels whatever was running. Selecting the listing that is
    /// already being fetched is ignored.
    public func select(_ url: String?) {
        if url != nil, url == selectedURL, phase == .fetching { return }
        cancel()
        selectedURL = url
        statuses = [:]
        guard let url else { phase = .idle; return }
        start(url)
    }

    /// Manual Refresh: refetch and reprobe the open listing. Ignored while a fetch is running.
    public func refresh() {
        guard let url = selectedURL, phase != .fetching else { return }
        cancel()
        statuses = [:]
        start(url)
    }

    /// A listing was removed: forget it, cancelling it first if it is open.
    public func forget(_ url: String) {
        if selectedURL == url { select(nil) }
        outcomes[url] = nil
        names[url] = nil
    }

    /// The preview draft for adding `entry` as a profile: its four values, name made unique.
    public func draft(for entry: ListingServer, existingNames: [String]) -> ImportDraft {
        let name = ProfileOps.uniqueName(entry.name, existing: existingNames)
        return ImportDraft(name: name, config: entry.config, wasRenamed: name != entry.name)
    }

    /// Waits for the running fetch and probes (for tests).
    public func waitForIdle() async { await task?.value }

    private func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        if phase == .fetching { phase = .idle }
    }

    private func start(_ url: String) {
        generation += 1
        let mine = generation
        phase = .fetching
        let fetcher = self.fetcher
        task = Task { [weak self] in
            let result = await fetcher.fetch(urlText: url)
            await self?.finish(result, url: url, generation: mine)
        }
    }

    private func finish(_ result: Result<ServerListing, ListingFetchError>, url: String, generation mine: Int) async {
        guard mine == generation, !Task.isCancelled else { return }
        switch result {
        case .failure(let e):
            phase = .failed(e)
            outcomes[url] = false
        case .success(let listing):
            phase = .loaded(listing)
            outcomes[url] = true
            names[url] = listing.name
            await probeAll(listing.servers, generation: mine)
        }
    }

    /// Probes every entry once, at most `maxConcurrentProbes` at a time; each result is applied as it finishes.
    private func probeAll(_ servers: [ListingServer], generation mine: Int) async {
        let prober = self.prober
        let limit = maxConcurrentProbes
        await withTaskGroup(of: (Int, ServerStatus).self) { group in
            var next = 0
            while next < min(limit, servers.count) {
                let s = servers[next]; next += 1
                group.addTask { (s.id, await prober.probe(versionURL: s.config.versionURL, hostname: s.config.hostname)) }
            }
            while let (id, status) = await group.next() {
                if mine == generation, !Task.isCancelled { statuses[id] = status }
                // Superseded or cancelled: start nothing more, let the running probes end.
                guard mine == generation, !Task.isCancelled else { group.cancelAll(); continue }
                if next < servers.count {
                    let s = servers[next]; next += 1
                    group.addTask { (s.id, await prober.probe(versionURL: s.config.versionURL, hostname: s.config.hostname)) }
                }
            }
        }
    }
}
