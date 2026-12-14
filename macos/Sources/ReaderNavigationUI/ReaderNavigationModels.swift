import Foundation
import ReaderCore

/// Sidebar section tabs for active document navigation.
public enum ReaderSidebarTab: String, Hashable, Sendable, CaseIterable, Identifiable {
    case contents
    case bookmarks
    case search

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .contents: "Contents"
        case .bookmarks: "Bookmarks"
        case .search: "Search"
        }
    }

    public var symbolName: String {
        switch self {
        case .contents: "list.bullet.indent"
        case .bookmarks: "bookmark"
        case .search: "magnifyingglass"
        }
    }
}

/// Immutable presentation model for an open document's cover and bibliographic metadata.
public struct BookMetadataPresentation: Hashable, Sendable {
    public let documentID: DocumentID?
    public let title: String
    public let author: String
    public let publisher: String
    public let format: DocumentFormat
    public let sectionCount: Int
    public let currentSectionIndex: Int?
    public let coverImageData: Data?

    public init(
        documentID: DocumentID? = nil,
        title: String,
        author: String = "",
        publisher: String = "",
        format: DocumentFormat,
        sectionCount: Int,
        currentSectionIndex: Int? = nil,
        coverImageData: Data? = nil
    ) {
        self.documentID = documentID
        self.title = title
        self.author = author
        self.publisher = publisher
        self.format = format
        self.sectionCount = max(0, sectionCount)
        if let currentSectionIndex, sectionCount > 0 {
            self.currentSectionIndex = min(max(currentSectionIndex, 0), sectionCount - 1)
        } else {
            self.currentSectionIndex = nil
        }
        self.coverImageData = (coverImageData?.isEmpty == true) ? nil : coverImageData
    }

    public init(document: OpenedDocument, currentSectionIndex: Int? = nil) {
        self.init(
            documentID: document.id,
            title: document.title,
            author: document.author,
            publisher: document.publisher,
            format: document.format,
            sectionCount: document.sections.count,
            currentSectionIndex: currentSectionIndex,
            coverImageData: document.coverImageData
        )
    }

    /// Display title falling back to `"Untitled Document"` if the source title is blank.
    public var resolvedTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled Document" : trimmed
    }

    /// Trimmed author string, empty when omitted.
    public var resolvedAuthor: String {
        author.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Trimmed publisher string, empty when omitted.
    public var resolvedPublisher: String {
        publisher.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Format and section count summary matching `MainWindow::populateDocument()` (e.g. `"EPUB · 12 chapters"`).
    public var detailsText: String {
        let unit = sectionCount == 1 ? format.sectionUnitSingular : format.sectionUnitPlural
        return "\(format.displayName) · \(sectionCount) \(unit)"
    }

    /// Current section progress label when a valid section index is provided (e.g. `"Chapter 2 of 12"`).
    public var sectionProgressText: String? {
        guard let currentSectionIndex, sectionCount > 0 else {
            return nil
        }
        let unitTitle = format == .pdf ? "Page" : "Chapter"
        return "\(unitTitle) \(currentSectionIndex + 1) of \(sectionCount)"
    }

    /// Fallback label rendered inside the cover frame when no valid cover image is available.
    public var coverFallbackText: String {
        format.displayName
    }

    /// Concise VoiceOver summary combining title, author, format, and reading position.
    public var accessibilitySummary: String {
        var components: [String] = [resolvedTitle]
        if !resolvedAuthor.isEmpty {
            components.append("by \(resolvedAuthor)")
        }
        if !resolvedPublisher.isEmpty {
            components.append(resolvedPublisher)
        }
        components.append(detailsText)
        if let sectionProgressText {
            components.append(sectionProgressText)
        }
        return components.joined(separator: ", ")
    }
}

/// Deterministic structural path identity for a hierarchical table-of-contents node.
///
/// Guarantees stable, unique SwiftUI identity even when multiple TOC entries share identical titles
/// or point to the same ``TOCEntry/sectionIndex``.
public struct TOCNodeID: Hashable, Sendable, CustomStringConvertible {
    public let path: [Int]

    public init(path: [Int]) {
        self.path = path
    }

    public var parentID: TOCNodeID? {
        guard path.count > 1 else { return nil }
        return TOCNodeID(path: Array(path.dropLast()))
    }

    public var depth: Int {
        max(0, path.count - 1)
    }

    public var description: String {
        path.map(String.init).joined(separator: ".")
    }
}

/// Immutable hierarchical table-of-contents presentation node with stable structural identity.
public struct TOCNodeItem: Hashable, Sendable, Identifiable {
    public let id: TOCNodeID
    public let title: String
    public let sectionIndex: Int
    public let depth: Int
    public let children: [TOCNodeItem]

    public init(
        id: TOCNodeID,
        title: String,
        sectionIndex: Int,
        depth: Int,
        children: [TOCNodeItem] = []
    ) {
        self.id = id
        self.title = title
        self.sectionIndex = max(0, sectionIndex)
        self.depth = max(0, depth)
        self.children = children
    }

    public var hasChildren: Bool {
        !children.isEmpty
    }
}

/// Flattened visible row produced from a hierarchical ``TOCNodeItem`` tree for rendering and keyboard navigation.
public struct FlattenedTOCRow: Hashable, Sendable, Identifiable {
    public let id: TOCNodeID
    public let parentID: TOCNodeID?
    public let title: String
    public let sectionIndex: Int
    public let depth: Int
    public let hasChildren: Bool
    public let isExpanded: Bool
    public let isActive: Bool

    public init(
        id: TOCNodeID,
        parentID: TOCNodeID?,
        title: String,
        sectionIndex: Int,
        depth: Int,
        hasChildren: Bool,
        isExpanded: Bool,
        isActive: Bool
    ) {
        self.id = id
        self.parentID = parentID
        self.title = title
        self.sectionIndex = max(0, sectionIndex)
        self.depth = max(0, depth)
        self.hasChildren = hasChildren
        self.isExpanded = isExpanded
        self.isActive = isActive
    }
}

/// Stable identity for a rendered bookmark row, preserving uniqueness even if duplicate coordinates appear in raw input.
public struct BookmarkItemID: Hashable, Sendable, CustomStringConvertible {
    public let position: ReadingPosition
    public let occurrenceIndex: Int

    public init(position: ReadingPosition, occurrenceIndex: Int = 0) {
        self.position = position
        self.occurrenceIndex = max(0, occurrenceIndex)
    }

    public var description: String {
        "\(position.sectionIndex):\(position.chunkIndex)#\(occurrenceIndex)"
    }
}

/// Immutable bookmark presentation item for the sidebar bookmarks list.
public struct BookmarkItemPresentation: Hashable, Sendable, Identifiable {
    public let id: BookmarkItemID
    public let entry: BookmarkEntry
    public let locationSummary: String
    public let isCurrentPosition: Bool

    public init(
        id: BookmarkItemID,
        entry: BookmarkEntry,
        locationSummary: String,
        isCurrentPosition: Bool
    ) {
        self.id = id
        self.entry = entry
        self.locationSummary = locationSummary
        self.isCurrentPosition = isCurrentPosition
    }

    public var sectionIndex: Int { entry.sectionIndex }
    public var chunkIndex: Int { entry.chunkIndex }
    public var position: ReadingPosition { entry.position }
    public var label: String { entry.label }
}

/// Stable identity for a full-document search result row.
///
/// Combines reading position and ordinal result index so repeated snippets or multiple hits
/// sharing identical text or coordinates remain uniquely identifiable.
public struct SearchHitID: Hashable, Sendable, CustomStringConvertible {
    public let position: ReadingPosition
    public let resultIndex: Int

    public init(position: ReadingPosition, resultIndex: Int) {
        self.position = position
        self.resultIndex = max(0, resultIndex)
    }

    public var description: String {
        "\(position.sectionIndex):\(position.chunkIndex)#\(resultIndex)"
    }
}

/// Immutable search result presentation item with precomputed location metadata.
public struct SearchHitItem: Hashable, Sendable, Identifiable {
    public let id: SearchHitID
    public let hit: SearchHit
    public let resultIndex: Int
    public let locationSummary: String

    public init(
        id: SearchHitID,
        hit: SearchHit,
        resultIndex: Int,
        locationSummary: String
    ) {
        self.id = id
        self.hit = hit
        self.resultIndex = max(0, resultIndex)
        self.locationSummary = locationSummary
    }

    public var sectionIndex: Int { hit.sectionIndex }
    public var chunkIndex: Int { hit.chunkIndex }
    public var position: ReadingPosition { hit.position }
    public var sectionTitle: String { hit.sectionTitle }
    public var snippet: String { hit.snippet }
}

/// Exhaustive immutable presentation state for full-document search.
public enum SearchPresentationState: Hashable, Sendable {
    case idle
    case loading(query: String)
    case loaded(query: String, hits: [SearchHit])
    case failed(query: String, message: String)

    /// Convenience constructor mapping query, results, loading flag, and typed error into a coherent state.
    public init(
        submittedQuery: String,
        hits: [SearchHit],
        isSearching: Bool,
        error: ReaderError? = nil
    ) {
        let trimmed = submittedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSearching {
            self = .loading(query: trimmed)
        } else if let error {
            let message = error.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
            self = .failed(
                query: trimmed,
                message: (message?.isEmpty == false) ? message! : "Could not complete search."
            )
        } else if !trimmed.isEmpty {
            self = .loaded(query: trimmed, hits: hits)
        } else {
            self = .idle
        }
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var submittedQuery: String {
        switch self {
        case .idle: ""
        case let .loading(query), let .loaded(query, _), let .failed(query, _): query
        }
    }

    public var hits: [SearchHit] {
        if case let .loaded(_, hits) = self {
            return hits
        }
        return []
    }

    public var errorMessage: String? {
        if case let .failed(_, message) = self {
            return message
        }
        return nil
    }

    /// Status summary string matching `MainWindow::search()` (`"Searching…"`, `"1 match"`, `"N matches"`).
    public var statusSummary: String {
        switch self {
        case .idle:
            return ""
        case .loading:
            return "Searching…"
        case let .loaded(_, hits):
            return hits.count == 1 ? "1 match" : "\(hits.count) matches"
        case .failed:
            return "Search failed"
        }
    }
}

/// Immutable aggregate presentation input for ``DocumentNavigationSidebarView``.
public struct DocumentNavigationPresentation: Hashable, Sendable {
    public let documentID: DocumentID?
    public let metadata: BookMetadataPresentation?
    public let toc: [TOCEntry]
    public let bookmarks: [BookmarkEntry]
    public let search: SearchPresentationState
    public let currentPosition: ReadingPosition?
    public let canNavigatePreviousSection: Bool
    public let canNavigateNextSection: Bool
    public let canAddBookmark: Bool
    public let isMutatingBookmarks: Bool
    public let bookmarkErrorMessage: String?
    public let isSearchEnabled: Bool
    public let isPlaying: Bool

    public static let empty = DocumentNavigationPresentation(
        documentID: nil,
        metadata: nil,
        toc: [],
        bookmarks: [],
        search: .idle,
        currentPosition: nil,
        canNavigatePreviousSection: false,
        canNavigateNextSection: false,
        canAddBookmark: false,
        isMutatingBookmarks: false,
        bookmarkErrorMessage: nil,
        isSearchEnabled: false,
        isPlaying: false
    )

    public init(
        documentID: DocumentID? = nil,
        metadata: BookMetadataPresentation? = nil,
        toc: [TOCEntry] = [],
        bookmarks: [BookmarkEntry] = [],
        search: SearchPresentationState = .idle,
        currentPosition: ReadingPosition? = nil,
        canNavigatePreviousSection: Bool = false,
        canNavigateNextSection: Bool = false,
        canAddBookmark: Bool = false,
        isMutatingBookmarks: Bool = false,
        bookmarkErrorMessage: String? = nil,
        isSearchEnabled: Bool = false,
        isPlaying: Bool = false
    ) {
        self.documentID = documentID
        self.metadata = metadata
        self.toc = toc
        self.bookmarks = bookmarks
        self.search = search
        self.currentPosition = currentPosition
        self.canNavigatePreviousSection = canNavigatePreviousSection
        self.canNavigateNextSection = canNavigateNextSection
        self.canAddBookmark = canAddBookmark
        self.isMutatingBookmarks = isMutatingBookmarks
        self.bookmarkErrorMessage = bookmarkErrorMessage
        self.isSearchEnabled = isSearchEnabled
        self.isPlaying = isPlaying
    }

    /// Convenience initializer projecting an ``OpenedDocument`` and reading position into sidebar presentation state.
    public init(
        document: OpenedDocument,
        position: ReadingPosition,
        bookmarks: [BookmarkEntry]? = nil,
        search: SearchPresentationState = .idle,
        isOpening: Bool = false,
        isMutatingBookmarks: Bool = false,
        bookmarkErrorMessage: String? = nil,
        isPlaying: Bool = false
    ) {
        let clamped = document.clampedPosition(position)
        let hasSections = !document.sections.isEmpty
        self.init(
            documentID: document.id,
            metadata: BookMetadataPresentation(
                document: document,
                currentSectionIndex: hasSections ? clamped.sectionIndex : nil
            ),
            toc: document.toc,
            bookmarks: bookmarks ?? document.entry.bookmarks,
            search: search,
            currentPosition: hasSections ? clamped : nil,
            canNavigatePreviousSection: !isOpening && hasSections && clamped.sectionIndex > 0,
            canNavigateNextSection: !isOpening && hasSections && clamped.sectionIndex + 1 < document.sections.count,
            canAddBookmark: !isOpening && hasSections,
            isMutatingBookmarks: isMutatingBookmarks,
            bookmarkErrorMessage: bookmarkErrorMessage,
            isSearchEnabled: !isOpening && hasSections,
            isPlaying: !isOpening && isPlaying
        )
    }

    public var format: DocumentFormat {
        metadata?.format ?? .epub
    }
}

/// Stable identity for an item in ``SentenceQueuePanelView``.
///
/// Scoped by document, mode, section/selection revision, and zero-based ordinal index so repeated
/// sentences never collide and section/document/mode transitions cleanly reset row identity.
public enum SentenceQueueItemID: Hashable, Sendable, CustomStringConvertible {
    case sectionChunk(documentID: DocumentID?, sectionIndex: Int, chunkIndex: Int)
    case selectionChunk(documentID: DocumentID?, selectionRevision: Int, index: Int)

    public var description: String {
        switch self {
        case let .sectionChunk(docID, sectionIndex, chunkIndex):
            "sec:\(docID?.description ?? "none"):\(sectionIndex):\(chunkIndex)"
        case let .selectionChunk(docID, revision, index):
            "sel:\(docID?.description ?? "none"):\(revision):\(index)"
        }
    }
}

/// Source mode rendered by ``SentenceQueuePanelView``.
public enum SentenceQueueMode: Hashable, Sendable {
    case section(
        sectionIndex: Int,
        sectionTitle: String,
        format: DocumentFormat,
        chunks: [SpeechChunk],
        activeChunkIndex: Int?,
        needsOCR: Bool = false
    )
    case selection(
        chunks: [String],
        activeIndex: Int?,
        isPreparing: Bool = false,
        selectionRevision: Int = 0,
        sourceSectionTitle: String? = nil
    )
}

/// Immutable sentence row model rendered inside ``SentenceQueuePanelView``.
public struct SentenceQueueItem: Hashable, Sendable, Identifiable {
    public let id: SentenceQueueItemID
    public let index: Int
    public let text: String
    public let previewText: String
    public let isOCR: Bool
    public let isActive: Bool
    public let isSelectionItem: Bool

    public init(
        id: SentenceQueueItemID,
        index: Int,
        text: String,
        previewText: String,
        isOCR: Bool,
        isActive: Bool,
        isSelectionItem: Bool
    ) {
        self.id = id
        self.index = max(0, index)
        self.text = text
        self.previewText = previewText
        self.isOCR = isOCR
        self.isActive = isActive
        self.isSelectionItem = isSelectionItem
    }

    public var ordinalNumber: Int { index + 1 }
}

/// Immutable presentation input for ``SentenceQueuePanelView``.
public struct SentenceQueuePresentation: Hashable, Sendable {
    public let documentID: DocumentID?
    public let mode: SentenceQueueMode
    public let playbackState: PlaybackState
    public let autoScrollToActive: Bool
    public let scrollRequestToken: Int

    public init(
        documentID: DocumentID? = nil,
        mode: SentenceQueueMode,
        playbackState: PlaybackState = .idle,
        autoScrollToActive: Bool = true,
        scrollRequestToken: Int = 0
    ) {
        self.documentID = documentID
        self.mode = mode
        self.playbackState = playbackState
        self.autoScrollToActive = autoScrollToActive
        self.scrollRequestToken = scrollRequestToken
    }

    /// Convenience initializer for section queue presentation from a ``DocumentSection``.
    public static func section(
        documentID: DocumentID? = nil,
        section: DocumentSection,
        format: DocumentFormat = .epub,
        activeChunkIndex: Int?,
        playbackState: PlaybackState = .idle,
        autoScrollToActive: Bool = true,
        scrollRequestToken: Int = 0
    ) -> SentenceQueuePresentation {
        SentenceQueuePresentation(
            documentID: documentID,
            mode: .section(
                sectionIndex: section.index,
                sectionTitle: section.title,
                format: format,
                chunks: section.chunks,
                activeChunkIndex: activeChunkIndex,
                needsOCR: section.needsOCR
            ),
            playbackState: playbackState,
            autoScrollToActive: autoScrollToActive,
            scrollRequestToken: scrollRequestToken
        )
    }

    /// Convenience initializer for selection narration queue presentation.
    public static func selection(
        documentID: DocumentID? = nil,
        chunks: [String],
        activeIndex: Int?,
        isPreparing: Bool = false,
        selectionRevision: Int = 0,
        sourceSectionTitle: String? = nil,
        playbackState: PlaybackState = .idle,
        autoScrollToActive: Bool = true,
        scrollRequestToken: Int = 0
    ) -> SentenceQueuePresentation {
        SentenceQueuePresentation(
            documentID: documentID,
            mode: .selection(
                chunks: chunks,
                activeIndex: activeIndex,
                isPreparing: isPreparing,
                selectionRevision: selectionRevision,
                sourceSectionTitle: sourceSectionTitle
            ),
            playbackState: playbackState,
            autoScrollToActive: autoScrollToActive,
            scrollRequestToken: scrollRequestToken
        )
    }

    public var isSelectionMode: Bool {
        if case .selection = mode { return true }
        return false
    }

    public var isPreparingSelection: Bool {
        if case let .selection(_, _, isPreparing, _, _) = mode {
            return isPreparing
        }
        return false
    }

    public var needsOCR: Bool {
        if case let .section(_, _, _, _, _, needsOCR) = mode {
            return needsOCR
        }
        return false
    }

    public var headerTitle: String {
        isSelectionMode ? "Selection Queue" : "Speech Queue"
    }

    public var subtitle: String? {
        switch mode {
        case let .section(_, sectionTitle, _, _, _, _):
            let trimmed = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let .selection(_, _, _, _, sourceSectionTitle):
            let trimmed = sourceSectionTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "Reading selected text" : "Selection from \(trimmed)"
        }
    }

    public var totalCount: Int {
        switch mode {
        case let .section(_, _, _, chunks, _, _):
            chunks.count
        case let .selection(chunks, _, _, _, _):
            chunks.count
        }
    }

    public var validActiveIndex: Int? {
        switch mode {
        case let .section(_, _, _, chunks, activeChunkIndex, _):
            guard let activeChunkIndex, chunks.indices.contains(activeChunkIndex) else {
                return nil
            }
            return activeChunkIndex
        case let .selection(chunks, activeIndex, _, _, _):
            guard let activeIndex, chunks.indices.contains(activeIndex) else {
                return nil
            }
            return activeIndex
        }
    }

    public var countText: String {
        SentenceQueueBuilder.countText(activeIndex: validActiveIndex, totalCount: totalCount)
    }

    public var isEmpty: Bool {
        totalCount == 0
    }

    public var items: [SentenceQueueItem] {
        SentenceQueueBuilder.buildItems(from: self)
    }

    public var activeItemID: SentenceQueueItemID? {
        SentenceQueueBuilder.activeItemID(for: self)
    }
}
