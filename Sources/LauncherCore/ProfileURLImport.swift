import Foundation
import Observation

/// State of the import sheet's "Fetch from URL" source. UI-framework-free.
/// idle -> fetching -> loaded(draft) | failed(reason). Saving goes through `LauncherModel.saveImport`, like paste/file.
@MainActor @Observable
public final class ProfileURLImport {
    public enum Phase: Equatable, Sendable {
        case idle, fetching
        case loaded(ImportDraft)
        case failed(ProfileFetchError)
    }

    public private(set) var phase: Phase = .idle
    /// Editing the URL discards a loaded draft or a shown error. Ignored while a request runs.
    public var urlText = "" {
        didSet {
            guard urlText != oldValue, phase != .fetching else { return }
            phase = .idle
        }
    }

    private let fetcher: ProfileFetcher
    private var generation = 0

    public init(fetcher: ProfileFetcher) { self.fetcher = fetcher }

    public var canFetch: Bool {
        phase != .fetching && !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// One request at a time: a call while one is in flight is ignored.
    public func fetch(existingNames: [String]) async {
        guard canFetch else { return }
        generation += 1
        let mine = generation
        phase = .fetching
        let result = await fetcher.fetch(urlText: urlText, existingNames: existingNames)
        guard mine == generation else { return } // superseded by cancel(): drop the result
        if Task.isCancelled { phase = .idle; return } // task cancelled without cancel(): do not stay stuck
        switch result {
        case .success(let draft): phase = .loaded(draft)
        case .failure(let error): phase = .failed(error)
        }
    }

    /// Sheet dismissed or source changed: forget any request and result.
    public func cancel() {
        generation += 1
        phase = .idle
    }
}
