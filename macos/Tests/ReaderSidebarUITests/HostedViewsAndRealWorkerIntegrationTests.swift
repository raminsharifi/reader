import AppKit
import Foundation
import Observation
import os
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import ReaderNavigationUI
import ReaderSidebarUI
import ReaderState
import ReaderWorker
import SwiftUI
import Testing

extension ReaderSidebarUITestSuites {
@Suite("Hosted SwiftUI Views, Themes, Shell Capabilities, and Real ReaderWorker Integration", .serialized)
@MainActor
struct HostedViewsAndRealWorkerIntegrationTests {
    @Test("ReaderWelcomeView hosts approved LibraryWelcomeView across dark/light/sepia, resumes featured doc, and invokes external picker")
    func hostedWelcomeViewFlowsAndThemes() async throws {
        let workspace = try TemporarySidebarWorkspace(prefix: "HostedWelcome")
        defer { workspace.cleanup() }

        let bookURL = workspace.fileURL("featured.epub")
        let missingURL = workspace.fileURL("deleted.pdf")
        try Data("epub".utf8).write(to: bookURL)

        let featuredEntry = SidebarTestFixtures.makeEntry(path: bookURL.path, title: "Featured Novel", totalSections: 5)
        let missingEntry = SidebarTestFixtures.makeEntry(path: missingURL.path, title: "Missing Paper", format: .pdf, totalSections: 3)

        let backend = SidebarMockBackend(recent: [featuredEntry, missingEntry])
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Featured Novel",
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Opening line."])],
                recent: [featuredEntry, missingEntry]
            )
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController()
        await model.bootstrap()

        var pickerInvocations = 0
        let rootView = ReaderWelcomeView(
            model: model,
            controller: controller,
            onOpenDocumentPicker: { pickerInvocations += 1 }
        )

        let (window, hosting) = HostedSidebarHelpers.makeHostedWindow(
            rootView: rootView,
            size: NSSize(width: 960, height: 700)
        )
        defer { HostedSidebarHelpers.closeWindow(window) }

        // Async live file-existence monitor detects missingURL off main thread without blocking initial render
        let detectedMissing = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 3.0) {
            controller.unavailableDocumentPaths.contains(missingURL.path)
                && !controller.unavailableDocumentPaths.contains(bookURL.path)
        }
        #expect(detectedMissing)

        // Verify approved LibraryWelcomeView identifiers are preserved
        #expect(HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.welcomeRoot) != nil)
        let openAnother = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.welcomeSecondaryOpenAction)
        )
        HostedSidebarHelpers.performAccessibilityPress(on: openAnother)
        #expect(pickerInvocations == 1)

        // Verify missing recent open button is disabled while its remove button stays enabled
        let missingOpenButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: missingURL.path))
        )
        let missingRemoveButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.welcomeRecentRemoveButton(for: missingURL.path))
        )
        #expect(!HostedSidebarHelpers.isAccessibilityEnabled(missingOpenButton))
        #expect(HostedSidebarHelpers.isAccessibilityEnabled(missingRemoveButton))

        // Switch themes dynamically across dark, light, and sepia
        for theme in ReaderTheme.allCases {
            await model.setTheme(theme)
            HostedSidebarHelpers.spinMainRunLoop(cycles: 2)
            #expect(HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.welcomeHeroCard) != nil)
        }

        // Press primary Resume reading button -> opens featured document
        let primaryAction = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.welcomePrimaryAction)
        )
        HostedSidebarHelpers.performAccessibilityPress(on: primaryAction)

        let resumed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 3.0) {
            model.document.activeDocument?.path == bookURL.path
        }
        #expect(resumed)

        await model.shutdown()
    }

    @Test("ReaderSidebarView unites Book (Contents/Bookmarks/Search + cover) and Library tabs, and ReaderSentenceQueueView handles section and selection modes")
    func hostedSidebarAndQueueViews() async throws {
        let coverPNG = try SidebarTestFixtures.makePNGData(width: 80, height: 110)
        let hit = SearchHit(sectionIndex: 1, sectionTitle: "Part Two", chunkIndex: 1, snippet: "Target beacon phrase.")
        let bookEntry = SidebarTestFixtures.makeEntry(path: "/tmp/sidebar-book.epub", title: "Sidebar Odyssey", totalSections: 2)

        let backend = SidebarMockBackend(recent: [bookEntry])
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Sidebar Odyssey",
                author: "Grace Hopper",
                coverImageData: coverPNG,
                sections: [
                    SidebarTestFixtures.makeSection(index: 0, title: "Part One", texts: ["First line.", "Second line."]),
                    SidebarTestFixtures.makeSection(index: 1, title: "Part Two", texts: ["Third line.", "Target beacon phrase."]),
                ],
                recent: [bookEntry]
            )
        }
        await backend.setSearchHandler { _ in SearchDocumentResult(hits: [hit]) }
        await backend.setChunkSelectionHandler { _ in
            ChunkSelectionResult(texts: ["Selected alpha.", "Selected beta."])
        }

        let playback = SidebarMockPlayback()
        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await model.bootstrap()
        await model.openDocument(path: bookEntry.filePath)

        let navModel = ReaderSidebarNavigationModel(
            selectedSection: .document,
            selectedDocumentTab: .contents,
            libraryController: ReaderLibraryController(fileExistenceProbe: { _ in true })
        )
        let capabilities = ReaderSidebarShellCapabilities(
            appModel: model,
            libraryController: navModel.libraryController
        )
        #expect(!capabilities.shouldShowWelcome)
        #expect(capabilities.canBookmarkCurrentPassage)
        #expect(capabilities.canSearchDocument)
        #expect(capabilities.canToggleQueuePanel)

        var pickerClicks = 0
        let compositeView = HStack(spacing: 0) {
            ReaderSidebarView(
                model: model,
                navigation: navModel,
                onOpenDocumentPicker: { pickerClicks += 1 }
            )
            .frame(width: 320)

            ReaderSentenceQueueView(
                model: model,
                respectsPanelVisibility: true
            )
            .frame(width: 300)
        }

        let (window, hosting) = HostedSidebarHelpers.makeHostedWindow(
            rootView: compositeView,
            size: NSSize(width: 660, height: 680)
        )
        defer { HostedSidebarHelpers.closeWindow(window) }

        // 1. Book metadata card with active metadata & cover presentation is visible on Book -> Contents
        let metadataCard = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.metadataCard)
        )
        let metadataLabel = HostedSidebarHelpers.accessibilityLabel(of: metadataCard) ?? ""
        #expect(metadataLabel.contains("Sidebar Odyssey"))
        #expect(metadataLabel.contains("Grace Hopper"))
        #expect(BookCoverDecoder.decodeImage(from: model.document.activeDocument?.coverImageData) != nil)
        #expect(HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.sidebar) != nil)
        #expect(HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queuePanel) != nil)

        // 2. Press TOC Next button -> moves to Part Two
        let nextButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocNextButton)
        )
        HostedSidebarHelpers.performAccessibilityPress(on: nextButton)
        let movedToPartTwo = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position.sectionIndex == 1
        }
        #expect(movedToPartTwo)

        // 3. Switch to Bookmarks tab and add bookmark
        let bookmarksTab = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tabButton(.bookmarks))
        )
        HostedSidebarHelpers.performAccessibilityPress(on: bookmarksTab)
        let switchedToBookmarks = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedDocumentTab == .bookmarks
                && HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.bookmarksAddButton) != nil
        }
        #expect(switchedToBookmarks)

        let addBookmarkButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.bookmarksAddButton)
        )
        HostedSidebarHelpers.performAccessibilityPress(on: addBookmarkButton)
        let bookmarkAdded = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.library.bookmarks.count == 1
        }
        #expect(bookmarkAdded)

        // 3b. Switch to Search tab, submit search, click search hit row, and jump with highlight
        let searchTab = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tabButton(.search))
        )
        HostedSidebarHelpers.performAccessibilityPress(on: searchTab)
        let switchedToSearch = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedDocumentTab == .search
                && HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchSubmitButton) != nil
        }
        #expect(switchedToSearch)

        model.updateSearchQuery("beacon")
        HostedSidebarHelpers.spinMainRunLoop(cycles: 2)
        let searchSubmit = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchSubmitButton)
        )
        HostedSidebarHelpers.performAccessibilityPress(on: searchSubmit)
        let searchHitRowID = ReaderNavigationAccessibilityID.searchHitRow(
            SearchHitID(position: hit.position, resultIndex: 0)
        )
        let hitAppeared = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedSidebarHelpers.findElement(in: hosting, identifier: searchHitRowID) != nil
        }
        #expect(hitAppeared)

        let hitRow = try #require(HostedSidebarHelpers.findElement(in: hosting, identifier: searchHitRowID))
        HostedSidebarHelpers.performAccessibilityPress(on: hitRow)
        let jumpedFromSearchHit = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position == hit.position && model.document.highlightedChunkIndex == hit.chunkIndex
        }
        #expect(jumpedFromSearchHit)

        // 4. Switch to Library section via sidebar section switcher and press Open…
        let librarySectionButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderSidebarAccessibilityID.sectionButton(.library))
        )
        HostedSidebarHelpers.performAccessibilityPress(on: librarySectionButton)
        let switchedToLibrary = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedSection == .library
                && HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.sidebarRoot) != nil
                && HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.sidebarOpenButton) != nil
        }
        #expect(switchedToLibrary)

        let sidebarOpenButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.sidebarOpenButton)
        )
        HostedSidebarHelpers.performAccessibilityPress(on: sidebarOpenButton)
        #expect(pickerClicks == 1)

        // 5. Activate sentence queue row 1 in section mode via accessibility press
        let docID = try #require(model.document.activeDocument?.id)
        let sectionRow1ID = ReaderNavigationAccessibilityID.queueRow(
            .sectionChunk(documentID: docID, sectionIndex: 1, chunkIndex: 1)
        )
        let sectionRow1 = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: sectionRow1ID)
        )
        HostedSidebarHelpers.performAccessibilityPress(on: sectionRow1)
        let startedSectionChunk1 = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 1)
                && model.playback.isActive
        }
        #expect(startedSectionChunk1)

        // 6. Enter selection queue mode, click selection row 1 (absolute index 1), then press Back to Section
        await model.readSelection("Selected alpha. Selected beta.")
        let selectionRevision = model.playback.selectionRevision
        let selRow1ID = ReaderNavigationAccessibilityID.queueRow(
            .selectionChunk(documentID: docID, selectionRevision: selectionRevision, index: 1)
        )
        let selRowAppeared = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedSidebarHelpers.findElement(in: hosting, identifier: selRow1ID) != nil
        }
        #expect(selRowAppeared)

        let selRow1 = try #require(HostedSidebarHelpers.findElement(in: hosting, identifier: selRow1ID))
        HostedSidebarHelpers.performAccessibilityPress(on: selRow1)
        let jumpedSel1 = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.playback.selectionIndex == 1 && model.playback.currentSelectionText == "Selected beta."
        }
        #expect(jumpedSel1)
        #expect(model.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 1))

        let clearSelectionButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queueClearSelectionButton)
        )
        HostedSidebarHelpers.performAccessibilityPress(on: clearSelectionButton)
        let cleared = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !model.playback.isNarratingSelection
                && HostedSidebarHelpers.findElement(in: hosting, identifier: sectionRow1ID) != nil
        }
        #expect(cleared)

        // 7. Toggle queue panel visibility via shell capability
        capabilities.toggleQueuePanel()
        let hidden = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.queuePanel) == nil
        }
        #expect(hidden)

        await model.shutdown()
    }

    @Test("Adapters observe only domain-relevant properties so unrelated playback and search updates do not invalidate sibling surfaces")
    func efficientObservationIsolation() async {
        let entry = SidebarTestFixtures.makeEntry(path: "/tmp/obs.epub", title: "Observation Book", totalSections: 2)
        let backend = SidebarMockBackend(recent: [entry])
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Observation Book",
                sections: [
                    SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Sentence one.", "Sentence two."]),
                    SidebarTestFixtures.makeSection(index: 1, title: "Ch 2", texts: ["Sentence three."]),
                ],
                recent: [entry]
            )
        }

        let playback = SidebarMockPlayback()
        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })
        await model.bootstrap()
        await model.openDocument(path: entry.filePath)

        await model.readFrom(chunkIndex: 0)

        // 1. Library adapter when ready should NOT invalidate when playback play/pause, statusMessage, or search query changes.
        let libraryInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        } onChange: {
            libraryInvalidated.withLock { $0 = true }
        }

        model.updateSearchQuery("unrelated")
        await model.playPause() // playing -> paused (changes playback.state and statusMessage)
        #expect(!libraryInvalidated.withLock { $0 })

        // 2. Document navigation adapter should NOT invalidate when playback toggles play/pause.
        let navInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = ReaderDocumentNavigationAdapter.makePresentationAndSnapshot(from: model)
        } onChange: {
            navInvalidated.withLock { $0 = true }
        }

        await model.playPause() // paused -> playing
        #expect(!navInvalidated.withLock { $0 })

        // 3. Sentence queue adapter should NOT invalidate when search query changes.
        let queueInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model)
        } onChange: {
            queueInvalidated.withLock { $0 = true }
        }

        model.updateSearchQuery("another query")
        #expect(!queueInvalidated.withLock { $0 })

        await model.shutdown()
    }

    @Test("Real ReaderWorker end-to-end integration with isolated temporary library, generated PDFs, bookmarks, search, queue, and missing-file detection")
    func realWorkerEndToEndIntegration() async throws {
        let workspace = try TemporarySidebarWorkspace(prefix: "SidebarRealWorker")
        defer { workspace.cleanup() }

        let pdf1 = workspace.fileURL("First Chronicle.pdf")
        let pdf2 = workspace.fileURL("Second Chronicle.pdf")
        try SidebarTestFixtures.createSearchablePDF(
            at: pdf1,
            pages: [
                "First page opening sentence. Second sentence on page one.",
                "Page two contains the compass keyword. Another concluding sentence.",
            ]
        )
        try SidebarTestFixtures.createSearchablePDF(
            at: pdf2,
            pages: [
                "Standalone second document sentence.",
            ]
        )

        // Session 1: boot real ReaderWorker against isolated temp library.json, open both PDFs,
        // bookmark, search, jump to hit, narrate selection with headless audio output, and shut down.
        do {
            let config = try SidebarTestFixtures.realWorkerConfiguration(libraryURL: workspace.libraryURL)
            let worker = ReaderWorker(configuration: config)
            let audioOutput = HeadlessSidebarAudioOutput()
            let playback = AudioPlaybackService(speech: worker, output: audioOutput)
            let model = AppModel(services: ReaderServices(backend: worker, playback: playback))

            await model.bootstrap()
            #expect(model.isWorkerReady)

            await model.openDocument(path: pdf2.path)
            await model.openDocument(path: pdf1.path)
            #expect(model.library.recent.count == 2)
            #expect(model.document.activeDocument?.path == pdf1.path)

            // Use ReaderDocumentNavigationAdapter to search for "compass" and jump to hit on Page 2
            let searchSnapshot = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
            let searchActions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: searchSnapshot)
            searchActions.onSubmitSearch("compass")
            let foundCompass = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 5.0) {
                !model.search.isSearching && !model.search.hits.isEmpty
            }
            #expect(foundCompass)

            let hit = try #require(model.search.hits.first)
            #expect(hit.sectionIndex == 1)

            let hitSnapshot = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
            let hitActions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: hitSnapshot)
            hitActions.onSelectSearchHit(hit)
            let jumped = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 5.0) {
                model.document.position == hit.position
            }
            #expect(jumped)

            // Add bookmark at the search hit position via adapter
            let bookmarkSnapshot = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
            let bookmarkActions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: bookmarkSnapshot)
            bookmarkActions.onAddBookmark()
            let bookmarked = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 5.0) {
                model.library.bookmarks.count == 1
            }
            #expect(bookmarked)

            // Real worker chunk_selection + ReaderSentenceQueueAdapter selection mode verification
            await model.readSelection("First real selection sentence. Second real selection sentence.")
            let (selPresentation, selSnapshot) = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(from: model)
            #expect(selPresentation.isSelectionMode)
            #expect(selPresentation.totalCount == 2)
            let rev = try #require(selSnapshot.displayedSelectionRevision)
            #expect(rev == model.playback.selectionRevision)

            await model.stopPlayback()
            await model.flushPendingPersistence()
            await model.shutdown()
            #expect(FileManager.default.fileExists(atPath: workspace.libraryURL.path))
        }

        // Delete pdf2 on disk before Session 2 to verify real async missing-file detection!
        try FileManager.default.removeItem(at: pdf2)

        // Session 2: fresh real ReaderWorker reading the SAME temporary library.json
        do {
            let config = try SidebarTestFixtures.realWorkerConfiguration(libraryURL: workspace.libraryURL)
            let worker = ReaderWorker(configuration: config)
            let model = AppModel(services: ReaderServices(backend: worker, playback: SidebarMockPlayback()))
            let controller = ReaderLibraryController()

            await model.bootstrap()
            #expect(model.library.recent.count == 2)

            await controller.availabilityMonitor.checkAvailability(for: model.library.recent.map(\.filePath))
            #expect(controller.unavailableDocumentPaths == [pdf2.path])

            // Welcome state marks pdf2 unavailable while featured pdf1 is resumable
            let welcomeState = ReaderLibraryAdapter.makeState(from: model, controller: controller)
            let featured = try #require(welcomeState.featuredEntry)
            #expect(featured.filePath == pdf1.path)
            #expect(welcomeState.canOpen(featured))
            let missingEntry = try #require(welcomeState.entries.first(where: { $0.filePath == pdf2.path }))
            #expect(welcomeState.isUnavailable(missingEntry))
            #expect(!welcomeState.canOpen(missingEntry))
            #expect(welcomeState.canRemove(missingEntry))

            // Resume featured pdf1 via adapter -> restores page 2 and saved bookmark
            let actions = ReaderLibraryAdapter.makeActions(
                for: model,
                controller: controller,
                onOpenDocumentPicker: {}
            )
            actions.onOpenRecent(featured)
            let resumed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 10.0) {
                model.document.activeDocument?.path == pdf1.path
            }
            #expect(resumed)
            #expect(model.document.position.sectionIndex == 1)
            #expect(model.library.bookmarks.count == 1)

            // Remove missing pdf2 from recents via adapter -> persists cleanly
            actions.onRemoveRecent(missingEntry)
            let removed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 5.0) {
                model.library.recent.count == 1 && model.library.recent.first?.filePath == pdf1.path
            }
            #expect(removed)

            await model.shutdown()
        }
    }

    @Test("ReaderSidebarView syncs missing files and external open errors at root even on Book tab, defaults onDocumentOpened to focusOpenedDocument, and handles arrow-key section switching")
    func hostedRootSidebarSyncDefaultFocusAndKeyboardArrows() async throws {
        let workspace = try TemporarySidebarWorkspace(prefix: "SidebarRootSync")
        defer { workspace.cleanup() }

        let missingFeaturedURL = workspace.fileURL("vanished-featured.epub")
        let presentSecondURL = workspace.fileURL("present-second.epub")
        let externalFailURL = workspace.fileURL("external-corrupt.epub")
        try Data("present".utf8).write(to: presentSecondURL)

        let missingEntry = SidebarTestFixtures.makeEntry(path: missingFeaturedURL.path, title: "Vanished Featured", totalSections: 3)
        let presentEntry = SidebarTestFixtures.makeEntry(path: presentSecondURL.path, title: "Present Second", totalSections: 2)

        let backend = SidebarMockBackend(recent: [missingEntry, presentEntry])
        await backend.setOpenHandler { req in
            if req.path == externalFailURL.path {
                throw ReaderError.workerFailure(operation: .open, message: "External file corrupt")
            }
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Present Second",
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."])],
                recent: [presentEntry, missingEntry]
            )
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        await model.bootstrap()

        // Start hosted ReaderSidebarView strictly on `.document` (Book) tab — NEVER switching to `.library` yet!
        let navModel = ReaderSidebarNavigationModel(
            selectedSection: .document,
            selectedDocumentTab: .contents
        )
        let capabilities = ReaderSidebarShellCapabilities(
            appModel: model,
            libraryController: navModel.libraryController
        )

        let sidebarView = ReaderSidebarView(
            model: model,
            navigation: navModel,
            onOpenDocumentPicker: {}
        )
        let (window, hosting) = HostedSidebarHelpers.makeHostedWindow(
            rootView: sidebarView,
            size: NSSize(width: 340, height: 640)
        )
        defer { HostedSidebarHelpers.closeWindow(window) }

        // 1. Even while on `.document` (Book) tab, root monitoring detects the missing featured file
        //    and updates ReaderSidebarShellCapabilities.canResumeFeaturedDocument!
        let detectedMissingOnBookTab = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 3.0) {
            navModel.libraryController.unavailableDocumentPaths.contains(missingFeaturedURL.path)
                && !capabilities.canResumeFeaturedDocument
        }
        #expect(detectedMissingOnBookTab)
        #expect(navModel.selectedSection == .document)

        // 2. External open failure while still on `.document` tab is observed via root-attached controller
        await model.openDocument(path: externalFailURL.path)
        let trackedExternalFailure = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.libraryController.lastAttemptedOpenPath == externalFailURL.path
        }
        #expect(trackedExternalFailure)
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: navModel.libraryController).error?.canRetry == true)

        // 3. Hosted keyboard left/right arrow navigation on Book / Library section switcher
        let bookButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderSidebarAccessibilityID.sectionButton(.document))
        )
        HostedSidebarHelpers.focusAccessibilityElement(bookButton, in: window)
        HostedSidebarHelpers.performAccessibilityPress(on: bookButton)
        #expect(navModel.selectedSection == .document)

        // Right arrow (keyCode 124) moves from Book -> Library
        let rightArrowChar = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        HostedSidebarHelpers.sendKeyDown(
            to: window,
            keyCode: 124,
            characters: rightArrowChar,
            modifierFlags: [.numericPad, .function]
        )
        let movedRightToLibrary = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedSection == .library
        }
        #expect(movedRightToLibrary)

        // Left arrow (keyCode 123) moves back from Library -> Book
        let leftArrowChar = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        HostedSidebarHelpers.sendKeyDown(
            to: window,
            keyCode: 123,
            characters: leftArrowChar,
            modifierFlags: [.numericPad, .function]
        )
        let movedLeftToBook = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedSection == .document
        }
        #expect(movedLeftToBook)

        // 4. Default `onDocumentOpened` in convenience init switches `.library` -> `.document` when opening a book!
        navModel.showLibrary()
        let libraryVisible = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedSidebarHelpers.findElement(
                in: hosting,
                identifier: LibraryAccessibilityID.sidebarOpenButton(for: presentSecondURL.path)
            ) != nil
        }
        #expect(libraryVisible)

        let openPresentButton = try #require(
            HostedSidebarHelpers.findElement(
                in: hosting,
                identifier: LibraryAccessibilityID.sidebarOpenButton(for: presentSecondURL.path)
            )
        )
        HostedSidebarHelpers.performAccessibilityPress(on: openPresentButton)
        let openedAndFocusedDocument = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 3.0) {
            model.document.activeDocument?.path == presentSecondURL.path
                && navModel.selectedSection == .document
        }
        #expect(openedAndFocusedDocument)

        await model.shutdown()
    }

    @Test("Focused unselected Book / Library section buttons activate via synthetic Space and Return key events without accessibility press")
    func hostedSectionSwitcherSpaceAndReturnActivation() async throws {
        let entry = SidebarTestFixtures.makeEntry(path: "/tmp/keyboard-sections.epub", title: "Keyboard Book")
        let backend = SidebarMockBackend(recent: [entry])
        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        await model.bootstrap()

        let navModel = ReaderSidebarNavigationModel(
            selectedSection: .document,
            selectedDocumentTab: .contents,
            libraryController: ReaderLibraryController(fileExistenceProbe: { _ in true })
        )

        let sidebarView = ReaderSidebarView(
            model: model,
            navigation: navModel,
            onOpenDocumentPicker: {}
        )
        let (window, hosting) = HostedSidebarHelpers.makeHostedWindow(
            rootView: sidebarView,
            size: NSSize(width: 340, height: 640)
        )
        defer { HostedSidebarHelpers.closeWindow(window) }

        #expect(navModel.selectedSection == .document)

        // 1. Focus the UNSELECTED Library section button WITHOUT performAccessibilityPress and press Space (keyCode 49)
        let libraryButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderSidebarAccessibilityID.sectionButton(.library))
        )
        HostedSidebarHelpers.focusAccessibilityElement(libraryButton, in: window)
        #expect(navModel.selectedSection == .document)

        HostedSidebarHelpers.sendKeyDown(to: window, keyCode: 49, characters: " ")
        let activatedLibraryViaSpace = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedSection == .library
                && HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.sidebarRoot) != nil
        }
        #expect(activatedLibraryViaSpace)

        // 2. Focus the UNSELECTED Book section button WITHOUT performAccessibilityPress and press Return (keyCode 36)
        let bookButton = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderSidebarAccessibilityID.sectionButton(.document))
        )
        HostedSidebarHelpers.focusAccessibilityElement(bookButton, in: window)
        #expect(navModel.selectedSection == .library)

        HostedSidebarHelpers.sendKeyDown(to: window, keyCode: 36, characters: "\r")
        let activatedBookViaReturn = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedSection == .document
                && HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.sidebar) != nil
        }
        #expect(activatedBookViaReturn)

        // 3. Focus UNSELECTED Library button and press Return -> switches to .library
        let libraryButtonAgain = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderSidebarAccessibilityID.sectionButton(.library))
        )
        HostedSidebarHelpers.focusAccessibilityElement(libraryButtonAgain, in: window)
        HostedSidebarHelpers.sendKeyDown(to: window, keyCode: 36, characters: "\r")
        let activatedLibraryViaReturn = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedSection == .library
        }
        #expect(activatedLibraryViaReturn)

        // 4. Focus UNSELECTED Book button and press Space -> switches back to .document
        let bookButtonAgain = try #require(
            HostedSidebarHelpers.findElement(in: hosting, identifier: ReaderSidebarAccessibilityID.sectionButton(.document))
        )
        HostedSidebarHelpers.focusAccessibilityElement(bookButtonAgain, in: window)
        HostedSidebarHelpers.sendKeyDown(to: window, keyCode: 49, characters: " ")
        let activatedBookViaSpace = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            navModel.selectedSection == .document
        }
        #expect(activatedBookViaSpace)

        await model.shutdown()
    }

    @Test("Hosted ReaderSidebarView displays controller-tracked operation-less bookmark errors on Bookmarks tab and hides them from Library banner")
    func hostedSidebarForwardsOperationLessBookmarkErrorToBookmarksTab() async throws {
        let entry = SidebarTestFixtures.makeEntry(path: "/tmp/hosted-op-less.epub", title: "Hosted Bookmark Book")
        let backend = SidebarMockBackend(recent: [entry])
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Hosted Bookmark Book",
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Line one."])],
                recent: [entry]
            )
        }
        await backend.setAddBookmarkHandler { _ in
            throw ReaderError.malformedPayload(detail: "Corrupt session NDJSON line")
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        await model.bootstrap()
        await model.openDocument(path: entry.filePath)

        let navModel = ReaderSidebarNavigationModel(
            selectedSection: .document,
            selectedDocumentTab: .bookmarks,
            libraryController: ReaderLibraryController(fileExistenceProbe: { _ in true })
        )
        let sidebarView = ReaderSidebarView(
            model: model,
            navigation: navModel,
            onOpenDocumentPicker: {}
        )
        let (window, hosting) = HostedSidebarHelpers.makeHostedWindow(
            rootView: sidebarView,
            size: NSSize(width: 340, height: 640)
        )
        defer { HostedSidebarHelpers.closeWindow(window) }

        await model.addBookmark()

        let bannerVisibleOnBookmarks = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            guard let banner = HostedSidebarHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.bookmarksErrorBanner
            ) else {
                return false
            }
            let label = HostedSidebarHelpers.accessibilityLabel(of: banner) ?? ""
            return label.contains("Corrupt session NDJSON line")
        }
        #expect(bannerVisibleOnBookmarks)

        // Switching to Library section must NOT show the bookmark error banner
        navModel.showLibrary()
        let libraryShown = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.sidebarRoot) != nil
        }
        #expect(libraryShown)
        #expect(HostedSidebarHelpers.findElement(in: hosting, identifier: LibraryAccessibilityID.sidebarErrorBanner) == nil)

        await model.shutdown()
    }
}
}
