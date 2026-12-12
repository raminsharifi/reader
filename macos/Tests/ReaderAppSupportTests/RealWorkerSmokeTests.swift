import Darwin
import Foundation
import ReaderAppSupport
import ReaderCore
import ReaderWorker
import Testing

@Suite("Real Worker Temporary-Library Smoke Tests", .serialized)
struct RealWorkerSmokeTests {
    /// Creates an isolated temporary workspace, awaits shutdown on every registered session
    /// (whether the test completes normally or throws early), and only then removes the workspace.
    @MainActor
    private func withTemporaryWorkspace(
        prefix: String,
        _ body: @MainActor (TemporaryAppSupportWorkspace, inout [ReaderAppSession]) async throws -> Void
    ) async throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: prefix)
        var sessions: [ReaderAppSession] = []
        do {
            try await body(workspace, &sessions)
        } catch {
            for session in sessions.reversed() {
                _ = await session.shutdown(forceAbortActiveExport: true)
            }
            workspace.cleanup()
            throw error
        }
        for session in sessions.reversed() {
            _ = await session.shutdown(forceAbortActiveExport: true)
        }
        workspace.cleanup()
    }

    @Test("Full production DI composition boots from /tmp cwd, opens EPUB, flushes state on shutdown, reloads library, and opens dropped PDF")
    @MainActor
    func realWorkerProductionCompositionEndToEnd() async throws {
        try await withTemporaryWorkspace(prefix: "RealAppSupportSmoke") { workspace, sessions in
            let epubURL = workspace.fileURL("harbor-signal.epub")
            let pdfURL = workspace.fileURL("acoustic-guide.pdf")
            try SmokeDocumentFixtures.createSampleEPUB(at: epubURL)
            try SmokeDocumentFixtures.createSamplePDF(at: pdfURL)

            let silentOutput1 = SilentTestAudioOutput()

            // Launch Session 1 using production DI (ReaderWorker + AudioPlaybackService + AppModel),
            // independent of cwd (`/tmp`), with macOS LaunchServices flags, a CLI EPUB, and an isolated
            // temporary `PHONON_LIBRARY_PATH` so `~/.document_reader/library.json` is never touched.
            let launchOptions1 = ReaderLaunchOptions(
                arguments: [
                    "/Applications/PhononReader.app/Contents/MacOS/PhononReader",
                    "-psn_0_123456",
                    "-NSDocumentRevisionsDebugMode", "YES",
                    epubURL.path,
                ],
                environment: [
                    BackendLocator.libraryPathEnvironmentKey: workspace.libraryURL.path,
                ],
                currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true)
            )

            let session1 = ReaderAppSession(
                launchOptions: launchOptions1,
                audioOutput: silentOutput1
            )
            sessions.append(session1)

            #expect(session1.launchContext.workerConfiguration.backendDirectory != nil)
            #expect(session1.launchContext.workerConfiguration.libraryPath == workspace.libraryURL.standardizedFileURL)
            #expect(session1.launchContext.initialDocumentURL == epubURL.standardizedFileURL)
            #expect(session1.lastIntakeError == nil)

            await session1.start()

            #expect(session1.appModel.bootstrapState == .ready)
            #expect(session1.appModel.isWorkerReady == true)
            #expect(session1.appModel.document.activeDocument?.title == "Harbor Signal")
            #expect(session1.appModel.document.activeDocument?.format == .epub)
            #expect(session1.appModel.document.sectionCount == 2)
            #expect(FileManager.default.fileExists(atPath: workspace.libraryURL.path))

            // Mutate preferences and reading position, then rely on bounded termination to stop audio,
            // flush pending updates to the temp library, and stop the Python worker cleanly.
            await session1.appModel.setTheme(.sepia)
            await session1.appModel.setFontSize(20)
            await session1.appModel.setVolume(0.75, persist: false)
            await session1.appModel.navigate(to: ReadingPosition(sectionIndex: 1, chunkIndex: 1))

            let coordinator = ReaderTerminationCoordinator(session: session1)
            var terminatedReply: Bool?
            #expect(coordinator.beginTermination { terminatedReply = $0 } == .terminateLater)
            await coordinator.waitForActiveTermination()

            #expect(terminatedReply == true)
            #expect(coordinator.lastDecision == .terminate(.completed(abortedActiveExport: false)))
            #expect(session1.appModel.isShutDown == true)
            #expect(silentOutput1.recordedStopCount >= 1)

            // Launch Session 2 against the SAME temporary library without CLI arguments and verify
            // persisted preferences, recent position, and SwiftUI drop intake for a real PDF.
            let silentOutput2 = SilentTestAudioOutput()
            let launchOptions2 = ReaderLaunchOptions(
                arguments: ["PhononReader", "-AppleLanguages", "(en)"],
                environment: [
                    BackendLocator.libraryPathEnvironmentKey: workspace.libraryURL.path,
                ],
                currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true)
            )

            let session2 = ReaderAppSession(
                launchOptions: launchOptions2,
                audioOutput: silentOutput2
            )
            sessions.append(session2)

            await session2.start()

            #expect(session2.appModel.bootstrapState == .ready)
            #expect(session2.appModel.preferences.theme == .sepia)
            #expect(session2.appModel.preferences.fontSize == 20)
            #expect(abs(session2.appModel.preferences.volume - 0.75) < 0.001)
            #expect(session2.appModel.library.recent.count == 1)
            #expect(session2.appModel.library.recent[0].lastPosition == ReadingPosition(sectionIndex: 1, chunkIndex: 1))

            // Drop a real PDF onto Session 2 and verify active document switches cleanly.
            let dropResult = await session2.openDroppedURLs([pdfURL])
            #expect(dropResult.acceptedURL == pdfURL.standardizedFileURL)
            #expect(session2.appModel.document.activeDocument?.format == .pdf)
            #expect(session2.appModel.document.sectionCount == 2)
            #expect(session2.appModel.library.recent.count == 2)

            let finalShutdown = await session2.shutdown()
            #expect(finalShutdown == .completed(abortedActiveExport: false))
        }
    }

    @Test("Real worker handles pre-bootstrap Finder open via ReaderApplicationDelegate")
    @MainActor
    func realWorkerPreBootstrapFinderOpenViaDelegate() async throws {
        try await withTemporaryWorkspace(prefix: "RealAppSupportDelegate") { workspace, sessions in
            let epubURL = workspace.fileURL("finder-opened.epub")
            try SmokeDocumentFixtures.createSampleEPUB(at: epubURL, title: "Finder Launch Book")

            let delegate = ReaderApplicationDelegate()
            delegate.receiveExternalOpenURLs([epubURL])

            let session = ReaderAppSession(
                launchOptions: ReaderLaunchOptions(
                    arguments: ["PhononReader"],
                    environment: [BackendLocator.libraryPathEnvironmentKey: workspace.libraryURL.path],
                    currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true)
                ),
                audioOutput: SilentTestAudioOutput()
            )
            sessions.append(session)

            delegate.attach(session: session)
            await session.start()

            #expect(session.appModel.bootstrapState == .ready)
            #expect(session.appModel.document.activeDocument?.title == "Finder Launch Book")
            let activePath = try #require(session.appModel.document.activeDocument?.path)
            #expect(
                URL(fileURLWithPath: activePath).resolvingSymlinksInPath().path
                    == epubURL.resolvingSymlinksInPath().path
            )

            let shutdownOutcome = await session.shutdown()
            #expect(shutdownOutcome == .completed(abortedActiveExport: false))
        }
    }

    @Test("Real worker honors broken PHONON_BACKEND_DIR override cleanly without touching user library")
    @MainActor
    func realWorkerBrokenBackendOverrideReportsFailureCleanly() async throws {
        try await withTemporaryWorkspace(prefix: "RealAppSupportBrokenOverride") { workspace, sessions in
            let missingBackend = workspace.fileURL("missing-backend")
            let session = ReaderAppSession(
                launchOptions: ReaderLaunchOptions(
                    arguments: ["PhononReader"],
                    environment: [
                        BackendLocator.backendDirEnvironmentKey: missingBackend.path,
                        BackendLocator.libraryPathEnvironmentKey: workspace.libraryURL.path,
                    ],
                    currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true)
                ),
                audioOutput: SilentTestAudioOutput()
            )
            sessions.append(session)

            await session.start()

            #expect(session.appModel.isWorkerReady == false)
            #expect(session.canRetryWorker == true)
            #expect(session.appModel.bootstrapState.failureError != nil)
            #expect(!FileManager.default.fileExists(atPath: workspace.libraryURL.path))

            let shutdownOutcome = await session.shutdown()
            #expect(shutdownOutcome == .completed(abortedActiveExport: false))
        }
    }

    @Test("Real worker startup and retry fail immediately when backend discovery misses with bridged Bundle anchors and decoy cwd, then recover once backend appears")
    @MainActor
    func realWorkerMissingBackendDiscoveryFailsImmediatelyWithoutCWDFallbackAndRecoversOnRetry() async throws {
        try await withTemporaryWorkspace(prefix: "RealAppSupportMissingBackend") { workspace, sessions in
            // Create a decoy backend inside a working directory and chdir there to prove
            // ReaderWorker never falls back into BackendLocator's default cwd / unstandardized search.
            let decoyCWD = workspace.rootURL.appendingPathComponent("decoy-cwd", isDirectory: true)
            let decoyWorkerDir = decoyCWD.appendingPathComponent("backend/desktop_reader", isDirectory: true)
            let decoyVenvBin = decoyCWD.appendingPathComponent("backend/.venv/bin", isDirectory: true)
            try FileManager.default.createDirectory(at: decoyWorkerDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: decoyVenvBin, withIntermediateDirectories: true)
            let decoyMarker = workspace.fileURL("decoy-invoked.marker")
            try "# decoy".write(to: decoyWorkerDir.appendingPathComponent("worker.py"), atomically: true, encoding: .utf8)
            let decoyPython = decoyVenvBin.appendingPathComponent("python")
            try "#!/bin/sh\ntouch \"\(decoyMarker.path)\"\nexit 0\n".write(to: decoyPython, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: decoyPython.path)

            let originalCWD = FileManager.default.currentDirectoryPath
            #expect(FileManager.default.changeCurrentDirectoryPath(decoyCWD.path))
            defer { _ = FileManager.default.changeCurrentDirectoryPath(originalCWD) }

            // Combine bridged CFURL/NSURL bundle anchors (which trigger BackendLocator's root loop if unguarded)
            // with an initially empty setup anchor.
            let setupAnchor = workspace.rootURL.appendingPathComponent("future-setup", isDirectory: true)
            try FileManager.default.createDirectory(at: setupAnchor, withIntermediateDirectories: true)
            let bridgedAnchors = [Bundle.main.resourceURL, Bundle.main.bundleURL, setupAnchor].compactMap { $0 }

            let session = ReaderAppSession(
                launchOptions: ReaderLaunchOptions(
                    arguments: ["PhononReader"],
                    environment: [BackendLocator.libraryPathEnvironmentKey: workspace.libraryURL.path],
                    currentDirectoryURL: decoyCWD,
                    searchAnchors: bridgedAnchors
                ),
                audioOutput: SilentTestAudioOutput()
            )
            sessions.append(session)

            #expect(session.launchContext.discoveredBackendDirectory == nil)
            #expect(session.launchContext.workerConfiguration.backendDirectory == nil)

            // 1. Initial start fails immediately and deterministically without hanging or launching the decoy cwd backend.
            await session.start()
            #expect(session.appModel.isWorkerReady == false)
            #expect(session.canRetryWorker == true)
            if case let .workerTerminated(detail)? = session.appModel.bootstrapState.failureError {
                #expect(detail.contains("setup.sh"))
            } else {
                Issue.record("Expected workerTerminated missing-backend error, got \(String(describing: session.appModel.bootstrapState.failureError))")
            }
            #expect(!FileManager.default.fileExists(atPath: decoyMarker.path))

            // 2. Retrying while backend is still absent also fails immediately without hanging or launching the decoy.
            await session.retryWorker()
            #expect(session.appModel.isWorkerReady == false)
            #expect(session.canRetryWorker == true)
            #expect(!FileManager.default.fileExists(atPath: decoyMarker.path))

            // 3. Simulate `./setup.sh` populating the real backend under `setupAnchor`, then verify
            // `retryWorker()` re-resolves ReaderLaunchResolver and boots cleanly.
            let defaultContext = ReaderLaunchResolver.resolve(
                options: ReaderLaunchOptions(arguments: ["PhononReader"], environment: [:]),
                validator: SyntacticDocumentIntakeValidator()
            )
            let realBackendDir = try #require(defaultContext.discoveredBackendDirectory)
            let linkedBackendDir = setupAnchor.appendingPathComponent("backend", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: linkedBackendDir, withDestinationURL: realBackendDir)

            await session.retryWorker()
            #expect(session.appModel.bootstrapState == .ready)
            #expect(session.appModel.isWorkerReady == true)
            #expect(session.launchContext.discoveredBackendDirectory != nil)
            #expect(!FileManager.default.fileExists(atPath: decoyMarker.path))

            let shutdownOutcome = await session.shutdown()
            #expect(shutdownOutcome == .completed(abortedActiveExport: false))
        }
    }

    @Test("Direct appModel.retryBootstrap() after fixing missing backend refreshes launchContext, flushes pre-ready external opens, and reconciles security scopes identically to retryWorker()")
    @MainActor
    func realWorkerDirectAppModelRetryBootstrapSynchronizesLaunchContextAndOpens() async throws {
        try await withTemporaryWorkspace(prefix: "RealAppSupportDirectRetry") { workspace, sessions in
            let setupAnchor = workspace.rootURL.appendingPathComponent("future-setup", isDirectory: true)
            try FileManager.default.createDirectory(at: setupAnchor, withIntermediateDirectories: true)

            let cliEPUB = workspace.fileURL("cli-initial.epub")
            let finderEPUB = workspace.fileURL("finder-queued.epub")
            try SmokeDocumentFixtures.createSampleEPUB(at: cliEPUB, title: "CLI Initial Book")
            try SmokeDocumentFixtures.createSampleEPUB(at: finderEPUB, title: "Finder Queued Book")

            let spyFinder = SpyScopedNSURL(fileURLWithPath: finderEPUB.path)

            let session = ReaderAppSession(
                launchOptions: ReaderLaunchOptions(
                    arguments: ["PhononReader", cliEPUB.path],
                    environment: [BackendLocator.libraryPathEnvironmentKey: workspace.libraryURL.path],
                    currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
                    searchAnchors: [setupAnchor]
                ),
                audioOutput: SilentTestAudioOutput()
            )
            sessions.append(session)

            #expect(session.launchContext.discoveredBackendDirectory == nil)
            await session.start()
            #expect(session.appModel.isWorkerReady == false)
            #expect(session.canRetryWorker == true)

            // Deliver a pre-ready security-scoped Finder open synchronously WITHOUT yielding
            // before fixing the backend and calling `session.appModel.retryBootstrap()` directly.
            let intake = session.handleExternalOpenURLs([spyFinder as URL])
            #expect(intake.isAccepted)
            #expect(spyFinder.activeCount == 1)

            // Fix the missing backend under `setupAnchor`.
            let defaultContext = ReaderLaunchResolver.resolve(
                options: ReaderLaunchOptions(arguments: ["PhononReader"], environment: [:]),
                validator: SyntacticDocumentIntakeValidator()
            )
            let realBackendDir = try #require(defaultContext.discoveredBackendDirectory)
            let linkedBackendDir = setupAnchor.appendingPathComponent("backend", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: linkedBackendDir, withDestinationURL: realBackendDir)

            // Invoke `appModel.retryBootstrap()` directly (as sidebar/welcome Retry banner does).
            await session.appModel.retryBootstrap()

            #expect(session.appModel.bootstrapState == .ready)
            #expect(session.appModel.isWorkerReady == true)
            #expect(session.launchContext.discoveredBackendDirectory != nil)
            #expect(session.launchContext.workerConfiguration.backendDirectory != nil)
            #expect(session.appModel.document.activeDocument?.title == "Finder Queued Book")
            #expect(spyFinder.activeCount == 1)

            // Switching away via direct `appModel.openDocument(path:)` prunes `spyFinder` immediately.
            await session.appModel.openDocument(path: cliEPUB.path)
            #expect(session.appModel.document.activeDocument?.title == "CLI Initial Book")
            #expect(spyFinder.activeCount == 0)

            let shutdownOutcome = await session.shutdown()
            #expect(shutdownOutcome == .completed(abortedActiveExport: false))
        }
    }

    @Test("Real subprocess ignoring stdin EOF and SIGTERM is killed via ReaderWorker escalation before timed-out shutdown returns")
    @MainActor
    func realWorkerTimedOutShutdownEscalatesThroughSIGKILLWithZeroLeftoverProcesses() async throws {
        try await withTemporaryWorkspace(prefix: "RealAppSupportStuckWorker") { workspace, sessions in
            let fakeBackend = workspace.rootURL.appendingPathComponent("stuck-backend", isDirectory: true)
            let packageDir = fakeBackend.appendingPathComponent("desktop_reader", isDirectory: true)
            try FileManager.default.createDirectory(at: packageDir, withIntermediateDirectories: true)
            try "".write(to: packageDir.appendingPathComponent("__init__.py"), atomically: true, encoding: .utf8)

            let pidFileURL = workspace.fileURL("worker.pid")
            let workerScript = """
            import json, os, signal, sys, time

            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            with open(\(String(reflecting: pidFileURL.path)), "w", encoding="utf-8") as handle:
                handle.write(str(os.getpid()))
                handle.flush()

            for raw in sys.stdin:
                raw = raw.strip()
                if not raw:
                    continue
                req = json.loads(raw)
                req_id = req["id"]
                op = req["op"]
                if op == "init":
                    reply = {
                        "id": req_id,
                        "result": {
                            "preferences": {
                                "theme": "dark",
                                "font_size": 16,
                                "voice": "Easton",
                                "speed": 1.0,
                                "volume": 1.0,
                                "auto_advance_sections": True,
                                "auto_ocr_scanned_pdf": False,
                                "pdf_view_mode": "split",
                            },
                            "recent": [],
                            "ocr_engines": [],
                            "weights_ready": True,
                            "selected_model_cached": True,
                        },
                    }
                    sys.stdout.write(json.dumps(reply) + "\\n")
                    sys.stdout.flush()
                elif op == "preferences":
                    # Deliberately stall without replying and ignore EOF + SIGTERM until SIGKILL.
                    while True:
                        time.sleep(60)

            # Even after stdin EOF, keep sleeping while ignoring SIGTERM until SIGKILL arrives.
            while True:
                time.sleep(60)
            """
            try workerScript.write(
                to: packageDir.appendingPathComponent("worker.py"),
                atomically: true,
                encoding: .utf8
            )

            let defaultContext = ReaderLaunchResolver.resolve(
                options: ReaderLaunchOptions(arguments: ["PhononReader"], environment: [:]),
                validator: SyntacticDocumentIntakeValidator()
            )
            let pythonURL: URL
            if let venvPython = defaultContext.workerConfiguration.pythonExecutable,
               FileManager.default.isExecutableFile(atPath: venvPython.path)
            {
                pythonURL = venvPython
            } else {
                pythonURL = URL(fileURLWithPath: "/usr/bin/python3")
            }
            try #require(FileManager.default.isExecutableFile(atPath: pythonURL.path))

            let session = ReaderAppSession(
                launchOptions: ReaderLaunchOptions(
                    arguments: ["PhononReader"],
                    environment: [BackendLocator.libraryPathEnvironmentKey: workspace.libraryURL.path],
                    backendDirectoryOverride: fakeBackend,
                    pythonExecutableOverride: pythonURL,
                    gracefulShutdownTimeout: .milliseconds(150),
                    terminateEscalationTimeout: .milliseconds(150)
                ),
                audioOutput: SilentTestAudioOutput(),
                shutdownTimeout: .milliseconds(150)
            )
            sessions.append(session)

            var spawnedPID: pid_t?
            defer {
                if let pid = spawnedPID, pid > 0 {
                    _ = Darwin.kill(pid, SIGKILL)
                }
            }

            await session.start()
            #expect(session.appModel.bootstrapState == .ready)
            #expect(session.appModel.isWorkerReady == true)

            let pidString = try String(contentsOf: pidFileURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let pid = try #require(pid_t(pidString))
            spawnedPID = pid
            #expect(Darwin.kill(pid, 0) == 0)

            // Mutate volume without immediate persistence so `AppModel.shutdown()` triggers
            // `preferences`, which stalls in our worker past `shutdownTimeout`.
            await session.appModel.setVolume(0.5, persist: false)

            let outcome = await session.shutdown()
            #expect(outcome == .timedOut(abortedActiveExport: false))

            // Before `shutdown()` returns, fallback must have allowed ReaderWorker to escalate all
            // the way through EOF -> SIGTERM -> SIGKILL and reap the stuck subprocess.
            let probe = Darwin.kill(pid, 0)
            let probeErrno = errno
            #expect(probe != 0)
            #expect(probeErrno == ESRCH)
        }
    }
}
