import Foundation
import ReaderCore
import ReaderNavigationUI
import ReaderState
import SwiftUI

/// Immutable render-time snapshot of document navigation context used to reject stale TOC,
/// section-step, bookmark, and search callbacks before dispatching to ``AppModel``.
public struct DocumentNavigationSnapshot: Hashable, Sendable {
    public let documentID: DocumentID?
    public let sectionIndex: Int?
    public let sectionCount: Int
    public let submittedSearchQuery: String
    public let searchHits: [SearchHit]

    public static let empty = DocumentNavigationSnapshot(
        documentID: nil,
        sectionIndex: nil,
        sectionCount: 0,
        submittedSearchQuery: "",
        searchHits: []
    )

    public init(
        documentID: DocumentID?,
        sectionIndex: Int?,
        sectionCount: Int,
        submittedSearchQuery: String,
        searchHits: [SearchHit]
    ) {
        self.documentID = documentID
        self.sectionIndex = sectionIndex
        self.sectionCount = max(0, sectionCount)
        self.submittedSearchQuery = submittedSearchQuery
        self.searchHits = searchHits
    }
}

/// Focused presentation and action adapter bridging ``AppModel`` to approved
/// ``DocumentNavigationSidebarView`` (metadata/cover, TOC, bookmarks, and full-document search).
///
/// Captures render-time document, section, and search coordinates in ``DocumentNavigationSnapshot``
/// and rejects any stale callback prior to dispatching into ``AppModel``.
@MainActor
public enum ReaderDocumentNavigationAdapter {
    /// Projects ``AppModel`` into both an immutable ``DocumentNavigationPresentation`` and its
    /// matching ``DocumentNavigationSnapshot`` from a single coherent state read.
    ///
    /// Pass `libraryController` when available so operation-less `ReaderError`s originating from
    /// bookmark mutations (such as untagged `.malformedPayload` or `.workerNotReady`) surface on
    /// the Bookmarks tab instead of being dropped across both sidebar surfaces.
    public static func makePresentationAndSnapshot(
        from model: AppModel,
        libraryController: ReaderLibraryController? = nil
    ) -> (presentation: DocumentNavigationPresentation, snapshot: DocumentNavigationSnapshot) {
        guard let activeDocument = model.document.activeDocument else {
            return (.empty, .empty)
        }

        let isInteractive = model.isWorkerReady && !model.isShutDown && !model.document.isOpening
        let hasSections = !activeDocument.sections.isEmpty
        let clampedPosition = activeDocument.clampedPosition(model.document.position)
        let currentSectionIndex: Int? = hasSections ? clampedPosition.sectionIndex : nil

        let submittedQuery = model.search.submittedQuery
        let searchHits = model.search.hits
        let searchState = SearchPresentationState(
            submittedQuery: submittedQuery,
            hits: searchHits,
            isSearching: model.search.isSearching,
            error: model.search.error
        )

        let bookmarkErrorMessage: String? = bookmarkError(
            from: model.library.error,
            libraryController: libraryController
        )

        let presentation = DocumentNavigationPresentation(
            document: activeDocument,
            position: clampedPosition,
            bookmarks: model.library.bookmarks,
            search: searchState,
            isOpening: !isInteractive,
            isMutatingBookmarks: model.library.isMutatingBookmarks,
            bookmarkErrorMessage: bookmarkErrorMessage
        )

        let snapshot = DocumentNavigationSnapshot(
            documentID: activeDocument.id,
            sectionIndex: currentSectionIndex,
            sectionCount: activeDocument.sections.count,
            submittedSearchQuery: submittedQuery,
            searchHits: searchHits
        )

        return (presentation, snapshot)
    }

    public static func makePresentation(
        from model: AppModel,
        libraryController: ReaderLibraryController? = nil
    ) -> DocumentNavigationPresentation {
        makePresentationAndSnapshot(from: model, libraryController: libraryController).presentation
    }

    public static func makeSnapshot(from model: AppModel) -> DocumentNavigationSnapshot {
        makePresentationAndSnapshot(from: model).snapshot
    }

    /// Returns whether live audio narration is actively playing for the open document.
    ///
    /// Kept separate from ``makePresentationAndSnapshot(from:libraryController:)`` so Bookmarks
    /// and Search sidebar surfaces do not observe playback state transitions when the Contents tab
    /// is not active.
    public static func isAudioPlaying(in model: AppModel) -> Bool {
        model.isWorkerReady
            && !model.isShutDown
            && !model.document.isOpening
            && model.document.hasDocument
            && model.playback.state == .playing
    }

    /// Creates a SwiftUI `Binding<String>` for the search field that guards writes against
    /// stale document identity or active document-open transitions before forwarding to
    /// ``AppModel/updateSearchQuery(_:)``.
    public static func makeSearchQueryBinding(
        for model: AppModel,
        snapshot: DocumentNavigationSnapshot
    ) -> Binding<String> {
        Binding(
            get: { model.search.query },
            set: { newValue in
                guard isActiveDocumentCurrent(snapshot: snapshot, model: model) else {
                    return
                }
                model.updateSearchQuery(newValue)
            }
        )
    }

    // MARK: - Synchronous Stale-Callback Validation

    public static func validateSectionSelection(
        _ sectionIndex: Int,
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        guard isActiveDocumentCurrent(snapshot: snapshot, model: model),
              let activeDoc = model.document.activeDocument,
              activeDoc.sections.indices.contains(sectionIndex) else {
            return false
        }
        return true
    }

    public static func validateSectionStep(
        delta: Int,
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        guard delta != 0,
              isActiveDocumentCurrent(snapshot: snapshot, model: model),
              let expectedSection = snapshot.sectionIndex,
              model.document.position.sectionIndex == expectedSection,
              let activeDoc = model.document.activeDocument else {
            return false
        }
        let target = expectedSection + delta
        return activeDoc.sections.indices.contains(target)
    }

    public static func validateBookmarkJump(
        to position: ReadingPosition,
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        guard isActiveDocumentCurrent(snapshot: snapshot, model: model),
              let activeDoc = model.document.activeDocument,
              activeDoc.sections.indices.contains(position.sectionIndex),
              model.library.bookmarks.contains(where: { $0.position == position }) else {
            return false
        }
        return true
    }

    public static func validateBookmarkAdd(
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        guard isActiveDocumentCurrent(snapshot: snapshot, model: model),
              let expectedSection = snapshot.sectionIndex,
              model.document.position.sectionIndex == expectedSection,
              model.document.hasSections,
              !model.library.isMutatingBookmarks else {
            return false
        }
        return true
    }

    public static func validateBookmarkRemoval(
        at position: ReadingPosition,
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        guard isActiveDocumentCurrent(snapshot: snapshot, model: model),
              !model.library.isMutatingBookmarks,
              model.library.bookmarks.contains(where: { $0.position == position }) else {
            return false
        }
        return true
    }

    public static func validateSearchSubmission(
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        guard isActiveDocumentCurrent(snapshot: snapshot, model: model),
              model.document.hasSections,
              !model.search.isSearching else {
            return false
        }
        return true
    }

    public static func validateSearchClear(
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        isActiveDocumentCurrent(snapshot: snapshot, model: model)
    }

    public static func validateSearchHitSelection(
        _ hit: SearchHit,
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        guard isActiveDocumentCurrent(snapshot: snapshot, model: model),
              !model.search.isSearching,
              !snapshot.submittedSearchQuery.isEmpty,
              model.search.submittedQuery == snapshot.submittedSearchQuery,
              snapshot.searchHits.contains(hit),
              model.search.hits.contains(hit),
              let activeDoc = model.document.activeDocument,
              activeDoc.sections.indices.contains(hit.sectionIndex) else {
            return false
        }
        return true
    }

    // MARK: - Action Dispatch Construction

    /// Builds ``DocumentNavigationActions`` wired to ``AppModel`` with render-time stale-callback
    /// rejection before every dispatch.
    public static func makeActions(
        for model: AppModel,
        snapshot: DocumentNavigationSnapshot
    ) -> DocumentNavigationActions {
        DocumentNavigationActions(
            onSelectSection: { sectionIndex in
                guard validateSectionSelection(sectionIndex, snapshot: snapshot, model: model) else {
                    return
                }
                Task { @MainActor in
                    guard validateSectionSelection(sectionIndex, snapshot: snapshot, model: model) else {
                        return
                    }
                    await model.navigate(toSection: sectionIndex, chunk: 0, highlight: false)
                }
            },
            onStepSection: { delta in
                guard validateSectionStep(delta: delta, snapshot: snapshot, model: model) else {
                    return
                }
                Task { @MainActor in
                    guard validateSectionStep(delta: delta, snapshot: snapshot, model: model) else {
                        return
                    }
                    await model.shiftSection(by: delta)
                }
            },
            onJumpToBookmark: { position in
                guard validateBookmarkJump(to: position, snapshot: snapshot, model: model) else {
                    return
                }
                Task { @MainActor in
                    guard validateBookmarkJump(to: position, snapshot: snapshot, model: model) else {
                        return
                    }
                    await model.navigate(to: position, highlight: true)
                }
            },
            onAddBookmark: {
                guard validateBookmarkAdd(snapshot: snapshot, model: model) else {
                    return
                }
                Task { @MainActor in
                    guard validateBookmarkAdd(snapshot: snapshot, model: model) else {
                        return
                    }
                    await model.addBookmark()
                }
            },
            onRemoveBookmark: { position in
                guard validateBookmarkRemoval(at: position, snapshot: snapshot, model: model) else {
                    return
                }
                Task { @MainActor in
                    guard validateBookmarkRemoval(at: position, snapshot: snapshot, model: model) else {
                        return
                    }
                    await model.removeBookmark(at: position)
                }
            },
            onSubmitSearch: { rawQuery in
                guard validateSearchSubmission(snapshot: snapshot, model: model) else {
                    return
                }
                guard let normalized = SearchPresentationBuilder.normalizedSubmissionQuery(from: rawQuery) else {
                    model.clearSearch()
                    return
                }
                Task { @MainActor in
                    guard validateSearchSubmission(snapshot: snapshot, model: model) else {
                        return
                    }
                    await model.search(query: normalized)
                }
            },
            onClearSearch: {
                guard validateSearchClear(snapshot: snapshot, model: model) else {
                    return
                }
                model.clearSearch()
            },
            onSelectSearchHit: { hit in
                guard validateSearchHitSelection(hit, snapshot: snapshot, model: model) else {
                    return
                }
                Task { @MainActor in
                    guard validateSearchHitSelection(hit, snapshot: snapshot, model: model) else {
                        return
                    }
                    await model.selectSearchHit(hit)
                }
            }
        )
    }

    // MARK: - Private Helpers

    private static func isActiveDocumentCurrent(
        snapshot: DocumentNavigationSnapshot,
        model: AppModel
    ) -> Bool {
        guard !model.isShutDown,
              model.isWorkerReady,
              !model.document.isOpening,
              let expectedDocumentID = snapshot.documentID,
              model.document.activeDocument?.id == expectedDocumentID else {
            return false
        }
        return true
    }

    private static func bookmarkError(
        from error: ReaderError?,
        libraryController: ReaderLibraryController?
    ) -> String? {
        guard let error else { return nil }
        if ReaderLibraryAdapter.isRecentRemovalError(error) {
            return nil
        }
        if case .workerTerminated = error {
            return nil
        }
        if ReaderLibraryAdapter.isBookmarkError(error)
            || libraryController?.libraryErrorOriginatedFromBookmark == true {
            return error.errorDescription
        }
        return nil
    }
}
