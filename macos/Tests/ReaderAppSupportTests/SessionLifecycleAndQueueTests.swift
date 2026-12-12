import AppKit
import Foundation
@testable import ReaderAppSupport
import ReaderCore
import ReaderState
import Testing

@Suite("Session Lifecycle, Finder Open URLs, Queued Opens & Retry")
struct SessionLifecycleAndQueueTests {
    @Test("Startup sequence runs start -> init -> opens CLI document in order")
    @MainActor
    func startupSequencingWithCLIDocument() async {
        let timeline = TimelineRecorder()
        let backend = MockReaderBackend(timeline: timeline)
        let playback = MockPlaybackService()
        let cliURL = URL(fileURLWithPath: "/tmp/cli-launch.epub")

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: cliURL),
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(session.hasStarted == false)
        #expect(session.appModel.document.queuedOpenPath == cliURL.path)

        await session.start()

        #expect(session.hasStarted == true)
        #expect(session.appModel.bootstrapState == .ready)
        #expect(session.appModel.isWorkerReady == true)
        #expect(session.appModel.document.activeDocument?.path == cliURL.path)

        let events = await timeline.entries
        #expect(events == [
            "worker.start",
            "worker.init.begin",
            "worker.init.end",
            "open:cli-launch.epub",
        ])

        // Repeated start() is idempotent and does not restart or reopen.
        await session.start()
        #expect(await backend.startCallCount == 1)
        #expect(await backend.initCallCount == 1)
        #expect(await backend.openedRequests.count == 1)
    }

    @Test("Invalid CLI document error survives bootstrap while worker still boots cleanly")
    @MainActor
    func invalidCLIErrorSurvivesBootstrap() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let context = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader", "/tmp/unsupported.docx"],
                environment: [:],
                searchAnchors: []
            ),
            validator: SyntacticDocumentIntakeValidator()
        )

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: context,
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(session.lastIntakeError == .unsupportedFileType(path: "/tmp/unsupported.docx", fileExtension: "docx"))

        await session.start()

        #expect(session.appModel.bootstrapState == .ready)
        #expect(session.appModel.isWorkerReady == true)
        #expect(session.appModel.document.activeDocument == nil)
        // Intake error remains visible to the shell after bootstrap finishes until dismissed or superseded.
        #expect(session.lastIntakeError == .unsupportedFileType(path: "/tmp/unsupported.docx", fileExtension: "docx"))

        session.dismissIntakeError()
        #expect(session.lastIntakeError == nil)
    }

    @Test("Finder open URL before start() supersedes CLI document and opens once bootstrapped")
    @MainActor
    func finderOpenBeforeStartSupersedesCLI() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let cliURL = URL(fileURLWithPath: "/tmp/cli-initial.epub")
        let finderURL = URL(fileURLWithPath: "/tmp/finder-clicked.pdf")

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: cliURL),
            validator: SyntacticDocumentIntakeValidator()
        )

        let result = session.handleExternalOpenURLs([finderURL])
        #expect(result.acceptedURL == finderURL)

        await session.start()

        let opened = await backend.openedRequests.map(\.path)
        #expect(opened == [finderURL.path])
        #expect(session.appModel.document.activeDocument?.path == finderURL.path)
    }

    @Test("ReaderApplicationDelegate buffers pre-attachment Finder opens and flushes on attach(session:)")
    @MainActor
    func delegateBuffersExternalOpensBeforeAttach() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let firstURL = URL(fileURLWithPath: "/tmp/early-first.epub")
        let secondURL = URL(fileURLWithPath: "/tmp/early-second.pdf")

        let delegate = ReaderApplicationDelegate()
        delegate.receiveExternalOpenURLs([firstURL])
        delegate.receiveExternalOpenURLs([secondURL])

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        delegate.attach(session: session)
        await session.start()

        let opened = await backend.openedRequests.map(\.path)
        #expect(opened == [secondURL.path])
        #expect(session.appModel.document.activeDocument?.path == secondURL.path)
    }

    @Test("Finder open URL arriving mid-bootstrap is queued on AppModel and opened immediately when ready")
    @MainActor
    func finderOpenDuringBootstrapQueuesAndDrains() async {
        let initGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(initGate: initGate)
        let playback = MockPlaybackService()
        let finderURL = URL(fileURLWithPath: "/tmp/during-bootstrap.epub")

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )

        let startTask = Task { @MainActor in
            await session.start()
        }
        await initGate.waitUntilArrived()

        #expect(session.appModel.bootstrapState == .bootstrapping)
        _ = session.handleExternalOpenURLs([finderURL])
        await session.waitForPendingIntake()
        #expect(session.appModel.document.queuedOpenPath == finderURL.path)

        await initGate.open()
        await startTask.value

        #expect(session.appModel.bootstrapState == .ready)
        #expect(session.appModel.document.queuedOpenPath == nil)
        #expect(session.appModel.document.activeDocument?.path == finderURL.path)
    }

    @Test("Single-worker rapid opens coalesce through AppModel so only latest supersedes in-flight open")
    @MainActor
    func singleWorkerRapidOpensCoalesceThroughAppModel() async {
        let firstOpenGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(
            openHandler: { request in
                if request.path.hasSuffix("first.epub") {
                    await firstOpenGate.wait()
                }
                return MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
            }
        )
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        let firstURL = URL(fileURLWithPath: "/tmp/first.epub")
        let secondURL = URL(fileURLWithPath: "/tmp/second.epub")
        let thirdURL = URL(fileURLWithPath: "/tmp/third.pdf")

        let firstTask = Task { @MainActor in
            await session.openDocument(url: firstURL)
        }
        await firstOpenGate.waitUntilArrived()

        // Queue second and third opens while `first.epub` is still parsing in the single worker.
        let secondTask = Task { @MainActor in
            await session.openExternalURLs([secondURL])
        }
        let thirdTask = Task { @MainActor in
            await session.openDroppedURLs([thirdURL])
        }
        await Task.yield()
        await Task.yield()

        await firstOpenGate.open()
        _ = await firstTask.value
        _ = await secondTask.value
        _ = await thirdTask.value

        let openedPaths = await backend.openedRequests.map(\.path)
        // `second.epub` was coalesced away before hitting the worker; only `first.epub` and `third.pdf` ran.
        #expect(openedPaths == [firstURL.path, thirdURL.path])
        #expect(session.appModel.document.activeDocument?.path == thirdURL.path)
    }

    @Test("Failed startup queues external open and retryWorker() recovers and opens queued document")
    @MainActor
    func failedStartupQueuesOpenAndRetryRecovers() async {
        let backend = MockReaderBackend()
        await backend.configure(
            startErrors: [ReaderError.workerTerminated(detail: "Could not start the reader backend.")]
        )
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )

        await session.start()

        #expect(session.appModel.isWorkerReady == false)
        #expect(session.canRetryWorker == true)

        // Calling start() again after failure does not silently spin; explicit retryWorker() is required.
        await session.start()
        #expect(await backend.startCallCount == 1)

        // Finder delivers a document while the worker is failed.
        let queuedURL = URL(fileURLWithPath: "/tmp/queued-while-failed.epub")
        _ = await session.openExternalURLs([queuedURL])
        #expect(session.appModel.document.queuedOpenPath == queuedURL.path)

        // Retry restarts the worker and automatically opens the queued document.
        await session.retryWorker()

        #expect(session.appModel.bootstrapState == .ready)
        #expect(session.appModel.isWorkerReady == true)
        #expect(session.canRetryWorker == false)
        #expect(session.appModel.document.activeDocument?.path == queuedURL.path)
        #expect(await backend.startCallCount == 2)
    }

    @Test("Mid-session worker crash can be retried via retryWorker() and reopens active document")
    @MainActor
    func midSessionWorkerCrashRetryReopensDocument() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let docURL = URL(fileURLWithPath: "/tmp/crash-recovery.epub")

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()
        #expect(session.appModel.document.activeDocument?.path == docURL.path)

        // Simulate worker crash during a document operation.
        await backend.configure(searchError: ReaderError.workerTerminated(detail: "Worker exited unexpectedly."))
        await session.appModel.search(query: "sentence")

        #expect(session.appModel.isWorkerReady == false)
        #expect(session.canRetryWorker == true)
        #expect(session.appModel.document.activeDocument == nil)

        await backend.clearSearchError()
        await session.retryWorker()

        #expect(session.appModel.bootstrapState == .ready)
        #expect(session.appModel.isWorkerReady == true)
        #expect(session.appModel.document.activeDocument?.path == docURL.path)
    }

    // MARK: - Duplicate Finder / .onOpenURL Deduplication & Bootstrap Final-Suspension Ordering

    @Test("Duplicate Finder delivery via delegate then .onOpenURL during an in-flight open triggers only one open RPC")
    @MainActor
    func duplicateFinderDeliveryDuringInFlightOpenDeduplicates() async {
        let openGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(
            openHandler: { request in
                await openGate.wait()
                return MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
            }
        )
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        let delegate = ReaderApplicationDelegate()
        delegate.attach(session: session)
        await session.start()

        let bookURL = URL(fileURLWithPath: "/tmp/finder-inflight.epub")

        // Turn 1: macOS delivers Finder open to NSApplicationDelegate.
        delegate.application(NSApplication.shared, open: [bookURL])
        await openGate.waitUntilArrived()

        // Turn 2: SwiftUI `.onOpenURL` delivers the exact same URL while the open is in flight.
        await Task.yield()
        let syncDup = session.handleExternalOpenURLs([bookURL])
        #expect(syncDup.acceptedURL == bookURL)
        let asyncDup = await session.openExternalURLs([bookURL])
        #expect(asyncDup.acceptedURL == bookURL)

        await openGate.open()
        await session.waitForPendingIntake()

        #expect(await backend.openedRequests.map(\.path) == [bookURL.path])
        #expect(session.appModel.document.activeDocument?.path == bookURL.path)
    }

    @Test("Duplicate Finder delivery right after open completion does not reopen or disturb active document, while direct open and post-error retry still work")
    @MainActor
    func duplicateFinderDeliveryAfterCompletionDeduplicates() async throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: "FinderDupPostOpen")
        defer { workspace.cleanup() }

        let targetURL = workspace.fileURL("real-book.epub")
        let linkURL = workspace.fileURL("linked-book.epub")
        try Data("epub".utf8).write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        let resolvedTargetPath = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
        let backend = MockReaderBackend()
        await backend.configure(
            openHandler: { request in
                // Mimic Python worker.py returning the symlink-resolved canonical target path.
                return MockReaderBackend.makeSampleDocument(id: request.document, path: resolvedTargetPath)
            }
        )
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: FileSystemDocumentIntakeValidator()
        )
        let delegate = ReaderApplicationDelegate()
        delegate.attach(session: session)
        await session.start()

        // Turn 1: Delegate delivers symlinked Finder URL and open completes.
        delegate.application(NSApplication.shared, open: [linkURL])
        await session.waitForPendingIntake()
        #expect(await backend.openedRequests.count == 1)
        #expect(session.appModel.document.activeDocument?.path == resolvedTargetPath)

        // Advance reading position to confirm duplicate delivery does not disturb active state.
        await session.appModel.navigate(to: ReadingPosition(sectionIndex: 1, chunkIndex: 1))
        #expect(session.appModel.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 1))

        // Turn 2: SwiftUI `.onOpenURL` delivers the same symlinked URL after open completed.
        await Task.yield()
        _ = session.handleExternalOpenURLs([linkURL])
        await session.waitForPendingIntake()
        _ = await session.openExternalURLs([linkURL])

        #expect(await backend.openedRequests.count == 1)
        #expect(session.appModel.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 1))

        // Explicit direct openDocument still works when requested directly by the user.
        _ = await session.openDocument(url: linkURL, source: .direct)
        #expect(await backend.openedRequests.count == 2)
    }

    @Test("Finder open retry succeeds after a prior open error when no active document was loaded")
    @MainActor
    func finderRetryWorksAfterFailedOpen() async {
        actor AttemptCounter {
            var count = 0
            func next() -> Int {
                count += 1
                return count
            }
        }
        let attempts = AttemptCounter()
        let backend = MockReaderBackend()
        await backend.configure(
            openHandler: { request in
                if await attempts.next() == 1 {
                    throw ReaderError.workerFailure(operation: .open, message: "Transient read error.")
                }
                return MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
            }
        )
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        let docURL = URL(fileURLWithPath: "/tmp/retry-after-fail.epub")
        _ = await session.openExternalURLs([docURL])
        #expect(session.appModel.document.activeDocument == nil)
        #expect(session.appModel.document.openError != nil)

        // Subsequent Finder open of the same URL is NOT suppressed because no document is active.
        _ = await session.openExternalURLs([docURL])
        #expect(session.appModel.document.activeDocument?.path == docURL.path)
        #expect(await backend.openedRequests.count == 2)
    }

    @Test("Finder URL arriving during final suspension point of AppModel.bootstrap() supersedes CLI doc without racing")
    @MainActor
    func finderOpenAtFinalBootstrapSuspensionSupersedesCLI() async {
        let eventsGate = AsyncTestGate()
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        await playback.configure(eventsGate: eventsGate)

        let cliURL = URL(fileURLWithPath: "/tmp/cli-superseded-final.epub")
        let finderURL = URL(fileURLWithPath: "/tmp/finder-wins-final.pdf")

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: cliURL),
            validator: SyntacticDocumentIntakeValidator()
        )

        let startTask = Task { @MainActor in
            await session.start()
        }

        // Wait until AppModel.bootstrap() is paused at its VERY LAST suspension point (`playback.events()`).
        await eventsGate.waitUntilArrived()
        #expect(session.appModel.isWorkerReady == false)

        // Deliver Finder open synchronously on @MainActor and immediately resume `playback.events()`
        // WITHOUT yielding or awaiting `waitForPendingIntake()` first.
        let result = session.handleExternalOpenURLs([finderURL])
        #expect(result.acceptedURL == finderURL)
        await eventsGate.open()

        await startTask.value
        await session.waitForPendingIntake()

        let opened = await backend.openedRequests.map(\.path)
        #expect(opened == [finderURL.path])
        #expect(session.appModel.document.activeDocument?.path == finderURL.path)
    }

    // MARK: - Security-Scoped Resource Lifetime Tests

    @Test("Security scopes balance across switch A->B, failed opens, preserved active doc, and shutdown")
    @MainActor
    func securityScopesBalanceAcrossSwitchesFailedOpensAndShutdown() async {
        let spyA = SpyScopedNSURL(fileURLWithPath: "/tmp/scope-a.epub")
        let spyB = SpyScopedNSURL(fileURLWithPath: "/tmp/scope-b.epub")
        let spyFail = SpyScopedNSURL(fileURLWithPath: "/tmp/scope-fail.epub")

        let backend = MockReaderBackend()
        await backend.configure(
            openHandler: { request in
                if request.path.hasSuffix("scope-fail.epub") {
                    throw ReaderError.workerFailure(operation: .open, message: "Corrupted archive.")
                }
                return MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
            }
        )
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        // 1. Failed open with no active doc immediately releases its newly acquired scope.
        _ = await session.openDocument(url: spyFail as URL)
        #expect(session.appModel.document.activeDocument == nil)
        #expect(spyFail.startCount == 1)
        #expect(spyFail.stopCount == 1)
        #expect(spyFail.activeCount == 0)
        #expect(session.activeSecurityScopeCount == 0)

        // 2. Open A -> scope A stays active.
        _ = await session.openDocument(url: spyA as URL)
        #expect(session.appModel.document.activeDocument?.path == (spyA as URL).path)
        #expect(spyA.startCount == 1)
        #expect(spyA.stopCount == 0)
        #expect(spyA.activeCount == 1)

        // 3. Open failing doc while A is active -> failing doc scope is released, A remains held.
        _ = await session.openDocument(url: spyFail as URL)
        #expect(session.appModel.document.activeDocument?.path == (spyA as URL).path)
        #expect(spyFail.startCount == 2)
        #expect(spyFail.stopCount == 2)
        #expect(spyFail.activeCount == 0)
        #expect(spyA.activeCount == 1)

        // 4. Switch from A to B -> A's scope is released IMMEDIATELY after B becomes active.
        _ = await session.openDocument(url: spyB as URL)
        #expect(session.appModel.document.activeDocument?.path == (spyB as URL).path)
        #expect(spyA.startCount == 1)
        #expect(spyA.stopCount == 1)
        #expect(spyA.activeCount == 0)
        #expect(spyB.startCount == 1)
        #expect(spyB.stopCount == 0)
        #expect(spyB.activeCount == 1)

        // 5. Shutdown balances all remaining scopes to 0.
        _ = await session.shutdown()
        #expect(spyB.startCount == 1)
        #expect(spyB.stopCount == 1)
        #expect(spyB.activeCount == 0)
        #expect(session.activeSecurityScopeCount == 0)
    }

    @Test("Pre-bootstrap Finder open releases superseded CLI document security scope immediately")
    @MainActor
    func supersededPreBootstrapCLIScopeIsReleased() async {
        let cliSpy = SpyScopedNSURL(fileURLWithPath: "/tmp/cli-scope.epub")
        let finderSpy = SpyScopedNSURL(fileURLWithPath: "/tmp/finder-scope.pdf")

        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: cliSpy as URL),
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(cliSpy.startCount == 1)
        #expect(cliSpy.stopCount == 0)

        // Synchronously supersede CLI open before bootstrap starts.
        let result = session.handleExternalOpenURLs([finderSpy as URL])
        #expect(result.isAccepted)

        // Superseded CLI scope is released immediately; finder scope is held.
        #expect(cliSpy.startCount == 1)
        #expect(cliSpy.stopCount == 1)
        #expect(cliSpy.activeCount == 0)
        #expect(finderSpy.startCount == 1)
        #expect(finderSpy.stopCount == 0)
        #expect(finderSpy.activeCount == 1)

        await session.start()
        #expect(session.appModel.document.activeDocument?.path == (finderSpy as URL).path)
        #expect(cliSpy.activeCount == 0)
        #expect(finderSpy.activeCount == 1)

        _ = await session.shutdown()
        #expect(finderSpy.startCount == 1)
        #expect(finderSpy.stopCount == 1)
        #expect(finderSpy.activeCount == 0)
        #expect(session.activeSecurityScopeCount == 0)
    }

    @Test("Rapid in-flight A->B open preserves A's scope while A is reading, then releases loser when B succeeds or fails")
    @MainActor
    func rapidInFlightOpenPreservesScopesForBothSuccessAndFailure() async {
        // Subcase 1: Rapid A -> B where B succeeds.
        do {
            let gateA = AsyncTestGate()
            let spyA = SpyScopedNSURL(fileURLWithPath: "/tmp/rapid-ok-a.epub")
            let spyB = SpyScopedNSURL(fileURLWithPath: "/tmp/rapid-ok-b.epub")

            let backend = MockReaderBackend()
            await backend.configure(
                openHandler: { request in
                    if request.path.hasSuffix("rapid-ok-a.epub") {
                        await gateA.wait()
                    }
                    return MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
                }
            )
            let session = ReaderAppSession(
                services: ReaderServices(backend: backend, playback: MockPlaybackService()),
                validator: SyntacticDocumentIntakeValidator()
            )
            await session.start()

            let taskA = Task { @MainActor in
                await session.openDocument(url: spyA as URL)
            }
            await gateA.waitUntilArrived()
            #expect(spyA.activeCount == 1)

            // Submit B while A is still being read by the worker.
            let taskB = Task { @MainActor in
                await session.openDocument(url: spyB as URL)
            }
            await Task.yield()
            await Task.yield()

            // A MUST NOT be revoked while Python is still reading A!
            #expect(spyA.activeCount == 1)
            #expect(spyB.activeCount == 1)

            await gateA.open()
            _ = await taskA.value
            _ = await taskB.value

            // Once B becomes active, A is released and B stays held.
            #expect(session.appModel.document.activeDocument?.path == (spyB as URL).path)
            #expect(spyA.startCount == 1)
            #expect(spyA.stopCount == 1)
            #expect(spyA.activeCount == 0)
            #expect(spyB.activeCount == 1)

            _ = await session.shutdown()
            #expect(spyB.activeCount == 0)
            #expect(session.activeSecurityScopeCount == 0)
        }

        // Subcase 2: Rapid A -> B where A succeeds and B fails (AppModel keeps A active).
        do {
            let gateA = AsyncTestGate()
            let spyA = SpyScopedNSURL(fileURLWithPath: "/tmp/rapid-fail-a.epub")
            let spyB = SpyScopedNSURL(fileURLWithPath: "/tmp/rapid-fail-b.epub")

            let backend = MockReaderBackend()
            await backend.configure(
                openHandler: { request in
                    if request.path.hasSuffix("rapid-fail-a.epub") {
                        await gateA.wait()
                        return MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
                    }
                    throw ReaderError.workerFailure(operation: .open, message: "B could not be parsed.")
                }
            )
            let session = ReaderAppSession(
                services: ReaderServices(backend: backend, playback: MockPlaybackService()),
                validator: SyntacticDocumentIntakeValidator()
            )
            await session.start()

            let taskA = Task { @MainActor in
                await session.openDocument(url: spyA as URL)
            }
            await gateA.waitUntilArrived()

            let taskB = Task { @MainActor in
                await session.openDocument(url: spyB as URL)
            }
            await Task.yield()
            await Task.yield()

            // Both scopes stay active while A is in flight and B is pending.
            #expect(spyA.activeCount == 1)
            #expect(spyB.activeCount == 1)

            await gateA.open()
            _ = await taskA.value
            _ = await taskB.value

            // B failed so AppModel preserved A -> B is released and A remains held!
            #expect(session.appModel.document.activeDocument?.path == (spyA as URL).path)
            #expect(spyB.startCount == 1)
            #expect(spyB.stopCount == 1)
            #expect(spyB.activeCount == 0)
            #expect(spyA.activeCount == 1)

            _ = await session.shutdown()
            #expect(spyA.startCount == 1)
            #expect(spyA.stopCount == 1)
            #expect(spyA.activeCount == 0)
            #expect(session.activeSecurityScopeCount == 0)
        }
    }

    @Test("Symlinked document security scope matches worker-returned canonical target path across failed open of C and balances on shutdown")
    @MainActor
    func symlinkedDocumentScopeSurvivesFailedOpenOfCAndBalancesOnShutdown() async throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: "SymlinkSecurityScope")
        defer { workspace.cleanup() }

        let targetEPUB = workspace.fileURL("canonical-target.epub")
        let linkEPUB = workspace.fileURL("shortcut-link")
        let failingEPUB = workspace.fileURL("broken-c.epub")
        try Data("epub".utf8).write(to: targetEPUB)
        try FileManager.default.createSymbolicLink(at: linkEPUB, withDestinationURL: targetEPUB)
        try Data("bad".utf8).write(to: failingEPUB)

        let resolvedTargetPath = targetEPUB.resolvingSymlinksInPath().standardizedFileURL.path
        let spyLink = SpyScopedNSURL(fileURLWithPath: linkEPUB.path)
        let spyC = SpyScopedNSURL(fileURLWithPath: failingEPUB.path)

        let backend = MockReaderBackend()
        await backend.configure(
            openHandler: { request in
                if request.path.hasSuffix("broken-c.epub") {
                    throw ReaderError.workerFailure(operation: .open, message: "Broken EPUB C")
                }
                // Python worker.py returns the symlink-resolved canonical path in activeDocument.path.
                return MockReaderBackend.makeSampleDocument(id: request.document, path: resolvedTargetPath)
            }
        )

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: MockPlaybackService()),
            validator: FileSystemDocumentIntakeValidator()
        )
        await session.start()

        // Open symlinked document: FileSystemDocumentIntakeValidator starts/stops once (+1/-1),
        // and session acquires +1 on the original symlink URL.
        let openLinkResult = await session.openDocument(url: spyLink as URL)
        #expect(openLinkResult.isAccepted)
        #expect(session.appModel.document.activeDocument?.path == resolvedTargetPath)
        #expect(spyLink.activeCount == 1)
        #expect(session.activeSecurityScopeCount == 1)

        // Attempt to open C which fails: C's scope must be released, while the symlinked active
        // document's scope MUST remain retained via dual-path canonical matching!
        let openCResult = await session.openDocument(url: spyC as URL)
        #expect(openCResult.isAccepted)
        #expect(session.appModel.document.activeDocument?.path == resolvedTargetPath)
        #expect(spyC.activeCount == 0)
        #expect(spyLink.activeCount == 1)
        #expect(session.activeSecurityScopeCount == 1)

        // Shutdown releases the original symlinked scoped URL exactly once -> balanced to 0.
        _ = await session.shutdown()
        #expect(spyLink.activeCount == 0)
        #expect(spyLink.startCount == spyLink.stopCount)
        #expect(spyC.startCount == spyC.stopCount)
        #expect(session.activeSecurityScopeCount == 0)
    }

    @Test("Pre-bootstrap queued security-scoped document is protected from mid-read scope revocation across rapid opens including trailing failure")
    @MainActor
    func preBootstrapQueuedScopedDocumentSurvivesTwoRapidOpensWithTrailingFailure() async {
        let gateA = AsyncTestGate()
        let spyA = SpyScopedNSURL(fileURLWithPath: "/tmp/queued-initial-a.epub")
        let spyB = SpyScopedNSURL(fileURLWithPath: "/tmp/rapid-b.epub")
        let spyC = SpyScopedNSURL(fileURLWithPath: "/tmp/rapid-fail-c.epub")

        let backend = MockReaderBackend()
        await backend.configure(
            openHandler: { request in
                if request.path.hasSuffix("queued-initial-a.epub") {
                    await gateA.wait()
                    return MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
                }
                if request.path.hasSuffix("rapid-fail-c.epub") {
                    throw ReaderError.workerFailure(operation: .open, message: "Trailing open C failed.")
                }
                return MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
            }
        )

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: MockPlaybackService()),
            launchContext: ReaderLaunchContext(initialDocumentURL: spyA as URL),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(spyA.activeCount == 1)

        // Start bootstrap: AppModel drains `spyA` directly via `drainQueuedOpenIfReady()`,
        // without going through `session.executeTrackedOpen`.
        let startTask = Task { @MainActor in
            await session.start()
        }
        await gateA.waitUntilArrived()
        #expect(spyA.activeCount == 1)
        #expect(spyA.stopCount == 0)

        // Fire two rapid opens while Python is still parsing `spyA`, overwriting `openingPath`
        // and triggering security-scope reconciliation multiple times.
        let taskB = Task { @MainActor in
            await session.openDocument(url: spyB as URL)
        }
        await Task.yield()
        let taskC = Task { @MainActor in
            await session.openDocument(url: spyC as URL)
        }
        await Task.yield()
        await Task.yield()

        // `openingPath` has been overwritten to `spyC`, yet `spyA`'s scope MUST NOT be revoked mid-read!
        #expect(session.appModel.document.openingPath == (spyC as URL).path)
        #expect(spyA.activeCount == 1)
        #expect(spyA.stopCount == 0)
        #expect(spyC.activeCount == 1)

        // Allow `spyA` to finish parsing: `spyA` commits as intermediate document, `spyC` fails,
        // and `AppModel` retains `spyA` as active with its security scope intact (never revoked).
        await gateA.open()
        await startTask.value
        _ = await taskB.value
        _ = await taskC.value

        #expect(session.appModel.document.activeDocument?.path == (spyA as URL).path)
        #expect(spyA.startCount == 1)
        #expect(spyA.stopCount == 0)
        #expect(spyA.activeCount == 1)
        #expect(spyB.activeCount == 0)
        #expect(spyB.startCount == spyB.stopCount)
        #expect(spyC.activeCount == 0)
        #expect(spyC.startCount == spyC.stopCount)
        #expect(session.activeSecurityScopeCount == 1)

        _ = await session.shutdown()
        #expect(spyA.activeCount == 0)
        #expect(spyA.startCount == spyA.stopCount)
        #expect(session.activeSecurityScopeCount == 0)
    }

    @Test("Switching away from a security-scoped document via direct appModel.resumeFeaturedDocument() or appModel.openDocument(path:) prunes prior scope immediately")
    @MainActor
    func directAppModelOpenAndRecentSwitchPrunesPriorSecurityScopeImmediately() async {
        let spyA = SpyScopedNSURL(fileURLWithPath: "/tmp/scoped-active-a.epub")
        let spyB = SpyScopedNSURL(fileURLWithPath: "/tmp/scoped-active-b.epub")
        let recentUnscopedPath = "/tmp/recent-unscoped-shelf.epub"
        let sidebarUnscopedPath = "/tmp/sidebar-unscoped-book.pdf"
        let failingUnscopedPath = "/tmp/sidebar-failing-book.epub"

        let recentEntry = LibraryEntry(
            filePath: recentUnscopedPath,
            title: "Recent Shelf Book",
            author: "Author",
            format: .epub,
            totalSections: 2
        )

        let backend = MockReaderBackend()
        await backend.configure(
            initResult: InitResult(recent: [recentEntry]),
            openHandler: { request in
                if request.path == failingUnscopedPath {
                    throw ReaderError.workerFailure(operation: .open, message: "Unreadable sidebar book.")
                }
                let doc = MockReaderBackend.makeSampleDocument(id: request.document, path: request.path)
                // Preserve `recentEntry` as featured recent so `resumeFeaturedDocument()` targets it.
                return OpenedDocument(
                    id: doc.id,
                    path: doc.path,
                    title: doc.title,
                    author: doc.author,
                    format: doc.format,
                    sections: doc.sections,
                    toc: doc.toc,
                    entry: doc.entry,
                    recent: [recentEntry, doc.entry]
                )
            }
        )

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: MockPlaybackService()),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        // 1. Open security-scoped A via `session`, then switch to featured recent via `appModel.resumeFeaturedDocument()`.
        _ = await session.openDocument(url: spyA as URL)
        #expect(session.appModel.document.activeDocument?.path == (spyA as URL).path)
        #expect(spyA.activeCount == 1)

        await session.appModel.resumeFeaturedDocument()
        #expect(session.appModel.document.activeDocument?.path == recentUnscopedPath)
        #expect(spyA.activeCount == 0)
        #expect(spyA.startCount == spyA.stopCount)
        #expect(session.activeSecurityScopeCount == 0)

        // 2. Open security-scoped B via `session`, fail a direct `appModel.openDocument(path:)` (B stays held),
        //    then succeed a direct `appModel.openDocument(path:)` to an unscoped sidebar book (B pruned immediately).
        _ = await session.openDocument(url: spyB as URL)
        #expect(spyB.activeCount == 1)

        await session.appModel.openDocument(path: failingUnscopedPath)
        #expect(session.appModel.document.activeDocument?.path == (spyB as URL).path)
        #expect(spyB.activeCount == 1)

        await session.appModel.openDocument(path: sidebarUnscopedPath)
        #expect(session.appModel.document.activeDocument?.path == sidebarUnscopedPath)
        #expect(spyB.activeCount == 0)
        #expect(spyB.startCount == spyB.stopCount)
        #expect(session.activeSecurityScopeCount == 0)

        _ = await session.shutdown()
        #expect(session.activeSecurityScopeCount == 0)
    }

    @Test("Direct appModel.retryBootstrap() flushes pre-ready external opens, preserves crash-recovery scopes, and executes without duplication")
    @MainActor
    func directAppModelRetryBootstrapMatchesRetryWorkerWithoutDoubleExecution() async {
        // Subcase 1: Failed startup -> synchronous pre-ready Finder open superseding CLI scope -> direct `appModel.retryBootstrap()`.
        do {
            let cliSpy = SpyScopedNSURL(fileURLWithPath: "/tmp/direct-retry-cli.epub")
            let finderSpy = SpyScopedNSURL(fileURLWithPath: "/tmp/direct-retry-finder.pdf")
            let backend = MockReaderBackend()
            await backend.configure(
                startErrors: [ReaderError.workerTerminated(detail: "Backend missing on first attempt.")]
            )
            let session = ReaderAppSession(
                services: ReaderServices(backend: backend, playback: MockPlaybackService()),
                launchContext: ReaderLaunchContext(initialDocumentURL: cliSpy as URL),
                validator: SyntacticDocumentIntakeValidator()
            )
            await session.start()
            #expect(session.appModel.isWorkerReady == false)
            #expect(cliSpy.activeCount == 1)

            // Deliver synchronous Finder open WITHOUT yielding or awaiting `waitForPendingIntake()`.
            let intake = session.handleExternalOpenURLs([finderSpy as URL])
            #expect(intake.isAccepted)
            #expect(cliSpy.activeCount == 0)
            #expect(finderSpy.activeCount == 1)

            // Invoke `appModel.retryBootstrap()` directly (as sidebar/welcome Retry banner does).
            await session.appModel.retryBootstrap()
            await session.waitForPendingIntake()

            #expect(session.appModel.bootstrapState == .ready)
            #expect(session.appModel.isWorkerReady == true)
            #expect(session.appModel.document.activeDocument?.path == (finderSpy as URL).path)
            #expect(await backend.startCallCount == 2)
            #expect(await backend.initCallCount == 1)
            #expect(await backend.openedRequests.map(\.path) == [(finderSpy as URL).path])
            #expect(cliSpy.activeCount == 0)
            #expect(finderSpy.activeCount == 1)

            _ = await session.shutdown()
            #expect(finderSpy.activeCount == 0)
            #expect(session.activeSecurityScopeCount == 0)
        }

        // Subcase 2: Mid-session crash with active security-scoped doc -> direct `appModel.retryBootstrap()`
        // preserves the active document's scope across crash recovery and reopens it cleanly.
        do {
            let activeSpy = SpyScopedNSURL(fileURLWithPath: "/tmp/crash-direct-retry.epub")
            let backend = MockReaderBackend()
            let session = ReaderAppSession(
                services: ReaderServices(backend: backend, playback: MockPlaybackService()),
                launchContext: ReaderLaunchContext(initialDocumentURL: activeSpy as URL),
                validator: SyntacticDocumentIntakeValidator()
            )
            await session.start()
            #expect(session.appModel.document.activeDocument?.path == (activeSpy as URL).path)
            #expect(activeSpy.activeCount == 1)

            await backend.configure(searchError: ReaderError.workerTerminated(detail: "Worker crashed."))
            await session.appModel.search(query: "test")
            await Task.yield()
            await Task.yield()

            #expect(session.appModel.isWorkerReady == false)
            #expect(session.appModel.document.activeDocument == nil)
            // Scope must survive crash while waiting for retry to reopen the recoverable document.
            #expect(activeSpy.activeCount == 1)
            #expect(activeSpy.stopCount == 0)

            await backend.clearSearchError()
            await session.appModel.retryBootstrap()

            #expect(session.appModel.bootstrapState == .ready)
            #expect(session.appModel.isWorkerReady == true)
            #expect(session.appModel.document.activeDocument?.path == (activeSpy as URL).path)
            #expect(activeSpy.activeCount == 1)
            #expect(activeSpy.stopCount == 0)
            #expect(await backend.startCallCount == 2)
            #expect(await backend.initCallCount == 2)

            _ = await session.shutdown()
            #expect(activeSpy.activeCount == 0)
            #expect(activeSpy.startCount == activeSpy.stopCount)
            #expect(session.activeSecurityScopeCount == 0)
        }
    }
}
