import Foundation
import ReaderCore
import ReaderNavigationUI
import ReaderSidebarUI
import ReaderState
import Testing

extension ReaderSidebarUITestSuites {
@Suite("Sentence Queue Section/Selection Mode & Critical selectionRevision Stale Rejection", .serialized)
@MainActor
struct SentenceQueueAndSelectionRevisionTests {
    @Test("Section queue projects active chunk and dispatches readFrom; rejects stale section and document callbacks")
    func sectionQueueAndStaleSectionRejection() async {
        let backend = SidebarMockBackend()
        await backend.setOpenHandler { req in
            if req.path == "/tmp/book1.epub" {
                return SidebarTestFixtures.makeDocument(
                    id: req.document,
                    path: req.path,
                    title: "Book One",
                    sections: [
                        SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["S0.", "S1.", "S2."]),
                        SidebarTestFixtures.makeSection(index: 1, title: "Ch 2", texts: ["C0.", "C1."]),
                    ]
                )
            }
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Book Two",
                sections: [
                    SidebarTestFixtures.makeSection(index: 0, title: "B2 Ch 1", texts: ["B0.", "B1."]),
                ]
            )
        }
        let playback = SidebarMockPlayback()
        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/book1.epub")

        let (presentation0, snapshot0) = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model)
        #expect(!presentation0.isSelectionMode)
        #expect(presentation0.countText == "1 / 3")
        #expect(snapshot0.displayedSectionIndex == 0)

        let actions0 = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: snapshot0)
        #expect(actions0.onClearSelectionQueue == nil)

        // Clicking row 2 reads chunk 2 of section 0
        actions0.onReadSectionChunk(2)
        let startedChunk2 = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 2)
                && model.playback.isActive
        }
        #expect(startedChunk2)
        #expect(await playback.playedRequests.last?.text == "S2.")

        // Navigate to section 1 -> stale actions0 (section 0) MUST be rejected before dispatch!
        await model.navigate(toSection: 1, chunk: 0, highlight: false)
        let playedCountBeforeStaleSection = await playback.playedRequests.count
        #expect(!ReaderSentenceQueueAdapter.validateSectionChunkActivation(chunkIndex: 1, snapshot: snapshot0, model: model))
        actions0.onReadSectionChunk(1)
        await Task.yield()
        #expect(model.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(await playback.playedRequests.count == playedCountBeforeStaleSection)

        // Switch to Book Two -> stale snapshot from Book One MUST be rejected before dispatch!
        let snapshotDoc1Sec1 = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model).snapshot
        let actionsDoc1Sec1 = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: snapshotDoc1Sec1)
        await model.openDocument(path: "/tmp/book2.epub")

        let playedCountBeforeStaleDoc = await playback.playedRequests.count
        actionsDoc1Sec1.onReadSectionChunk(0)
        await Task.yield()
        #expect(await playback.playedRequests.count == playedCountBeforeStaleDoc)

        await model.shutdown()
    }

    @Test("Selection queue captures displayed selectionRevision, dispatches absolute index, rejects stale selectionRevision, and clears cleanly")
    func selectionQueueRevisionCaptureAndStaleRejection() async {
        let chunkGate = SidebarTestGate()
        let backend = SidebarMockBackend()
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Selection Book",
                sections: [
                    SidebarTestFixtures.makeSection(
                        index: 0,
                        title: "Chapter One",
                        texts: ["Doc sentence zero.", "Doc sentence one.", "Doc sentence two."]
                    ),
                ]
            )
        }

        let playback = SidebarMockPlayback()
        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/selection.epub")
        await model.navigate(toSection: 0, chunk: 1, highlight: false)
        let savedDocumentPosition = model.document.position

        // 1. Preparing state while chunk_selection is in flight
        await backend.setChunkSelectionHandler { _ in
            await chunkGate.enterAndWait()
            return ChunkSelectionResult(texts: ["First selection.", "Second selection.", "Third selection."])
        }
        let sectionSnapshot = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model).snapshot
        let sectionActions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: sectionSnapshot)

        let selectionTask1 = Task { @MainActor in
            await model.readSelection("First selection. Second selection. Third selection.")
        }
        await chunkGate.waitUntilEntered()

        let (preparingPresentation, preparingSnapshot) = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model)
        #expect(preparingPresentation.isSelectionMode)
        #expect(preparingPresentation.isPreparingSelection)
        let preparingActions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: preparingSnapshot)

        // While preparing, both old section clicks and preparing selection clicks must be rejected
        let playedWhilePreparing = await playback.playedRequests.count
        sectionActions.onReadSectionChunk(0)
        preparingActions.onReadSelectionChunk(0)
        await Task.yield()
        #expect(await playback.playedRequests.count == playedWhilePreparing)

        await chunkGate.release()
        await selectionTask1.value

        // 2. Selection revision 1 loaded: capture displayed selectionRevision at render time
        let (sel1Presentation, sel1Snapshot) = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model)
        #expect(sel1Presentation.isSelectionMode)
        #expect(!sel1Presentation.isPreparingSelection)
        #expect(sel1Presentation.totalCount == 3)
        #expect(sel1Presentation.countText == "1 / 3")
        let rev1 = sel1Snapshot.displayedSelectionRevision
        #expect(rev1 == model.playback.selectionRevision)
        #expect((rev1 ?? 0) > 0)

        let sel1Actions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: sel1Snapshot)

        // Clicking absolute index 2 replays "Third selection." with captured revision 1 without moving document.position
        sel1Actions.onReadSelectionChunk(2)
        let jumpedToSelIndex2 = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.playback.selectionIndex == 2
                && model.playback.currentSelectionText == "Third selection."
                && model.playback.activeRequest?.text == "Third selection."
        }
        #expect(jumpedToSelIndex2)
        let lastPlayedText = await playback.playedRequests.last?.text
        #expect(lastPlayedText == "Third selection.")
        #expect(model.document.position == savedDocumentPosition)

        // Old section-mode callback must also be rejected while narrating selection
        let playedBeforeStaleSectionClick = await playback.playedRequests.count
        sectionActions.onReadSectionChunk(0)
        await Task.yield()
        let playedAfterStaleSectionClick = await playback.playedRequests.count
        #expect(playedAfterStaleSectionClick == playedBeforeStaleSectionClick)
        #expect(model.playback.isNarratingSelection)

        // 3. Start selection revision 2 -> stale callbacks captured at revision 1 MUST be rejected before dispatch!
        await backend.setChunkSelectionHandler { _ in
            ChunkSelectionResult(texts: ["New alpha.", "New beta."])
        }
        await model.readSelection("New alpha. New beta.")
        let (sel2Presentation, sel2Snapshot) = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model)
        let rev2 = sel2Snapshot.displayedSelectionRevision
        #expect(rev2 != rev1)
        #expect(sel2Presentation.totalCount == 2)
        #expect(model.playback.selectionIndex == 0)

        let playedBeforeStaleRev1 = await playback.playedRequests.count
        let stopsBeforeStaleRev1 = await playback.stopCount
        #expect(ReaderSentenceQueueAdapter.validateSelectionChunkActivation(index: 1, snapshot: sel1Snapshot, model: model) == nil)
        #expect(!ReaderSentenceQueueAdapter.validateClearSelectionQueue(snapshot: sel1Snapshot, model: model))
        sel1Actions.onReadSelectionChunk(1)
        sel1Actions.onClearSelectionQueue?()
        await Task.yield()

        // Selection 2 remains completely undisturbed!
        #expect(model.playback.isNarratingSelection)
        #expect(model.playback.selectionRevision == rev2)
        #expect(model.playback.selectionIndex == 0)
        #expect(model.playback.currentSelectionText == "New alpha.")
        #expect(await playback.playedRequests.count == playedBeforeStaleRev1)
        #expect(await playback.stopCount == stopsBeforeStaleRev1)

        // 4. Valid "Back to Section" on revision 2 clears selection and restores section queue at saved position
        let sel2Actions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: sel2Snapshot)
        sel2Actions.onClearSelectionQueue?()
        let returnedToSection = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !model.playback.isNarratingSelection && model.playback.state == .idle
        }
        #expect(returnedToSection)
        let (restoredSectionPresentation, _) = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model)
        #expect(!restoredSectionPresentation.isSelectionMode)
        #expect(restoredSectionPresentation.countText == "2 / 3")
        #expect(model.document.position == savedDocumentPosition)

        await model.shutdown()
    }

    @Test("Stale Back-to-Section from preparing snapshot and loaded revision-R snapshot during selection-2 chunking are rejected")
    func staleClearSelectionAcrossPreparingAndChunkingRaces() async {
        let gate1 = SidebarTestGate()
        let gate2 = SidebarTestGate()
        let gate3 = SidebarTestGate()

        let backend = SidebarMockBackend()
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Race Book",
                sections: [
                    SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Line one.", "Line two."]),
                ]
            )
        }

        let playback = SidebarMockPlayback()
        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/race-book.epub")

        // 1. Capture preparing snapshot during selection 1 (selectionRevision == 0, isPreparing == true)
        await backend.setChunkSelectionHandler { _ in
            await gate1.enterAndWait()
            return ChunkSelectionResult(texts: ["Sel1 A.", "Sel1 B."])
        }
        let sel1Task = Task { @MainActor in
            await model.readSelection("Sel1 A. Sel1 B.")
        }
        await gate1.waitUntilEntered()
        #expect(model.playback.isChunkingSelection)
        let preparingRev0 = model.playback.selectionRevision
        let preparingSnapshot1 = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model).snapshot
        let preparingActions1 = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: preparingSnapshot1)
        #expect(ReaderSentenceQueueAdapter.validateClearSelectionQueue(snapshot: preparingSnapshot1, model: model))

        // Finish loading selection 1 (selectionRevision becomes 1, isChunkingSelection == false)
        await gate1.release()
        await sel1Task.value
        #expect(model.playback.isNarratingSelection)
        #expect(!model.playback.isChunkingSelection)
        #expect(model.playback.selectionRevision != preparingRev0)

        // Race 1a: Delayed Back-to-Section from preparingSnapshot1 MUST NOT stop loaded selection 1!
        let stopsBeforeStalePrep1 = await playback.stopCount
        #expect(!ReaderSentenceQueueAdapter.validateClearSelectionQueue(snapshot: preparingSnapshot1, model: model))
        preparingActions1.onClearSelectionQueue?()
        await Task.yield()
        #expect(model.playback.isNarratingSelection)
        #expect(await playback.stopCount == stopsBeforeStalePrep1)

        // Capture loaded snapshot at revision R (sel1Snapshot: isPreparing == false, rev == R)
        let (sel1Pres, sel1Snapshot) = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model)
        #expect(!sel1Pres.isPreparingSelection)
        let rev1 = sel1Snapshot.displayedSelectionRevision
        let sel1Actions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: sel1Snapshot)

        // 2. Start selection 2 chunking: AppModel clears selectionChunks, sets isChunkingSelection = true,
        //    and leaves selectionRevision at R until chunking completes!
        await backend.setChunkSelectionHandler { _ in
            await gate2.enterAndWait()
            return ChunkSelectionResult(texts: ["Sel2 A.", "Sel2 B."])
        }
        let sel2Task = Task { @MainActor in
            await model.readSelection("Sel2 A. Sel2 B.")
        }
        await gate2.waitUntilEntered()
        #expect(model.playback.isChunkingSelection)
        #expect(!model.playback.isNarratingSelection)
        #expect(model.playback.selectionRevision == rev1)

        // Race 1b: Delayed clear from preparingSnapshot1 (rev 0) while selection 2 is chunking MUST be rejected!
        // Race 2: Delayed clear from loaded sel1Snapshot (rev R) while selection 2 is chunking at rev R MUST be rejected!
        let stopsWhileSel2Chunking = await playback.stopCount
        #expect(!ReaderSentenceQueueAdapter.validateClearSelectionQueue(snapshot: preparingSnapshot1, model: model))
        #expect(!ReaderSentenceQueueAdapter.validateClearSelectionQueue(snapshot: sel1Snapshot, model: model))
        preparingActions1.onClearSelectionQueue?()
        sel1Actions.onClearSelectionQueue?()
        await Task.yield()
        #expect(model.playback.isChunkingSelection)
        #expect(await playback.stopCount == stopsWhileSel2Chunking)

        // Release selection 2 -> loads cleanly undisturbed!
        await gate2.release()
        await sel2Task.value
        #expect(model.playback.isNarratingSelection)
        #expect(model.playback.currentSelectionText == "Sel2 A.")
        #expect(model.playback.selectionRevision != rev1)

        // 3. Valid clear while preparing: capture preparing snapshot during selection 3 and clear while STILL chunking!
        await backend.setChunkSelectionHandler { _ in
            await gate3.enterAndWait()
            return ChunkSelectionResult(texts: ["Sel3 A."])
        }
        let sel3Task = Task { @MainActor in
            await model.readSelection("Sel3 A.")
        }
        await gate3.waitUntilEntered()
        let preparingSnapshot3 = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model).snapshot
        let preparingActions3 = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: preparingSnapshot3)
        #expect(ReaderSentenceQueueAdapter.validateClearSelectionQueue(snapshot: preparingSnapshot3, model: model))

        preparingActions3.onClearSelectionQueue?()
        let cancelledSel3 = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !model.playback.isChunkingSelection && !model.playback.isNarratingSelection
        }
        #expect(cancelledSel3)
        await gate3.release()
        await sel3Task.value
        #expect(!model.playback.isNarratingSelection)

        await model.shutdown()
    }

    @Test("Post-OCR in-place section replacement rejects stale pre-OCR section chunk clicks (even with matching chunk count)")
    func postOCRSectionReplacementRejectsStaleClicks() async {
        let backend = SidebarMockBackend()
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Scanned PDF",
                format: .pdf,
                sections: [
                    SidebarTestFixtures.makeSection(
                        index: 0,
                        title: "Page 1",
                        texts: ["Garbled text one.", "Garbled text two."],
                        needsOCR: true,
                        ocrApplied: false,
                        isOCRChunks: false
                    ),
                ]
            )
        }
        await backend.setOCRHandler { _ in
            OCRSectionResult(
                section: SidebarTestFixtures.makeSection(
                    index: 0,
                    title: "Page 1",
                    texts: ["Recognized OCR one.", "Recognized OCR two."],
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }

        let playback = SidebarMockPlayback()
        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/scanned.pdf")

        // Capture pre-OCR snapshot (section 0, 2 non-OCR chunks)
        let preOCRSnapshot = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model).snapshot
        let preOCRActions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: preOCRSnapshot)
        #expect(ReaderSentenceQueueAdapter.validateSectionChunkActivation(chunkIndex: 1, snapshot: preOCRSnapshot, model: model))

        // Run OCR in place -> replaces section 0 with 2 OCR chunks (same index & same count, different content/ocrApplied!)
        await model.runOCR()
        #expect(model.document.currentSection?.ocrApplied == true)
        #expect(model.document.currentChunks.count == 2)
        #expect(model.document.currentChunks[1].text == "Recognized OCR two.")

        // Delayed click from pre-OCR snapshot MUST be rejected!
        let playedBefore = await playback.playedRequests.count
        #expect(!ReaderSentenceQueueAdapter.validateSectionChunkActivation(chunkIndex: 1, snapshot: preOCRSnapshot, model: model))
        preOCRActions.onReadSectionChunk(1)
        await Task.yield()
        #expect(await playback.playedRequests.count == playedBefore)

        // Fresh post-OCR snapshot succeeds!
        let postOCRSnapshot = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model).snapshot
        let postOCRActions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: postOCRSnapshot)
        postOCRActions.onReadSectionChunk(1)
        let startedPostOCR = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1) && model.playback.isActive
        }
        #expect(startedPostOCR)
        #expect(await playback.playedRequests.last?.text == "Recognized OCR two.")

        await model.shutdown()
    }

    @Test("Inner @MainActor Task post-hop guards reject queue callbacks when AppModel mutates in the same synchronous turn")
    func postHopGuardsRejectSameTurnMutations() async {
        let openGate = SidebarTestGate()
        let backend = SidebarMockBackend()
        await backend.setOpenHandler { req in
            if req.path == "/tmp/next.epub" {
                await openGate.enterAndWait()
            }
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Book",
                sections: [
                    SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["A.", "B."]),
                ]
            )
        }
        let playback = SidebarMockPlayback()
        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/first.epub")

        // 1. Section chunk action fired synchronously, then openDocument starts in the SAME turn before the inner Task hops
        let secSnapshot = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model).snapshot
        let secActions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: secSnapshot)
        let playedBeforeSecHop = await playback.playedRequests.count

        secActions.onReadSectionChunk(1) // passes outer guard, schedules inner Task
        let openingTask = Task { @MainActor in
            await model.openDocument(path: "/tmp/next.epub")
        }
        // Let the open start (sets isOpening = true) and drain yields
        await openGate.waitUntilEntered()
        await Task.yield()
        #expect(await playback.playedRequests.count == playedBeforeSecHop)

        await openGate.release()
        await openingTask.value

        // 2. Selection chunk & clear actions fired synchronously, then shutdown happens in the same turn
        await model.readSelection("Sel X. Sel Y.")
        let selSnapshot = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model).snapshot
        let selActions = ReaderSentenceQueueAdapter.makeActions(for: model, snapshot: selSnapshot)
        let playedBeforeSelHop = await playback.playedRequests.count

        selActions.onReadSelectionChunk(1) // passes outer guard, schedules inner Task
        selActions.onClearSelectionQueue?() // passes outer guard, schedules inner Task
        await model.shutdown() // synchronously sets isShutDown = true before awaiting stop!
        await Task.yield()

        // Neither inner Task dispatched readSelectionChunk after shutdown
        #expect(await playback.playedRequests.count == playedBeforeSelHop)
    }
}
}
