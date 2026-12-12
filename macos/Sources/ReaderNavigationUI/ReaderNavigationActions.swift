import Foundation
import ReaderCore

/// Injected `@MainActor` callbacks connecting ``DocumentNavigationSidebarView`` and its child
/// navigation views to document navigation, bookmarking, and full-document search state.
public struct DocumentNavigationActions: Sendable {
    public let onSelectSection: @MainActor @Sendable (Int) -> Void
    public let onStepSection: @MainActor @Sendable (Int) -> Void
    public let onJumpToBookmark: @MainActor @Sendable (ReadingPosition) -> Void
    public let onAddBookmark: @MainActor @Sendable () -> Void
    public let onRemoveBookmark: @MainActor @Sendable (ReadingPosition) -> Void
    public let onSubmitSearch: @MainActor @Sendable (String) -> Void
    public let onClearSearch: @MainActor @Sendable () -> Void
    public let onSelectSearchHit: @MainActor @Sendable (SearchHit) -> Void

    public static let none = DocumentNavigationActions()

    public init(
        onSelectSection: @escaping @MainActor @Sendable (Int) -> Void = { _ in },
        onStepSection: @escaping @MainActor @Sendable (Int) -> Void = { _ in },
        onJumpToBookmark: @escaping @MainActor @Sendable (ReadingPosition) -> Void = { _ in },
        onAddBookmark: @escaping @MainActor @Sendable () -> Void = {},
        onRemoveBookmark: @escaping @MainActor @Sendable (ReadingPosition) -> Void = { _ in },
        onSubmitSearch: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        onClearSearch: @escaping @MainActor @Sendable () -> Void = {},
        onSelectSearchHit: @escaping @MainActor @Sendable (SearchHit) -> Void = { _ in }
    ) {
        self.onSelectSection = onSelectSection
        self.onStepSection = onStepSection
        self.onJumpToBookmark = onJumpToBookmark
        self.onAddBookmark = onAddBookmark
        self.onRemoveBookmark = onRemoveBookmark
        self.onSubmitSearch = onSubmitSearch
        self.onClearSearch = onClearSearch
        self.onSelectSearchHit = onSelectSearchHit
    }
}

/// Injected `@MainActor` callbacks connecting ``SentenceQueuePanelView`` to section and selection playback.
public struct SentenceQueueActions: Sendable {
    public let onReadSectionChunk: @MainActor @Sendable (Int) -> Void
    public let onReadSelectionChunk: @MainActor @Sendable (Int) -> Void
    public let onClearSelectionQueue: (@MainActor @Sendable () -> Void)?

    public static let none = SentenceQueueActions()

    public init(
        onReadSectionChunk: @escaping @MainActor @Sendable (Int) -> Void = { _ in },
        onReadSelectionChunk: @escaping @MainActor @Sendable (Int) -> Void = { _ in },
        onClearSelectionQueue: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.onReadSectionChunk = onReadSectionChunk
        self.onReadSelectionChunk = onReadSelectionChunk
        self.onClearSelectionQueue = onClearSelectionQueue
    }
}
