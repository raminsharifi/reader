import AppKit
import Foundation
import Observation
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderState
import ReaderTransportUI
import Testing

@MainActor
private final class MarkedTextTestView: NSTextView {
    var simulatedMarkedText: Bool = false

    override func hasMarkedText() -> Bool {
        simulatedMarkedText
    }
}

extension ReaderTransportUITestSuites {
@MainActor
@Suite("Native Menu Commands & Keyboard Event Evaluation", .serialized)
struct ReaderCommandsAndKeyboardTests {
    @Test("File and Speech Settings commands respect enablement and invoke shell callbacks")
    func fileAndSpeechSettingsCommands() async {
        let exportGate = TransportTestGate()
        let fixture = TransportTestFixture()
        await fixture.backend.setExportHandler { request, _ in
            await exportGate.enterAndWait()
            return ExportAudioResult(path: request.path)
        }

        var openCalls = 0
        var exportCalls = 0
        var speechSettingsCalls = 0
        let controller = ReaderCommandController(
            appModel: fixture.appModel,
            callbacks: ReaderCommandCallbacks(
                onOpenDocument: { openCalls += 1 },
                onExportSectionWAV: { exportCalls += 1 },
                onOpenSpeechSettings: { speechSettingsCalls += 1 }
            )
        )

        // Before bootstrap: all disabled
        #expect(!controller.snapshot.canOpenDocument)
        #expect(!controller.snapshot.canExportSectionWAV)
        #expect(!controller.snapshot.canOpenSpeechSettings)
        controller.openDocument()
        controller.exportSectionWAV()
        controller.openSpeechSettings()
        #expect(openCalls == 0 && exportCalls == 0 && speechSettingsCalls == 0)

        // After bootstrap, no document open: Open + Speech Settings enabled; Export disabled
        await fixture.appModel.bootstrap()
        #expect(controller.snapshot.canOpenDocument)
        #expect(!controller.snapshot.canExportSectionWAV)
        #expect(controller.snapshot.canOpenSpeechSettings)

        controller.openDocument()
        controller.openSpeechSettings()
        #expect(openCalls == 1)
        #expect(speechSettingsCalls == 1)

        // Open document with empty section 0 and readable section 1
        await fixture.backend.setOpenHandler { request in
            TransportTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                sections: [
                    TransportTestFixtures.makeSection(index: 0, title: "Cover", texts: []),
                    TransportTestFixtures.makeSection(index: 1, title: "Ch 1", texts: ["Readable text."]),
                ],
                lastSection: 0
            )
        }
        await fixture.appModel.openDocument(path: "/tmp/book.epub")
        #expect(!controller.snapshot.canExportSectionWAV) // Section 0 has 0 chunks

        // Navigate to readable section 1 -> Export enabled
        await fixture.appModel.navigate(toSection: 1, chunk: 0)
        #expect(controller.snapshot.canExportSectionWAV)
        controller.exportSectionWAV()
        #expect(exportCalls == 1)

        // While export is in progress -> Export disabled
        let exportTask = Task { await fixture.appModel.exportCurrentSection(to: "/tmp/ch1.wav") }
        await exportGate.waitUntilEntered()
        #expect(!controller.snapshot.canExportSectionWAV)
        controller.exportSectionWAV()
        #expect(exportCalls == 1)

        await exportGate.release()
        await exportTask.value
        #expect(controller.snapshot.canExportSectionWAV)

        await fixture.appModel.shutdown()
    }

    @Test("Playback commands enforce Read from Start, Read Selection, Stop, and navigation bounds")
    func playbackCommandsEnablementAndDispatch() async {
        let chunkGate = TransportTestGate()
        let fixture = TransportTestFixture()
        await fixture.bootstrapAndOpen(
            sections: [
                TransportTestFixtures.makeSection(index: 0, title: "Cover", texts: []),
                TransportTestFixtures.makeSection(index: 1, title: "Ch 1", texts: ["First.", "Second."]),
                TransportTestFixtures.makeSection(index: 2, title: "Ch 2", texts: ["Third."]),
            ],
            lastSection: 1,
            lastChunk: 1
        )

        let controller = ReaderCommandController(appModel: fixture.appModel)

        // Read from Start starts at chunk 0 of current section
        #expect(controller.snapshot.canReadFromStart)
        await controller.readFromStart()
        #expect(fixture.appModel.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(fixture.appModel.playback.state == .playing)
        #expect(controller.snapshot.canStop)

        // Stop stops active playback cleanly
        await controller.stopPlayback()
        #expect(fixture.appModel.playback.state == .idle)
        #expect(!controller.snapshot.canStop)

        // Read Selection disabled when empty or whitespace
        #expect(!controller.snapshot.canReadSelection)
        controller.updateSelectedText("   \n\t  ")
        #expect(!controller.snapshot.canReadSelection)

        // Read Selection enabled when non-empty; disabled while preparing selection
        controller.updateSelectedText("Selected sentence.")
        #expect(controller.snapshot.canReadSelection)

        await fixture.backend.setChunkSelectionHandler { request in
            await chunkGate.enterAndWait()
            return ChunkSelectionResult(texts: [request.text])
        }
        let selTask = Task { await controller.readSelection() }
        await chunkGate.waitUntilEntered()

        #expect(!controller.snapshot.canReadSelection)
        #expect(!controller.snapshot.canPlayPause)
        #expect(controller.snapshot.canStop)

        // Escape / Stop cancels preparing selection
        await controller.stopPlayback()
        await chunkGate.release()
        await selTask.value
        #expect(!fixture.appModel.playback.isChunkingSelection)

        // Navigate to empty section 0 -> Read from Start & Play/Pause disabled
        await controller.previousSection()
        #expect(fixture.appModel.document.position.sectionIndex == 0)
        #expect(!controller.snapshot.canReadFromStart)
        #expect(!controller.snapshot.canPlayPause)
        #expect(!controller.snapshot.canPreviousSection)
        #expect(controller.snapshot.canNextSection)
        #expect(!controller.snapshot.canPreviousSentence)
        #expect(controller.snapshot.canNextSentence)

        // Next Sentence from empty section 0 jumps to (1, 0)
        await controller.nextSentence()
        #expect(fixture.appModel.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))

        // Next Section jumps to section 2
        await controller.nextSection()
        #expect(fixture.appModel.document.position.sectionIndex == 2)
        #expect(!controller.snapshot.canNextSection)
        #expect(!controller.snapshot.canNextSentence)

        await fixture.appModel.shutdown()
    }

    @Test("View commands handle Bookmark Passage, Run Offline OCR, Auto OCR immediate trigger on scanned PDF, and font bounds")
    func viewCommandsBookmarkOCRAutoOCRAndFontSize() async {
        let fixture = TransportTestFixture(
            initialPreferences: ReaderPreferences(fontSize: 30, autoOCRScannedPDF: false),
            ocrEngines: [.macOSVision]
        )
        // PDF with scanned page 0 (needsOCR = true, 0 chunks) and text page 1 (2 chunks)
        await fixture.bootstrapAndOpen(
            sections: [
                TransportTestFixtures.makeSection(index: 0, title: "Page 1", texts: [], needsOCR: true),
                TransportTestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Page two sentence."], needsOCR: false),
            ],
            path: "/tmp/scanned.pdf",
            title: "Scanned PDF",
            format: .pdf,
            lastSection: 0,
            lastChunk: 0
        )

        let controller = ReaderCommandController(appModel: fixture.appModel)

        // On scanned page 0 (0 chunks): Bookmark Passage IS enabled (zero-chunk parity with desktop/AppModel),
        // Run Offline OCR enabled, Auto OCR unchecked
        #expect(controller.snapshot.canBookmarkPassage)
        #expect(controller.snapshot.canRunOCR)
        #expect(!controller.snapshot.autoOCRScannedPDF)
        #expect(controller.snapshot.canToggleAutoOCRScannedPDF)

        // Bookmarking zero-chunk scanned page succeeds at (section: 0, chunk: 0)
        // and disables Bookmark Passage while bookmark mutation is in flight!
        let bookmarkGate = TransportTestGate()
        await fixture.backend.setAddBookmarkHandler { request in
            await bookmarkGate.enterAndWait()
            return BookmarksResult(bookmarks: [
                BookmarkEntry(
                    sectionIndex: request.section,
                    chunkIndex: request.chunk,
                    label: request.label,
                    createdISO: "2026-01-01T12:00:00Z"
                ),
            ])
        }
        let bookmarkTask = Task { await controller.bookmarkCurrentPassage() }
        await bookmarkGate.waitUntilEntered()
        #expect(fixture.appModel.library.isMutatingBookmarks)
        #expect(!controller.snapshot.canBookmarkPassage)

        await bookmarkGate.release()
        await bookmarkTask.value
        #expect(!fixture.appModel.library.isMutatingBookmarks)
        #expect(controller.snapshot.canBookmarkPassage)
        let zeroChunkBookmarks = await fixture.backend.addBookmarkRequests
        #expect(zeroChunkBookmarks.count == 1)
        #expect(zeroChunkBookmarks.first?.section == 0)
        #expect(zeroChunkBookmarks.first?.chunk == 0)

        await fixture.backend.setAddBookmarkHandler(nil)

        // Enabling "Automatically OCR Scanned PDFs" on a scanned PDF page immediately triggers runOCR()!
        await controller.setAutoOCRScannedPDF(true)
        #expect(fixture.appModel.preferences.autoOCRScannedPDF == true)
        #expect(controller.snapshot.autoOCRScannedPDF == true)
        let ocrCalls = await fixture.backend.ocrRequests
        #expect(ocrCalls.count == 1)
        #expect(ocrCalls.first?.section == 0)

        // After OCR completes, page 0 remains bookmarkable
        #expect(controller.snapshot.canBookmarkPassage)
        await controller.bookmarkCurrentPassage()
        let bookmarks = await fixture.backend.addBookmarkRequests
        #expect(bookmarks.count == 2)
        #expect(bookmarks.last?.section == 0)
        #expect(bookmarks.last?.chunk == 0)

        // Font size bounds: 30 -> 32 (disabled at 32) -> 30 -> ... -> 11 (disabled at 11)
        #expect(controller.snapshot.canIncreaseFontSize)
        await controller.increaseFontSize()
        #expect(fixture.appModel.preferences.fontSize == 32)
        #expect(!controller.snapshot.canIncreaseFontSize)
        #expect(controller.snapshot.canDecreaseFontSize)

        // Further increase is a no-op
        await controller.increaseFontSize()
        #expect(fixture.appModel.preferences.fontSize == 32)

        // Step down to minimum bound 11
        await fixture.appModel.setFontSize(12)
        #expect(controller.snapshot.canDecreaseFontSize)
        await controller.decreaseFontSize()
        #expect(fixture.appModel.preferences.fontSize == 11)
        #expect(!controller.snapshot.canDecreaseFontSize)
        #expect(controller.snapshot.canIncreaseFontSize)

        // Further decrease is a no-op
        await controller.decreaseFontSize()
        #expect(fixture.appModel.preferences.fontSize == 11)

        await fixture.appModel.shutdown()

        // Verify Run Offline OCR is disabled when no OCR engines are available
        let noOCRFixture = TransportTestFixture(ocrEngines: [])
        await noOCRFixture.bootstrapAndOpen(
            sections: [TransportTestFixtures.makeSection(index: 0, title: "Page 1", texts: [], needsOCR: true)],
            format: .pdf
        )
        let noOCRController = ReaderCommandController(appModel: noOCRFixture.appModel)
        #expect(!noOCRController.snapshot.canRunOCR)
        await noOCRFixture.appModel.shutdown()

        // Verify enabling Auto OCR on an EPUB persists preference without triggering OCR
        let epubFixture = TransportTestFixture(
            initialPreferences: ReaderPreferences(autoOCRScannedPDF: false),
            ocrEngines: [.macOSVision]
        )
        await epubFixture.bootstrapAndOpen(
            sections: [TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."], needsOCR: true)],
            format: .epub
        )
        let epubController = ReaderCommandController(appModel: epubFixture.appModel)
        await epubController.setAutoOCRScannedPDF(true)
        #expect(epubFixture.appModel.preferences.autoOCRScannedPDF == true)
        #expect(await epubFixture.backend.ocrRequests.isEmpty)
        await epubFixture.appModel.shutdown()
    }

    @Test("Command controller supports pull-based selectedTextProvider and custom export capability overrides")
    func commandControllerOverridesAndPullSelection() async {
        @MainActor
        final class PullSelectionState {
            var selection = ""
            var canExport = false
        }

        let fixture = TransportTestFixture()
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Sentence one."]),
        ])

        let state = PullSelectionState()
        let controller = ReaderCommandController(
            appModel: fixture.appModel,
            callbacks: ReaderCommandCallbacks(
                selectedTextProvider: { state.selection },
                canExportSectionWAVOverride: { state.canExport },
                exportSectionWAVTitleOverride: { "Show WAV Export Progress…" },
                speechSettingsTitleOverride: { "Speech Model Progress…" }
            )
        )

        #expect(!controller.snapshot.canReadSelection)
        #expect(!controller.snapshot.canExportSectionWAV)
        #expect(controller.snapshot.exportSectionWAVTitle == "Show WAV Export Progress…")
        #expect(controller.snapshot.speechSettingsTitle == "Speech Model Progress…")

        state.selection = "Pulled selection."
        state.canExport = true
        #expect(controller.snapshot.canReadSelection)
        #expect(controller.snapshot.canExportSectionWAV)

        await controller.readSelection()
        #expect(fixture.appModel.playback.isNarratingSelection)
        #expect(fixture.appModel.playback.selectionChunks == ["Pulled selection."])

        await fixture.appModel.shutdown()
    }

    @Test("Speech Model Progress… command stays enabled while configuring and supports canOpenSpeechSettingsOverride")
    func speechSettingsProgressEnablementAndOverride() async {
        let configGate = TransportTestGate()
        let fixture = TransportTestFixture()
        await fixture.backend.setConfigureSpeechHandler { _, onProgress in
            onProgress(ModelConfigurationProgress(phase: .downloading, percent: 50))
            await configGate.enterAndWait()
            return ConfigureSpeechResult(
                preferences: try SpeechPreferencesUpdate(speechBackend: "", speechModel: nil),
                weightsReady: true
            )
        }
        await fixture.appModel.bootstrap()

        var openedCount = 0
        let controller = ReaderCommandController(
            appModel: fixture.appModel,
            callbacks: ReaderCommandCallbacks(
                onOpenSpeechSettings: { openedCount += 1 }
            )
        )
        #expect(controller.snapshot.canOpenSpeechSettings)
        #expect(controller.snapshot.speechSettingsTitle == "Speech Model and Backend…")

        // Start speech model configuration -> menu item stays enabled with progress title!
        let configTask = Task {
            await fixture.appModel.configureSpeech(backend: "", repo: "gradium/phonon-31m-en")
        }
        await configGate.waitUntilEntered()
        #expect(fixture.appModel.speechSettings.isConfiguring)
        #expect(controller.snapshot.canOpenSpeechSettings)
        #expect(controller.snapshot.speechSettingsTitle == "Speech Model Progress…")

        controller.openSpeechSettings()
        #expect(openedCount == 1)

        // Custom canOpenSpeechSettingsOverride can override enablement
        controller.setCallbacks(
            ReaderCommandCallbacks(
                onOpenSpeechSettings: { openedCount += 1 },
                canOpenSpeechSettingsOverride: { false }
            )
        )
        #expect(!controller.snapshot.canOpenSpeechSettings)
        controller.openSpeechSettings()
        #expect(openedCount == 1)

        await configGate.release()
        await configTask.value
        await fixture.appModel.shutdown()
    }

    @Test("Command controller tracks observable selection/callbacks changes and captures Read Selection synchronously")
    func observableSelectionCallbacksAndSyncCapture() async {
        @MainActor
        final class PullState {
            var text = ""
        }

        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() {
                lock.lock()
                value = true
                lock.unlock()
            }
            var isSet: Bool {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let fixture = TransportTestFixture()
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Sentence one."]),
        ])

        let pullState = PullState()
        let controller = ReaderCommandController(appModel: fixture.appModel)

        // 1. Pushed updateSelectedText invalidates @Observable tracking
        let selectionInvalidated = FlagBox()
        _ = withObservationTracking {
            controller.snapshot.canReadSelection
        } onChange: {
            selectionInvalidated.set()
        }
        controller.updateSelectedText("Fresh selection.")
        #expect(selectionInvalidated.isSet)
        #expect(controller.snapshot.canReadSelection)

        // 2. Replacing callbacks invalidates @Observable tracking
        let callbacksInvalidated = FlagBox()
        _ = withObservationTracking {
            controller.snapshot.canReadSelection
        } onChange: {
            callbacksInvalidated.set()
        }
        controller.setCallbacks(
            ReaderCommandCallbacks(
                selectedTextProvider: { pullState.text }
            )
        )
        #expect(callbacksInvalidated.isSet)
        #expect(!controller.snapshot.canReadSelection)

        // 3. invalidateSelection() invalidates @Observable tracking for pull-based provider
        let pullInvalidated = FlagBox()
        _ = withObservationTracking {
            controller.snapshot.canReadSelection
        } onChange: {
            pullInvalidated.set()
        }
        pullState.text = "Pulled text."
        controller.invalidateSelection()
        #expect(pullInvalidated.isSet)
        #expect(controller.snapshot.canReadSelection)

        // 4. dispatchReadSelection captures text synchronously before selection clears
        controller.dispatchReadSelection()
        pullState.text = ""
        controller.invalidateSelection()
        #expect(!controller.snapshot.canReadSelection)

        let started = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.playback.isNarratingSelection
        }
        #expect(started)
        #expect(fixture.appModel.playback.selectionChunks == ["Pulled text."])

        await fixture.appModel.shutdown()
    }

    @Test("Key event handler enforces Space, Escape, and shifted Cmd++ rules across responder types")
    func keyEventHandlerDecisionMatrix() {
        OffscreenHostedWindow.ensureApplicationInitialized()
        let readyIdle = ReaderCommandSnapshot(
            canOpenDocument: true,
            canExportSectionWAV: true,
            exportSectionWAVTitle: "Export Section WAV…",
            canPlayPause: true,
            playPauseTitle: "Play or Pause",
            canReadFromStart: true,
            canReadSelection: false,
            canStop: false,
            canOpenSpeechSettings: true,
            speechSettingsTitle: "Speech Model and Backend…",
            canPreviousSentence: true,
            canNextSentence: true,
            canPreviousSection: true,
            canNextSection: true,
            canBookmarkPassage: true,
            canRunOCR: true,
            autoOCRScannedPDF: false,
            canToggleAutoOCRScannedPDF: true,
            fontSize: 16,
            canIncreaseFontSize: true,
            canDecreaseFontSize: true
        )
        let activePlaying = ReaderCommandSnapshot(
            canOpenDocument: true,
            canExportSectionWAV: true,
            exportSectionWAVTitle: "Export Section WAV…",
            canPlayPause: true,
            playPauseTitle: "Play or Pause",
            canReadFromStart: true,
            canReadSelection: false,
            canStop: true,
            canOpenSpeechSettings: true,
            speechSettingsTitle: "Speech Model and Backend…",
            canPreviousSentence: true,
            canNextSentence: true,
            canPreviousSection: true,
            canNextSection: true,
            canBookmarkPassage: true,
            canRunOCR: true,
            autoOCRScannedPDF: false,
            canToggleAutoOCRScannedPDF: true,
            fontSize: 32,
            canIncreaseFontSize: false,
            canDecreaseFontSize: true
        )

        let editableField = NSTextField(frame: .zero)
        editableField.isEditable = true
        let searchField = NSSearchField(frame: .zero)
        let fieldEditor = NSTextView(frame: .zero)
        fieldEditor.isFieldEditor = true
        let editableTextView = NSTextView(frame: .zero)
        editableTextView.isEditable = true
        let readOnlyReaderSurface = NSTextView(frame: .zero)
        readOnlyReaderSurface.isEditable = false
        readOnlyReaderSurface.isFieldEditor = false
        let button = NSButton(title: "Play", target: nil, action: nil)

        // Editable inputs pass Space through
        for responder: NSResponder in [editableField, searchField, fieldEditor, editableTextView] {
            let result = ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.spaceKeyCode,
                characters: " ",
                charactersIgnoringModifiers: " ",
                modifierFlags: [],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: responder,
                snapshot: readyIdle
            )
            #expect(result == .passThrough)
        }

        // Read-only reader surface & focused button toggle Play/Pause on non-repeat bare Space
        for responder: NSResponder in [readOnlyReaderSurface, button] {
            let press = ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.spaceKeyCode,
                characters: " ",
                charactersIgnoringModifiers: " ",
                modifierFlags: [],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: responder,
                snapshot: readyIdle
            )
            #expect(press == .togglePlayPause)

            // Auto-repeat Space is consumed without re-toggling
            let repeatPress = ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.spaceKeyCode,
                characters: " ",
                charactersIgnoringModifiers: " ",
                modifierFlags: [],
                isRepeat: true,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: responder,
                snapshot: readyIdle
            )
            #expect(repeatPress == .consumeWithoutAction)
        }

        // Modifiers with Space pass through
        for flags: NSEvent.ModifierFlags in [[.shift], [.command], [.option], [.control]] {
            let result = ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.spaceKeyCode,
                characters: " ",
                charactersIgnoringModifiers: " ",
                modifierFlags: flags,
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: readOnlyReaderSurface,
                snapshot: readyIdle
            )
            #expect(result == .passThrough)
        }

        // Attached modal sheet, sheet window, modal window, and visible child window pass through
        for (sheet, isSheet, modal, child) in [
            (true, false, false, false),
            (false, true, false, false),
            (false, false, true, false),
            (false, false, false, true),
        ] {
            #expect(
                ReaderWindowKeyEventHandler.evaluateKeyEvent(
                    keyCode: ReaderWindowKeyEventHandler.spaceKeyCode,
                    characters: " ",
                    charactersIgnoringModifiers: " ",
                    modifierFlags: [],
                    isRepeat: false,
                    isInTargetWindow: true,
                    hasAttachedSheet: sheet,
                    isSheetWindow: isSheet,
                    hasModalWindow: modal,
                    hasVisibleChildWindow: child,
                    firstResponder: readOnlyReaderSurface,
                    snapshot: readyIdle
                ) == .passThrough
            )
            #expect(
                ReaderWindowKeyEventHandler.evaluateKeyEvent(
                    keyCode: ReaderWindowKeyEventHandler.escapeKeyCode,
                    characters: "\u{1B}",
                    charactersIgnoringModifiers: "\u{1B}",
                    modifierFlags: [],
                    isRepeat: false,
                    isInTargetWindow: true,
                    hasAttachedSheet: sheet,
                    isSheetWindow: isSheet,
                    hasModalWindow: modal,
                    hasVisibleChildWindow: child,
                    firstResponder: readOnlyReaderSurface,
                    snapshot: activePlaying
                ) == .passThrough
            )
        }

        // Active IME marked text passes both Space and Escape through even on read-only NSTextInputClient
        let imeView = MarkedTextTestView(frame: .zero)
        imeView.isEditable = false
        imeView.simulatedMarkedText = true
        #expect(
            ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.spaceKeyCode,
                characters: " ",
                charactersIgnoringModifiers: " ",
                modifierFlags: [],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: imeView,
                snapshot: readyIdle
            ) == .passThrough
        )
        #expect(
            ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.escapeKeyCode,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                modifierFlags: [],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: imeView,
                snapshot: activePlaying
            ) == .passThrough
        )

        // Visible inline Find Bar in enclosing NSScrollView lets Escape close the Find Bar first
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let docTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        docTextView.isEditable = false
        docTextView.usesFindBar = true
        scrollView.documentView = docTextView
        scrollView.findBarPosition = .aboveContent
        scrollView.isFindBarVisible = true
        #expect(
            ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.escapeKeyCode,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                modifierFlags: [],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: docTextView,
                snapshot: activePlaying
            ) == .passThrough
        )
        scrollView.isFindBarVisible = false
        #expect(
            ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.escapeKeyCode,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                modifierFlags: [],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: docTextView,
                snapshot: activePlaying
            ) == .stopPlayback
        )

        // Escape passes through when idle (preserving text-field focus) and stops when active
        #expect(
            ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.escapeKeyCode,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                modifierFlags: [],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: editableField,
                snapshot: readyIdle
            ) == .passThrough
        )
        #expect(
            ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: ReaderWindowKeyEventHandler.escapeKeyCode,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                modifierFlags: [],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: readOnlyReaderSurface,
                snapshot: activePlaying
            ) == .stopPlayback
        )

        // Shifted Cmd++ triggers increaseFontSize when below max, passes through at max 32 pt
        #expect(
            ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: 24,
                characters: "+",
                charactersIgnoringModifiers: "=",
                modifierFlags: [.command, .shift],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: readOnlyReaderSurface,
                snapshot: readyIdle
            ) == .increaseFontSize
        )
        #expect(
            ReaderWindowKeyEventHandler.evaluateKeyEvent(
                keyCode: 24,
                characters: "+",
                charactersIgnoringModifiers: "=",
                modifierFlags: [.command, .shift],
                isRepeat: false,
                isInTargetWindow: true,
                hasAttachedSheet: false,
                firstResponder: readOnlyReaderSurface,
                snapshot: activePlaying
            ) == .passThrough
        )
    }
}
}
