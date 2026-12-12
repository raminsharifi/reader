import AppKit
import Foundation
@testable import ReaderAppSupport
import ReaderCore
import ReaderState
import ReaderWorker
import Testing

@Suite("Bounded Shutdown, Termination Delegate & Active Export Protection")
struct ShutdownAndTerminationTests {
    @Test("Normal shutdown stops audio, flushes pending preferences and position, and stops worker in order")
    @MainActor
    func normalShutdownOrderAndFlush() async {
        let timeline = TimelineRecorder()
        let prefsGate = AsyncTestGate()
        let backend = MockReaderBackend(timeline: timeline)
        let playback = MockPlaybackService(onEvent: { event in
            await timeline.record(event)
        })
        let docURL = URL(fileURLWithPath: "/tmp/shutdown-test.epub")

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        // Hold preferences flush in-flight so shutdown must flush pending persistence cleanly.
        await backend.configure(
            preferencesHandler: { _ in
                await prefsGate.wait()
            }
        )
        await session.appModel.setTheme(.sepia)
        await prefsGate.waitUntilArrived()

        // Also update volume (only persisted on commit/shutdown) and navigate so a position update exists.
        await session.appModel.setVolume(0.65, persist: false)
        await session.appModel.navigate(to: ReadingPosition(sectionIndex: 1, chunkIndex: 1))

        let coordinator = ReaderTerminationCoordinator(session: session)
        var receivedReply: Bool?
        let immediateReply = coordinator.beginTermination { shouldTerminate in
            receivedReply = shouldTerminate
        }
        #expect(immediateReply == .terminateLater)
        #expect(coordinator.isTerminating == true)

        // Release pending preferences flush so bounded shutdown can finish cleanly.
        await prefsGate.open()
        await coordinator.waitForActiveTermination()

        #expect(receivedReply == true)
        #expect(coordinator.isTerminating == false)
        #expect(coordinator.lastDecision == .terminate(.completed(abortedActiveExport: false)))
        #expect(session.appModel.isShutDown == true)
        #expect(session.lastShutdownOutcome == .completed(abortedActiveExport: false))

        let events = await timeline.entries
        let lastPlaybackStop = events.lastIndex(of: "playback.stop")
        let lastPrefs = events.lastIndex(of: "library.preferences")
        let lastWorkerStop = events.lastIndex(of: "worker.stop")
        #expect(lastPlaybackStop != nil)
        #expect(lastPrefs != nil)
        #expect(lastWorkerStop != nil)
        if let lastPlaybackStop, let lastPrefs, let lastWorkerStop {
            #expect(lastPlaybackStop < lastPrefs)
            #expect(lastPrefs < lastWorkerStop)
        }

        let persistedVolumes = await backend.updatedPreferences.compactMap(\.volume)
        #expect(persistedVolumes.contains(0.65))
        let persistedPositions = await backend.updatedPositions
        #expect(persistedPositions.contains { $0.section == 1 && $0.chunk == 1 })

        // Subsequent termination request returns .terminateNow immediately.
        var secondReplyCalled = false
        let afterShutdownReply = coordinator.beginTermination { _ in
            secondReplyCalled = true
        }
        #expect(afterShutdownReply == .terminateNow)
        #expect(secondReplyCalled == false)
    }

    @Test("Programmatic shutdown(forceAbortActiveExport: false) defers honestly without killing active export")
    @MainActor
    func programmaticShutdownDefersForActiveExport() async {
        let exportGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(
            exportHandler: { request, onProgress in
                onProgress(ExportProgress(completed: 1, total: request.texts.count))
                await exportGate.wait()
                return ExportAudioResult(path: request.path)
            }
        )
        let playback = MockPlaybackService()
        let docURL = URL(fileURLWithPath: "/tmp/export-book.epub")
        let exportPath = "/tmp/chapter1.wav"

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        let exportTask = Task { @MainActor in
            await session.appModel.exportCurrentSection(to: exportPath)
        }
        await exportGate.waitUntilArrived()

        // Dismiss export progress sheet (background export still active).
        session.appModel.dismissExportProgress()
        #expect(session.appModel.export.isExporting == true)
        #expect(session.appModel.export.isProgressDismissed == true)

        let outcome = await session.shutdown(forceAbortActiveExport: false)
        guard case let .deferredForActiveExport(context) = outcome else {
            Issue.record("Expected deferredForActiveExport, got \(outcome)")
            await exportGate.open()
            await exportTask.value
            return
        }
        #expect(context.destinationPath == exportPath)
        #expect(context.destinationFileName == "chapter1.wav")
        // Dismissed progress sheet is re-presented so the user sees the running export.
        #expect(session.appModel.export.isProgressPresented == true)
        #expect(session.appModel.isShutDown == false)
        #expect(await backend.stopCallCount == 0)

        // Allow export to complete cleanly, then shut down.
        await exportGate.open()
        await exportTask.value
        #expect(session.appModel.export.isExporting == false)
        #expect(session.appModel.export.lastExportedPath == exportPath)

        let finalOutcome = await session.shutdown()
        #expect(finalOutcome == .completed(abortedActiveExport: false))
        #expect(await backend.stopCallCount == 1)
    }

    @Test("Termination coordinator cancels quit when active-export handler declines, then succeeds on explicit abort")
    @MainActor
    func terminationCoordinatorActiveExportCancelThenAbort() async {
        let exportGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(
            exportHandler: { request, onProgress in
                onProgress(ExportProgress(completed: 1, total: request.texts.count))
                await exportGate.wait()
                return ExportAudioResult(path: request.path)
            }
        )
        let playback = MockPlaybackService()
        let docURL = URL(fileURLWithPath: "/tmp/export-cancel.epub")
        let exportPath = "/tmp/output.wav"

        @MainActor
        final class DecisionController {
            var observedContexts: [ActiveExportTerminationContext] = []
            var nextDecision: ActiveExportTerminationDecision = .cancelTermination
        }
        let controller = DecisionController()

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator(),
            activeExportTerminationHandler: { context in
                controller.observedContexts.append(context)
                return controller.nextDecision
            }
        )
        await session.start()

        let exportTask = Task { @MainActor in
            await session.appModel.exportCurrentSection(to: exportPath)
        }
        await exportGate.waitUntilArrived()
        session.appModel.dismissExportProgress()

        let coordinator = ReaderTerminationCoordinator(session: session)

        // 1. User chooses "Keep Exporting" -> termination is cancelled and progress re-shown.
        var firstReply: Bool?
        #expect(coordinator.beginTermination { firstReply = $0 } == .terminateLater)
        await coordinator.waitForActiveTermination()

        #expect(firstReply == false)
        #expect(coordinator.lastDecision == .cancel)
        #expect(session.appModel.isShutDown == false)
        #expect(session.appModel.export.isExporting == true)
        #expect(session.appModel.export.isProgressPresented == true)
        #expect(controller.observedContexts.count == 1)
        #expect(controller.observedContexts[0].destinationFileName == "output.wav")

        // 2. User explicitly chooses "Quit and Abort Export" -> bounded shutdown runs and replies true.
        controller.nextDecision = .terminateAndAbortExport
        var secondReply: Bool?
        #expect(coordinator.beginTermination { secondReply = $0 } == .terminateLater)
        await coordinator.waitForActiveTermination()

        #expect(secondReply == true)
        #expect(coordinator.lastDecision == .terminate(.completed(abortedActiveExport: true)))
        #expect(session.appModel.isShutDown == true)
        #expect(await playback.stopCallCount >= 1)
        #expect(await backend.stopCallCount == 1)

        await exportGate.open()
        await exportTask.value
    }

    @Test("Bounded shutdown enforces timeout when persistence flush hangs and still stops audio and worker")
    @MainActor
    func boundedShutdownTimeoutStopsAudioAndWorker() async {
        let flushGate = AsyncTestGate()
        let timeProvider = ControlledTimeProvider()
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let docURL = URL(fileURLWithPath: "/tmp/hung-flush.epub")

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback, time: timeProvider),
            launchContext: ReaderLaunchContext(initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator(),
            shutdownTimeout: .seconds(2)
        )
        await session.start()

        // Install a position handler that ignores cancellation until manually released.
        await backend.configure(
            positionHandler: { _ in
                await flushGate.wait()
            }
        )
        await session.appModel.navigate(to: ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        await flushGate.waitUntilArrived()

        let coordinator = ReaderTerminationCoordinator(session: session)
        var replyA: Bool?
        var replyB: Bool?
        #expect(coordinator.beginTermination { replyA = $0 } == .terminateLater)
        // Duplicate termination request while in flight coalesces cleanly.
        #expect(coordinator.beginTermination { replyB = $0 } == .terminateLater)

        await timeProvider.waitForSleeper(count: 1)
        timeProvider.triggerAllSleepers()
        await coordinator.waitForActiveTermination()

        #expect(replyA == true)
        #expect(replyB == true)
        #expect(coordinator.lastDecision == .terminate(.timedOut(abortedActiveExport: false)))
        #expect(session.lastShutdownOutcome == .timedOut(abortedActiveExport: false))
        #expect(await playback.stopCallCount >= 1)
        #expect(await backend.stopCallCount >= 1)

        // Release the hung gate after test assertions so no leaked task remains.
        await flushGate.open()
    }

    @Test("Active-export alert copy clearly identifies file name, progress, and data-loss warning")
    func activeExportAlertCopyIsHonest() {
        let context = ActiveExportTerminationContext(
            destinationPath: "/Users/example/Documents/Chapter 3.wav",
            progress: ExportProgress(completed: 4, total: 10),
            progressText: "Exporting WAV · 4 of 10"
        )
        let copy = ReaderActiveExportAlert.makeCopy(for: context)

        #expect(copy.title == "WAV Export in Progress")
        #expect(copy.message.contains("Chapter 3.wav"))
        #expect(copy.message.contains("4 of 10"))
        #expect(copy.message.contains("will not be saved"))
        #expect(copy.keepButtonTitle == "Keep Exporting")
        #expect(copy.quitButtonTitle == "Quit and Abort Export")
    }

    @Test("Document intake after shutdown is cleanly rejected with sessionShutDown")
    @MainActor
    func intakeRejectedAfterShutdown() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()
        let outcome = await session.shutdown()
        #expect(outcome == .completed(abortedActiveExport: false))

        let url = URL(fileURLWithPath: "/tmp/after-shutdown.epub")
        let direct = await session.openDocument(url: url)
        #expect(direct == .rejected(.sessionShutDown))
        #expect(session.lastIntakeError == .sessionShutDown)

        #expect(session.handleDroppedURLs([url]) == false)
        #expect(session.handleExternalOpenURLs([url]) == .rejected(.sessionShutDown))
    }

    @Test("Direct concurrent requestTermination() calls coalesce while awaiting activeExportTerminationHandler")
    @MainActor
    func directConcurrentRequestTerminationCoalescesDuringExportAlert() async {
        let exportGate = AsyncTestGate()
        let alertGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(
            exportHandler: { request, onProgress in
                onProgress(ExportProgress(completed: 1, total: request.texts.count))
                await exportGate.wait()
                return ExportAudioResult(path: request.path)
            }
        )
        let playback = MockPlaybackService()
        let docURL = URL(fileURLWithPath: "/tmp/concurrent-term.epub")

        @MainActor
        final class AlertSpy {
            var invocationCount = 0
        }
        let alertSpy = AlertSpy()

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator(),
            activeExportTerminationHandler: { _ in
                alertSpy.invocationCount += 1
                await alertGate.wait()
                return .cancelTermination
            }
        )
        await session.start()

        let exportTask = Task { @MainActor in
            await session.appModel.exportCurrentSection(to: "/tmp/out.wav")
        }
        await exportGate.waitUntilArrived()

        let firstRequest = Task { @MainActor in
            await session.requestTermination()
        }
        await alertGate.waitUntilArrived()

        // Second direct caller arrives while the export confirmation handler is still suspended.
        let secondRequest = Task { @MainActor in
            await session.requestTermination()
        }
        await Task.yield()
        await Task.yield()

        #expect(alertSpy.invocationCount == 1)

        await alertGate.open()
        let firstDecision = await firstRequest.value
        let secondDecision = await secondRequest.value

        #expect(firstDecision == .cancel)
        #expect(secondDecision == .cancel)
        #expect(alertSpy.invocationCount == 1)
        #expect(session.appModel.isShutDown == false)

        await exportGate.open()
        await exportTask.value
    }

    @Test("Timed-out shutdown fallback bounds hung audio stop separately and budgets worker escalation using TimeProviding")
    @MainActor
    func timedOutShutdownFallbackUsesInjectedClockAndProtectsWorkerStopBudget() async {
        let flushGate = AsyncTestGate()
        let audioStopGate = AsyncTestGate()
        let workerStopGate = AsyncTestGate()
        let timeProvider = ControlledTimeProvider()
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let docURL = URL(fileURLWithPath: "/tmp/fallback-budget.epub")

        let workerConfig = WorkerConfiguration(
            gracefulShutdownTimeout: .milliseconds(700),
            terminateEscalationTimeout: .milliseconds(600)
        )
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback, time: timeProvider),
            launchContext: ReaderLaunchContext(workerConfiguration: workerConfig, initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator(),
            shutdownTimeout: .seconds(1)
        )
        await session.start()

        // Stall persistence flush first, then install hung audio + gated worker stop right before shutdown.
        await backend.configure(positionHandler: { _ in await flushGate.wait() })
        await session.appModel.navigate(to: ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        await flushGate.waitUntilArrived()

        await playback.configure(stopGate: audioStopGate)
        await backend.configure(stopGate: workerStopGate)

        let shutdownTask = Task { @MainActor in
            await session.shutdown()
        }

        // Sleeper 1: primary shutdownTimeout (1s)
        await timeProvider.waitForSleeper(count: 1)
        timeProvider.triggerAllSleepers()

        // Sleeper 2: fallback audio stop slice (300ms) because playback.stop() is hung
        await timeProvider.waitForSleeper(count: 2)
        timeProvider.triggerAllSleepers()

        // Sleeper 3: fallback worker stop budget (graceful 700ms + escalation 600ms + 1s margin = 2.3s)
        await timeProvider.waitForSleeper(count: 3)
        await workerStopGate.waitUntilArrived()
        await workerStopGate.open()

        let outcome = await shutdownTask.value
        #expect(outcome == .timedOut(abortedActiveExport: false))
        #expect(await backend.stopCallCount >= 1)

        let durations = timeProvider.recordedSleepDurations
        #expect(durations.count == 3)
        #expect(durations[0] == .seconds(1))
        #expect(durations[1] == .milliseconds(300))
        // Worker fallback timeout must strictly exceed graceful + terminateEscalation (1.3s).
        #expect(durations[2] == .milliseconds(2_300))

        await audioStopGate.open()
        await flushGate.open()
    }

    @Test("ReaderApplicationDelegate.applicationShouldTerminate and applicationWillTerminate bridge AppKit termination lifecycle cleanly")
    @MainActor
    func applicationDelegateShouldTerminateAndWillTerminate() async {
        @MainActor
        final class ReplyRecorder {
            var replies: [Bool] = []
        }
        let recorder = ReplyRecorder()
        let delegate = ReaderApplicationDelegate { _, shouldTerminate in
            recorder.replies.append(shouldTerminate)
        }

        // Default macOS document-app behavior: stay running after last window closes unless opted in.
        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared) == false)
        delegate.terminatesAfterLastWindowClosed = true
        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared) == true)

        // With no attached session, applicationShouldTerminate returns .terminateNow immediately.
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        #expect(recorder.replies.isEmpty)

        // Attach a live session with a security-scoped document and active export.
        let exportGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(
            exportHandler: { request, onProgress in
                onProgress(ExportProgress(completed: 1, total: request.texts.count))
                await exportGate.wait()
                return ExportAudioResult(path: request.path)
            }
        )
        let spyDoc = SpyScopedNSURL(fileURLWithPath: "/tmp/delegate-term.epub")

        @MainActor
        final class PolicyBox {
            var next: ActiveExportTerminationDecision = .cancelTermination
        }
        let policy = PolicyBox()

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: MockPlaybackService()),
            launchContext: ReaderLaunchContext(initialDocumentURL: spyDoc as URL),
            validator: SyntacticDocumentIntakeValidator(),
            activeExportTerminationHandler: { _ in policy.next }
        )
        delegate.attach(session: session)
        await session.start()
        #expect(spyDoc.activeCount == 1)

        let exportTask = Task { @MainActor in
            await session.appModel.exportCurrentSection(to: "/tmp/delegate-out.wav")
        }
        await exportGate.waitUntilArrived()

        // 1. Export active and policy cancels -> .terminateLater followed by reply(false).
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        await delegate.terminationCoordinator.waitForActiveTermination()
        #expect(recorder.replies == [false])
        #expect(session.appModel.isShutDown == false)
        #expect(spyDoc.activeCount == 1)

        // 2. Export active and policy aborts -> .terminateLater followed by reply(true) and clean shutdown.
        policy.next = .terminateAndAbortExport
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        await delegate.terminationCoordinator.waitForActiveTermination()
        #expect(recorder.replies == [false, true])
        #expect(session.appModel.isShutDown == true)
        #expect(spyDoc.activeCount == 0)

        // 3. Subsequent applicationShouldTerminate after shutdown returns .terminateNow immediately.
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        #expect(recorder.replies == [false, true])

        await exportGate.open()
        await exportTask.value

        // 4. applicationWillTerminate releases any remaining security scopes even if called directly.
        let spyDirect = SpyScopedNSURL(fileURLWithPath: "/tmp/will-terminate-scope.epub")
        let session2 = ReaderAppSession(
            services: ReaderServices(backend: MockReaderBackend(), playback: MockPlaybackService()),
            launchContext: ReaderLaunchContext(initialDocumentURL: spyDirect as URL),
            validator: SyntacticDocumentIntakeValidator()
        )
        let delegate2 = ReaderApplicationDelegate { _, _ in }
        delegate2.attach(session: session2)
        #expect(spyDirect.activeCount == 1)

        delegate2.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(spyDirect.activeCount == 0)
        #expect(spyDirect.startCount == spyDirect.stopCount)
    }

    @Test("Concurrent beginTermination, shutdown, and requestTermination await in-flight shutdown mid-flush instead of short-circuiting on appModel.isShutDown")
    @MainActor
    func concurrentTerminationAndShutdownAwaitInFlightFlushAndWorkerStop() async {
        let flushGate = AsyncTestGate()
        let workerStopGate = AsyncTestGate()
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let docURL = URL(fileURLWithPath: "/tmp/concurrent-mid-flush.epub")

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        // Mutate volume without immediate persistence so `AppModel.shutdown()` performs a
        // persistence flush (`updatePreferences`), and gate both persistence flush and worker stop.
        await session.appModel.setVolume(0.45, persist: false)
        await backend.configure(
            stopGate: workerStopGate,
            preferencesHandler: { _ in
                await flushGate.wait()
            }
        )

        // Start programmatic shutdown; `AppModel.shutdown()` flips `appModel.isShutDown = true`
        // synchronously BEFORE suspending on persistence flush and worker stop.
        let primaryShutdownTask = Task { @MainActor in
            await session.shutdown()
        }
        await flushGate.waitUntilArrived()

        #expect(session.appModel.isShutDown == true)
        #expect(session.isShuttingDown == true)
        #expect(session.lastShutdownOutcome == nil)

        // While mid-flush, AppKit termination arrives via ReaderTerminationCoordinator,
        // along with a second coordinator request, a concurrent `session.shutdown()`, and
        // a concurrent `session.requestTermination()`.
        let coordinator = ReaderTerminationCoordinator(session: session)
        var coordinatorReply1: Bool?
        var coordinatorReply2: Bool?

        let immediateReply1 = coordinator.beginTermination { shouldTerminate in
            coordinatorReply1 = shouldTerminate
        }
        let immediateReply2 = coordinator.beginTermination { shouldTerminate in
            coordinatorReply2 = shouldTerminate
        }
        #expect(immediateReply1 == .terminateLater)
        #expect(immediateReply2 == .terminateLater)
        #expect(coordinator.isTerminating == true)

        let concurrentShutdownTask = Task { @MainActor in
            await session.shutdown()
        }
        let concurrentRequestTask = Task { @MainActor in
            await session.requestTermination()
        }
        await Task.yield()
        await Task.yield()

        // None of the concurrent callers may have replied or overwritten `lastShutdownOutcome`
        // while persistence flush is still suspended.
        #expect(coordinatorReply1 == nil)
        #expect(coordinatorReply2 == nil)
        #expect(session.isShuttingDown == true)
        #expect(session.lastShutdownOutcome == nil)

        // Release persistence flush -> shutdown advances to worker stop and suspends there.
        await flushGate.open()
        await workerStopGate.waitUntilArrived()
        await Task.yield()
        await Task.yield()

        // Still MUST NOT reply until worker stop actually completes.
        #expect(coordinatorReply1 == nil)
        #expect(coordinatorReply2 == nil)
        #expect(session.isShuttingDown == true)
        #expect(session.lastShutdownOutcome == nil)

        // Release worker stop -> shutdown completes and all waiters receive the real outcome.
        await workerStopGate.open()

        let primaryOutcome = await primaryShutdownTask.value
        let concurrentOutcome = await concurrentShutdownTask.value
        let concurrentDecision = await concurrentRequestTask.value
        await coordinator.waitForActiveTermination()

        #expect(primaryOutcome == .completed(abortedActiveExport: false))
        #expect(concurrentOutcome == .completed(abortedActiveExport: false))
        #expect(concurrentDecision == .terminate(.completed(abortedActiveExport: false)))
        #expect(coordinatorReply1 == true)
        #expect(coordinatorReply2 == true)
        #expect(coordinator.lastDecision == .terminate(.completed(abortedActiveExport: false)))
        #expect(session.isShuttingDown == false)
        #expect(session.lastShutdownOutcome == .completed(abortedActiveExport: false))
        #expect(await backend.stopCallCount == 1)

        // Only AFTER shutdown fully finishes does a subsequent beginTermination return .terminateNow.
        var lateReplyCalled = false
        #expect(coordinator.beginTermination { _ in lateReplyCalled = true } == .terminateNow)
        #expect(lateReplyCalled == false)
    }

    @Test("requestTermination() awaiting export alert joins an in-flight programmatic shutdown instead of returning .terminateNow mid-flush")
    @MainActor
    func requestTerminationDuringAlertJoinsConcurrentInFlightShutdown() async {
        let exportGate = AsyncTestGate()
        let alertGate = AsyncTestGate()
        let workerStopGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(
            stopGate: workerStopGate,
            exportHandler: { request, onProgress in
                onProgress(ExportProgress(completed: 1, total: request.texts.count))
                await exportGate.wait()
                return ExportAudioResult(path: request.path)
            }
        )
        let docURL = URL(fileURLWithPath: "/tmp/alert-vs-shutdown.epub")
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: MockPlaybackService()),
            launchContext: ReaderLaunchContext(initialDocumentURL: docURL),
            validator: SyntacticDocumentIntakeValidator(),
            activeExportTerminationHandler: { _ in
                await alertGate.wait()
                return .cancelTermination
            }
        )
        await session.start()

        let exportTask = Task { @MainActor in
            await session.appModel.exportCurrentSection(to: "/tmp/out.wav")
        }
        await exportGate.waitUntilArrived()

        let requestTask = Task { @MainActor in
            await session.requestTermination()
        }
        await alertGate.waitUntilArrived()

        // Programmatic forced shutdown begins while the alert is still open and stalls on worker stop.
        let shutdownTask = Task { @MainActor in
            await session.shutdown(forceAbortActiveExport: true)
        }
        await workerStopGate.waitUntilArrived()
        #expect(session.appModel.isShutDown == true)
        #expect(session.isShuttingDown == true)

        // Dismiss alert while shutdown is still mid-worker-stop: requestTask must wait for worker stop.
        await alertGate.open()
        await Task.yield()
        await Task.yield()
        #expect(session.isShuttingDown == true)

        await workerStopGate.open()
        let shutdownOutcome = await shutdownTask.value
        let requestDecision = await requestTask.value

        #expect(shutdownOutcome == .completed(abortedActiveExport: true))
        #expect(requestDecision == .terminate(.completed(abortedActiveExport: true)))
        #expect(session.lastShutdownOutcome == .completed(abortedActiveExport: true))

        await exportGate.open()
        await exportTask.value
    }

    @Test("ReaderWindowCloseGuard intercepts windowShouldClose during active export, forwards other delegate selectors, and restores original delegate on detach")
    @MainActor
    func windowCloseGuardActiveExportAndDelegateForwarding() async {
        final class SpyOriginalWindowDelegate: NSObject, NSWindowDelegate {
            var didResizeCount = 0
            func windowDidResize(_ notification: Notification) {
                didResizeCount += 1
            }
        }

        let exportGate = AsyncTestGate()
        let backend = MockReaderBackend()
        await backend.configure(
            exportHandler: { request, onProgress in
                onProgress(ExportProgress(completed: 1, total: request.texts.count))
                await exportGate.wait()
                return ExportAudioResult(path: request.path)
            }
        )

        @MainActor
        final class PolicyState {
            var decision: ActiveExportTerminationDecision = .cancelTermination
            var confirmedCount = 0
        }
        let policy = PolicyState()

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: MockPlaybackService()),
            launchContext: ReaderLaunchContext(initialDocumentURL: URL(fileURLWithPath: "/tmp/guard.epub")),
            validator: SyntacticDocumentIntakeValidator(),
            activeExportTerminationHandler: { _ in policy.decision }
        )
        await session.start()

        let exportTask = Task { @MainActor in
            await session.appModel.exportCurrentSection(to: "/tmp/guard.wav")
        }
        await exportGate.waitUntilArrived()

        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 300),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let originalDelegate = SpyOriginalWindowDelegate()
        window.delegate = originalDelegate

        let coordinator = ReaderTerminationCoordinator(session: session)
        let closeGuard = ReaderWindowCloseGuard(
            terminationCoordinator: coordinator,
            isEnabled: true,
            onTerminationConfirmed: { _ in
                policy.confirmedCount += 1
            }
        )
        closeGuard.attach(to: window)
        #expect(window.delegate === closeGuard)

        // Unrelated delegate methods forward cleanly to originalDelegate
        #expect(closeGuard.responds(to: #selector(NSWindowDelegate.windowDidResize(_:))))
        window.delegate?.windowDidResize?(Notification(name: NSWindow.didResizeNotification, object: window))
        #expect(originalDelegate.didResizeCount == 1)

        // Cancel active export quit -> windowShouldClose returns false and does NOT confirm close
        #expect(closeGuard.windowShouldClose(window) == false)
        await coordinator.waitForActiveTermination()
        #expect(policy.confirmedCount == 0)
        #expect(!session.appModel.isShutDown)

        // Confirm abort -> bounded shutdown runs and confirms close once
        policy.decision = .terminateAndAbortExport
        #expect(closeGuard.windowShouldClose(window) == false)
        await coordinator.waitForActiveTermination()
        #expect(policy.confirmedCount == 1)
        #expect(session.appModel.isShutDown)

        // Detach restores originalDelegate cleanly
        closeGuard.detach(from: window)
        #expect(window.delegate === originalDelegate)

        await exportGate.open()
        await exportTask.value
    }
}
