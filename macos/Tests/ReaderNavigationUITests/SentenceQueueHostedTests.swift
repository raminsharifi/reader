import AppKit
import Foundation
import Observation
import ReaderCore
import ReaderDesign
import ReaderNavigationUI
import SwiftUI
import Testing

@Suite("ReaderNavigationUI Hosted Sentence Queue Panel", .serialized)
@MainActor
struct SentenceQueueHostedTests {
    @Observable
    @MainActor
    fileprivate final class QueueHostModel {
        var presentation: SentenceQueuePresentation
        var style: ReaderThemeStyle

        init(
            presentation: SentenceQueuePresentation,
            style: ReaderThemeStyle = ReaderThemeStyle(theme: .dark, fontSize: 16)
        ) {
            self.presentation = presentation
            self.style = style
        }
    }

    private struct QueueHostView: View {
        @Bindable var model: QueueHostModel
        let actions: SentenceQueueActions

        var body: some View {
            SentenceQueuePanelView(
                presentation: model.presentation,
                actions: actions
            )
            .readerThemeStyle(model.style)
        }
    }

    private static func makeSixtySentenceSection() -> DocumentSection {
        var chunks: [SpeechChunk] = []
        for idx in 0..<60 {
            chunks.append(
                SpeechChunk(
                    index: idx,
                    text: idx.isMultiple(of: 2) ? "First sentence." : "Second sentence.",
                    isOCR: idx == 59
                )
            )
        }
        return DocumentSection(index: 0, title: "Long Chapter", chunks: chunks)
    }

    @Test("Hosted queue tracks active sentence, auto-scrolls on update, and dispatches exact chunk index on repeated text")
    func hostedSectionQueueActiveTrackingAutoScrollAndRepeatedText() async throws {
        var sectionClicks: [Int] = []
        var selectionClicks: [Int] = []
        let section = Self.makeSixtySentenceSection()
        let docID = DocumentID(rawValue: 7)

        let model = QueueHostModel(
            presentation: .section(
                documentID: docID,
                section: section,
                activeChunkIndex: 0,
                playbackState: .playing,
                autoScrollToActive: true
            ),
            style: ReaderThemeStyle(
                theme: .dark,
                fontSize: 16,
                accessibility: ReaderAccessibilityPreferences(reduceMotion: true)
            )
        )
        let actions = SentenceQueueActions(
            onReadSectionChunk: { sectionClicks.append($0) },
            onReadSelectionChunk: { selectionClicks.append($0) }
        )

        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: QueueHostView(model: model, actions: actions),
            size: NSSize(width: 280, height: 320)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        let countElement = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueHeaderCount)
        )
        #expect((HostedTestHelpers.accessibilityLabel(of: countElement) ?? "").contains("1 / 60"))

        let row0ID = SentenceQueueItemID.sectionChunk(documentID: docID, sectionIndex: 0, chunkIndex: 0)
        let row0 = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueRow(row0ID))
        )
        #expect(HostedTestHelpers.isAccessibilitySelected(row0))
        #expect((HostedTestHelpers.accessibilityLabel(of: row0) ?? "").contains("Currently playing"))

        // Advance active sentence to index 59 (60th sentence, repeated text "Second sentence.")
        let row59ID = SentenceQueueItemID.sectionChunk(documentID: docID, sectionIndex: 0, chunkIndex: 59)
        model.presentation = .section(
            documentID: docID,
            section: section,
            activeChunkIndex: 59,
            playbackState: .playing,
            autoScrollToActive: true
        )

        let scrolledTo59 = await HostedTestHelpers.pumpMainRunLoop(timeout: 2.5) {
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.queueRow(row59ID)
            ) != nil
        }
        #expect(scrolledTo59)

        let updatedCount = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueHeaderCount)
        )
        #expect((HostedTestHelpers.accessibilityLabel(of: updatedCount) ?? "").contains("60 / 60"))

        let row59 = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueRow(row59ID))
        )
        #expect(HostedTestHelpers.isAccessibilitySelected(row59))
        let row59Label = HostedTestHelpers.accessibilityLabel(of: row59) ?? ""
        #expect(row59Label.contains("Sentence 60 of 60"))
        #expect(row59Label.contains("OCR recognized"))
        #expect(row59Label.contains("Second sentence."))

        // Clicking sentence 60 dispatches chunk index 59 (not chunk 1 which has identical text)
        #expect(HostedTestHelpers.performAccessibilityPress(on: row59))
        #expect(sectionClicks == [59])
        #expect(selectionClicks.isEmpty)

        // Verify scroll view moved past top when scrolled to the end of 60 items
        let scrollViews = HostedTestHelpers.findScrollViews(in: hosting)
        if let primaryScroll = scrollViews.first {
            #expect(primaryScroll.documentVisibleRect.origin.y > 0)
        }
    }

    @Test("Hosted queue supports selection queue preparing, click-to-read, and exiting back to section mode")
    func hostedSelectionQueueLifecycleAndActions() async throws {
        var sectionClicks: [Int] = []
        var selectionClicks: [Int] = []
        var clearSelectionCount = 0
        let docID = DocumentID(rawValue: 12)

        let model = QueueHostModel(
            presentation: .selection(
                documentID: docID,
                chunks: [],
                activeIndex: nil,
                isPreparing: true,
                selectionRevision: 1,
                sourceSectionTitle: "Chapter 4"
            )
        )
        let actions = SentenceQueueActions(
            onReadSectionChunk: { sectionClicks.append($0) },
            onReadSelectionChunk: { selectionClicks.append($0) },
            onClearSelectionQueue: { clearSelectionCount += 1 }
        )

        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: QueueHostView(model: model, actions: actions),
            size: NSSize(width: 280, height: 360)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        // Preparing selection shows loading state and selection badge
        #expect(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueLoadingState) != nil
        )
        #expect(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueSelectionBadge) != nil
        )

        // Transition to loaded selection queue with repeated sentences
        model.presentation = .selection(
            documentID: docID,
            chunks: ["Selected line.", "Selected line.", "Closing line."],
            activeIndex: 0,
            isPreparing: false,
            selectionRevision: 1,
            sourceSectionTitle: "Chapter 4",
            playbackState: .paused
        )

        let selRow1ID = SentenceQueueItemID.selectionChunk(documentID: docID, selectionRevision: 1, index: 1)
        let selectionLoaded = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.queueRow(selRow1ID)
            ) != nil
        }
        #expect(selectionLoaded)

        let selRow1 = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueRow(selRow1ID))
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: selRow1))
        #expect(selectionClicks == [1])
        #expect(sectionClicks.isEmpty)

        // Back to Section button fires onClearSelectionQueue
        let clearButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueClearSelectionButton)
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: clearButton))
        #expect(clearSelectionCount == 1)

        // Empty scanned PDF section displays OCR-specific empty state
        model.presentation = .section(
            documentID: docID,
            section: DocumentSection(index: 2, title: "Page 3", chunks: [], needsOCR: true),
            format: .pdf,
            activeChunkIndex: nil
        )
        let emptyShown = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueEmptyState) != nil
        }
        #expect(emptyShown)
        let emptyElement = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueEmptyState)
        )
        let emptyLabel = HostedTestHelpers.accessibilityLabel(of: emptyElement) ?? ""
        #expect(emptyLabel.contains("OCR"))
    }

    @Test("Hosted queue resets row identities cleanly across document switches and respects autoScrollToActive = false")
    func hostedQueueDocumentSwitchAndDisabledAutoScroll() async throws {
        var clickedChunks: [Int] = []
        let section = Self.makeSixtySentenceSection()
        let doc1 = DocumentID(rawValue: 1)
        let doc2 = DocumentID(rawValue: 2)

        let model = QueueHostModel(
            presentation: .section(
                documentID: doc1,
                section: section,
                activeChunkIndex: 0,
                autoScrollToActive: false
            ),
            style: ReaderThemeStyle(
                theme: .sepia,
                fontSize: 16,
                accessibility: ReaderAccessibilityPreferences(reduceMotion: true)
            )
        )
        let actions = SentenceQueueActions(onReadSectionChunk: { clickedChunks.append($0) })

        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: QueueHostView(model: model, actions: actions),
            size: NSSize(width: 280, height: 280)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        let doc1Row0ID = SentenceQueueItemID.sectionChunk(documentID: doc1, sectionIndex: 0, chunkIndex: 0)
        #expect(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueRow(doc1Row0ID)) != nil
        )

        // Advance active index to 59 with autoScrollToActive == false: count updates, scroll stays near top
        model.presentation = .section(
            documentID: doc1,
            section: section,
            activeChunkIndex: 59,
            autoScrollToActive: false
        )
        let countUpdated = await HostedTestHelpers.pumpMainRunLoop {
            guard let countEl = HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.queueHeaderCount
            ) else {
                return false
            }
            return (HostedTestHelpers.accessibilityLabel(of: countEl) ?? "").contains("60 / 60")
        }
        #expect(countUpdated)
        if let primaryScroll = HostedTestHelpers.findScrollViews(in: hosting).first {
            #expect(primaryScroll.documentVisibleRect.origin.y == 0)
        }

        // Switch documentID from doc1 -> doc2: old doc1 row IDs disappear and new doc2 row IDs mount cleanly
        let doc2Row0ID = SentenceQueueItemID.sectionChunk(documentID: doc2, sectionIndex: 0, chunkIndex: 0)
        model.presentation = .section(
            documentID: doc2,
            section: section,
            activeChunkIndex: 0,
            autoScrollToActive: true
        )
        let switchedToDoc2 = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueRow(doc2Row0ID)) != nil
                && HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueRow(doc1Row0ID)) == nil
        }
        #expect(switchedToDoc2)

        let doc2Row0 = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueRow(doc2Row0ID))
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: doc2Row0))
        #expect(clickedChunks == [0])
    }
}
