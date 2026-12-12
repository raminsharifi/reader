import Foundation
import ReaderCore
import ReaderNavigationUI
import ReaderState

/// Immutable render-time snapshot of sentence queue mode and coordinates.
///
/// Captures the exact displayed `documentID`, `sectionIndex`, and `selectionRevision` at render
/// time so section-chunk and selection-chunk callbacks can reject stale dispatches and pass the
/// displayed `selectionRevision` verbatim to ``AppModel/readSelectionChunk(at:selectionRevision:)``.
public struct SentenceQueueRenderSnapshot: Hashable, Sendable {
    public enum Mode: Hashable, Sendable {
        case empty
        case section(sectionIndex: Int, chunkCount: Int)
        case selection(selectionRevision: Int, chunkCount: Int, isPreparing: Bool)
    }

    public let documentID: DocumentID?
    public let mode: Mode
    public let sectionContentDigest: UInt64?

    public static let empty = SentenceQueueRenderSnapshot(documentID: nil, mode: .empty)

    public init(
        documentID: DocumentID?,
        mode: Mode,
        sectionContentDigest: UInt64? = nil
    ) {
        self.documentID = documentID
        self.mode = mode
        self.sectionContentDigest = sectionContentDigest
    }

    /// The `selectionRevision` rendered when this snapshot represents a selection queue, else `nil`.
    public var displayedSelectionRevision: Int? {
        if case let .selection(revision, _, _) = mode {
            return revision
        }
        return nil
    }

    /// The `sectionIndex` rendered when this snapshot represents a section queue, else `nil`.
    public var displayedSectionIndex: Int? {
        if case let .section(sectionIndex, _) = mode {
            return sectionIndex
        }
        return nil
    }
}

/// Focused presentation and action adapter bridging ``AppModel`` to approved
/// ``SentenceQueuePanelView`` in both section and selection narration modes.
@MainActor
public enum ReaderSentenceQueueAdapter {
    /// Projects ``AppModel`` into both an immutable ``SentenceQueuePresentation`` and its exact
    /// matching ``SentenceQueueRenderSnapshot`` from a single coherent state read.
    ///
    /// Critical invariant: the `selectionRevision` passed to ``SentenceQueuePresentation/selection``
    /// and the `selectionRevision` stored in ``SentenceQueueRenderSnapshot`` are captured from the
    /// same read so row activations always pass the exact displayed revision to
    /// ``AppModel/readSelectionChunk(at:selectionRevision:)``.
    public static func makePresentationAndSnapshot(
        from model: AppModel,
        autoScrollToActive: Bool = true,
        scrollRequestToken: Int = 0
    ) -> (presentation: SentenceQueuePresentation, snapshot: SentenceQueueRenderSnapshot) {
        guard let activeDoc = model.document.activeDocument else {
            let emptyPresentation = SentenceQueuePresentation(
                documentID: nil,
                mode: .section(
                    sectionIndex: 0,
                    sectionTitle: "",
                    format: .epub,
                    chunks: [],
                    activeChunkIndex: nil,
                    needsOCR: false
                ),
                playbackState: .idle,
                autoScrollToActive: autoScrollToActive,
                scrollRequestToken: scrollRequestToken
            )
            return (emptyPresentation, .empty)
        }

        let currentSection = model.document.currentSection
        let playbackState = model.playback.state

        if model.playback.isChunkingSelection {
            let displayedRevision = model.playback.selectionRevision
            let presentation = SentenceQueuePresentation.selection(
                documentID: activeDoc.id,
                chunks: [],
                activeIndex: nil,
                isPreparing: true,
                selectionRevision: displayedRevision,
                sourceSectionTitle: currentSection?.title,
                playbackState: playbackState,
                autoScrollToActive: autoScrollToActive,
                scrollRequestToken: scrollRequestToken
            )
            let snapshot = SentenceQueueRenderSnapshot(
                documentID: activeDoc.id,
                mode: .selection(
                    selectionRevision: displayedRevision,
                    chunkCount: 0,
                    isPreparing: true
                )
            )
            return (presentation, snapshot)
        }

        if model.playback.isNarratingSelection {
            let chunks = model.playback.selectionChunks
            let activeIndex = model.playback.selectionIndex
            let displayedRevision = model.playback.selectionRevision
            let presentation = SentenceQueuePresentation.selection(
                documentID: activeDoc.id,
                chunks: chunks,
                activeIndex: activeIndex,
                isPreparing: false,
                selectionRevision: displayedRevision,
                sourceSectionTitle: currentSection?.title,
                playbackState: playbackState,
                autoScrollToActive: autoScrollToActive,
                scrollRequestToken: scrollRequestToken
            )
            let snapshot = SentenceQueueRenderSnapshot(
                documentID: activeDoc.id,
                mode: .selection(
                    selectionRevision: displayedRevision,
                    chunkCount: chunks.count,
                    isPreparing: false
                )
            )
            return (presentation, snapshot)
        }

        guard let currentSection else {
            let emptyPresentation = SentenceQueuePresentation(
                documentID: activeDoc.id,
                mode: .section(
                    sectionIndex: 0,
                    sectionTitle: "",
                    format: activeDoc.format,
                    chunks: [],
                    activeChunkIndex: nil,
                    needsOCR: false
                ),
                playbackState: playbackState,
                autoScrollToActive: autoScrollToActive,
                scrollRequestToken: scrollRequestToken
            )
            return (
                emptyPresentation,
                SentenceQueueRenderSnapshot(documentID: activeDoc.id, mode: .empty)
            )
        }

        let activeChunkIndex: Int? = if currentSection.chunks.isEmpty {
            nil
        } else {
            model.document.highlightedChunkIndex ?? model.document.position.chunkIndex
        }

        let presentation = SentenceQueuePresentation.section(
            documentID: activeDoc.id,
            section: currentSection,
            format: activeDoc.format,
            activeChunkIndex: activeChunkIndex,
            playbackState: playbackState,
            autoScrollToActive: autoScrollToActive,
            scrollRequestToken: scrollRequestToken
        )
        let snapshot = SentenceQueueRenderSnapshot(
            documentID: activeDoc.id,
            mode: .section(
                sectionIndex: currentSection.index,
                chunkCount: currentSection.chunks.count
            ),
            sectionContentDigest: Self.sectionContentDigest(for: currentSection)
        )
        return (presentation, snapshot)
    }

    public static func makePresentation(
        from model: AppModel,
        autoScrollToActive: Bool = true,
        scrollRequestToken: Int = 0
    ) -> SentenceQueuePresentation {
        makePresentationAndSnapshot(
            from: model,
            autoScrollToActive: autoScrollToActive,
            scrollRequestToken: scrollRequestToken
        ).presentation
    }

    // MARK: - Synchronous Stale-Callback Validation

    /// Validates whether a section-queue row activation from `snapshot` is still current and safe to dispatch.
    public static func validateSectionChunkActivation(
        chunkIndex: Int,
        snapshot: SentenceQueueRenderSnapshot,
        model: AppModel
    ) -> Bool {
        guard case let .section(capturedSectionIndex, capturedChunkCount) = snapshot.mode,
              isDocumentReadyAndCurrent(snapshot: snapshot, model: model),
              !model.playback.isChunkingSelection,
              !model.playback.isNarratingSelection,
              let currentSection = model.document.currentSection,
              currentSection.index == capturedSectionIndex,
              model.document.position.sectionIndex == capturedSectionIndex,
              currentSection.chunks.count == capturedChunkCount,
              currentSection.chunks.indices.contains(chunkIndex) else {
            return false
        }
        if let expectedDigest = snapshot.sectionContentDigest,
           Self.sectionContentDigest(for: currentSection) != expectedDigest {
            return false
        }
        return true
    }

    /// Validates whether a selection-queue row activation from `snapshot` is still current and returns
    /// the captured `selectionRevision` to pass to ``AppModel/readSelectionChunk(at:selectionRevision:)``.
    public static func validateSelectionChunkActivation(
        index: Int,
        snapshot: SentenceQueueRenderSnapshot,
        model: AppModel
    ) -> Int? {
        guard case let .selection(capturedRevision, _, isPreparing) = snapshot.mode,
              !isPreparing,
              isDocumentReadyAndCurrent(snapshot: snapshot, model: model),
              !model.playback.isChunkingSelection,
              model.playback.isNarratingSelection,
              model.playback.selectionRevision == capturedRevision,
              model.playback.selectionChunks.indices.contains(index) else {
            return nil
        }
        return capturedRevision
    }

    /// Validates whether clearing the selection queue ("Back to Section") from `snapshot` is still current.
    ///
    /// Enforces strict preparing-vs-loaded state and `selectionRevision` isolation:
    /// - A snapshot captured while preparing requires live `isChunkingSelection == true` AND matching `selectionRevision`.
    /// - A snapshot captured while loaded requires live `isChunkingSelection == false`, active selection narration,
    ///   AND matching `selectionRevision`.
    public static func validateClearSelectionQueue(
        snapshot: SentenceQueueRenderSnapshot,
        model: AppModel
    ) -> Bool {
        guard case let .selection(capturedRevision, _, isPreparing) = snapshot.mode,
              isDocumentReadyAndCurrent(snapshot: snapshot, model: model),
              model.playback.selectionRevision == capturedRevision else {
            return false
        }
        if isPreparing {
            return model.playback.isChunkingSelection
        }
        return !model.playback.isChunkingSelection && model.playback.isNarratingSelection
    }

    // MARK: - Action Dispatch Construction

    /// Builds ``SentenceQueueActions`` wired to ``AppModel``, capturing the displayed
    /// `selectionRevision` from `snapshot` and rejecting stale callbacks prior to dispatch.
    public static func makeActions(
        for model: AppModel,
        snapshot: SentenceQueueRenderSnapshot
    ) -> SentenceQueueActions {
        let clearSelectionAction: (@MainActor @Sendable () -> Void)?
        if case .selection = snapshot.mode {
            clearSelectionAction = {
                guard validateClearSelectionQueue(snapshot: snapshot, model: model) else {
                    return
                }
                Task { @MainActor in
                    guard validateClearSelectionQueue(snapshot: snapshot, model: model) else {
                        return
                    }
                    await model.stopPlayback()
                }
            }
        } else {
            clearSelectionAction = nil
        }

        return SentenceQueueActions(
            onReadSectionChunk: { chunkIndex in
                guard validateSectionChunkActivation(
                    chunkIndex: chunkIndex,
                    snapshot: snapshot,
                    model: model
                ) else {
                    return
                }
                Task { @MainActor in
                    guard validateSectionChunkActivation(
                        chunkIndex: chunkIndex,
                        snapshot: snapshot,
                        model: model
                    ) else {
                        return
                    }
                    await model.readFrom(chunkIndex: chunkIndex)
                }
            },
            onReadSelectionChunk: { absoluteIndex in
                guard let capturedRevision = validateSelectionChunkActivation(
                    index: absoluteIndex,
                    snapshot: snapshot,
                    model: model
                ) else {
                    return
                }
                Task { @MainActor in
                    guard let validatedRevision = validateSelectionChunkActivation(
                        index: absoluteIndex,
                        snapshot: snapshot,
                        model: model
                    ), validatedRevision == capturedRevision else {
                        return
                    }
                    await model.readSelectionChunk(
                        at: absoluteIndex,
                        selectionRevision: capturedRevision
                    )
                }
            },
            onClearSelectionQueue: clearSelectionAction
        )
    }

    // MARK: - Private Helpers

    private static func isDocumentReadyAndCurrent(
        snapshot: SentenceQueueRenderSnapshot,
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

    /// Deterministic 64-bit FNV-1a digest of section OCR state and chunk contents used to reject
    /// delayed section-chunk activations after in-place section replacement (e.g., post-OCR updates).
    private static func sectionContentDigest(for section: DocumentSection) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211

        @inline(__always)
        func mixByte(_ byte: UInt8) {
            hash ^= UInt64(byte)
            hash &*= prime
        }

        @inline(__always)
        func mixInt(_ value: Int) {
            var bits = UInt64(bitPattern: Int64(value))
            for _ in 0..<8 {
                mixByte(UInt8(truncatingIfNeeded: bits))
                bits >>= 8
            }
        }

        mixInt(section.index)
        mixByte(section.ocrApplied ? 1 : 0)
        mixByte(section.needsOCR ? 1 : 0)
        mixInt(section.chunks.count)
        for chunk in section.chunks {
            mixInt(chunk.index)
            mixByte(chunk.isOCR ? 1 : 0)
            mixInt(chunk.text.utf8.count)
            for byte in chunk.text.utf8 {
                mixByte(byte)
            }
        }
        return hash
    }
}
