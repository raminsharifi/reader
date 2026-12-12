import Foundation
import Observation
import ReaderCore

/// Observable audio narration and selection-chunk playback state.
@MainActor
@Observable
public final class PlaybackModel {
    public private(set) var state: PlaybackState = .idle
    public private(set) var supportsLiveRate: Bool = false
    public private(set) var selectionChunks: [String] = []
    public private(set) var selectionIndex: Int = 0
    /// Monotonically increasing revision assigned whenever a new non-empty selection queue is loaded.
    /// Stays stable across index jumps, replays, pause/resume, and relative shifts within the same
    /// selection, and never resets on clear so callers can maintain stable row identity and reject
    /// obsolete selection actions.
    public private(set) var selectionRevision: Int = 0
    public private(set) var isChunkingSelection: Bool = false
    public private(set) var activeRequest: SynthesizeSpeechRequest?
    public private(set) var prefetchedRequest: SynthesizeSpeechRequest?
    public private(set) var error: ReaderError?

    public init() {}

    public var isNarratingSelection: Bool {
        !selectionChunks.isEmpty
    }

    public var currentSelectionText: String? {
        guard selectionChunks.indices.contains(selectionIndex) else { return nil }
        return selectionChunks[selectionIndex]
    }

    public var isActive: Bool {
        state.isActive
    }

    public var isPaused: Bool {
        state == .paused
    }

    public var isIdle: Bool {
        state == .idle
    }

    func setSupportsLiveRate(_ supported: Bool) {
        supportsLiveRate = supported
    }

    func setState(_ newState: PlaybackState) {
        state = newState
    }

    func setChunkingSelection(_ chunking: Bool) {
        isChunkingSelection = chunking
    }

    func setSelection(chunks: [String], index: Int = 0) {
        selectionChunks = chunks
        selectionIndex = chunks.isEmpty ? 0 : min(max(index, 0), chunks.count - 1)
        if !chunks.isEmpty {
            selectionRevision = selectionRevision == Int.max ? 1 : selectionRevision + 1
        }
    }

    func setSelectionIndex(_ index: Int) {
        guard !selectionChunks.isEmpty else {
            selectionIndex = 0
            return
        }
        selectionIndex = min(max(index, 0), selectionChunks.count - 1)
    }

    func clearSelection() {
        selectionChunks = []
        selectionIndex = 0
        isChunkingSelection = false
    }

    func setRequests(active: SynthesizeSpeechRequest?, prefetched: SynthesizeSpeechRequest?) {
        activeRequest = active
        prefetchedRequest = prefetched
    }

    func setPrefetchedRequest(_ prefetched: SynthesizeSpeechRequest?) {
        prefetchedRequest = prefetched
    }

    func setError(_ error: ReaderError?) {
        self.error = error
    }
}

/// Observable document full-text search state.
@MainActor
@Observable
public final class SearchModel {
    public private(set) var query: String = ""
    public private(set) var submittedQuery: String = ""
    public private(set) var hits: [SearchHit] = []
    public private(set) var isSearching: Bool = false
    public private(set) var error: ReaderError?

    public init() {}

    public var resultSummary: String {
        if isSearching {
            return "Searching…"
        }
        guard !submittedQuery.isEmpty else {
            return ""
        }
        return hits.count == 1 ? "1 match" : "\(hits.count) matches"
    }

    func setQuery(_ value: String) {
        query = value
    }

    func beginSearch(submittedQuery: String) {
        self.submittedQuery = submittedQuery
        self.hits = []
        self.error = nil
        self.isSearching = true
    }

    func completeSearch(hits: [SearchHit]) {
        self.hits = hits
        self.error = nil
        self.isSearching = false
    }

    func failSearch(_ error: ReaderError) {
        self.hits = []
        self.error = error
        self.isSearching = false
    }

    func clear(keepQuery: Bool = false) {
        if !keepQuery {
            query = ""
        }
        submittedQuery = ""
        hits = []
        error = nil
        isSearching = false
    }
}
