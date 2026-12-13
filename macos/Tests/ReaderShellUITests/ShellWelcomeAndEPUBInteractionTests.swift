import AppKit
import Foundation
import ReaderAppSupport
import ReaderAudio
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import ReaderNavigationUI
import ReaderShellUI
import ReaderSidebarUI
import ReaderSpeechUI
import ReaderState
import ReaderText
import ReaderTransportUI
import ReaderWorker
import ReaderWorkspaceUI
import SwiftUI
import Testing

extension ReaderShellUITestSuites {
@Suite("Shell Welcome Flow, Intake, Recovery & 60-Sentence EPUB Interaction", .serialized)
@MainActor
struct ShellWelcomeAndEPUBInteractionTests {
    // MARK: - Scenario 1: Empty Library Welcome Flow, Open Action, Drop & Worker Recovery

    @Test("Scenario 1: Empty library renders ReaderWelcomeView, Open/Cmd+O presents file importer, and dropping an EPUB transitions to ReadingWorkspace and Book sidebar")
    func emptyLibraryWelcomeFlowAndDropTransition() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellScenario1")
        defer { temp.cleanup() }

        let epubURL = temp.fileURL("welcome-sample.epub")
        try ShellDocumentFixtures.createSixtySentenceEPUB(at: epubURL, title: "Harbor Atlas")

        let launchOptions = try ShellDocumentFixtures.realWorkerLaunchOptions(libraryURL: temp.libraryURL)
        let audioOutput = ShellHeadlessAudioOutput(supportsLiveRate: true)
        let session = ReaderAppSession(
            launchOptions: launchOptions,
            audioOutput: audioOutput
        )
        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false
            )
        )
        defer { hosted.close() }

        await shellModel.startSessionIfNeeded()
        hosted.layoutAndSettle(passes: 4)

        // Empty library renders ReaderWelcomeView with actionable Open action and no workspace yet
        #expect(shellModel.appModel.isWorkerReady)
        #expect(shellModel.shouldShowWelcome)
        #expect(shellModel.sidebarNavigation.selectedSection == .library)
        #expect(!shellModel.appearanceController.showsTypographyControls)
        #expect(hosted.accessibilityElement(identifier: LibraryAccessibilityID.welcomeRoot) != nil)
        #expect(hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.root) == nil)
        #expect(hosted.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.dark)) != nil)
        #expect(hosted.accessibilityElement(identifier: ControlsAccessibilityID.typographyStepper) == nil)

        // Clicking header/welcome Open button opens file importer
        #expect(!shellModel.isFileImporterPresented)
        #expect(hosted.pressAccessibilityElement(identifier: ShellAccessibilityID.openDocumentButton))
        #expect(shellModel.isFileImporterPresented)
        shellModel.isFileImporterPresented = false

        // Cmd+O menu command also opens file importer
        #expect(shellModel.commandController.snapshot.canOpenDocument)
        shellModel.commandController.openDocument()
        #expect(shellModel.isFileImporterPresented)
        shellModel.isFileImporterPresented = false

        // Dropping an unsupported file displays the intake error banner inside statusBannerStack, and Dismiss clears it
        let unsupportedURL = temp.fileURL("notes.txt")
        try "not a book".write(to: unsupportedURL, atomically: true, encoding: .utf8)
        let rejected = await shellModel.openDroppedURLs([unsupportedURL])
        #expect(!rejected.isAccepted)
        #expect(shellModel.intakeErrorMessage != nil)
        hosted.layoutAndSettle(passes: 3)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.statusBannerStack) != nil)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.intakeErrorBanner) != nil)
        #expect(hosted.pressAccessibilityElement(identifier: ShellAccessibilityID.intakeErrorDismissButton))
        #expect(shellModel.intakeErrorMessage == nil)

        // Dropping a valid EPUB opens it, transitions to ReadingWorkspace, shows typography, and focuses Book sidebar
        let accepted = await shellModel.openDroppedURLs([epubURL])
        #expect(accepted.isAccepted)

        let transitioned = await shellWaitUntil {
            !shellModel.shouldShowWelcome
                && shellModel.appModel.document.activeDocument?.title == "Harbor Atlas"
                && shellModel.sidebarNavigation.selectedSection == .document
                && shellModel.appearanceController.showsTypographyControls
                && hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.root) != nil
        }
        #expect(transitioned)
        #expect(hosted.accessibilityElement(identifier: LibraryAccessibilityID.welcomeRoot) == nil)
        #expect(hosted.accessibilityElement(identifier: ControlsAccessibilityID.typographyStepper) != nil)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.queueInspector) != nil)

        // Verify temporary library.json was written inside isolated workspace
        await shellModel.appModel.flushPendingPersistence()
        _ = await session.shutdown()
        #expect(FileManager.default.fileExists(atPath: temp.libraryURL.path))
    }

    @Test("Worker startup and crash failures render a single detail recovery surface without duplicate stacked banners and recover via Retry")
    func shellWorkerFailureBannerAndRetryRecovery() async throws {
        let backend = FlakyStartBackend()
        let playback = SilentShellMockPlayback()
        let services = ReaderServices(backend: backend, playback: playback)
        let session = ReaderAppSession(services: services)
        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false
            )
        )
        defer { hosted.close() }

        // First startup fails -> ReaderWelcomeView owns the single recovery card; duplicate shell banner is suppressed
        await shellModel.startSessionIfNeeded()
        hosted.layoutAndSettle(passes: 4)
        #expect(shellModel.shouldShowWelcome)
        #expect(session.canRetryWorker)
        #expect(!shellModel.shouldShowWorkerFailureBanner)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.workerErrorBanner) == nil)
        #expect(hosted.accessibilityElement(identifier: LibraryAccessibilityID.welcomeUnavailableRetryButton) != nil)

        // Press Retry in the single Welcome unavailable recovery card -> recovers cleanly
        #expect(hosted.pressAccessibilityElement(identifier: LibraryAccessibilityID.welcomeUnavailableRetryButton))
        let recovered = await shellWaitUntil {
            shellModel.appModel.isWorkerReady && !session.canRetryWorker
        }
        #expect(recovered)
        hosted.layoutAndSettle(passes: 3)
        #expect(hosted.accessibilityElement(identifier: LibraryAccessibilityID.welcomeUnavailableRetryButton) == nil)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.workerErrorBanner) == nil)

        // Mid-session crash also renders a single detail recovery surface without duplicate stacked banners
        await backend.setSearchCrash(true)
        await shellModel.appModel.openDocument(path: "/tmp/crash-book.epub")
        #expect(shellModel.appModel.document.hasDocument)
        await shellModel.appModel.search(query: "boom")
        hosted.layoutAndSettle(passes: 4)
        #expect(shellModel.shouldShowWelcome)
        #expect(session.canRetryWorker)
        #expect(!shellModel.shouldShowWorkerFailureBanner)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.workerErrorBanner) == nil)
        #expect(hosted.accessibilityElement(identifier: LibraryAccessibilityID.welcomeUnavailableRetryButton) != nil)

        await backend.setSearchCrash(false)
        #expect(hosted.pressAccessibilityElement(identifier: LibraryAccessibilityID.welcomeUnavailableRetryButton))
        #expect(await shellWaitUntil {
            shellModel.appModel.isWorkerReady && shellModel.appModel.document.activeDocument?.path == "/tmp/crash-book.epub"
        })

        _ = await session.shutdown()
    }

    // MARK: - Scenario 2: 60-Sentence EPUB Click-to-Read vs Drag-to-Select

    @Test("Scenario 2: 60-sentence EPUB single-click on sentence 60 activates chunk 59 while dragging selects without narrating and enables Read Selection without disturbing reading position")
    func sixtySentenceEPUBClickToReadVsDragToSelect() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellScenario2")
        defer { temp.cleanup() }

        let epubURL = temp.fileURL("sixty-sentences.epub")
        try ShellDocumentFixtures.createSixtySentenceEPUB(at: epubURL)

        let workerConfig = try ShellDocumentFixtures.realWorkerConfiguration(libraryURL: temp.libraryURL)
        let realWorker = ReaderWorker(configuration: workerConfig)
        let proxyBackend = RealWorkerWithDeterministicSpeechProxy(worker: realWorker)
        let audioOutput = ShellHeadlessAudioOutput(supportsLiveRate: true)
        let playback = AudioPlaybackService(speech: proxyBackend, output: audioOutput)
        let services = ReaderServices(backend: proxyBackend, playback: playback)
        let session = ReaderAppSession(services: services)
        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                autoScrollToHighlight: false,
                applyPreferredColorScheme: false
            ),
            size: NSSize(width: 1240, height: 640)
        )
        defer { hosted.close() }

        await shellModel.startSessionIfNeeded()
        let openOutcome = await shellModel.handleFileImporterResult(.success(epubURL))
        #expect(openOutcome.isAccepted)

        let ready = await shellWaitUntil {
            guard shellModel.appModel.document.currentChunks.count >= 60,
                  let tv = hosted.findSubviews(ofType: ReaderPlatformTextView.self).first
            else {
                return false
            }
            return tv.preparedLayout.sentenceRanges.count == 60
        }
        #expect(ready)
        #expect(shellModel.appModel.document.currentChunks.count == 60)

        let textView = try #require(hosted.findSubviews(ofType: ReaderPlatformTextView.self).first)
        let scrollView = try #require(textView.enclosingScrollView)
        textView.currentEventProvider = { [weak window = hosted.window] in
            window?.lastDequeuedEvent
        }
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        scrollView.layoutSubtreeIfNeeded()
        hosted.layoutAndSettle(passes: 3)

        // Scroll to the bottom where sentence 60 (0-based index 59) resides
        let maxScrollY = max(0, textView.bounds.height - scrollView.documentVisibleRect.height)
        #expect(maxScrollY > 0)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        hosted.layoutAndSettle(passes: 2)

        // Locate point inside sentence 60 (index 59: "Paragraph 30 closing sentence.")
        let range59 = try #require(textView.preparedLayout.range(forChunkIndex: 59))
        let sentence60ViewPoint = try #require(textView.viewPoint(forUTF16Offset: range59.utf16Start + 4))
        #expect(textView.chunkIndex(atViewPoint: sentence60ViewPoint) == 59)
        let sentence60WindowPoint = textView.convert(sentence60ViewPoint, to: nil)

        // 1. Single-click sentence 60 -> activates 0-based chunk index 59 for narration
        let clickDown = try ShellHostedWindow.makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: sentence60WindowPoint,
            windowNumber: hosted.window.windowNumber
        )
        let clickUp = try ShellHostedWindow.makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: sentence60WindowPoint,
            windowNumber: hosted.window.windowNumber
        )
        hosted.window.queuedEvents.append(clickUp)
        textView.mouseDown(with: clickDown)

        let activatedChunk59 = await shellWaitUntil {
            shellModel.appModel.document.position.chunkIndex == 59
                && shellModel.appModel.playback.state == .playing
        }
        #expect(activatedChunk59)
        #expect(shellModel.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 59))

        // Stop playback cleanly while preserving document reading position at chunk 59
        await shellModel.appModel.stopPlayback()
        #expect(shellModel.appModel.playback.state == .idle)
        #expect(shellModel.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 59))

        let playCallsBeforeDrag = audioOutput.playCalls
        #expect(!shellModel.commandController.snapshot.canReadSelection)

        // 2. Drag across sentence 59 -> sentence 60: selects text WITHOUT activating narration
        let range58 = try #require(textView.preparedLayout.range(forChunkIndex: 58))
        let sentence59ViewPoint = try #require(textView.viewPoint(forUTF16Offset: range58.utf16Start + 2))
        let sentence59WindowPoint = textView.convert(sentence59ViewPoint, to: nil)

        let dragDown = try ShellHostedWindow.makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: sentence59WindowPoint,
            windowNumber: hosted.window.windowNumber
        )
        let dragMove = try ShellHostedWindow.makeMouseEvent(
            type: .leftMouseDragged,
            windowPoint: sentence60WindowPoint,
            windowNumber: hosted.window.windowNumber
        )
        let dragUp = try ShellHostedWindow.makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: sentence60WindowPoint,
            windowNumber: hosted.window.windowNumber
        )
        hosted.window.queuedEvents.append(dragMove)
        hosted.window.queuedEvents.append(dragUp)
        textView.mouseDown(with: dragDown)
        hosted.layoutAndSettle(passes: 3)

        // Selection updated ReaderCommandController live and did NOT start playback
        #expect(shellModel.appModel.playback.state == .idle)
        #expect(audioOutput.playCalls == playCallsBeforeDrag)
        #expect(!shellModel.commandController.effectiveSelectedText.isEmpty)
        #expect(shellModel.commandController.effectiveSelectedText.contains("opening sentence"))
        #expect(shellModel.commandController.snapshot.canReadSelection)

        // 3. Invoking Read Selection narrates the temporary selection queue without disturbing doc position (59)
        await shellModel.commandController.readSelection()
        let narratingSelection = await shellWaitUntil {
            shellModel.appModel.playback.isNarratingSelection
                && shellModel.appModel.playback.state == .playing
        }
        #expect(narratingSelection)
        #expect(!shellModel.appModel.playback.selectionChunks.isEmpty)
        #expect(shellModel.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 59))

        await shellModel.appModel.stopPlayback()
        #expect(shellModel.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 59))
        _ = await session.shutdown()
    }

    @Test("Shell chrome toggles sidebar & queue panels, switches Obsidian Dark/Light/Sepia themes, and excludes macOS full-screen toolbar child windows from blocking Space/Escape")
    func shellChromeTogglesThemesAndFullScreenChildWindowFilter() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellChrome")
        defer { temp.cleanup() }

        let epubURL = temp.fileURL("chrome.epub")
        try ShellDocumentFixtures.createSixtySentenceEPUB(at: epubURL, title: "Chrome Check")

        let launchOptions = try ShellDocumentFixtures.realWorkerLaunchOptions(libraryURL: temp.libraryURL)
        let session = ReaderAppSession(
            launchOptions: launchOptions,
            audioOutput: ShellHeadlessAudioOutput(supportsLiveRate: true)
        )
        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }

        var prepareSessionCallCount = 0
        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false,
                onPrepareSession: {
                    prepareSessionCallCount += 1
                }
            ),
            size: NSSize(width: 1300, height: 820)
        )
        defer { hosted.close() }

        // Initial preparation hook ran strictly once (not duplicated across onAppear + .task)
        #expect(prepareSessionCallCount == 1)

        await shellModel.startSessionIfNeeded()
        _ = await shellModel.openDroppedURLs([epubURL])
        #expect(await shellWaitUntil {
            !shellModel.shouldShowWelcome
                && hosted.findSubviews(ofType: ReaderPlatformTextView.self).first?.preparedLayout.sentenceRanges.isEmpty == false
        })
        hosted.layoutAndSettle(passes: 3)

        // Capture ReaderPlatformTextView identity and establish an active text selection
        let initialTextView = try #require(hosted.findSubviews(ofType: ReaderPlatformTextView.self).first)
        let initialTextViewID = ObjectIdentifier(initialTextView)
        let firstSentenceRange = try #require(initialTextView.preparedLayout.range(forChunkIndex: 0))
        let expectedSelection = NSRange(
            location: firstSentenceRange.utf16Start,
            length: min(14, firstSentenceRange.utf16Range.length)
        )
        initialTextView.setSelectedRange(expectedSelection)
        #expect(initialTextView.selectedRange() == expectedSelection)

        // Toggle sidebar and queue panels through header buttons while preserving ReaderPlatformTextView identity & selection
        #expect(shellModel.isSidebarVisible)
        #expect(hosted.pressAccessibilityElement(identifier: ShellAccessibilityID.sidebarToggleButton))
        #expect(!shellModel.isSidebarVisible)
        let afterSidebarHide = try #require(hosted.findSubviews(ofType: ReaderPlatformTextView.self).first)
        #expect(ObjectIdentifier(afterSidebarHide) == initialTextViewID)
        #expect(afterSidebarHide.selectedRange() == expectedSelection)

        #expect(hosted.pressAccessibilityElement(identifier: ShellAccessibilityID.sidebarToggleButton))
        #expect(shellModel.isSidebarVisible)
        let afterSidebarShow = try #require(hosted.findSubviews(ofType: ReaderPlatformTextView.self).first)
        #expect(ObjectIdentifier(afterSidebarShow) == initialTextViewID)
        #expect(afterSidebarShow.selectedRange() == expectedSelection)

        let initialQueueVisible = shellModel.isQueuePanelVisible
        #expect(hosted.pressAccessibilityElement(identifier: ShellAccessibilityID.queueToggleButton))
        #expect(shellModel.isQueuePanelVisible != initialQueueVisible)
        let afterQueueToggle1 = try #require(hosted.findSubviews(ofType: ReaderPlatformTextView.self).first)
        #expect(ObjectIdentifier(afterQueueToggle1) == initialTextViewID)
        #expect(afterQueueToggle1.selectedRange() == expectedSelection)

        #expect(hosted.pressAccessibilityElement(identifier: ShellAccessibilityID.queueToggleButton))
        #expect(shellModel.isQueuePanelVisible == initialQueueVisible)
        let afterQueueToggle2 = try #require(hosted.findSubviews(ofType: ReaderPlatformTextView.self).first)
        #expect(ObjectIdentifier(afterQueueToggle2) == initialTextViewID)
        #expect(afterQueueToggle2.selectedRange() == expectedSelection)

        // External Finder open targeting the already-active document while sidebar is on .library switches back to .document
        shellModel.sidebarNavigation.selectedSection = .library
        #expect(shellModel.sidebarNavigation.selectedSection == .library)
        let reopenSameResult = shellModel.handleOpenURL(epubURL)
        #expect(reopenSameResult.isAccepted)
        #expect(shellModel.sidebarNavigation.selectedSection == .document)

        // Switch themes via ReaderAppearanceController across Light, Sepia, and back to Obsidian Dark
        await shellModel.appearanceController.selectTheme(.light)
        #expect(shellModel.appModel.preferences.theme == .light)
        await shellModel.appearanceController.selectTheme(.sepia)
        #expect(shellModel.appModel.preferences.theme == .sepia)
        await shellModel.appearanceController.selectTheme(.dark)
        #expect(shellModel.appModel.preferences.theme == .dark)

        // Verify ReaderWindowKeyEventHandler.isBlockingChildWindow distinguishes transient panels from full-screen toolbar windows
        let transientPanel = NSPanel(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 120, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        transientPanel.isReleasedWhenClosed = false
        transientPanel.alphaValue = 0.0
        hosted.window.addChildWindow(transientPanel, ordered: .above)
        transientPanel.orderFront(nil)
        defer {
            hosted.window.removeChildWindow(transientPanel)
            transientPanel.orderOut(nil)
            transientPanel.close()
        }
        #expect(ReaderWindowKeyEventHandler.isBlockingChildWindow(transientPanel))

        let fullScreenToolbar = FakeNSToolbarFullScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 44),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        fullScreenToolbar.isReleasedWhenClosed = false
        fullScreenToolbar.alphaValue = 0.0
        hosted.window.addChildWindow(fullScreenToolbar, ordered: .above)
        fullScreenToolbar.orderFront(nil)
        defer {
            hosted.window.removeChildWindow(fullScreenToolbar)
            fullScreenToolbar.orderOut(nil)
            fullScreenToolbar.close()
        }
        #expect(!ReaderWindowKeyEventHandler.isBlockingChildWindow(fullScreenToolbar))

        _ = await session.shutdown()
    }

    // MARK: - Blocking Issue 1: Single-Window Close Guard, Eager Attachment & Cold Finder Launch

    @Test("Window close guard intercepts Cmd+W / close button during active WAV export, keeps window open on cancel, and terminates cleanly on confirm or idle")
    func windowCloseGuardProtectsActiveExportAndTerminatesCleanly() async throws {
        let exportGate = ShellAsyncGate()
        let backend = ShellControllableBackend(exportGate: exportGate)
        let playback = SilentShellMockPlayback()

        @MainActor
        final class ClosePolicyBox {
            var promptCount: Int = 0
            var decision: ActiveExportTerminationDecision = .cancelTermination
            var confirmedCloseCount: Int = 0
        }
        let policyBox = ClosePolicyBox()

        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator(),
            activeExportTerminationHandler: { _ in
                policyBox.promptCount += 1
                return policyBox.decision
            }
        )
        let appDelegate = ReaderApplicationDelegate()
        appDelegate.terminatesAfterLastWindowClosed = true
        appDelegate.attach(session: session)

        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false,
                windowCloseTerminationCoordinator: appDelegate.terminationCoordinator,
                terminatesOnWindowClose: appDelegate.terminatesAfterLastWindowClosed,
                onWindowCloseTerminationConfirmed: { _ in
                    policyBox.confirmedCloseCount += 1
                }
            )
        )
        defer { hosted.close() }

        await shellModel.startSessionIfNeeded()
        await shellModel.appModel.openDocument(path: "/tmp/export-close-guard.epub")
        #expect(shellModel.appModel.document.hasSections)

        // Start a gated WAV export and hide progress to background
        let exportTask = Task { @MainActor in
            await shellModel.appModel.exportCurrentSection(to: "/tmp/export-close-guard.wav")
        }
        await exportGate.waitUntilArrived()
        hosted.layoutAndSettle(passes: 3)
        shellModel.appModel.dismissExportProgress()
        #expect(await shellWaitUntil {
            shellModel.appModel.export.isProgressDismissed && hosted.attachedSheetWindow == nil
        })
        hosted.layoutAndSettle(passes: 3)
        #expect(shellModel.appModel.export.isExporting)
        #expect(shellModel.appModel.export.isProgressDismissed)

        // 1. User attempts to close the window (Cmd+W / red close button) and cancels quit -> window MUST stay open!
        let closeAllowedOnCancel = hosted.window.delegate?.windowShouldClose?(hosted.window) ?? true
        #expect(closeAllowedOnCancel == false)
        await appDelegate.terminationCoordinator.waitForActiveTermination()
        hosted.layoutAndSettle(passes: 3)

        #expect(policyBox.promptCount == 1)
        #expect(policyBox.confirmedCloseCount == 0)
        #expect(hosted.window.isVisible)
        #expect(!shellModel.appModel.isShutDown)
        #expect(shellModel.appModel.export.isExporting)
        #expect(shellModel.appModel.export.isProgressPresented)

        // 2. Dismiss progress sheet again, then confirm quit and abort export -> bounded shutdown runs and confirmed close callback fires once
        shellModel.appModel.dismissExportProgress()
        #expect(await shellWaitUntil { hosted.attachedSheetWindow == nil })
        hosted.layoutAndSettle(passes: 2)
        policyBox.decision = .terminateAndAbortExport
        let closeAllowedOnAbort = hosted.window.delegate?.windowShouldClose?(hosted.window) ?? true
        #expect(closeAllowedOnAbort == false)
        await appDelegate.terminationCoordinator.waitForActiveTermination()

        #expect(policyBox.promptCount == 2)
        #expect(policyBox.confirmedCloseCount == 1)
        #expect(shellModel.appModel.isShutDown)

        await exportGate.open()
        await exportTask.value

        // 3. Idle window close (no active export) runs bounded shutdown cleanly and confirms close
        let idleBackend = ShellControllableBackend(exportGate: nil)
        let idleSession = ReaderAppSession(
            services: ReaderServices(backend: idleBackend, playback: SilentShellMockPlayback()),
            validator: SyntacticDocumentIntakeValidator()
        )
        let idleDelegate = ReaderApplicationDelegate()
        idleDelegate.terminatesAfterLastWindowClosed = true
        idleDelegate.attach(session: idleSession)
        let idleShell = ReaderShellModel(session: idleSession)
        defer { idleShell.cancelPendingTasks() }

        var idleConfirmedCount = 0
        let idleHosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: idleShell,
                autoStartSession: false,
                applyPreferredColorScheme: false,
                windowCloseTerminationCoordinator: idleDelegate.terminationCoordinator,
                terminatesOnWindowClose: true,
                onWindowCloseTerminationConfirmed: { _ in
                    idleConfirmedCount += 1
                }
            )
        )
        defer { idleHosted.close() }

        await idleShell.startSessionIfNeeded()
        #expect(idleShell.appModel.isWorkerReady)
        let closeAllowedOnIdle = idleHosted.window.delegate?.windowShouldClose?(idleHosted.window) ?? true
        #expect(closeAllowedOnIdle == false)
        await idleDelegate.terminationCoordinator.waitForActiveTermination()

        #expect(idleConfirmedCount == 1)
        #expect(idleShell.appModel.isShutDown)
    }

    @Test("Eager delegate attachment flushes cold Finder URLs, invokes main-window presenter on cold open and Dock reopen, and guards activation policy in headless tests")
    func eagerDelegateAttachmentColdFinderLaunchAndReopen() async throws {
        let backend = ShellControllableBackend(exportGate: nil)
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: SilentShellMockPlayback()),
            validator: SyntacticDocumentIntakeValidator()
        )
        let appDelegate = ReaderApplicationDelegate()
        appDelegate.terminatesAfterLastWindowClosed = true

        // Cold Finder document arrives BEFORE attach(session:) and BEFORE window presenter registration
        let coldURL = URL(fileURLWithPath: "/tmp/cold-finder-launch.epub")
        appDelegate.application(NSApplication.shared, open: [coldURL])

        // Launch notifications invoked on a non-active delegate MUST NOT disturb headless .accessory activation policy
        let previousPolicy = NSApplication.shared.activationPolicy()
        appDelegate.applicationWillFinishLaunching(
            Notification(name: NSApplication.willFinishLaunchingNotification, object: NSApplication.shared)
        )
        appDelegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification, object: NSApplication.shared)
        )
        #expect(NSApplication.shared.activationPolicy() == previousPolicy)

        // Eager attach flushes buffered cold URL into session
        appDelegate.attach(session: session)

        // Registering the SwiftUI main-window presenter immediately flushes the pending cold-launch presentation
        var windowPresentationCount = 0
        appDelegate.registerMainWindowPresenter {
            windowPresentationCount += 1
        }
        #expect(windowPresentationCount == 1)

        // Starting the session drains and opens the cold Finder document
        await session.start()
        #expect(session.appModel.document.activeDocument?.path == coldURL.path)

        // Dock reopen with no visible windows invokes the registered main-window presenter
        let handledReopen = appDelegate.applicationShouldHandleReopen(
            NSApplication.shared,
            hasVisibleWindows: false
        )
        #expect(handledReopen)
        #expect(windowPresentationCount == 2)

        // Warm Finder open invokes the presenter again and switches sidebar focus to Book
        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }
        shellModel.sidebarNavigation.selectedSection = .library
        let warmURL = URL(fileURLWithPath: "/tmp/warm-finder-launch.pdf")
        appDelegate.application(NSApplication.shared, open: [warmURL])
        await session.waitForPendingIntake()
        #expect(windowPresentationCount == 3)
        #expect(session.appModel.document.activeDocument?.path == warmURL.path)
        #expect(await shellWaitUntil { shellModel.sidebarNavigation.selectedSection == .document })

        _ = await session.shutdown()
    }

    // MARK: - Blocking Issue 2: Non-Self-Referential Header Width & Zero Clipping at 980pt + Large Dynamic Type

    @Test("Header controls stay strictly within detail-column horizontal bounds at 980x600 with sidebar, queue, active export progress, and large/accessibility Dynamic Type")
    func headerControlsStayStrictlyWithinDetailBoundsAt980pxAndLargeDynamicType() async throws {
        let exportGate = ShellAsyncGate()
        let backend = ShellControllableBackend(exportGate: exportGate)
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: SilentShellMockPlayback()),
            validator: SyntacticDocumentIntakeValidator()
        )
        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }

        await shellModel.startSessionIfNeeded()
        await shellModel.appModel.openDocument(path: "/tmp/extremely-long-book-title-for-header-bounds-verification.epub")
        #expect(shellModel.appModel.document.hasSections)

        // Put WAV export in active background mode so the header export button renders progress text
        let exportTask = Task { @MainActor in
            await shellModel.appModel.exportCurrentSection(to: "/tmp/bounds-check.wav")
        }
        await exportGate.waitUntilArrived()
        shellModel.appModel.dismissExportProgress()
        #expect(shellModel.appModel.export.isExporting)
        #expect(shellModel.appModel.export.isProgressDismissed)

        let checkedIDs = [
            ShellAccessibilityID.sidebarToggleButton,
            ShellAccessibilityID.headerTitle,
            SpeechAccessibilityID.statusBadge,
            SpeechAccessibilityID.exportButton,
            ControlsAccessibilityID.appearanceRoot,
            ShellAccessibilityID.queueToggleButton,
        ]

        for dynamicType in [DynamicTypeSize.large, .xxxLarge, .accessibility2] {
            // 1. Full hosted ReaderWindowView at minimum 980x600 size with sidebar + queue open
            let hosted = ShellHostedWindow(
                rootView: ReaderWindowView(
                    shellModel: shellModel,
                    autoStartSession: false,
                    applyPreferredColorScheme: false
                )
                .environment(\.dynamicTypeSize, dynamicType),
                size: NSSize(width: 980, height: 600)
            )
            defer { hosted.close() }

            #expect(shellModel.isSidebarVisible)
            #expect(shellModel.isQueuePanelVisible)
            hosted.layoutAndSettle(passes: 6)

            #expect(hosted.window.frame.width <= 981.0)
            let detailElement = try #require(
                hosted.accessibilityElement(identifier: ShellAccessibilityID.detailColumn)
            )
            let detailFrame = try #require(ShellHostedWindow.accessibilityFrame(of: detailElement))
            let headerElement = try #require(
                hosted.accessibilityElement(identifier: ShellAccessibilityID.headerBar)
            )
            let headerFrame = try #require(ShellHostedWindow.accessibilityFrame(of: headerElement))
            #expect(headerFrame.minX >= detailFrame.minX - 1.0)
            #expect(headerFrame.maxX <= detailFrame.maxX + 1.0)

            for controlID in checkedIDs {
                let control = try #require(
                    hosted.accessibilityElement(identifier: controlID),
                    "Missing header control '\(controlID)' at \(dynamicType)"
                )
                let frame = try #require(
                    ShellHostedWindow.accessibilityFrame(of: control),
                    "Missing accessibility frame for '\(controlID)' at \(dynamicType)"
                )
                #expect(
                    frame.width > 0 && frame.height > 0,
                    "Control '\(controlID)' collapsed at \(dynamicType): \(frame)"
                )
                #expect(
                    frame.minX >= headerFrame.minX - 1.0 && frame.minX >= detailFrame.minX - 1.0,
                    "Control '\(controlID)' clipped past leading edge at \(dynamicType): control=\(frame) header=\(headerFrame) detail=\(detailFrame)"
                )
                #expect(
                    frame.maxX <= headerFrame.maxX + 1.0 && frame.maxX <= detailFrame.maxX + 1.0,
                    "Control '\(controlID)' clipped past trailing edge at \(dynamicType): control=\(frame) header=\(headerFrame) detail=\(detailFrame)"
                )
            }

            // 2. Direct constrained detail-column width probes at 619pt (980 - 360 max sidebar) and 500pt
            for constrainedWidth in [CGFloat(619), CGFloat(500)] {
                let narrowHeaderHost = ShellHostedWindow(
                    rootView: VStack(spacing: 0) {
                        ReaderShellHeaderView(shellModel: shellModel)
                        Spacer(minLength: 0)
                    }
                    .frame(width: constrainedWidth, height: 320, alignment: .top)
                    .readerTheme(
                        shellModel.appModel.preferences.theme,
                        fontSize: shellModel.appModel.preferences.fontSize,
                        applyPreferredColorScheme: false
                    )
                    .environment(\.dynamicTypeSize, dynamicType),
                    size: NSSize(width: constrainedWidth, height: 320)
                )
                defer { narrowHeaderHost.close() }
                narrowHeaderHost.layoutAndSettle(passes: 5)

                let narrowHeaderElement = try #require(
                    narrowHeaderHost.accessibilityElement(identifier: ShellAccessibilityID.headerBar)
                )
                let narrowHeaderFrame = try #require(
                    ShellHostedWindow.accessibilityFrame(of: narrowHeaderElement)
                )
                #expect(
                    narrowHeaderFrame.width <= constrainedWidth + 1.0,
                    "Header overflowed constrained width \(constrainedWidth) at \(dynamicType): \(narrowHeaderFrame)"
                )

                for controlID in checkedIDs {
                    let control = try #require(
                        narrowHeaderHost.accessibilityElement(identifier: controlID),
                        "Missing constrained header control '\(controlID)' at width \(constrainedWidth), \(dynamicType)"
                    )
                    let frame = try #require(
                        ShellHostedWindow.accessibilityFrame(of: control),
                        "Missing frame for constrained control '\(controlID)' at width \(constrainedWidth), \(dynamicType)"
                    )
                    #expect(frame.width > 0 && frame.height > 0)
                    #expect(
                        frame.minX >= narrowHeaderFrame.minX - 1.0,
                        "Constrained control '\(controlID)' clipped leading at width \(constrainedWidth), \(dynamicType): \(frame) vs \(narrowHeaderFrame)"
                    )
                    #expect(
                        frame.maxX <= narrowHeaderFrame.maxX + 1.0,
                        "Constrained control '\(controlID)' clipped trailing at width \(constrainedWidth), \(dynamicType): \(frame) vs \(narrowHeaderFrame)"
                    )
                }
            }
        }

        await exportGate.open()
        await exportTask.value
        _ = await session.shutdown()
    }

    // MARK: - Blocking Issue 3: Unified Open-Error Dismissal & Stale Intake Error Auto-Clear

    @Test("Unified error banner dismissal clears Open Failed from both workspace and sidebar, and opening a recent book auto-clears stale intake errors")
    func unifiedErrorBannerDismissalAndStaleIntakeAutoClear() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellBanners")
        defer { temp.cleanup() }

        let docAURL = temp.fileURL("document-a.epub")
        let docBURL = temp.fileURL("document-b-broken.epub")
        let badDropURL = temp.fileURL("unsupported.txt")
        try Data("a".utf8).write(to: docAURL)
        try Data("b".utf8).write(to: docBURL)
        try "nope".write(to: badDropURL, atomically: true, encoding: .utf8)

        let backend = ShellControllableBackend(
            exportGate: nil,
            failingOpenFileName: "document-b-broken.epub",
            initialRecents: [
                LibraryEntry(
                    filePath: docAURL.path,
                    title: "Document A",
                    author: "Tester",
                    format: .epub,
                    lastSectionIndex: 0,
                    lastChunkIndex: 0,
                    totalSections: 1
                )
            ]
        )
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: SilentShellMockPlayback()),
            validator: FileSystemDocumentIntakeValidator()
        )
        let shellModel = ReaderShellModel(
            session: session,
            fileExistenceProbe: { _ in true }
        )
        defer { shellModel.cancelPendingTasks() }

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false
            ),
            size: NSSize(width: 1240, height: 780)
        )
        defer { hosted.close() }

        await shellModel.startSessionIfNeeded()
        hosted.layoutAndSettle(passes: 4)

        // (b) Trigger invalid-extension drop intake error on Welcome, then open Document A directly from Welcome
        let rejected = await shellModel.openDroppedURLs([badDropURL])
        #expect(!rejected.isAccepted)
        #expect(session.lastIntakeError != nil)
        hosted.layoutAndSettle(passes: 3)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.statusBannerStack) != nil)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.intakeErrorBanner) != nil)

        // Clicking Welcome Resume opens Document A through AppModel directly -> stale intake error MUST auto-clear!
        #expect(hosted.pressAccessibilityElement(identifier: LibraryAccessibilityID.welcomePrimaryAction))
        let openedDocA = await shellWaitUntil {
            shellModel.appModel.document.activeDocument?.path == docAURL.path
                && session.lastIntakeError == nil
        }
        #expect(openedDocA)
        hosted.layoutAndSettle(passes: 3)
        #expect(hosted.accessibilityElement(identifier: ShellAccessibilityID.intakeErrorBanner) == nil)

        // (a.1) While Document A is open, fail to open Document B -> Open Failed banner appears with Dismiss button
        await shellModel.appModel.openDocument(path: docBURL.path)
        hosted.layoutAndSettle(passes: 4)
        #expect(shellModel.appModel.document.activeDocument?.path == docAURL.path)
        #expect(shellModel.appModel.document.openError != nil)
        #expect(hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.openErrorBanner) != nil)
        #expect(hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.openErrorDismissButton) != nil)

        // Dismiss from ReadingWorkspace -> clears openError globally (both workspace and sidebar clear)
        #expect(hosted.pressAccessibilityElement(identifier: WorkspaceAccessibilityID.openErrorDismissButton))
        hosted.layoutAndSettle(passes: 3)
        #expect(shellModel.appModel.document.openError == nil)
        #expect(hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.openErrorBanner) == nil)

        // (a.2) Fail Document B again, switch sidebar to Library, and dismiss from the Library sidebar -> workspace banner ALSO clears!
        await shellModel.appModel.openDocument(path: docBURL.path)
        shellModel.sidebarNavigation.selectedSection = .library
        hosted.layoutAndSettle(passes: 4)
        #expect(shellModel.appModel.document.openError != nil)
        #expect(hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.openErrorBanner) != nil)
        #expect(hosted.accessibilityElement(identifier: LibraryAccessibilityID.sidebarErrorDismissButton) != nil)

        #expect(hosted.pressAccessibilityElement(identifier: LibraryAccessibilityID.sidebarErrorDismissButton))
        hosted.layoutAndSettle(passes: 3)
        #expect(shellModel.appModel.document.openError == nil)
        #expect(hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.openErrorBanner) == nil)
        #expect(hosted.accessibilityElement(identifier: LibraryAccessibilityID.sidebarErrorBanner) == nil)

        _ = await session.shutdown()
    }
}
}

@MainActor
private final class FakeNSToolbarFullScreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - Local Minimal Test Doubles for Worker Recovery Banner Test

actor FlakyStartBackend: ReaderBackendServicing {
    let failFirstStart: Bool
    let initial: InitResult

    init(failFirstStart: Bool = true, initial: InitResult = InitResult(weightsReady: true)) {
        self.failFirstStart = failFirstStart
        self.initial = initial
    }

    private var startAttempts = 0
    private var crashOnSearch = false

    func setSearchCrash(_ shouldCrash: Bool) {
        crashOnSearch = shouldCrash
    }

    func start() async throws {
        startAttempts += 1
        if failFirstStart && startAttempts == 1 {
            throw ReaderError.workerTerminated(detail: "Simulated startup error for recovery verification.")
        }
    }

    func initialize() async throws -> InitResult {
        initial
    }

    func stop() async {}
    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        let title = URL(fileURLWithPath: request.path).deletingPathExtension().lastPathComponent
        let entry = LibraryEntry(
            filePath: request.path,
            title: title,
            author: "Recovery Author",
            format: .epub,
            lastSectionIndex: 0,
            lastChunkIndex: 0,
            totalSections: 1
        )
        return OpenedDocument(
            id: request.document,
            path: request.path,
            title: title,
            author: "Recovery Author",
            format: .epub,
            sections: [
                DocumentSection(
                    index: 0,
                    title: "Chapter 1",
                    paragraphs: [ParagraphBlock(kind: .paragraph, headingLevel: 0, chunkIndices: [0])],
                    chunks: [SpeechChunk(text: "Recovered sentence.", isOCR: false)]
                )
            ],
            toc: [TOCEntry(title: "Chapter 1", sectionIndex: 0, level: 0)],
            entry: entry,
            recent: [entry]
        )
    }
    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        if crashOnSearch {
            throw ReaderError.workerTerminated(detail: "Simulated mid-session worker crash.")
        }
        return SearchDocumentResult(hits: [])
    }
    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        RenderPageResult(imageData: Data())
    }
    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        throw ReaderError.workerFailure(operation: .ocr, message: "Unused")
    }
    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        ChunkSelectionResult(texts: [])
    }
    func updatePreferences(_ patch: PreferencesPatch) async throws {}
    func updatePosition(_ request: UpdatePositionRequest) async throws {}
    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        RecentDocumentsResult(recent: [])
    }
    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }
    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }
    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        SynthesizeSpeechResult(wavData: Data())
    }
    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        ListSpeechModelsResult(models: [])
    }
    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        try ConfigureSpeechResult(
            preferences: SpeechPreferencesUpdate(speechBackend: "", speechModel: nil),
            weightsReady: true
        )
    }
    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        ExportAudioResult(path: request.path)
    }
}

actor SilentShellMockPlayback: AudioPlaybackServicing {
    var state: PlaybackState { .idle }
    var supportsLiveRate: Bool { true }
    func events() async -> AsyncStream<PlaybackEvent> { AsyncStream { _ in } }
    func play(_ request: SynthesizeSpeechRequest) async {}
    func prefetch(_ request: SynthesizeSpeechRequest) async {}
    func togglePlayPause() async {}
    func stop() async {}
    func setVolume(_ volume: Double) async {}
    func setRate(_ rate: Double) async {}
    func clearCache() async {}
}

private actor ShellAsyncGate {
    private var isOpen = false
    private var arrived = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        arrived = true
        let ready = arrivalWaiters
        arrivalWaiters.removeAll()
        for waiter in ready {
            waiter.resume()
        }
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func waitUntilArrived() async {
        guard !arrived else { return }
        await withCheckedContinuation { continuation in
            arrivalWaiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

private actor ShellControllableBackend: ReaderBackendServicing {
    private let exportGate: ShellAsyncGate?
    private let failingOpenFileName: String?
    private let initialRecents: [LibraryEntry]

    init(
        exportGate: ShellAsyncGate?,
        failingOpenFileName: String? = nil,
        initialRecents: [LibraryEntry] = []
    ) {
        self.exportGate = exportGate
        self.failingOpenFileName = failingOpenFileName
        self.initialRecents = initialRecents
    }

    func start() async throws {}

    func initialize() async throws -> InitResult {
        InitResult(recent: initialRecents, weightsReady: true)
    }

    func stop() async {}

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        if let failingOpenFileName, request.path.hasSuffix(failingOpenFileName) {
            throw ReaderError.workerFailure(operation: .open, message: "Corrupted document archive.")
        }
        let title = URL(fileURLWithPath: request.path)
            .deletingPathExtension()
            .lastPathComponent
            .replacingOccurrences(of: "-", with: " ")
        let entry = LibraryEntry(
            filePath: request.path,
            title: title,
            author: "Shell Author",
            format: request.path.lowercased().hasSuffix(".pdf") ? .pdf : .epub,
            lastSectionIndex: 0,
            lastChunkIndex: 0,
            totalSections: 1
        )
        return OpenedDocument(
            id: request.document,
            path: request.path,
            title: title,
            author: "Shell Author",
            format: entry.format,
            sections: [
                DocumentSection(
                    index: 0,
                    title: "Chapter 1",
                    paragraphs: [
                        ParagraphBlock(kind: .paragraph, headingLevel: 0, chunkIndices: [0, 1])
                    ],
                    chunks: [
                        SpeechChunk(text: "First controllable sentence.", isOCR: false),
                        SpeechChunk(text: "Second controllable sentence.", isOCR: false),
                    ]
                )
            ],
            toc: [TOCEntry(title: "Chapter 1", sectionIndex: 0, level: 0)],
            entry: entry,
            recent: [entry]
        )
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        RenderPageResult(imageData: Data())
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        throw ReaderError.workerFailure(operation: .ocr, message: "Unused")
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        ChunkSelectionResult(texts: [request.text])
    }

    func updatePreferences(_ patch: PreferencesPatch) async throws {}
    func updatePosition(_ request: UpdatePositionRequest) async throws {}

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        RecentDocumentsResult(recent: [])
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        SynthesizeSpeechResult(wavData: ShellDocumentFixtures.makeDeterministicPCM24kWAV())
    }

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        ListSpeechModelsResult(models: [])
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        try ConfigureSpeechResult(
            preferences: SpeechPreferencesUpdate(speechBackend: "", speechModel: nil),
            weightsReady: true
        )
    }

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        onProgress(ExportProgress(completed: 3, total: 10))
        if let exportGate {
            await exportGate.wait()
        }
        return ExportAudioResult(path: request.path)
    }
}
