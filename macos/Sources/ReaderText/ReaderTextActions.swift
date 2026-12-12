import Foundation
import ReaderCore

/// Injected callbacks connecting the reading surface to playback, bookmarking, and selection state.
public struct ReaderTextActions: Sendable {
    public let onReadFromChunk: @MainActor @Sendable (Int) -> Void
    public let onReadSelectedText: @MainActor @Sendable (String) -> Void
    public let onBookmarkChunk: @MainActor @Sendable (Int) -> Void
    public let onSelectionChange: (@MainActor @Sendable (String) -> Void)?

    public static let none = ReaderTextActions()

    public init(
        onReadFromChunk: @escaping @MainActor @Sendable (Int) -> Void = { _ in },
        onReadSelectedText: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        onBookmarkChunk: @escaping @MainActor @Sendable (Int) -> Void = { _ in },
        onSelectionChange: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        self.onReadFromChunk = onReadFromChunk
        self.onReadSelectedText = onReadSelectedText
        self.onBookmarkChunk = onBookmarkChunk
        self.onSelectionChange = onSelectionChange
    }
}

/// Stable identity key for a rendered section, capturing document revision and section contents
/// so OCR updates trigger layout rebuilds while pure highlight updates reuse the text view.
public struct ReaderSectionRenderKey: Hashable, Sendable {
    public let documentID: DocumentID?
    public let section: DocumentSection

    public init(documentID: DocumentID?, section: DocumentSection) {
        self.documentID = documentID
        self.section = section
    }
}

/// Explicit state of the reading surface's context menu actions for a given click or caret position.
public struct ReaderContextMenuState: Hashable, Sendable {
    public let targetChunkIndex: Int?
    public let selectedText: String
    public let hasSelection: Bool
    public let hasDocumentText: Bool

    public init(
        targetChunkIndex: Int?,
        selectedText: String,
        hasSelection: Bool,
        hasDocumentText: Bool
    ) {
        self.targetChunkIndex = targetChunkIndex
        self.selectedText = selectedText
        self.hasSelection = hasSelection
        self.hasDocumentText = hasDocumentText
    }

    public var canReadFromHere: Bool {
        targetChunkIndex != nil
    }

    public var canReadSelectedText: Bool {
        !selectedText.isEmpty
    }

    public var canBookmarkPassage: Bool {
        targetChunkIndex != nil
    }

    public var canCopy: Bool {
        hasSelection
    }

    public var canSelectAll: Bool {
        hasDocumentText
    }
}
