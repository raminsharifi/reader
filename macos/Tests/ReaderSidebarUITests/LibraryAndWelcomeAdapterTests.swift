import Foundation
import os
import ReaderCore
import ReaderLibraryUI
import ReaderSidebarUI
import ReaderState
import Testing

extension ReaderSidebarUITestSuites {
@Suite("Library & Welcome Presentation, Actions, Errors, and Async File Availability", .serialized)
@MainActor
struct LibraryAndWelcomeAdapterTests {
    @Test("Bootstrap lifecycle maps idle, loading, failed/retry, ready, and shutdown cleanly")
    func bootstrapLifecycleAndRetry() async {
        let failOnce = OSAllocatedUnfairLock(initialState: true)
        let recentEntry = SidebarTestFixtures.makeEntry(path: "/tmp/virtual-book.epub", title: "Dune")
        let backend = SidebarMockBackend(recent: [recentEntry])
        await backend.setInitHandler {
            let shouldFail = failOnce.withLock { value -> Bool in
                defer { value = false }
                return value
            }
            if shouldFail {
                throw ReaderError.workerTerminated(detail: "Worker crashed on startup.")
            }
            return InitResult(
                preferences: .default,
                recent: [recentEntry],
                ocrEngines: [],
                weightsReady: true,
                selectedModelCached: true
            )
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })

        // Before bootstrap: loading
        let initialState = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(initialState.availability.isLoading)
        #expect(initialState.error == nil)

        // Failed bootstrap -> unavailable with actionable Retry
        await model.bootstrap()
        let failedState = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(failedState.availability == .unavailable(
            title: "Reader Engine Unavailable",
            message: "Worker crashed on startup.",
            canRetry: true
        ))
        // Do not duplicate the bootstrap error as an inline banner when already in full unavailable state
        #expect(failedState.error == nil)

        let failedActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )
        #expect(failedActions.onRetry != nil)
        failedActions.onRetry?()

        let recovered = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.isWorkerReady && model.library.recent.count == 1
        }
        #expect(recovered)

        let readyState = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(readyState.availability == .ready)
        #expect(readyState.entries == [recentEntry])

        await model.shutdown()
        let shutdownState = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(shutdownState.availability == .unavailable(
            title: "Reader Session Closed",
            message: "The reader session has been shut down.",
            canRetry: false
        ))
        let shutdownActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )
        #expect(shutdownActions.onRetry == nil)
    }

    @Test("Open, resume, remove, external picker guard, cover caching, and stale recent rejection")
    func recentsOpenRemoveCoverAndStaleRejection() async throws {
        let coverA = try SidebarTestFixtures.makePNGData(red: 0.2, green: 0.4, blue: 0.7)
        let coverB = try SidebarTestFixtures.makePNGData(red: 0.7, green: 0.3, blue: 0.2)
        let entryA = SidebarTestFixtures.makeEntry(path: "/tmp/book-a.epub", title: "Book A", totalSections: 4)
        let entryB = SidebarTestFixtures.makeEntry(path: "/tmp/book-b.pdf", title: "Book B", format: .pdf, totalSections: 2)

        let removeGate = SidebarTestGate()
        let backend = SidebarMockBackend(recent: [entryA, entryB])
        await backend.setOpenHandler { req in
            let isA = req.path == entryA.filePath
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: isA ? "Book A" : "Book B",
                format: isA ? .epub : .pdf,
                coverImageData: isA ? coverA : coverB,
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello world."])],
                recent: isA ? [entryA, entryB] : [entryB, entryA]
            )
        }
        await backend.setRemoveRecentHandler { req in
            await removeGate.enterAndWait()
            return RecentDocumentsResult(recent: [entryA].filter { $0.filePath != req.path })
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })
        await model.bootstrap()

        var pickerCount = 0
        var openedPaths: [String] = []
        let actions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: { pickerCount += 1 },
            onDocumentOpened: { openedPaths.append($0) }
        )

        actions.onOpenDocumentPicker()
        #expect(pickerCount == 1)

        // Open featured entry A -> propagates cover A into LibraryViewState
        actions.onOpenRecent(entryA)
        let openedA = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.activeDocument?.path == entryA.filePath
                && openedPaths == [entryA.filePath]
        }
        #expect(openedA)
        #expect(openedPaths == [entryA.filePath])

        let stateAfterA = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(stateAfterA.activeDocumentPath == entryA.filePath)
        #expect(stateAfterA.coverImageData(for: entryA) == coverA)

        // Switch to B -> both A (cached) and B (active) have covers available
        controller.syncActiveDocumentCover(from: model.document.activeDocument)
        actions.onOpenRecent(entryB)
        let openedB = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.activeDocument?.path == entryB.filePath
        }
        #expect(openedB)
        let stateAfterB = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(stateAfterB.coverImageData(for: entryA) == coverA)
        #expect(stateAfterB.coverImageData(for: entryB) == coverB)

        // Start removing B while gated -> removingDocumentPaths reflects B and rejects duplicate open/remove
        actions.onRemoveRecent(entryB)
        await removeGate.waitUntilEntered()
        #expect(controller.removingDocumentPaths.contains(entryB.filePath))
        #expect(!ReaderLibraryAdapter.canOpenRecent(entryB, in: model, controller: controller))
        #expect(!ReaderLibraryAdapter.canRemoveRecent(entryB, in: model, controller: controller))

        let openCountBeforeBlocked = await backend.openRequests.count
        actions.onOpenRecent(entryB)
        await Task.yield()
        #expect(await backend.openRequests.count == openCountBeforeBlocked)

        await removeGate.release()
        let removedB = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !controller.removingDocumentPaths.contains(entryB.filePath)
                && !model.library.recent.contains(where: { $0.filePath == entryB.filePath })
        }
        #expect(removedB)

        // Stale callback for already-removed entryB must be rejected before dispatch
        let openCountBeforeStale = await backend.openRequests.count
        let removeCountBeforeStale = await backend.removeRecentRequests.count
        actions.onOpenRecent(entryB)
        actions.onRemoveRecent(entryB)
        await Task.yield()
        #expect(await backend.openRequests.count == openCountBeforeStale)
        #expect(await backend.removeRecentRequests.count == removeCountBeforeStale)

        await model.shutdown()
    }

    @Test("Open failure surfaces retryable inline error banner, dismiss clears banner, and bookmark errors stay separated")
    func errorBannerRetryDismissAndSeparation() async {
        let entry = SidebarTestFixtures.makeEntry(path: "/tmp/flaky.epub", title: "Flaky Book")
        let shouldFailOpen = OSAllocatedUnfairLock(initialState: true)
        let backend = SidebarMockBackend(recent: [entry])
        await backend.setOpenHandler { req in
            let fail = shouldFailOpen.withLock { value -> Bool in
                defer { value = false }
                return value
            }
            if fail {
                throw ReaderError.workerFailure(operation: .open, message: "Temporary read failure")
            }
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Flaky Book",
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Recovered text."])],
                recent: [entry]
            )
        }
        await backend.setAddBookmarkHandler { _ in
            throw ReaderError.workerFailure(operation: .bookmark, message: "Bookmark disk full")
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })
        await model.bootstrap()

        let actions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )
        actions.onOpenRecent(entry)

        let failed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.openError != nil
        }
        #expect(failed)

        let errorState = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(errorState.error?.title == "Unable to Open Document")
        #expect(errorState.error?.message == "Temporary read failure")
        #expect(errorState.error?.canRetry == true)

        // Dismiss hides banner immediately and clears AppModel.document.openError + lastError
        let errorActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )
        errorActions.onDismissError?()
        #expect(model.document.openError == nil)
        #expect(model.lastError == nil)
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)

        // Re-opening after dismiss succeeds on the second attempt
        actions.onOpenRecent(entry)
        let recovered = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.activeDocument?.path == entry.filePath
        }
        #expect(recovered)
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)

        // Bookmark failure must surface in DocumentNavigationPresentation, NOT LibraryViewState
        await model.addBookmark()
        #expect(model.library.error != nil)
        let libraryStateAfterBookmarkError = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(libraryStateAfterBookmarkError.error == nil)
        let navPresentation = ReaderDocumentNavigationAdapter.makePresentation(from: model)
        #expect(navPresentation.bookmarkErrorMessage == "Bookmark disk full")

        await model.shutdown()
    }

    @Test("Async missing-file detection runs off main thread, detects deleted temp files, and discards stale probe generations")
    func asyncMissingFileDetection() async throws {
        let workspace = try TemporarySidebarWorkspace(prefix: "MissingFileProbe")
        defer { workspace.cleanup() }

        let existingFile = workspace.fileURL("present.pdf")
        let deletedFile = workspace.fileURL("vanished.pdf")
        try Data("present".utf8).write(to: existingFile)
        try Data("temp".utf8).write(to: deletedFile)

        // 1. Verify default live probe runs off MainActor and detects deletions asynchronously.
        let liveMonitor = LibraryFileAvailabilityMonitor()
        await liveMonitor.checkAvailability(for: [existingFile.path, deletedFile.path])
        #expect(liveMonitor.unavailablePaths.isEmpty)
        #expect(!liveMonitor.isChecking)

        try FileManager.default.removeItem(at: deletedFile)
        await liveMonitor.checkAvailability(for: [existingFile.path, deletedFile.path])
        #expect(liveMonitor.unavailablePaths == [deletedFile.path])

        // 2. Verify custom probe executes off main thread and stale probe cannot overwrite newer generation.
        let slowProbeGate = SidebarTestGate()
        let ranOffMainThread = OSAllocatedUnfairLock(initialState: false)
        let probeCallCount = OSAllocatedUnfairLock(initialState: 0)

        let gatedMonitor = LibraryFileAvailabilityMonitor { path in
            if !Self.checkIsMainThread() {
                ranOffMainThread.withLock { $0 = true }
            }
            let callIndex = probeCallCount.withLock { count -> Int in
                count += 1
                return count
            }
            if callIndex == 1 {
                await slowProbeGate.enterAndWait()
                return false // stale result claiming path1 is missing
            }
            return path == existingFile.path
        }

        // Start slow generation 1 (does not block main thread!)
        gatedMonitor.updateMonitoredPaths(["/tmp/slow-stale.epub"])
        #expect(gatedMonitor.isChecking)
        await slowProbeGate.waitUntilEntered()

        // Supersede with generation 2 before generation 1 finishes
        await gatedMonitor.checkAvailability(for: [existingFile.path, "/tmp/gen2-missing.epub"])
        #expect(gatedMonitor.unavailablePaths == ["/tmp/gen2-missing.epub"])
        #expect(!gatedMonitor.isChecking)

        // Release generation 1 -> stale result must be discarded!
        await slowProbeGate.release()
        await Task.yield()
        #expect(gatedMonitor.unavailablePaths == ["/tmp/gen2-missing.epub"])
        #expect(ranOffMainThread.withLock { $0 })

        // 3. Verify opening an unavailable recent is rejected before dispatch while removing stays allowed.
        let missingEntry = SidebarTestFixtures.makeEntry(path: deletedFile.path, title: "Vanished")
        let backend = SidebarMockBackend(recent: [missingEntry])
        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        await model.bootstrap()

        let controller = ReaderLibraryController(availabilityMonitor: liveMonitor)
        #expect(!ReaderLibraryAdapter.canOpenRecent(missingEntry, in: model, controller: controller))
        #expect(ReaderLibraryAdapter.canRemoveRecent(missingEntry, in: model, controller: controller))

        let actions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )
        actions.onOpenRecent(missingEntry)
        await Task.yield()
        #expect(await backend.openRequests.isEmpty)

        actions.onRemoveRecent(missingEntry)
        let removed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.library.recent.isEmpty
        }
        #expect(removed)

        await model.shutdown()
    }

    @Test("Per-domain banner dismissal prevents resurrection on picker cancel or removal, routes failed removal cleanly, and omits non-functional dismiss when controller is nil")
    func perDomainDismissalAndFallthrough() async {
        let entryA = SidebarTestFixtures.makeEntry(path: "/tmp/fail-open-a.epub", title: "Book A")
        let entryB = SidebarTestFixtures.makeEntry(path: "/tmp/remove-ok-b.epub", title: "Book B")
        let entryC = SidebarTestFixtures.makeEntry(path: "/tmp/remove-fail-c.epub", title: "Book C")

        let failRemoveC = OSAllocatedUnfairLock(initialState: true)
        let backend = SidebarMockBackend(recent: [entryA, entryB, entryC])
        await backend.setOpenHandler { _ in
            throw ReaderError.workerFailure(operation: .open, message: "Open A failed")
        }
        await backend.setRemoveRecentHandler { req in
            if req.path == entryC.filePath {
                let shouldFail = failRemoveC.withLock { value -> Bool in
                    defer { value = false }
                    return value
                }
                if shouldFail {
                    throw ReaderError.workerFailure(operation: .removeRecent, message: "Could not remove Book C")
                }
                return RecentDocumentsResult(recent: [entryA])
            }
            return RecentDocumentsResult(recent: [entryA, entryC])
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })
        controller.attach(to: model)
        await model.bootstrap()

        var pickerClicks = 0
        let initialActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: { pickerClicks += 1 }
        )
        initialActions.onOpenRecent(entryA)
        let openFailed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.openError != nil
        }
        #expect(openFailed)

        // Nil controller must NOT advertise a non-functional dismiss action
        let nilControllerState = ReaderLibraryAdapter.makeState(from: model, controller: nil)
        let nilControllerActions = ReaderLibraryAdapter.makeActions(for: model, controller: nil, onOpenDocumentPicker: {})
        #expect(nilControllerState.error?.canDismiss == false)
        #expect(nilControllerActions.onDismissError == nil)

        // With controller, open error banner is visible and retryable
        let openErrorState = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(openErrorState.error?.title == "Unable to Open Document")
        #expect(openErrorState.error?.canRetry == true)
        #expect(openErrorState.error?.canDismiss == true)

        // Dismiss open error -> both banner AND retry action disappear
        let openErrorActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: { pickerClicks += 1 }
        )
        openErrorActions.onDismissError?()
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)
        let dismissedActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: { pickerClicks += 1 }
        )
        #expect(dismissedActions.onRetry == nil)
        #expect(dismissedActions.onDismissError == nil)

        // 1. Open file picker and cancel (never calling openDocument) -> dismissed open error MUST NOT resurrect!
        dismissedActions.onOpenDocumentPicker()
        #expect(pickerClicks == 1)
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)

        // 2. Remove Book B successfully -> dismissed open error MUST NOT resurrect!
        dismissedActions.onRemoveRecent(entryB)
        let removedB = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !model.library.recent.contains(where: { $0.filePath == entryB.filePath })
        }
        #expect(removedB)
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)

        // 3. Remove Book C and FAIL -> falls through past dismissed open error, surfaces library error
        //    with Retry wired to remove Book C (NOT reopen Book A)!
        let openRequestsBeforeRemoveFail = await backend.openRequests.count
        dismissedActions.onRemoveRecent(entryC)
        let removeCFailed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.library.error != nil && !controller.removingDocumentPaths.contains(entryC.filePath)
        }
        #expect(removeCFailed)

        let removalErrorState = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(removalErrorState.error?.title == "Unable to Update Library")
        #expect(removalErrorState.error?.message == "Could not remove Book C")
        #expect(removalErrorState.error?.canRetry == true)

        let removalErrorActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )
        #expect(removalErrorActions.onRetry != nil)
        removalErrorActions.onRetry?()
        let retriedRemovalC = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !model.library.recent.contains(where: { $0.filePath == entryC.filePath })
        }
        #expect(retriedRemovalC)
        // Must NEVER have reopened Book A!
        #expect(await backend.openRequests.count == openRequestsBeforeRemoveFail)
        // Dismissed open error still stays dismissed after removal succeeds!
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)

        await model.shutdown()
    }

    @Test("External open failure of Book B after opening Book A never retries Book A, and failed re-open of active path never fires onDocumentOpened")
    func externalOpenFailureTrackingAndActiveReopenGuard() async {
        let entryA = SidebarTestFixtures.makeEntry(path: "/tmp/book-a-ok.epub", title: "Book A")
        let entryBPath = "/tmp/book-b-external.epub"

        let failNextOpenA = OSAllocatedUnfairLock(initialState: false)
        let failOpenB = OSAllocatedUnfairLock(initialState: true)
        let backend = SidebarMockBackend(recent: [entryA])
        await backend.setOpenHandler { req in
            if req.path == entryA.filePath {
                let shouldFail = failNextOpenA.withLock { $0 }
                if shouldFail {
                    throw ReaderError.workerFailure(operation: .open, message: "Book A temporarily unreadable")
                }
                return SidebarTestFixtures.makeDocument(
                    id: req.document,
                    path: req.path,
                    title: "Book A",
                    sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello A."])],
                    recent: [entryA]
                )
            }
            let shouldFailB = failOpenB.withLock { value -> Bool in
                defer { value = false }
                return value
            }
            if shouldFailB {
                throw ReaderError.workerFailure(operation: .open, message: "Book B read error")
            }
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Book B",
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello B."])],
                recent: [entryA]
            )
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let attachedController = ReaderLibraryController(fileExistenceProbe: { _ in true })
        let unattachedController = ReaderLibraryController(fileExistenceProbe: { _ in true })
        attachedController.attach(to: model)
        await model.bootstrap()

        // 1. Open Book A via library adapter (succeeds -> clears lastAttemptedOpenPath on both controllers)
        var openedPaths: [String] = []
        let actionsA = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: unattachedController,
            onOpenDocumentPicker: {},
            onDocumentOpened: { openedPaths.append($0) }
        )
        actionsA.onOpenRecent(entryA)
        let openedA = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.activeDocument?.path == entryA.filePath && openedPaths == [entryA.filePath]
        }
        #expect(openedA)
        #expect(unattachedController.lastAttemptedOpenPath == nil)
        #expect(attachedController.lastAttemptedOpenPath == nil)

        // 2. External open of Book B fails:
        //    - Unattached controller MUST suppress Retry (never retrying Book A!)
        //    - Attached controller captures Book B via Observation and retries Book B!
        await model.openDocument(path: entryBPath)
        let observedFailure = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            attachedController.lastAttemptedOpenPath == entryBPath
        }
        #expect(observedFailure)

        let unattachedState = ReaderLibraryAdapter.makeState(from: model, controller: unattachedController)
        #expect(unattachedState.error?.title == "Unable to Open Document")
        #expect(unattachedState.error?.canRetry == false)
        #expect(ReaderLibraryAdapter.makeActions(for: model, controller: unattachedController, onOpenDocumentPicker: {}).onRetry == nil)

        let attachedState = ReaderLibraryAdapter.makeState(from: model, controller: attachedController)
        #expect(attachedState.error?.title == "Unable to Open Document")
        #expect(attachedState.error?.canRetry == true)

        let attachedActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: attachedController,
            onOpenDocumentPicker: {},
            onDocumentOpened: { openedPaths.append($0) }
        )
        attachedActions.onRetry?()
        let retriedB = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.activeDocument?.path == entryBPath
        }
        #expect(retriedB)
        #expect(openedPaths == [entryA.filePath, entryBPath])

        // 3. Re-open Book A (succeeds), then fail a re-open of ALREADY-ACTIVE Book A -> MUST NOT fire onDocumentOpened!
        actionsA.onOpenRecent(entryA)
        let reopenedA = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.activeDocument?.path == entryA.filePath && openedPaths.count == 3
        }
        #expect(reopenedA)

        failNextOpenA.withLock { $0 = true }
        let countBeforeFailedReopen = openedPaths.count
        actionsA.onOpenRecent(entryA)
        let failedReopenA = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.openError != nil && !model.document.isOpening
        }
        #expect(failedReopenA)
        #expect(model.document.activeDocument?.path == entryA.filePath)
        #expect(openedPaths.count == countBeforeFailedReopen)

        // Allow Book A re-open to succeed via Retry -> now fires onDocumentOpened!
        failNextOpenA.withLock { $0 = false }
        let retryReopenActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: unattachedController,
            onOpenDocumentPicker: {},
            onDocumentOpened: { openedPaths.append($0) }
        )
        retryReopenActions.onRetry?()
        let succeededReopenA = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.openError == nil && openedPaths.count == countBeforeFailedReopen + 1
        }
        #expect(succeededReopenA)

        await model.shutdown()
    }

    @Test("Same-turn post-hop guards prevent double-dispatch and reject actions invalidated before inner Task runs")
    func sameTurnPostHopLibraryGuards() async {
        let openGate = SidebarTestGate()
        let removeGate = SidebarTestGate()
        let entryA = SidebarTestFixtures.makeEntry(path: "/tmp/post-hop-a.epub", title: "PostHop A")
        let entryB = SidebarTestFixtures.makeEntry(path: "/tmp/post-hop-b.epub", title: "PostHop B")

        let backend = SidebarMockBackend(recent: [entryA, entryB])
        await backend.setOpenHandler { req in
            await openGate.enterAndWait()
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "PostHop A",
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Text."])],
                recent: [entryA, entryB]
            )
        }
        await backend.setRemoveRecentHandler { _ in
            await removeGate.enterAndWait()
            return RecentDocumentsResult(recent: [entryA])
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })
        await model.bootstrap()

        let actions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )

        // 1. Back-to-back synchronous onOpenRecent calls in the same turn -> only ONE open dispatched!
        actions.onOpenRecent(entryA)
        actions.onOpenRecent(entryA)
        await openGate.waitUntilEntered()
        await Task.yield()
        #expect(await backend.openRequests.count == 1)
        await openGate.release()
        let finishedOpen = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !model.document.isOpening && model.document.activeDocument?.path == entryA.filePath
        }
        #expect(finishedOpen)

        // 2. Back-to-back synchronous onRemoveRecent calls in the same turn -> only ONE removal dispatched!
        actions.onRemoveRecent(entryB)
        actions.onRemoveRecent(entryB)
        await removeGate.waitUntilEntered()
        await Task.yield()
        #expect(await backend.removeRecentRequests.count == 1)
        await removeGate.release()
        let finishedRemove = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !controller.removingDocumentPaths.contains(entryB.filePath)
                && !model.library.recent.contains(where: { $0.filePath == entryB.filePath })
        }
        #expect(finishedRemove)

        // 3. Synchronous onOpenRecent + onRemoveRecent followed immediately by shutdown in the SAME turn ->
        //    inner post-hop guards reject both cleanly without sticking removingDocumentPaths!
        let openCountBeforeShutdown = await backend.openRequests.count
        let removeCountBeforeShutdown = await backend.removeRecentRequests.count
        actions.onOpenRecent(entryA)
        actions.onRemoveRecent(entryA)
        await model.shutdown()
        await Task.yield()
        #expect(await backend.openRequests.count == openCountBeforeShutdown)
        #expect(await backend.removeRecentRequests.count == removeCountBeforeShutdown)
        #expect(controller.removingDocumentPaths.isEmpty)
    }

    @Test("Exhaustive bookmark-vs-library error routing keeps all bookmark errors off library banner and onto Bookmarks tab")
    func exhaustiveBookmarkVsLibraryErrorSeparation() async {
        let entry = SidebarTestFixtures.makeEntry(path: "/tmp/bookmark-err.epub", title: "Bookmark Book")
        let nextBookmarkError = OSAllocatedUnfairLock<ReaderError?>(initialState: nil)
        let nextRemoveError = OSAllocatedUnfairLock<ReaderError?>(initialState: nil)

        let backend = SidebarMockBackend(recent: [entry])
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Bookmark Book",
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."])],
                recent: [entry]
            )
        }
        await backend.setAddBookmarkHandler { _ in
            if let error = nextBookmarkError.withLock({ $0 }) {
                throw error
            }
            return BookmarksResult(bookmarks: [])
        }
        await backend.setRemoveRecentHandler { _ in
            if let error = nextRemoveError.withLock({ $0 }) {
                throw error
            }
            return RecentDocumentsResult(recent: [])
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })
        controller.attach(to: model)
        await model.bootstrap()
        await model.openDocument(path: entry.filePath)

        let bookmarkErrors: [ReaderError] = [
            .workerFailure(operation: .bookmark, message: "Bookmark save failed"),
            .workerFailure(operation: .removeBookmark, message: "Bookmark remove failed"),
            .invalidPosition(ReadingPosition(sectionIndex: 99, chunkIndex: 0)),
            .malformedPayload(detail: "bookmark: missing bookmarks array"),
            .malformedPayload(detail: "remove_bookmark: invalid payload"),
            .malformedPayload(detail: "Failed to encode 'bookmark' request: invalid"),
        ]

        for error in bookmarkErrors {
            nextBookmarkError.withLock { $0 = error }
            await model.addBookmark()
            #expect(ReaderLibraryAdapter.isBookmarkError(error))
            #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)
            #expect(ReaderLibraryAdapter.makeState(from: model, controller: nil).error == nil)
            let navPresentation = ReaderDocumentNavigationAdapter.makePresentation(from: model)
            #expect(navPresentation.bookmarkErrorMessage == error.errorDescription)
        }

        let removalErrors: [ReaderError] = [
            .workerFailure(operation: .removeRecent, message: "Remove recent failed"),
            .malformedPayload(detail: "remove_recent: invalid response"),
            .invalidDocumentPath("/tmp/bad.epub"),
        ]

        for error in removalErrors {
            nextRemoveError.withLock { $0 = error }
            await model.removeRecent(entry)
            #expect(ReaderLibraryAdapter.isRecentRemovalError(error))
            #expect(!ReaderLibraryAdapter.isBookmarkError(error))
            #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error?.title == "Unable to Update Library")
            #expect(ReaderDocumentNavigationAdapter.makePresentation(from: model).bookmarkErrorMessage == nil)
        }

        await model.shutdown()
    }

    @Test("Cancelling LibraryFileAvailabilityMonitor propagates structured cancellation mid-batch into detached probes")
    func midBatchCancellationPropagation() async {
        let probedPaths = OSAllocatedUnfairLock<[String]>(initialState: [])
        let firstPathStarted = SidebarTestGate()
        let firstPathCancelled = OSAllocatedUnfairLock(initialState: false)
        let cancelObservedGate = SidebarTestGate()

        let monitor = LibraryFileAvailabilityMonitor { path in
            probedPaths.withLock { $0.append(path) }
            if path == "/tmp/cancel-1.epub" {
                return await withTaskCancellationHandler {
                    await firstPathStarted.enterAndWait()
                    return !Task.isCancelled
                } onCancel: {
                    firstPathCancelled.withLock { $0 = true }
                    Task {
                        await firstPathStarted.release()
                        await cancelObservedGate.release()
                    }
                }
            }
            return true
        }

        monitor.updateMonitoredPaths([
            "/tmp/cancel-1.epub",
            "/tmp/cancel-2.epub",
            "/tmp/cancel-3.epub",
            "/tmp/cancel-4.epub",
        ])
        await firstPathStarted.waitUntilEntered()
        #expect(monitor.isChecking)

        // Cancel the monitor mid-batch -> cancellation MUST propagate directly into the detached probe!
        monitor.cancel()
        #expect(!monitor.isChecking)

        let cancelledInFlight = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            firstPathCancelled.withLock { $0 }
        }
        #expect(cancelledInFlight)

        // Give any stray continuation a chance to run and verify subsequent paths were NEVER probed!
        await Task.yield()
        let observedPaths = probedPaths.withLock { $0 }
        #expect(observedPaths == ["/tmp/cancel-1.epub"])
    }

    @Test("In-place activeDocument mutations (offline PDF OCR and bookmarks) do not resurrect dismissed open banner, wipe Retry, or mask removal error")
    func inPlaceActiveDocumentMutationsPreserveOpenAndLibraryBannerState() async throws {
        let pdfEntry = SidebarTestFixtures.makeEntry(
            path: "/tmp/scanned.pdf",
            title: "Scanned Paper",
            format: .pdf,
            totalSections: 1
        )
        let removableEntry = SidebarTestFixtures.makeEntry(
            path: "/tmp/removable.epub",
            title: "Removable Book",
            totalSections: 1
        )
        let brokenPathA = "/tmp/broken-ocr-a.epub"
        let brokenPathB = "/tmp/broken-ocr-b.epub"

        let ocrPass = OSAllocatedUnfairLock(initialState: 0)
        let backend = SidebarMockBackend(recent: [pdfEntry, removableEntry])
        await backend.setOpenHandler { req in
            if req.path == brokenPathA {
                throw ReaderError.workerFailure(operation: .open, message: "Broken A read error")
            }
            if req.path == brokenPathB {
                throw ReaderError.workerFailure(operation: .open, message: "Broken B read error")
            }
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Scanned Paper",
                format: .pdf,
                sections: [
                    SidebarTestFixtures.makeSection(
                        index: 0,
                        title: "Page 1",
                        texts: [],
                        needsOCR: true,
                        ocrApplied: false
                    ),
                ],
                recent: [pdfEntry, removableEntry]
            )
        }
        await backend.setOCRHandler { req in
            let pass = ocrPass.withLock { count -> Int in
                count += 1
                return count
            }
            return OCRSectionResult(
                section: SidebarTestFixtures.makeSection(
                    index: req.section,
                    title: "Page 1",
                    texts: ["OCR pass \(pass) recognized text."],
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }
        await backend.setRemoveRecentHandler { _ in
            throw ReaderError.workerFailure(operation: .removeRecent, message: "Cannot delete removable entry")
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })
        controller.attach(to: model)
        await model.bootstrap()
        await model.openDocument(path: pdfEntry.filePath)
        let initialDocumentID = try #require(model.document.activeDocument?.id)

        // (a) Dismissed open failure: completing offline OCR MUST NOT resurrect the dismissed open banner.
        await model.openDocument(path: brokenPathA)
        let trackedA = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.lastAttemptedOpenPath == brokenPathA && model.document.openError != nil
        }
        #expect(trackedA)
        let dismissActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )
        dismissActions.onDismissError?()
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)

        await model.runOCR()
        HostedSidebarHelpers.spinMainRunLoop(cycles: 4)
        #expect(model.document.activeDocument?.id == initialDocumentID)
        #expect(model.document.activeDocument?.sections.first?.ocrApplied == true)
        #expect(model.document.openError == nil)
        #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)

        // (b) Retryable open failure: completing offline OCR MUST NOT wipe lastAttemptedOpenPath / Retry.
        await model.openDocument(path: brokenPathB)
        let trackedB = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.lastAttemptedOpenPath == brokenPathB
                && ReaderLibraryAdapter.makeState(from: model, controller: controller).error?.canRetry == true
        }
        #expect(trackedB)

        await model.runOCR()
        HostedSidebarHelpers.spinMainRunLoop(cycles: 4)
        #expect(model.document.activeDocument?.id == initialDocumentID)
        #expect(controller.lastAttemptedOpenPath == brokenPathB)
        let stateAfterSecondOCR = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(stateAfterSecondOCR.error?.title == "Unable to Open Document")
        #expect(stateAfterSecondOCR.error?.canRetry == true)

        // (c) Active recent-removal failure while openError is still present: completing offline OCR
        //     (or adding a bookmark, which also mutates activeDocument in place) MUST NOT mask the
        //     removal error by flipping banner priority back to `.open` or wiping lastAttemptedOpenPath.
        let removeActions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: {}
        )
        removeActions.onRemoveRecent(removableEntry)
        let removalFailed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            ReaderLibraryAdapter.makeState(from: model, controller: controller).error?.title == "Unable to Update Library"
                && !controller.removingDocumentPaths.contains(removableEntry.filePath)
        }
        #expect(removalFailed)

        await model.runOCR()
        HostedSidebarHelpers.spinMainRunLoop(cycles: 4)
        let stateAfterThirdOCR = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        #expect(stateAfterThirdOCR.error?.title == "Unable to Update Library")
        #expect(stateAfterThirdOCR.error?.canRetry == true)
        #expect(controller.lastAttemptedOpenPath == brokenPathB)

        await model.shutdown()
    }

    @Test("Operation-less bookmark errors are hidden from Library banner and forwarded to Bookmarks tab via libraryController")
    func operationLessBookmarkErrorsSurfaceOnBookmarksTabOnly() async throws {
        let existingBookmark = BookmarkEntry(sectionIndex: 0, chunkIndex: 0, label: "Ch 1 — Hello.")
        let entry = SidebarTestFixtures.makeEntry(
            path: "/tmp/op-less-bookmark.epub",
            title: "Operationless Book",
            bookmarks: [existingBookmark]
        )
        let nextBookmarkError = OSAllocatedUnfairLock<ReaderError?>(initialState: nil)
        let nextRemoveRecentError = OSAllocatedUnfairLock<ReaderError?>(initialState: nil)

        let backend = SidebarMockBackend(recent: [entry])
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Operationless Book",
                sections: [SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."])],
                bookmarks: [existingBookmark],
                recent: [entry]
            )
        }
        await backend.setAddBookmarkHandler { _ in
            if let error = nextBookmarkError.withLock({ $0 }) {
                throw error
            }
            return BookmarksResult(bookmarks: [existingBookmark])
        }
        await backend.setRemoveBookmarkHandler { _ in
            if let error = nextBookmarkError.withLock({ $0 }) {
                throw error
            }
            return BookmarksResult(bookmarks: [])
        }
        await backend.setRemoveRecentHandler { _ in
            if let error = nextRemoveRecentError.withLock({ $0 }) {
                throw error
            }
            return RecentDocumentsResult(recent: [])
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })
        controller.attach(to: model)
        await model.bootstrap()
        await model.openDocument(path: entry.filePath)

        let operationLessErrors: [ReaderError] = [
            .malformedPayload(detail: "Unexpected EOF while decoding NDJSON frame"),
            .workerNotReady,
            .workerFailure(operation: nil, message: "Untagged worker error during bookmark"),
        ]

        for error in operationLessErrors {
            #expect(!ReaderLibraryAdapter.isBookmarkError(error))
            #expect(!ReaderLibraryAdapter.isRecentRemovalError(error))

            // 1. Add bookmark failure with operation-less error
            nextBookmarkError.withLock { $0 = error }
            await model.addBookmark()
            let surfacedAdd = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
                ReaderDocumentNavigationAdapter.makePresentation(
                    from: model,
                    libraryController: controller
                ).bookmarkErrorMessage == error.errorDescription
            }
            #expect(surfacedAdd)
            #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)

            // 2. Remove bookmark failure with operation-less error
            await model.removeBookmark(existingBookmark)
            let surfacedRemove = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
                ReaderDocumentNavigationAdapter.makePresentation(
                    from: model,
                    libraryController: controller
                ).bookmarkErrorMessage == error.errorDescription
            }
            #expect(surfacedRemove)
            #expect(ReaderLibraryAdapter.makeState(from: model, controller: controller).error == nil)
        }

        // 3. Subsequent operation-less error from removeRecent MUST surface on Library banner and NOT Bookmarks tab
        let recentUntaggedError = ReaderError.malformedPayload(detail: "Unexpected EOF while decoding NDJSON frame")
        nextRemoveRecentError.withLock { $0 = recentUntaggedError }
        await model.removeRecent(entry)
        let surfacedRecent = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            ReaderLibraryAdapter.makeState(from: model, controller: controller).error?.title == "Unable to Update Library"
        }
        #expect(surfacedRecent)
        #expect(
            ReaderDocumentNavigationAdapter.makePresentation(
                from: model,
                libraryController: controller
            ).bookmarkErrorMessage == nil
        )

        await model.shutdown()
    }

    @Test("Reattaching ReaderLibraryController to a distinct AppModel resets transient per-session state while reattaching to same model is a no-op")
    func reattachToFreshAppModelResetsTransientState() async {
        let entry = SidebarTestFixtures.makeEntry(path: "/tmp/reattach.epub", title: "Reattach Book")
        let backend1 = SidebarMockBackend(recent: [entry])
        await backend1.setOpenHandler { _ in
            throw ReaderError.workerFailure(operation: .open, message: "Session 1 open failure")
        }
        await backend1.setRemoveRecentHandler { _ in
            throw ReaderError.workerFailure(operation: .removeRecent, message: "Session 1 remove failure")
        }

        let model1 = AppModel(services: ReaderServices(backend: backend1, playback: SidebarMockPlayback()))
        let model2 = AppModel(services: ReaderServices(backend: SidebarMockBackend(), playback: SidebarMockPlayback()))
        let controller = ReaderLibraryController(fileExistenceProbe: { _ in true })

        controller.attach(to: model1)
        await model1.bootstrap()

        // Populate transient open, removal, and per-domain dismissal state on model1
        await model1.openDocument(path: entry.filePath)
        let trackedOpen = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.lastAttemptedOpenPath == entry.filePath && model1.document.openError != nil
        }
        #expect(trackedOpen)
        if let openErr = model1.document.openError {
            controller.dismissBannerError(openErr, in: .open)
        }
        controller.dismissBannerError(.workerNotReady, in: .bootstrap)

        let actions1 = ReaderLibraryAdapter.makeActions(for: model1, controller: controller, onOpenDocumentPicker: {})
        actions1.onRemoveRecent(entry)
        let failedRemove = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.lastFailedRemovalPath == entry.filePath && model1.library.error != nil
        }
        #expect(failedRemove)
        if let libErr = model1.library.error {
            controller.dismissBannerError(libErr, in: .library)
        }

        // Re-attaching to the SAME model1 instance must be a no-op
        controller.attach(to: model1)
        #expect(controller.lastAttemptedOpenPath == entry.filePath)
        #expect(controller.lastFailedRemovalPath == entry.filePath)
        #expect(controller.dismissedBootstrapError == .workerNotReady)
        #expect(controller.dismissedOpenError != nil)
        #expect(controller.dismissedLibraryError != nil)

        // Switching to a distinct fresh AppModel resets all transient per-session fields
        controller.attach(to: model2)
        #expect(controller.lastAttemptedOpenPath == nil)
        #expect(controller.lastFailedRemovalPath == nil)
        #expect(controller.removingDocumentPaths.isEmpty)
        #expect(controller.dismissedBootstrapError == nil)
        #expect(controller.dismissedOpenError == nil)
        #expect(controller.dismissedLibraryError == nil)

        await model1.shutdown()
        await model2.shutdown()
    }

    private nonisolated static func checkIsMainThread() -> Bool {
        Thread.isMainThread
    }
}
}
