import AppKit
import Foundation
import os
import ReaderCore
import ReaderDesign
import ReaderState
import ReaderText
import ReaderWorkspaceUI
import SwiftUI
import Testing

@Suite("ReadingWorkspace Hosted Views, PDF Modes, OCR & Accessibility", .serialized)
@MainActor
struct WorkspaceHostedViewTests {
    @Test("EPUB workspace composes ReaderTextView with narration, selection, bookmark callbacks, highlight scrolling, and section updates")
    func epubWorkspaceCompositionAndCallbacks() async throws {
        let backend = WorkspaceMockBackend()
        let playback = WorkspaceMockPlayback()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Acoustic Essays",
                format: .epub,
                sections: [
                    WorkspaceTestFixtures.makeSection(
                        index: 0,
                        title: "Chapter One",
                        texts: ["Opening sentence of chapter one.", "Second sentence for narration."]
                    ),
                    WorkspaceTestFixtures.makeSection(
                        index: 1,
                        title: "Chapter Two",
                        texts: ["Fresh sentence in chapter two."]
                    ),
                ]
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/acoustic.epub")

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let textLoaded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Second sentence for narration.") == true
        }
        #expect(textLoaded)

        // EPUB hides PDF mode picker and PDF pane, shows OCR Figures trigger.
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfModePicker) == nil)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPane) == nil)
        let ocrButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRunButton)
        )
        #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(ocrButton))

        // Section title & progress labels.
        let titleEl = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.sectionTitle)
        )
        #expect(HostedWorkspaceHelpers.accessibilityLabel(of: titleEl)?.contains("Chapter One") == true)

        let textView = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)

        // Invoke ReaderTextView narration callback -> wires through to AppModel.readFrom.
        textView.actions.onReadFromChunk(1)
        let played = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.document.highlightedChunkIndex == 1
                && textView.highlightedChunkIndex == 1
                && appModel.playback.isActive
        }
        #expect(played)
        let playedRequests = await playback.playedRequests
        #expect(playedRequests.last?.text == "Second sentence for narration.")

        // Invoke ReaderTextView bookmark callback -> wires through to AppModel.addBookmark.
        textView.actions.onBookmarkChunk(1)
        let bookmarked = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.library.bookmarks.count == 1
        }
        #expect(bookmarked)
        #expect(appModel.library.bookmarks.first?.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))

        // Invoke selection narration callback -> wires through to AppModel.readSelection.
        textView.actions.onReadSelectedText("Selected excerpt.")
        let selectionRead = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.playback.isNarratingSelection
        }
        #expect(selectionRead)

        // Navigate to section 2 -> ReaderTextView refreshes cleanly.
        await appModel.navigate(toSection: 1, chunk: 0, highlight: true)
        let sectionTwoLoaded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Fresh sentence in chapter two.") == true
                && HostedWorkspaceHelpers.findTextViews(in: hosting).first?.highlightedChunkIndex == 0
        }
        #expect(sectionTwoLoaded)
        // The turn cue belongs to the header. Navigating must retain the same text view,
        // and the accessible position must reflect the destination immediately.
        #expect(HostedWorkspaceHelpers.findTextViews(in: hosting).first === textView)
        let position = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.sectionProgress)
        )
        #expect(HostedWorkspaceHelpers.accessibilityLabel(of: position) == "Chapter 2 of 2")

        await appModel.shutdown()
    }

    @Test("PDF workspace supports split/text/page modes, zoom 50-300% in 25% steps, Fit Width, responsive sizing, and backing-scale viewport intent")
    func pdfModesZoomFitWidthAndBackingScale() async throws {
        let backend = WorkspaceMockBackend()
        let playback = WorkspaceMockPlayback()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Field Manual",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(
                        index: 0,
                        title: "Page 1",
                        texts: ["Reflowed sentence one.", "Reflowed sentence two."],
                        pageNumber: 1
                    ),
                ]
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/manual.pdf")

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel)
                .environment(\.displayScale, 2.0),
            size: NSSize(width: 1020, height: 680)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        // Split mode renders both reflowed text and rendered PDF page image.
        let splitReady = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 4.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Reflowed sentence two.") == true
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPageImage) != nil
        }
        #expect(splitReady)
        #expect(appModel.pdf.viewMode == .split)
        #expect(abs(appModel.pdf.displayBackingScale - 2.0) < 0.01)

        // Switch to Text View -> PDF pane hidden, text pane remains.
        let textModeButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfModeOption(.text))
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: textModeButton))
        let inTextMode = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.viewMode == .text
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPane) == nil
                && HostedWorkspaceHelpers.findTextViews(in: hosting).isEmpty == false
        }
        #expect(inTextMode)

        // Switch to Page View -> text pane hidden, PDF pane visible.
        let pageModeButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfModeOption(.page))
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: pageModeButton))
        let inPageMode = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            appModel.pdf.viewMode == .page
                && HostedWorkspaceHelpers.findTextViews(in: hosting).isEmpty
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPageImage) != nil
        }
        #expect(inPageMode)

        // Zoom in 25% steps (100% -> 125% -> 150%) and verify higher-res backing-scale render (1.5 * 2.0 = 3.0).
        let zoomInButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfZoomInButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: zoomInButton))
        let at125 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.zoomPercentage == 125
        }
        #expect(at125)

        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: zoomInButton))
        let at150 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            appModel.pdf.zoomPercentage == 150 && abs(appModel.pdf.renderedScale - 3.0) < 0.01
        }
        #expect(at150)

        // Step down to 50% minimum and confirm zoom-out disables at lower bound.
        await appModel.setPDFZoom(0.5)
        let at50 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.zoomPercentage == 50
        }
        #expect(at50)
        let zoomOutButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfZoomOutButton)
        )
        #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(zoomOutButton) == false)

        // Step up to 300% maximum and confirm zoom-in disables at upper bound and render scale clamps to 4.0.
        await appModel.setPDFZoom(3.0)
        let at300 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            appModel.pdf.zoomPercentage == 300 && abs(appModel.pdf.renderedScale - 4.0) < 0.01
        }
        #expect(at300)
        let zoomInAtMax = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfZoomInButton)
        )
        #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(zoomInAtMax) == false)

        // Toggle Fit Width and resize hosted window -> responsive viewport width updates effective zoom.
        let fitWidthButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfFitWidthButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: fitWidthButton))
        let fitEnabled = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.isFitWidth
        }
        #expect(fitEnabled)

        window.setContentSize(NSSize(width: 640, height: 600))
        hosting.layoutSubtreeIfNeeded()
        let widthUpdated = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            if let width = appModel.pdf.viewportWidth {
                return width < 700
            }
            return false
        }
        #expect(widthUpdated)

        // Switch back to Split View.
        let splitModeButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfModeOption(.split))
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: splitModeButton))
        let backToSplit = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            appModel.pdf.viewMode == .split
                && HostedWorkspaceHelpers.findTextViews(in: hosting).isEmpty == false
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPageImage) != nil
        }
        #expect(backToSplit)

        await appModel.shutdown()
    }

    @Test("PDF pane shows loading state while rendering, error state on failure, and recovers via Retry")
    func pdfLoadingErrorAndRetry() async throws {
        let backend = WorkspaceMockBackend()
        let playback = WorkspaceMockPlayback()
        let firstRenderGate = WorkspaceTestGate()
        let attemptCounter = OSAllocatedUnfairLock<Int>(initialState: 0)

        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Retry Doc",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Text."], pageNumber: 1),
                ]
            )
        }
        await backend.setRenderHandler { request in
            let attempt = attemptCounter.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                await firstRenderGate.enterAndWait()
                throw ReaderError.workerFailure(operation: .render, message: "Simulated renderer timeout")
            }
            let data = try WorkspaceTestFixtures.makePNGData(width: 612, height: 792)
            return RenderPageResult(imageData: data)
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/retry.pdf")

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        await firstRenderGate.waitUntilEntered()
        let showsLoading = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfLoadingState) != nil
        }
        #expect(showsLoading)

        // Release first render -> fails -> shows error state and Retry button.
        await firstRenderGate.release()
        let showsError = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfErrorState) != nil
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfRetryButton) != nil
        }
        #expect(showsError)

        // Press Retry -> succeeds and renders PDF page image.
        let retryButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfRetryButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: retryButton))
        let recovered = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPageImage) != nil
                && appModel.pdf.renderError == nil
        }
        #expect(recovered)

        await appModel.shutdown()
    }

    @Test("Deterministic scanned PDF manual OCR, progress, error/retry, auto OCR toggle, and EPUB figure OCR")
    func deterministicOCRFlows() async throws {
        // 1. Manual OCR progress -> error -> retry -> refreshed content on scanned PDF.
        let backend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [.macOSVision], weightsReady: true))
        let playback = WorkspaceMockPlayback()
        let ocrGate = WorkspaceTestGate()
        let ocrAttempts = OSAllocatedUnfairLock<Int>(initialState: 0)

        await backend.setOpenHandler { request in
            let isPDF = request.path.hasSuffix(".pdf")
            if isPDF {
                return WorkspaceTestFixtures.makeDocument(
                    id: request.document,
                    path: request.path,
                    title: "Scanned Manual",
                    format: .pdf,
                    sections: [
                        WorkspaceTestFixtures.makeSection(
                            index: 0,
                            title: "Page 1",
                            texts: [],
                            pageNumber: 1,
                            needsOCR: true,
                            ocrApplied: false
                        ),
                        WorkspaceTestFixtures.makeSection(
                            index: 1,
                            title: "Page 2",
                            texts: [],
                            pageNumber: 2,
                            needsOCR: true,
                            ocrApplied: false
                        ),
                    ]
                )
            } else {
                return WorkspaceTestFixtures.makeDocument(
                    id: request.document,
                    path: request.path,
                    title: "Illustrated EPUB",
                    format: .epub,
                    sections: [
                        WorkspaceTestFixtures.makeSection(
                            index: 0,
                            title: "Chapter 1",
                            texts: ["Prose before figure."],
                            needsOCR: true,
                            ocrApplied: false
                        ),
                    ]
                )
            }
        }

        await backend.setOCRHandler { request in
            let attempt = ocrAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                await ocrGate.enterAndWait()
                throw ReaderError.ocrFailed(message: "Temporary OCR engine hiccup")
            }
            if request.section == 0 && attempt == 2 {
                return OCRSectionResult(
                    section: WorkspaceTestFixtures.makeSection(
                        index: 0,
                        title: "Page 1",
                        texts: ["Recovered page one scan text."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
            if request.section == 1 {
                return OCRSectionResult(
                    section: WorkspaceTestFixtures.makeSection(
                        index: 1,
                        title: "Page 2",
                        texts: ["Auto OCR recovered page two."],
                        pageNumber: 2,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
            // EPUB figure OCR
            return OCRSectionResult(
                section: DocumentSection(
                    index: 0,
                    title: "Chapter 1",
                    paragraphs: [
                        ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0]),
                        ParagraphBlock(index: 1, kind: .ocr, chunkIndices: [1]),
                    ],
                    chunks: [
                        SpeechChunk(index: 0, text: "Prose before figure.", isOCR: false),
                        SpeechChunk(index: 1, text: "Diagram label extracted via OCR.", isOCR: true),
                    ],
                    needsOCR: false,
                    ocrApplied: true
                )
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/scanned.pdf")

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let placeholderReady = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Use offline OCR") == true
        }
        #expect(placeholderReady)

        // Trigger manual OCR via hosted button -> enters in-progress state.
        let runButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRunButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: runButton))
        await ocrGate.waitUntilEntered()
        let showsProgress = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.ocr.isRecognizing
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrStatusBanner) != nil
        }
        #expect(showsProgress)

        // Release first attempt -> fails -> shows error banner + Retry OCR button.
        await ocrGate.release()
        let showsOCRError = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) != nil
        }
        #expect(showsOCRError)

        // Click Retry OCR -> succeeds and refreshes ReaderTextView content!
        let retryOCR = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRetryButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: retryOCR))
        let refreshedPDF = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Recovered page one scan text.") == true
                && appModel.ocr.error == nil
        }
        #expect(refreshedPDF)

        // Enable Auto OCR via hosted toggle, navigate to scanned Page 2 -> auto OCR runs and refreshes content.
        let autoToggle = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrAutoToggle)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: autoToggle))
        let autoEnabled = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.preferences.autoOCRScannedPDF == true
        }
        #expect(autoEnabled)

        await appModel.navigate(toSection: 1)
        let autoRefreshed = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Auto OCR recovered page two.") == true
        }
        #expect(autoRefreshed)

        // Open EPUB with figures -> run EPUB figure OCR -> refreshed chapter shows diagram text.
        await appModel.openDocument(path: "/tmp/illustrated.epub")
        let epubReady = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Prose before figure.") == true
        }
        #expect(epubReady)

        let epubOCRButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRunButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: epubOCRButton))
        let epubRefreshed = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Diagram label extracted via OCR.") == true
        }
        #expect(epubRefreshed)

        await appModel.shutdown()
    }

    @Test("Unavailable OCR disables trigger and surfaces availability badge, while themes and accessibility propagate")
    func ocrUnavailableAndThemesAccessibility() async throws {
        let backend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [], weightsReady: true))
        let playback = WorkspaceMockPlayback()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Accessible Reader",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(
                        index: 0,
                        title: "Page 1",
                        texts: [],
                        pageNumber: 1,
                        needsOCR: true,
                        ocrApplied: false
                    ),
                ]
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/no-ocr.pdf")

        let highContrastReducedMotionStyle = ReaderThemeStyle(
            theme: .dark,
            fontSize: 16,
            accessibility: ReaderAccessibilityPreferences(
                contrast: .increased,
                reduceMotion: true,
                differentiateWithoutColor: true,
                dynamicTypeSize: .accessibility2,
                legibilityWeight: .bold
            )
        )

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel)
                .readerThemeStyle(highContrastReducedMotionStyle)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let ready = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).isEmpty == false
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrAvailabilityBadge) != nil
        }
        #expect(ready)

        let ocrButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRunButton)
        )
        #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(ocrButton) == false)

        let textView = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
        #expect(textView.themeStyle.accessibility.reduceMotion == true)
        #expect(textView.themeStyle.accessibility.scrollAnimationDuration == 0.0)
        #expect(textView.themeStyle.accessibility.contrast == .increased)
        #expect(textView.themeStyle.accessibility.dynamicTypeSize == .accessibility2)
        #expect(textView.themeStyle.theme == .light)

        // Switch theme to Sepia and increase font size -> live style updates while preserving accessibility prefs!
        await appModel.setTheme(.sepia)
        await appModel.setFontSize(22)
        let themeUpdated = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            textView.themeStyle.theme == .sepia && textView.themeStyle.typography.baseFontSize == 22
        }
        #expect(themeUpdated)
        #expect(textView.themeStyle.accessibility.contrast == .increased)
        #expect(textView.themeStyle.accessibility.reduceMotion == true)

        await appModel.setTheme(.light)
        let lightUpdated = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            textView.themeStyle.theme == .light
        }
        #expect(lightUpdated)

        await appModel.shutdown()
    }

    @Test("Workspace renders empty, opening, and empty-sections states cleanly and scrolls to highlighted distant sentence")
    func lifecycleStatesAndHighlightedSentenceScrolling() async throws {
        let backend = WorkspaceMockBackend()
        let playback = WorkspaceMockPlayback()
        let openGate = WorkspaceTestGate()

        // Generate a long 30-paragraph section so sentence 58 requires scrolling to become visible.
        var chunks: [SpeechChunk] = []
        var paragraphs: [ParagraphBlock] = []
        for idx in 0..<30 {
            let start = chunks.count
            chunks.append(SpeechChunk(index: start, text: "Paragraph \(idx) opening sentence with prose."))
            chunks.append(SpeechChunk(index: start + 1, text: "Paragraph \(idx) second sentence to verify scrolling."))
            paragraphs.append(ParagraphBlock(index: idx, kind: .paragraph, chunkIndices: [start, start + 1]))
        }
        let longSection = DocumentSection(
            index: 0,
            title: "Long Chapter",
            paragraphs: paragraphs,
            chunks: chunks
        )

        await backend.setOpenHandler { request in
            if request.path.contains("gated") {
                await openGate.enterAndWait()
            }
            if request.path.contains("empty-sections") {
                return WorkspaceTestFixtures.makeDocument(
                    id: request.document,
                    path: request.path,
                    title: "Empty Book",
                    format: .epub,
                    sections: []
                )
            }
            return WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Long Book",
                format: .epub,
                sections: [longSection]
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel),
            size: NSSize(width: 780, height: 380)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        // Initial state with no open document shows emptyDocumentState.
        let showsEmpty = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.emptyDocumentState) != nil
        }
        #expect(showsEmpty)

        // Start gated open -> shows openingState.
        let openTask = Task { @MainActor in
            await appModel.openDocument(path: "/tmp/gated-long.epub")
        }
        await openGate.waitUntilEntered()
        let showsOpening = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.openingState) != nil
        }
        #expect(showsOpening)

        await openGate.release()
        await openTask.value

        let longLoaded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Paragraph 29 second sentence") == true
        }
        #expect(longLoaded)

        // Highlight chunk 59 near the end of the chapter -> text view must scroll down automatically.
        await appModel.navigate(toSection: 0, chunk: 59, highlight: true)
        let scrolledToHighlight = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            guard let tv = HostedWorkspaceHelpers.findTextViews(in: hosting).first,
                  let scrollView = tv.enclosingScrollView else {
                return false
            }
            return tv.highlightedChunkIndex == 59 && scrollView.contentView.bounds.origin.y > 0
        }
        #expect(scrolledToHighlight)

        // Open a document with zero sections -> shows emptySectionsState.
        await appModel.openDocument(path: "/tmp/empty-sections.epub")
        let showsEmptySections = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.emptySectionsState) != nil
        }
        #expect(showsEmptySections)

        await appModel.shutdown()
    }

    @Test("Backing scale change from 1x to 2x at 150% zoom triggers higher-resolution PDF render and PDF keyboard zoom works")
    func backingScaleChangeAndPDFKeyboardZoom() async throws {
        let backend = WorkspaceMockBackend()
        let playback = WorkspaceMockPlayback()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Retina Test",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Retina text."], pageNumber: 1),
                ]
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/retina.pdf")

        // Start at 1x display scale and zoom to 150% -> targetRenderScale stays clamped at 2.0.
        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel)
                .environment(\.displayScale, 1.0),
            size: NSSize(width: 960, height: 640)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let initialReady = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPageImage) != nil
                && abs(appModel.pdf.displayBackingScale - 1.0) < 0.01
        }
        #expect(initialReady)

        await appModel.setPDFZoom(1.5)
        let zoomedAt1x = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.zoomPercentage == 150 && abs(appModel.pdf.renderedScale - 2.0) < 0.01
        }
        #expect(zoomedAt1x)

        // Move to 2x Retina display scale -> backing-scale-aware viewport intent triggers scale 3.0 re-render!
        hosting.rootView = ReadingWorkspace(model: appModel)
            .environment(\.displayScale, 2.0)
        hosting.layoutSubtreeIfNeeded()
        let rerenderedFor2x = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            abs(appModel.pdf.displayBackingScale - 2.0) < 0.01
                && abs(appModel.pdf.renderedScale - 3.0) < 0.01
        }
        #expect(rerenderedFor2x)

        // Exercise focused keyboard zoom ('-' and '0') directly on the PDF page image canvas view.
        let pdfCanvas = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPageImage) as? NSView
        )
        let minusEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "-",
                charactersIgnoringModifiers: "-",
                isARepeat: false,
                keyCode: 27
            )
        )
        pdfCanvas.keyDown(with: minusEvent)
        let zoomedOutByKey = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.zoomPercentage == 125
        }
        #expect(zoomedOutByKey)

        let resetEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "0",
                charactersIgnoringModifiers: "0",
                isARepeat: false,
                keyCode: 29
            )
        )
        pdfCanvas.keyDown(with: resetEvent)
        let resetByKey = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.zoomPercentage == 100
        }
        #expect(resetByKey)

        // Shifted '+' (Shift + '=') and Command + Shift + '=' must zoom in cleanly.
        let shiftedPlusEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.shift],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "+",
                charactersIgnoringModifiers: "=",
                isARepeat: false,
                keyCode: 24
            )
        )
        pdfCanvas.keyDown(with: shiftedPlusEvent)
        let zoomedInShiftedPlus = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.zoomPercentage == 125
        }
        #expect(zoomedInShiftedPlus)

        let cmdShiftedPlusEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command, .shift],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "+",
                charactersIgnoringModifiers: "=",
                isARepeat: false,
                keyCode: 24
            )
        )
        pdfCanvas.keyDown(with: cmdShiftedPlusEvent)
        let zoomedInCmdShiftedPlus = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.zoomPercentage == 150
        }
        #expect(zoomedInCmdShiftedPlus)

        // Native keyboard scrolling (Down arrow) must advance the PDF NSScrollView clip origin.
        let pdfScrollView = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfScrollSurface) as? NSScrollView
        )
        let initialScrollY = pdfScrollView.contentView.bounds.origin.y
        let downArrowEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: String(UnicodeScalar(NSDownArrowFunctionKey)!),
                charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!),
                isARepeat: false,
                keyCode: 125
            )
        )
        pdfCanvas.keyDown(with: downArrowEvent)
        #expect(pdfScrollView.contentView.bounds.origin.y > initialScrollY)

        await appModel.shutdown()
    }

    @Test("Fit Width produces zero horizontal scrollable overflow across window resizes and expands when zoomed")
    func hostedFitWidthActualScrollableDimensionsAcrossResizes() async throws {
        let backend = WorkspaceMockBackend()
        let playback = WorkspaceMockPlayback()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Fit Width Geometry",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Page text."], pageNumber: 1),
                ]
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/fit-width.pdf")
        await appModel.setPDFViewMode(.page)
        await appModel.setPDFFitWidth(true)

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel)
                .environment(\.displayScale, 2.0),
            size: NSSize(width: 900, height: 620)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let initialReady = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfScrollSurface) is NSScrollView
        }
        #expect(initialReady)

        let scrollView = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfScrollSurface) as? NSScrollView
        )
        let documentView = try #require(scrollView.documentView)

        // Verify zero horizontal overflow across multiple resized window widths.
        var observedCanvasHeights: [CGFloat] = []
        for targetWidth in [900.0, 640.0, 440.0] {
            window.setContentSize(NSSize(width: targetWidth, height: 620))
            hosting.layoutSubtreeIfNeeded()
            let settled = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
                abs(scrollView.contentView.bounds.width - (targetWidth - 22)) < 40
                    && abs(documentView.frame.width - scrollView.contentView.bounds.width) < 0.5
            }
            #expect(settled)

            let clipSize = scrollView.contentView.bounds.size
            let docSize = documentView.frame.size
            #expect(docSize.width <= clipSize.width + 0.01)
            #expect(abs(docSize.width - clipSize.width) < 0.5)
            #expect(docSize.height >= clipSize.height)
            observedCanvasHeights.append(docSize.height)
        }

        // Shrinking window width in Fit Width must proportionally reduce vertical scrollable height.
        #expect(observedCanvasHeights[0] > observedCanvasHeights[1])
        #expect(observedCanvasHeights[1] > observedCanvasHeights[2])

        // Disabling Fit Width and zooming to 200% must exceed viewport width so horizontal scrolling works.
        await appModel.setPDFZoom(2.0)
        let zoomedWide = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            !appModel.pdf.isFitWidth && documentView.frame.width > scrollView.contentView.bounds.width + 100
        }
        #expect(zoomedWide)

        await appModel.shutdown()
    }

    @Test("Hosted PDF explicit retry after transient decode error re-prepares identical PNG bytes and succeeds")
    func hostedPDFTransientDecodeErrorThenSameDataRetrySuccess() async throws {
        let identicalPNG = try WorkspaceTestFixtures.makePNGData(width: 612, height: 792)
        let backend = WorkspaceMockBackend()
        let playback = WorkspaceMockPlayback()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Decode Retry PDF",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Page text."], pageNumber: 1),
                ]
            )
        }
        await backend.setRenderHandler { _ in
            RenderPageResult(imageData: identicalPNG)
        }

        let decodeAttempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        let transientPreparer = PDFPageImagePreparer { data in
            let attempt = decodeAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                throw ReaderError.malformedPayload(detail: "Transient off-main PNG decode failure")
            }
            return try await PDFPageImagePreparer.decodePNGOffMain(data)
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/decode-retry.pdf")

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel, imagePreparer: transientPreparer)
                .environment(\.displayScale, 2.0),
            size: NSSize(width: 960, height: 640)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let showsDecodeError = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfErrorState) != nil
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfRetryButton) != nil
        }
        #expect(showsDecodeError)
        #expect(decodeAttempts.withLock { $0 } == 1)
        #expect(appModel.pdf.renderError == nil)

        // Press Retry: worker returns identical PNG bytes, controller must re-prepare and succeed.
        let retryButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfRetryButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: retryButton))

        let recovered = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPageImage) != nil
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfErrorState) == nil
        }
        #expect(recovered)
        #expect(decodeAttempts.withLock { $0 } == 2)

        await appModel.shutdown()
    }

    @Test("Hosted OCR feedback and Retry stay scoped to originating section across navigation, auto OCR, and EPUB chapters")
    func hostedOCRScopedFeedbackNavigationAutoOCRAndEPUBTitle() async throws {
        let backend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [.macOSVision], weightsReady: true))
        let playback = WorkspaceMockPlayback()
        let pdfManualGate = WorkspaceTestGate()
        let pdfAutoGate = WorkspaceTestGate()
        let epubGate = WorkspaceTestGate()
        let phase = OSAllocatedUnfairLock<String>(initialState: "pdf-manual-fail")

        await backend.setOpenHandler { request in
            if request.path.hasSuffix(".epub") {
                return WorkspaceTestFixtures.makeDocument(
                    id: request.document,
                    path: request.path,
                    title: "Illustrated Monograph",
                    format: .epub,
                    sections: [
                        WorkspaceTestFixtures.makeSection(index: 0, title: "Prologue Figures", texts: ["Intro prose."], needsOCR: true),
                        WorkspaceTestFixtures.makeSection(index: 1, title: "Second Chapter", texts: ["Chapter two prose."], needsOCR: false),
                    ]
                )
            }
            return WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Multi-Page Scan",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: [], pageNumber: 1, needsOCR: true, ocrApplied: false),
                    WorkspaceTestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Clean text page 2."], pageNumber: 2, needsOCR: false, ocrApplied: false),
                    WorkspaceTestFixtures.makeSection(index: 2, title: "Page 3", texts: [], pageNumber: 3, needsOCR: true, ocrApplied: false),
                ]
            )
        }

        await backend.setOCRHandler { request in
            let currentPhase = phase.withLock { $0 }
            switch currentPhase {
            case "pdf-manual-fail":
                await pdfManualGate.enterAndWait()
                throw ReaderError.ocrFailed(message: "Page 1 manual OCR failure")
            case "pdf-manual-retry-succeed":
                return OCRSectionResult(
                    section: WorkspaceTestFixtures.makeSection(
                        index: request.section,
                        title: "Page \(request.section + 1)",
                        texts: ["Recovered page \(request.section + 1)."],
                        pageNumber: request.section + 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            case "pdf-auto-fail":
                if request.section == 0 {
                    await pdfAutoGate.enterAndWait()
                    throw ReaderError.ocrFailed(message: "Page 1 auto OCR failure")
                }
                return OCRSectionResult(
                    section: WorkspaceTestFixtures.makeSection(
                        index: request.section,
                        title: "Page \(request.section + 1)",
                        texts: ["Auto OCR page \(request.section + 1)."],
                        pageNumber: request.section + 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            case "epub-fail":
                await epubGate.enterAndWait()
                throw ReaderError.ocrFailed(message: "Prologue figure OCR failed")
            default:
                return OCRSectionResult(
                    section: WorkspaceTestFixtures.makeSection(
                        index: request.section,
                        title: "Recovered",
                        texts: ["Recovered text."],
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/multi-scan.pdf")

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel),
            size: NSSize(width: 980, height: 660)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        // 1. Trigger manual OCR on Page 1, navigate to Page 2 while in flight -> progress names page 1.
        let runButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRunButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: runButton))
        await pdfManualGate.waitUntilEntered()

        await appModel.navigate(toSection: 1)
        let showsPage1ProgressOnPage2 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            guard let banner = HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrStatusBanner),
                  let label = HostedWorkspaceHelpers.accessibilityLabel(of: banner) else {
                return false
            }
            return label.contains("page 1") && !label.contains("page 2")
        }
        #expect(showsPage1ProgressOnPage2)

        // Release Page 1 OCR to fail while viewing Page 2 -> Page 2 MUST NOT show OCR error or Retry!
        await pdfManualGate.release()
        let settledFailure = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            !appModel.ocr.isRecognizing && appModel.ocr.error != nil
        }
        #expect(settledFailure)
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 4)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) == nil)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) == nil)

        // Navigate back to Page 1 -> Page 1 MUST show its error banner and Retry button!
        await appModel.navigate(toSection: 0)
        let showsErrorBackOnPage1 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) != nil
        }
        #expect(showsErrorBackOnPage1)

        // Retry OCR on Page 1 -> targets section 0 and recovers cleanly.
        phase.withLock { $0 = "pdf-manual-retry-succeed" }
        let retryButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRetryButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: retryButton))
        let retriedPage1 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            appModel.document.currentSection?.ocrApplied == true && appModel.ocr.error == nil
        }
        #expect(retriedPage1)
        let requestsAfterManualRetry = await backend.ocrRequests
        #expect(requestsAfterManualRetry.last?.section == 0)

        // 2. Auto OCR: open a fresh scanned PDF with Auto OCR enabled, navigate to Page 2 while Page 1 auto OCR is running.
        phase.withLock { $0 = "pdf-auto-fail" }
        await appModel.setAutoOCRScannedPDF(true)
        await appModel.openDocument(path: "/tmp/auto-scan.pdf")
        await pdfAutoGate.waitUntilEntered()
        #expect(appModel.ocr.isRecognizing == true)
        #expect(appModel.ocr.recognizingSectionIndex == 0)

        // Navigate to non-scanned Page 2 while Page 1 auto OCR fails -> Page 2 must NOT show Page 1's error or Retry.
        await appModel.navigate(toSection: 1)
        await pdfAutoGate.release()
        let autoFailed = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            !appModel.ocr.isRecognizing && appModel.ocr.error != nil
        }
        #expect(autoFailed)
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 4)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) == nil)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) == nil)

        // Navigating back to Page 1 shows its scoped auto-OCR error + Retry.
        await appModel.navigate(toSection: 0)
        let autoErrorOnPage1 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
        }
        #expect(autoErrorOnPage1)

        // 2b. Auto OCR deferred transition: open another scanned PDF, navigate from Page 1 to scanned Page 3
        // while Page 1 auto OCR is in flight -> Page 1 fails, deferred auto OCR runs on Page 3 and succeeds cleanly.
        let deferredAutoGate = WorkspaceTestGate()
        phase.withLock { $0 = "pdf-auto-deferred" }
        await backend.setOCRHandler { request in
            let currentPhase = phase.withLock { $0 }
            if currentPhase == "pdf-auto-deferred" {
                if request.section == 0 {
                    await deferredAutoGate.enterAndWait()
                    throw ReaderError.ocrFailed(message: "Page 1 auto OCR failure before deferred Page 3")
                }
                return OCRSectionResult(
                    section: WorkspaceTestFixtures.makeSection(
                        index: request.section,
                        title: "Page \(request.section + 1)",
                        texts: ["Deferred auto OCR page \(request.section + 1)."],
                        pageNumber: request.section + 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
            if currentPhase == "epub-fail" {
                await epubGate.enterAndWait()
                throw ReaderError.ocrFailed(message: "Prologue figure OCR failed")
            }
            return OCRSectionResult(
                section: WorkspaceTestFixtures.makeSection(
                    index: request.section,
                    title: "Recovered",
                    texts: ["Recovered text."],
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }

        await appModel.openDocument(path: "/tmp/auto-scan-deferred.pdf")
        await deferredAutoGate.waitUntilEntered()
        #expect(appModel.ocr.isRecognizing == true)
        #expect(appModel.ocr.recognizingSectionIndex == 0)

        await appModel.navigate(toSection: 2)
        await deferredAutoGate.release()
        let deferredPage3Succeeded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            !appModel.ocr.isRecognizing
                && appModel.document.position.sectionIndex == 2
                && appModel.document.currentSection?.ocrApplied == true
                && HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Deferred auto OCR page 3.") == true
        }
        #expect(deferredPage3Succeeded)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) == nil)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) == nil)

        // 3. EPUB figure OCR: start on "Prologue Figures", navigate to "Second Chapter" while in flight ->
        // progress banner must display "Prologue Figures" (not "Second Chapter"), and failure must stay scoped to Chapter 0.
        phase.withLock { $0 = "epub-fail" }
        await appModel.openDocument(path: "/tmp/monograph.epub")
        let epubReady = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Intro prose.") == true
        }
        #expect(epubReady)

        let epubRunButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRunButton)
        )
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: epubRunButton))
        await epubGate.waitUntilEntered()

        await appModel.navigate(toSection: 1)
        let showsPrologueTitleOnSecondChapter = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            guard let banner = HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrStatusBanner),
                  let label = HostedWorkspaceHelpers.accessibilityLabel(of: banner) else {
                return false
            }
            return label.contains("Prologue Figures") && !label.contains("Second Chapter")
        }
        #expect(showsPrologueTitleOnSecondChapter)

        await epubGate.release()
        let epubFailed = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            !appModel.ocr.isRecognizing && appModel.ocr.error != nil
        }
        #expect(epubFailed)
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 4)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) == nil)
        #expect(HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) == nil)

        await appModel.navigate(toSection: 0)
        let epubErrorOnPrologue = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
        }
        #expect(epubErrorOnPrologue)

        await appModel.shutdown()
    }

    @Test("Split/Text preserves text view identity and selection, while Page mode, navigation, and workspace exit invalidate selection without stale-clear overwrite")
    func selectionIdentityPreservationAndInvalidationWithoutStaleOverwrite() async throws {
        let backend = WorkspaceMockBackend()
        let playback = WorkspaceMockPlayback()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Selection Lifecycle",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(
                        index: 0,
                        title: "Page 1",
                        texts: ["Alpha selection sentence.", "Beta second sentence."],
                        pageNumber: 1
                    ),
                    WorkspaceTestFixtures.makeSection(
                        index: 1,
                        title: "Page 2",
                        texts: ["Gamma chapter two sentence."],
                        pageNumber: 2
                    ),
                ]
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/selection-lifecycle.pdf")

        let selectionEvents = OSAllocatedUnfairLock<[String]>(initialState: [])
        let onSelectionChange: @MainActor @Sendable (String) -> Void = { text in
            selectionEvents.withLock { $0.append(text) }
        }

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: AnyView(
                ReadingWorkspace(model: appModel, onSelectionChange: onSelectionChange)
                    .environment(\.displayScale, 2.0)
            ),
            size: NSSize(width: 1020, height: 680)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let loaded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Alpha selection sentence.") == true
        }
        #expect(loaded)

        let textView = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
        let originalIdentity = ObjectIdentifier(textView)

        // Select "Alpha selection sentence." in Split mode.
        let alphaRange = (textView.string as NSString).range(of: "Alpha selection sentence.")
        #expect(alphaRange.location != NSNotFound)
        textView.setSelectedRange(alphaRange)
        let alphaReported = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            selectionEvents.withLock { $0.last } == "Alpha selection sentence."
        }
        #expect(alphaReported)

        // Switch Split -> Text -> Split: same ReaderPlatformTextView instance & selection preserved!
        await appModel.setPDFViewMode(.text)
        let inTextMode = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.viewMode == .text
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPane) == nil
        }
        #expect(inTextMode)
        let textViewInTextMode = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
        #expect(ObjectIdentifier(textViewInTextMode) == originalIdentity)
        #expect(selectionEvents.withLock { $0.last } == "Alpha selection sentence.")

        await appModel.setPDFViewMode(.split)
        let backToSplit = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.viewMode == .split
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPane) != nil
        }
        #expect(backToSplit)
        let textViewBackInSplit = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
        #expect(ObjectIdentifier(textViewBackInSplit) == originalIdentity)
        #expect(selectionEvents.withLock { $0.last } == "Alpha selection sentence.")

        // Capture old selection callback from Page 1 before leaving text pane to verify delayed stale clear cannot overwrite newer selection.
        let stalePage1SelectionCallback = textViewBackInSplit.actions.onSelectionChange

        // Switch Split -> Page mode: text pane unmounts and external selection MUST immediately invalidate to "".
        await appModel.setPDFViewMode(.page)
        let clearedOnPageMode = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.viewMode == .page
                && HostedWorkspaceHelpers.findTextViews(in: hosting).isEmpty
                && selectionEvents.withLock { $0.last } == ""
        }
        #expect(clearedOnPageMode)

        // Return Page -> Split and select "Beta second sentence." on the new text pane.
        await appModel.setPDFViewMode(.split)
        let restoredSplit = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Beta second sentence.") == true
        }
        #expect(restoredSplit)
        let newTextView = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
        let betaRange = (newTextView.string as NSString).range(of: "Beta second sentence.")
        newTextView.setSelectedRange(betaRange)
        let betaReported = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            selectionEvents.withLock { $0.last } == "Beta second sentence."
        }
        #expect(betaReported)

        // Simulate a delayed stale clear "" arriving from the outgoing text pane -> MUST NOT overwrite "Beta second sentence."!
        stalePage1SelectionCallback?("")
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 4)
        #expect(selectionEvents.withLock { $0.last } == "Beta second sentence.")

        // Navigate to Page 2 -> clears outgoing selection, and selecting Page 2 text survives any delayed stale clear.
        let stalePreNavCallback = newTextView.actions.onSelectionChange
        await appModel.navigate(toSection: 1)
        let clearedOnNav = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Gamma chapter two sentence.") == true
                && selectionEvents.withLock { $0.last } == ""
        }
        #expect(clearedOnNav)

        let page2TextView = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
        let gammaRange = (page2TextView.string as NSString).range(of: "Gamma chapter two sentence.")
        page2TextView.setSelectedRange(gammaRange)
        let gammaReported = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            selectionEvents.withLock { $0.last } == "Gamma chapter two sentence."
        }
        #expect(gammaReported)

        stalePreNavCallback?("")
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 4)
        #expect(selectionEvents.withLock { $0.last } == "Gamma chapter two sentence.")

        // Leaving workspace (unmounting ReadingWorkspace) must immediately invalidate external selection to "".
        hosting.rootView = AnyView(EmptyView())
        hosting.layoutSubtreeIfNeeded()
        let clearedOnWorkspaceExit = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            selectionEvents.withLock { $0.last } == ""
        }
        #expect(clearedOnWorkspaceExit)

        await appModel.shutdown()
    }

    @Test("Stale deferred read-from, read-selection, and bookmark callbacks are rejected after navigation, OCR replacement, and document switch")
    func staleTextActionCallbacksRejectedAcrossNavigationOCRAndDocumentSwitch() async throws {
        let backend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [.macOSVision], weightsReady: true))
        let playback = WorkspaceMockPlayback()

        await backend.setOpenHandler { request in
            if request.path.contains("doc2") {
                return WorkspaceTestFixtures.makeDocument(
                    id: request.document,
                    path: request.path,
                    title: "Second Document",
                    format: .epub,
                    sections: [
                        WorkspaceTestFixtures.makeSection(index: 0, title: "Doc 2 Ch 1", texts: ["Document two text."]),
                    ]
                )
            }
            return WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Race Test Book",
                format: .epub,
                sections: [
                    WorkspaceTestFixtures.makeSection(
                        index: 0,
                        title: "Chapter 1",
                        texts: ["Original chapter one sentence."],
                        needsOCR: true
                    ),
                    WorkspaceTestFixtures.makeSection(
                        index: 1,
                        title: "Chapter 2",
                        texts: ["Original chapter two sentence."]
                    ),
                ]
            )
        }
        await backend.setOCRHandler { request in
            OCRSectionResult(
                section: WorkspaceTestFixtures.makeSection(
                    index: request.section,
                    title: "Chapter 1",
                    texts: ["Original chapter one sentence.", "New OCR figure sentence."],
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/doc1.epub")

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let loaded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Original chapter one sentence.") == true
        }
        #expect(loaded)

        let textView = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
        let staleChapter0Actions = textView.actions

        // 1. Navigate to Chapter 2, then fire stale Chapter 1 callbacks -> all 3 must be rejected!
        await appModel.navigate(toSection: 1)
        let onChapter2 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Original chapter two sentence.") == true
        }
        #expect(onChapter2)

        staleChapter0Actions.onReadFromChunk(0)
        staleChapter0Actions.onReadSelectedText("Stale chapter one excerpt")
        staleChapter0Actions.onBookmarkChunk(0)
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 6)
        try await Task.sleep(for: .milliseconds(50))

        #expect(await playback.playedRequests.isEmpty)
        #expect(await backend.chunkSelectionRequests.isEmpty)
        #expect(await backend.addBookmarkRequests.isEmpty)
        #expect(appModel.library.bookmarks.isEmpty)

        // 2. Return to Chapter 1, run OCR (replacing section 0 content), then fire pre-OCR Chapter 1 callbacks -> all 3 rejected!
        await appModel.navigate(toSection: 0)
        let backOnCh1 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Original chapter one sentence.") == true
        }
        #expect(backOnCh1)

        await appModel.runOCR()
        let ocrReplaced = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            appModel.document.currentSection?.ocrApplied == true
                && HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("New OCR figure sentence.") == true
        }
        #expect(ocrReplaced)

        staleChapter0Actions.onReadFromChunk(0)
        staleChapter0Actions.onReadSelectedText("Stale pre-OCR excerpt")
        staleChapter0Actions.onBookmarkChunk(0)
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 6)
        try await Task.sleep(for: .milliseconds(50))

        #expect(await playback.playedRequests.isEmpty)
        #expect(await backend.chunkSelectionRequests.isEmpty)
        #expect(await backend.addBookmarkRequests.isEmpty)

        // 3. Capture post-OCR actions on Doc 1, switch to Doc 2 -> stale Doc 1 callbacks rejected!
        let staleDoc1Actions = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first).actions
        await appModel.openDocument(path: "/tmp/doc2.epub")
        let doc2Ready = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Document two text.") == true
        }
        #expect(doc2Ready)

        staleDoc1Actions.onReadFromChunk(0)
        staleDoc1Actions.onReadSelectedText("Stale doc 1 excerpt")
        staleDoc1Actions.onBookmarkChunk(0)
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 6)
        try await Task.sleep(for: .milliseconds(50))

        #expect(await playback.playedRequests.isEmpty)
        #expect(await backend.chunkSelectionRequests.isEmpty)
        #expect(await backend.addBookmarkRequests.isEmpty)

        await appModel.shutdown()
    }

    @Test("Leaving PDF pane releases bitmap and obsolete decode error, and narrow accessibility toolbars remain usable")
    func leavingPDFPaneReleasesErrorAndNarrowAccessibilityToolbarRemainsUsable() async throws {
        let identicalPNG = try WorkspaceTestFixtures.makePNGData(width: 612, height: 792)
        let backend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [], weightsReady: true))
        let playback = WorkspaceMockPlayback()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Narrow Accessibility Manual With A Very Long Section Header Title",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(
                        index: 0,
                        title: "Page 1 Scanned Appendix",
                        texts: ["Accessible PDF text."],
                        pageNumber: 1,
                        needsOCR: true
                    ),
                ]
            )
        }
        await backend.setRenderHandler { _ in
            RenderPageResult(imageData: identicalPNG)
        }

        let decodeAttempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        let preparer = PDFPageImagePreparer { data in
            let attempt = decodeAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                throw ReaderError.malformedPayload(detail: "Initial transient decode error")
            }
            return try await PDFPageImagePreparer.decodePNGOffMain(data)
        }

        let appModel = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/narrow-a11y.pdf")

        let accessibilityStyle = ReaderThemeStyle(
            theme: .light,
            fontSize: 18,
            accessibility: ReaderAccessibilityPreferences(
                contrast: .increased,
                reduceMotion: true,
                differentiateWithoutColor: true,
                dynamicTypeSize: .accessibility3,
                legibilityWeight: .bold
            )
        )

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel, imagePreparer: preparer)
                .readerThemeStyle(accessibilityStyle)
                .environment(\.displayScale, 2.0),
            size: NSSize(width: 560, height: 640)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        // First render fails decode transiently -> shows error state.
        let showsInitialError = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfErrorState) != nil
        }
        #expect(showsInitialError)

        // Leaving PDF pane (.split -> .text) releases obsolete decode error & dispatch state;
        // returning (.text -> .page) re-prepares cleanly and succeeds!
        await appModel.setPDFViewMode(.text)
        let leftPDFPane = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPane) == nil
        }
        #expect(leftPDFPane)

        await appModel.setPDFViewMode(.page)
        let reloadedCleanly = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfPageImage) != nil
                && HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfErrorState) == nil
        }
        #expect(reloadedCleanly)
        #expect(decodeAttempts.withLock { $0 } == 2)

        // Resize to genuine narrow accessibility width (310pt) -> container must NOT clamp to 467pt!
        window.setContentSize(NSSize(width: 310, height: 760))
        hosting.layoutSubtreeIfNeeded()
        let reached310 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            abs(window.contentLayoutRect.width - 310.0) < 1.0
                && abs(hosting.bounds.width - 310.0) < 1.0
        }
        #expect(reached310)
        #expect(abs(window.contentLayoutRect.width - 310.0) < 1.0)
        #expect(abs(hosting.bounds.width - 310.0) < 1.0)
        HostedWorkspaceHelpers.spinMainRunLoop(cycles: 5)

        let sectionHeader = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.sectionHeaderBar)
        )
        let sectionTitle = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.sectionTitle)
        )
        let sectionProgress = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.sectionProgress)
        )
        let modePicker = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfModePicker)
        )
        let autoToggle = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrAutoToggle)
        )
        let ocrRun = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRunButton)
        )
        let availabilityBadge = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrAvailabilityBadge)
        )
        let ocrStatusBanner = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrStatusBanner)
        )
        let pdfToolbar = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfToolbar)
        )
        let zoomOut = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfZoomOutButton)
        )
        let zoomLabel = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfZoomLabel)
        )
        let zoomIn = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfZoomInButton)
        )
        let fitWidth = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.pdfFitWidthButton)
        )

        // Assert ALL visible controls in both WorkspaceSectionHeaderBar and PDFToolbarView fit strictly
        // within [hostBounds.minX, hostBounds.maxX] with zero horizontal overflow or clipping.
        let hostScreenFrame = window.convertToScreen(hosting.frame)
        let allControls: [(String, AnyObject)] = [
            ("sectionHeader", sectionHeader),
            ("sectionTitle", sectionTitle),
            ("sectionProgress", sectionProgress),
            ("modePicker", modePicker),
            ("autoToggle", autoToggle),
            ("ocrRun", ocrRun),
            ("availabilityBadge", availabilityBadge),
            ("ocrStatusBanner", ocrStatusBanner),
            ("pdfToolbar", pdfToolbar),
            ("zoomOut", zoomOut),
            ("zoomLabel", zoomLabel),
            ("zoomIn", zoomIn),
            ("fitWidth", fitWidth),
        ]
        for (name, control) in allControls {
            let frame = try #require(control.accessibilityFrame?(), "Missing accessibilityFrame for \(name)")
            #expect(frame.width > 0, "Expected non-zero width for \(name)")
            #expect(frame.minX >= hostScreenFrame.minX - 1.5, "\(name) overflowed left edge: \(frame.minX) < \(hostScreenFrame.minX)")
            #expect(frame.maxX <= hostScreenFrame.maxX + 1.5, "\(name) overflowed right edge: \(frame.maxX) > \(hostScreenFrame.maxX)")
        }

        // Verify PDFToolbarView's narrow vertical fallback tier was actually exercised (Fit Width stacked below Zoom row).
        let zoomInFrame = try #require(zoomIn.accessibilityFrame?())
        let fitWidthFrame = try #require(fitWidth.accessibilityFrame?())
        #expect(fitWidthFrame.maxY <= zoomInFrame.minY + 1.5)

        // Verify WorkspaceSectionHeaderBar's narrow fallback stacked Auto OCR and Run OCR vertically.
        let autoToggleFrame = try #require(autoToggle.accessibilityFrame?())
        let ocrRunFrame = try #require(ocrRun.accessibilityFrame?())
        #expect(ocrRunFrame.maxY <= autoToggleFrame.minY + 1.5)

        // Verify controls remain interactive at 310pt under .accessibility3 bold typography.
        #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(modePicker) == true)
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: autoToggle))
        let autoToggled = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.preferences.autoOCRScannedPDF == true
        }
        #expect(autoToggled)

        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: fitWidth))
        let fitToggled = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.isFitWidth == true
        }
        #expect(fitToggled)

        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: zoomIn))
        let zoomedInNarrow = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            appModel.pdf.zoomPercentage == 125
        }
        #expect(zoomedInNarrow)

        await appModel.shutdown()
    }

    @Test("Pre-mount synchronous and automatic OCR failures display scoped banners and survive disappear/reappear cycles")
    func preMountOCRFailuresAndDisappearReappearPreservation() async throws {
        // 1. Pre-mount synchronous AppModel.runOCR() failure when no OCR engine is available.
        let unavailableBackend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [], weightsReady: true))
        await unavailableBackend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Pre-Mount Sync Failure PDF",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: [], pageNumber: 1, needsOCR: true),
                    WorkspaceTestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Readable page two."], pageNumber: 2, needsOCR: false),
                ]
            )
        }

        let syncModel = AppModel(services: ReaderServices(backend: unavailableBackend, playback: WorkspaceMockPlayback()))
        await syncModel.bootstrap()
        await syncModel.openDocument(path: "/tmp/pre-mount-sync-fail.pdf")

        // Trigger synchronous failure BEFORE ReadingWorkspace mounts (e.g., via menu command).
        await syncModel.runOCR()
        #expect(syncModel.ocr.error == .ocrUnavailable)
        #expect(syncModel.ocr.failedDocumentID == syncModel.document.activeDocument?.id)
        #expect(syncModel.ocr.failedSectionIndex == 0)

        let (syncWindow, syncHosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: AnyView(ReadingWorkspace(model: syncModel)),
            size: NSSize(width: 960, height: 640)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(syncWindow) }

        // Failed section 0 displays error banner and scoped (disabled) Retry button immediately on mount.
        let syncBannerOnPage1 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: syncHosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
                && HostedWorkspaceHelpers.findElement(in: syncHosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) != nil
        }
        #expect(syncBannerOnPage1)
        let syncRetry = try #require(
            HostedWorkspaceHelpers.findElement(in: syncHosting, identifier: WorkspaceAccessibilityID.ocrRetryButton)
        )
        #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(syncRetry) == false)

        // Non-failed section 1 hides the error banner and Retry button.
        await syncModel.navigate(toSection: 1)
        let syncHiddenOnPage2 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: syncHosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) == nil
                && HostedWorkspaceHelpers.findElement(in: syncHosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) == nil
        }
        #expect(syncHiddenOnPage2)

        await syncModel.navigate(toSection: 0)
        let syncBackOnPage1 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: syncHosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
        }
        #expect(syncBackOnPage1)
        await syncModel.shutdown()

        // 2. Pre-mount failed automatic OCR + unmount/disappear -> remount/reappear + scoped Retry dispatch.
        let autoFailBackend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [.macOSVision], weightsReady: true))
        let ocrAttempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        await autoFailBackend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Pre-Mount Auto OCR PDF",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: [], pageNumber: 1, needsOCR: true),
                    WorkspaceTestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Page two prose."], pageNumber: 2, needsOCR: false),
                ]
            )
        }
        await autoFailBackend.setOCRHandler { request in
            let attempt = ocrAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                throw ReaderError.ocrFailed(message: "Pre-mount auto OCR failure")
            }
            return OCRSectionResult(
                section: WorkspaceTestFixtures.makeSection(
                    index: request.section,
                    title: "Page \(request.section + 1)",
                    texts: ["Recovered after remount retry."],
                    pageNumber: request.section + 1,
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }

        let autoModel = AppModel(services: ReaderServices(backend: autoFailBackend, playback: WorkspaceMockPlayback()))
        await autoModel.bootstrap()
        await autoModel.setAutoOCRScannedPDF(true)
        await autoModel.openDocument(path: "/tmp/pre-mount-auto.pdf")

        // Wait for automatic OCR to fail completely BEFORE ReadingWorkspace mounts.
        let preMountAutoFailed = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            !autoModel.ocr.isRecognizing && autoModel.ocr.error != nil
        }
        #expect(preMountAutoFailed)
        #expect(autoModel.ocr.failedDocumentID == autoModel.document.activeDocument?.id)
        #expect(autoModel.ocr.failedSectionIndex == 0)

        let (autoWindow, autoHosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: AnyView(ReadingWorkspace(model: autoModel)),
            size: NSSize(width: 960, height: 640)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(autoWindow) }

        // Mounting displays error banner + enabled Retry on section 0.
        let autoBannerMounted = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
                && HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) != nil
        }
        #expect(autoBannerMounted)

        // Section 1 hides the error banner.
        await autoModel.navigate(toSection: 1)
        let autoHiddenOnPage2 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) == nil
                && HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) == nil
        }
        #expect(autoHiddenOnPage2)

        await autoModel.navigate(toSection: 0)
        let autoRestoredOnPage1 = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
        }
        #expect(autoRestoredOnPage1)

        // Unmount/disappear ReadingWorkspace completely, then remount/reappear it.
        autoHosting.rootView = AnyView(EmptyView())
        autoHosting.layoutSubtreeIfNeeded()
        let unmounted = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.root) == nil
        }
        #expect(unmounted)

        autoHosting.rootView = AnyView(ReadingWorkspace(model: autoModel))
        autoHosting.layoutSubtreeIfNeeded()
        let preservedAfterRemount = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) != nil
                && HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrRetryButton) != nil
        }
        #expect(preservedAfterRemount)

        // Scoped Retry after remount dispatches OCR for section 0, recovers content, and clears the error banner.
        let retryAfterRemount = try #require(
            HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrRetryButton)
        )
        #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(retryAfterRemount) == true)
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: retryAfterRemount))

        let recoveredAfterRemount = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
            autoModel.document.currentSection?.ocrApplied == true
                && autoModel.ocr.error == nil
                && HostedWorkspaceHelpers.findElement(in: autoHosting, identifier: WorkspaceAccessibilityID.ocrErrorBanner) == nil
                && HostedWorkspaceHelpers.findTextViews(in: autoHosting).first?.string.contains("Recovered after remount retry.") == true
        }
        #expect(recoveredAfterRemount)
        let recordedRequests = await autoFailBackend.ocrRequests
        #expect(recordedRequests.last?.section == 0)

        await autoModel.shutdown()
    }
}
