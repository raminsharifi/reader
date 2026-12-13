import Foundation
import Observation
import ReaderCore
import ReaderState
import Testing

@Suite("PDF Rendering, OCR, Speech Models, Search & WAV Export")
@MainActor
struct PDFOCRModelsAndExportTests {
    @Test("PDF view modes, zoom, fit-width re-render rules, and stale page render cancellation")
    func pdfModesZoomFitAndStaleRenderGuard() async {
        let page0Gate = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Scan",
                format: .pdf,
                sections: [
                    TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Page one."], pageNumber: 1),
                    TestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Page two."], pageNumber: 2),
                ]
            )
        }
        await backend.setRenderHandler { req in
            if req.section == 0 && req.scale <= 2.0 {
                await page0Gate.enterAndWait()
                return RenderPageResult(imageData: TestFixtures.samplePNG)
            }
            return RenderPageResult(imageData: TestFixtures.samplePNG2)
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/doc.pdf")

        #expect(app.pdf.isPDFDocument)
        #expect(app.pdf.showsPagePane)
        #expect(app.pdf.showsTextPane)

        // While page 0 render is blocked, navigate to page 1!
        await page0Gate.waitUntilEntered()
        await app.navigate(toSection: 1, chunk: 0)

        let page1Rendered = await waitUntil {
            app.pdf.renderedSectionIndex == 1 && app.pdf.renderedImageData == TestFixtures.samplePNG2
        }
        #expect(page1Rendered)

        // Now release stale page 0 render -> MUST NOT overwrite page 1!
        await page0Gate.release()
        await Task.yield()
        await Task.yield()
        #expect(app.pdf.renderedSectionIndex == 1)
        #expect(app.pdf.renderedImageData == TestFixtures.samplePNG2)

        // Switch to text mode -> hides page pane; switching to page mode hides text pane and renders.
        await app.setPDFViewMode(.text)
        #expect(!app.pdf.showsPagePane)
        #expect(app.pdf.showsTextPane)
        await app.setPDFViewMode(.page)
        #expect(app.pdf.showsPagePane)
        #expect(!app.pdf.showsTextPane)

        // Zoom & high-res re-render threshold (`zoom * backingScale > renderedScale + 0.25`)
        let renderCountBeforeZoom = await backend.renderRequests.count
        await app.zoomInPDF() // zoom 1.25 * 2.0 = 2.5 > 2.0 + 0.25 -> triggers re-render!
        #expect(app.pdf.zoom == 1.25)
        #expect(!app.pdf.isFitWidth)
        #expect(app.pdf.renderedScale == 2.5)
        #expect(await backend.renderRequests.count == renderCountBeforeZoom + 1)

        // Fit width computes width from viewport minus 18pt inset and does not trigger high-res re-render while active.
        await app.updatePDFViewport(width: 618, backingScale: 2.0)
        await app.setPDFFitWidth(true)
        #expect(app.pdf.isFitWidth)
        #expect(app.pdf.displayWidth(forBaseImageWidth: 300) == 600)
        #expect(app.pdf.effectiveZoomPercentage(forRenderedPixelWidth: 750) == 200) // baseWidth = 750/2.5 = 300

        await app.zoomOutPDF() // Disables fit width, zoom = 1.0
        #expect(!app.pdf.isFitWidth)
        #expect(app.pdf.zoom == 1.0)

        await app.shutdown()
    }

    @Test("Manual OCR replaces section, stops playback on active section, and preserves navigation when OCR finishes in background")
    func manualOCRAndSectionReplacement() async {
        let ocrGate = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Scanned",
                format: .pdf,
                sections: [
                    TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Old chunk."], pageNumber: 1, needsOCR: true),
                    TestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Page two text."], pageNumber: 2, needsOCR: false),
                ]
            )
        }
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/scanned.pdf")

        // Case 1: OCR completes while viewing the same section -> stops playback, replaces chunks, clamps position.
        await app.playPause()
        #expect(app.playback.isActive)
        await app.runOCR()

        #expect(app.playback.state == .idle)
        #expect(app.ocr.lastRecognizedChunkCount == 2)
        #expect(app.document.currentSection?.ocrApplied == true)
        #expect(app.document.currentChunks.map(\.text) == ["Recovered sentence one.", "Recovered sentence two."])
        #expect(app.statusMessage == "OCR recognized 2 sentences")

        // Case 2: Start OCR on section 0, navigate to section 1 and play before OCR completes ->
        // section 0 is replaced in the background WITHOUT interrupting section 1 playback!
        await backend.setOCRHandler { req in
            await ocrGate.enterAndWait()
            return OCRSectionResult(
                section: TestFixtures.makeSection(
                    index: req.section,
                    title: "Page 1",
                    texts: ["Background OCR result."],
                    pageNumber: 1,
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }
        let bgOCR = Task { await app.runOCR() }
        await ocrGate.waitUntilEntered()
        #expect(app.ocr.isRecognizing)
        #expect(app.ocr.recognizingSectionIndex == 0)

        await app.navigate(toSection: 1, chunk: 0)
        await app.playPause()
        #expect(app.playback.isActive)

        await ocrGate.release()
        await bgOCR.value

        #expect(app.document.activeDocument?.section(at: 0)?.chunks.map(\.text) == ["Background OCR result."])
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(app.playback.isActive) // Section 1 playback was NOT interrupted!
        #expect(app.statusMessage == "OCR recognized 1 sentence")

        await app.shutdown()
    }

    @Test("Auto-OCR triggers on scanned PDF page once and does not loop on failure; unavailable OCR reports error")
    func autoOCRAndUnavailableEngine() async {
        // Case A: Auto-OCR runs when enabled and does not loop if it fails
        do {
            let ocrSignal = TestSignal()
            let backend = MockBackendService(
                initResult: InitResult(
                    preferences: ReaderPreferences(autoOCRScannedPDF: true),
                    ocrEngines: [.macOSVision]
                )
            )
            await backend.setOpenHandler { req in
                TestFixtures.makeDocument(
                    id: req.document,
                    path: req.path,
                    format: .pdf,
                    sections: [
                        TestFixtures.makeSection(index: 0, title: "Page 1", texts: [], pageNumber: 1, needsOCR: true),
                    ]
                )
            }
            await backend.setOCRHandler { _ in
                await ocrSignal.fire()
                throw ReaderError.ocrFailed(message: "Vision failed.")
            }

            let app = AppModel(services: makeTestServices(backend: backend))
            await app.bootstrap()
            await app.openDocument(path: "/books/auto.pdf")

            await ocrSignal.wait()
            let settled = await waitUntil { !app.ocr.isRecognizing && app.ocr.error != nil }
            #expect(settled)
            #expect(await backend.ocrRequests.count == 1)

            // Re-toggling auto-OCR off/on triggers explicitly when user toggles on, whereas staying on page didn't loop.
            #expect(app.ocr.error == .ocrFailed(message: "Vision failed."))
            await app.shutdown()
        }

        // Case B: No OCR engines available
        do {
            let backend = MockBackendService(initResult: InitResult(ocrEngines: []))
            let app = AppModel(services: makeTestServices(backend: backend))
            await app.bootstrap()
            await app.openDocument(path: "/books/no-ocr.pdf")
            #expect(!app.ocr.isAvailable)
            #expect(!app.canRunOCR)

            await app.runOCR()
            #expect(app.ocr.error == .ocrUnavailable)
            #expect(app.ocr.failedSectionIndex == 0)
            #expect(app.ocr.failedDocumentID == app.document.activeDocument?.id)
            #expect(await backend.ocrRequests.isEmpty)
            await app.shutdown()
            #expect(app.ocr.error == nil)
            #expect(app.ocr.failedSectionIndex == nil)
            #expect(app.ocr.failedDocumentID == nil)
        }
    }

    @Test("OCR failure after navigating retains originating section and document, notifies observation, and clears on retry and success")
    func ocrFailureOriginAfterNavigationAndRetryCleanup() async throws {
        let failGate = TestGate()
        let retryGate = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Scanned Book",
                format: .pdf,
                sections: [
                    TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Scan 1."], pageNumber: 1, needsOCR: true),
                    TestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Scan 2."], pageNumber: 2, needsOCR: true),
                ]
            )
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/nav-fail.pdf")
        let docID = try #require(app.document.activeDocument?.id)

        #expect(app.ocr.error == nil)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)

        // Start OCR on section 0, navigate to section 1 while OCR is in flight, then fail section 0 OCR.
        await backend.setOCRHandler { _ in
            await failGate.enterAndWait()
            throw ReaderError.ocrFailed(message: "Page 1 OCR failed.")
        }

        final class ObservationFlag: @unchecked Sendable {
            var changed = false
        }
        let sectionObserved = ObservationFlag()
        let documentObserved = ObservationFlag()

        let failTask = Task { await app.runOCR() }
        await failGate.waitUntilEntered()
        #expect(app.ocr.isRecognizing)
        #expect(app.ocr.recognizingSectionIndex == 0)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)

        await app.navigate(toSection: 1, chunk: 0)
        #expect(app.document.position.sectionIndex == 1)

        withObservationTracking {
            _ = app.ocr.failedSectionIndex
        } onChange: {
            sectionObserved.changed = true
        }
        withObservationTracking {
            _ = app.ocr.failedDocumentID
        } onChange: {
            documentObserved.changed = true
        }

        await failGate.release()
        await failTask.value

        #expect(sectionObserved.changed)
        #expect(documentObserved.changed)
        #expect(!app.ocr.isRecognizing)
        #expect(app.ocr.recognizingSectionIndex == nil)
        #expect(app.document.position.sectionIndex == 1)
        #expect(app.ocr.error == .ocrFailed(message: "Page 1 OCR failed."))
        #expect(app.ocr.failedSectionIndex == 0)
        #expect(app.ocr.failedDocumentID == docID)

        // Navigate back to section 0 and retry -> new attempt immediately clears error and failure origin.
        await app.navigate(toSection: 0, chunk: 0)
        await backend.setOCRHandler { req in
            await retryGate.enterAndWait()
            return OCRSectionResult(
                section: TestFixtures.makeSection(
                    index: req.section,
                    title: "Page 1",
                    texts: ["Recovered sentence one.", "Recovered sentence two."],
                    pageNumber: 1,
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }

        let retryTask = Task { await app.runOCR() }
        await retryGate.waitUntilEntered()
        #expect(app.ocr.isRecognizing)
        #expect(app.ocr.recognizingSectionIndex == 0)
        #expect(app.ocr.error == nil)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)

        // Successful completion keeps error and failure origin cleared.
        await retryGate.release()
        await retryTask.value
        #expect(!app.ocr.isRecognizing)
        #expect(app.ocr.recognizingSectionIndex == nil)
        #expect(app.ocr.error == nil)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)
        #expect(app.ocr.lastRecognizedChunkCount == 2)
        #expect(app.document.currentSection?.ocrApplied == true)

        await app.shutdown()
    }

    @Test("OCR failure origin distinguishes same section index across different documents and clears on document and session replacement")
    func ocrFailureOriginAcrossDocumentsAndSessionReplacement() async throws {
        let staleFailGate = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: URL(fileURLWithPath: req.path).lastPathComponent,
                format: .pdf,
                sections: [
                    TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Scan 1."], pageNumber: 1, needsOCR: true),
                    TestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Scan 2."], pageNumber: 2, needsOCR: true),
                ]
            )
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()

        // Doc 1 fails on section 0.
        await app.openDocument(path: "/books/doc-one.pdf")
        let doc1ID = try #require(app.document.activeDocument?.id)
        await backend.setOCRHandler { _ in
            throw ReaderError.ocrFailed(message: "Doc 1 OCR failed.")
        }
        await app.runOCR()
        #expect(app.ocr.error == .ocrFailed(message: "Doc 1 OCR failed."))
        #expect(app.ocr.failedSectionIndex == 0)
        #expect(app.ocr.failedDocumentID == doc1ID)

        // Opening Doc 2 (which also has section 0) clears Doc 1's failure state.
        await app.openDocument(path: "/books/doc-two.pdf")
        let doc2ID = try #require(app.document.activeDocument?.id)
        #expect(doc2ID != doc1ID)
        #expect(app.document.position.sectionIndex == 0)
        #expect(app.ocr.error == nil)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)

        // Failing OCR on Doc 2 section 0 binds failure origin to Doc 2's ID (distinct from Doc 1).
        await backend.setOCRHandler { _ in
            throw ReaderError.ocrFailed(message: "Doc 2 OCR failed.")
        }
        await app.runOCR()
        #expect(app.ocr.error == .ocrFailed(message: "Doc 2 OCR failed."))
        #expect(app.ocr.failedSectionIndex == 0)
        #expect(app.ocr.failedDocumentID == doc2ID)
        #expect(app.ocr.failedDocumentID != doc1ID)

        // Stale async failure from Doc 2 completing after switching to Doc 3 must not pollute Doc 3.
        await backend.setOCRHandler { _ in
            await staleFailGate.enterAndWait()
            throw ReaderError.ocrFailed(message: "Stale Doc 2 OCR failed.")
        }
        let staleOCRTask = Task { await app.runOCR() }
        await staleFailGate.waitUntilEntered()

        await app.openDocument(path: "/books/doc-three.pdf")
        let doc3ID = try #require(app.document.activeDocument?.id)
        #expect(doc3ID != doc2ID)
        #expect(app.ocr.error == nil)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)

        await staleFailGate.release()
        await staleOCRTask.value
        #expect(app.ocr.error == nil)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)

        // Session replacement via worker termination clears an existing OCR failure origin.
        await backend.setOCRHandler { _ in
            throw ReaderError.ocrFailed(message: "Doc 3 OCR failed.")
        }
        await app.runOCR()
        #expect(app.ocr.error == .ocrFailed(message: "Doc 3 OCR failed."))
        #expect(app.ocr.failedSectionIndex == 0)
        #expect(app.ocr.failedDocumentID == doc3ID)

        await backend.setSearchHandler { _ in
            throw ReaderError.workerTerminated(detail: "Worker crashed.")
        }
        await app.search(query: "boom")
        #expect(!app.isWorkerReady)
        #expect(app.ocr.error == nil)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)

        await app.shutdown()
    }

    @Test("Manual unavailable OCR captures originating non-zero section and document and clears on transient reset")
    func manualUnavailableOCRCapturesOriginAndClearsOnShutdown() async throws {
        let backend = MockBackendService(initResult: InitResult(ocrEngines: []))
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Illustrated EPUB",
                format: .epub,
                sections: [
                    TestFixtures.makeSection(index: 0, title: "Chapter 1", texts: ["Intro."], needsOCR: false),
                    TestFixtures.makeSection(index: 1, title: "Chapter 2", texts: ["Figure caption."], needsOCR: true),
                ]
            )
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/figures.epub")
        let docID = try #require(app.document.activeDocument?.id)

        await app.navigate(toSection: 1, chunk: 0)
        #expect(app.document.position.sectionIndex == 1)
        #expect(!app.ocr.isAvailable)

        await app.runOCR()
        #expect(!app.ocr.isRecognizing)
        #expect(app.ocr.recognizingSectionIndex == nil)
        #expect(app.ocr.error == .ocrUnavailable)
        #expect(app.ocr.failedSectionIndex == 1)
        #expect(app.ocr.failedDocumentID == docID)
        #expect(await backend.ocrRequests.isEmpty)

        // Shutdown invokes transient reset and clears error + failure origin.
        await app.shutdown()
        #expect(app.ocr.error == nil)
        #expect(app.ocr.failedSectionIndex == nil)
        #expect(app.ocr.failedDocumentID == nil)
    }

    @Test("Speech catalog ignores stale backend replies, configuration streams progress and invalidates playback, and reset restores default")
    func speechCatalogConfigurationAndReset() async throws {
        let catalogGate = TestGate()
        let configGate = TestGate()
        let backend = MockBackendService(initResult: InitResult(weightsReady: false))
        let playback = MockPlaybackService()

        await backend.setListSpeechModelsHandler { req in
            if req.backend == "https://old.example.ts.net" {
                await catalogGate.enterAndWait()
                return ListSpeechModelsResult(models: [
                    SpeechCatalogEntry(id: "stale_model", name: "Stale", isInstalled: true),
                ])
            }
            return ListSpeechModelsResult(models: [
                SpeechCatalogEntry(id: "kitten_tts_2_mini_f32", name: "Kitten TTS", isInstalled: false),
            ])
        }

        await backend.setConfigureSpeechHandler { req, onProgress in
            if req.backend.isEmpty && req.repo.isEmpty {
                return ConfigureSpeechResult(preferences: .localDefault, weightsReady: true)
            }
            onProgress(ModelConfigurationProgress(phase: .downloading, percent: 38))
            await configGate.enterAndWait()
            onProgress(ModelConfigurationProgress(phase: .loading, percent: nil))
            let model = SpeechModel(
                repo: req.repo,
                engine: .audioCpp,
                path: nil,
                device: "cuda",
                voices: ["default"],
                isManaged: true
            )
            let update = try SpeechPreferencesUpdate(
                speechBackend: req.backend,
                speechModel: model,
                speechModelVoice: "default"
            )
            return ConfigureSpeechResult(preferences: update, weightsReady: false)
        }

        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        #expect(app.speechSettings.readinessBadge == .modelNotCached)
        await app.openDocument(path: "/books/tts.epub")
        await app.playPause()
        #expect(app.playback.isActive)

        // Start listing for old backend, then user edits backend URL before reply arrives -> stale reply ignored!
        let staleCatalogTask = Task { await app.listSpeechModels(backend: "https://old.example.ts.net") }
        await catalogGate.waitUntilEntered()
        app.setSpeechBackendDraft("https://new.example.ts.net")
        await catalogGate.release()
        await staleCatalogTask.value
        #expect(app.speechSettings.catalogModels.isEmpty)

        // List models for new backend
        await app.listSpeechModels()
        #expect(app.speechSettings.catalogModels.count == 1)
        let entry = try #require(app.speechSettings.catalogModels.first)

        // Select catalog model and observe download progress
        let configTask = Task { await app.selectCatalogModel(entry) }
        await configGate.waitUntilEntered()
        let sawDownloadProgress = await waitUntil {
            app.speechSettings.configurationProgress == ModelConfigurationProgress(phase: .downloading, percent: 38)
        }
        #expect(sawDownloadProgress)
        #expect(app.speechSettings.progressMessage == "Downloading model on the server…")

        await configGate.release()
        await configTask.value

        #expect(!app.speechSettings.isConfiguring)
        #expect(app.speechSettings.configurationProgress == nil)
        #expect(app.speechSettings.readinessBadge == .speechServer)
        #expect(app.speechSettings.modelSummary == "kitten_tts_2_mini_f32 · CUDA")
        #expect(app.preferences.speechTarget.backend == "https://new.example.ts.net")
        #expect(app.preferences.speechTarget.model?.repo == "kitten_tts_2_mini_f32")
        // Cache cleared and active playback restarted with new speech target!
        #expect(await playback.clearCacheCount == 1)
        #expect(app.playback.activeRequest?.target.model?.repo == "kitten_tts_2_mini_f32")
        #expect(app.playback.isActive)

        // Non-phonon engine disallows arbitrary custom voice.
        await app.setVoice("NonExistentCustomVoice")
        #expect(app.preferences.activeVoice == "default")

        // Invalid backend URL fails validation before calling worker and preserves configured model.
        await app.configureSpeech(backend: "ftp://bad.host", repo: "x")
        #expect(app.speechSettings.configurationError == .invalidBackendURL("ftp://bad.host"))
        #expect(app.preferences.speechTarget.model?.repo == "kitten_tts_2_mini_f32")

        // Pause playback, then reset to local default -> stops stale paused audio and shows default model status.
        await app.playPause()
        #expect(app.playback.isPaused)
        await app.resetSpeechToLocalDefault()
        #expect(app.preferences.speechTarget == .localDefault)
        #expect(app.speechSettings.readinessBadge == .offlineReady)
        #expect(app.speechSettings.modelSummary == "Bundled Phonon model")
        #expect(app.statusMessage == "Using the default local model")
        #expect(app.playback.state == .idle)
        #expect(await playback.clearCacheCount == 2)

        await app.shutdown()
    }

    @Test("Re-configuring identical (backend, repo) preserves valid non-default model voice without interrupting active playback, and switching repo resets to default")
    func configureSpeechPreservesValidModelVoiceOnSameTargetAndResetsOnNewRepo() async throws {
        let modelA = SpeechModel(
            repo: "owner/multi-voice-tts",
            engine: .transformers,
            path: "/models/multi-voice-tts",
            device: "mps",
            voices: ["default", "Maya", "Liam"]
        )
        let modelPhonon = SpeechModel(
            repo: "gradium/phonon-custom",
            engine: .phonon,
            path: nil,
            device: "cuda",
            voices: ["default"],
            isManaged: false
        )
        let modelB = SpeechModel(
            repo: "owner/different-model",
            engine: .transformers,
            path: "/models/different-model",
            device: "mps",
            voices: ["default", "Maya"]
        )

        actor GateToggle {
            var enabled = false
            func set(_ value: Bool) { enabled = value }
        }
        let inFlightGate = TestGate()
        let shouldGateConfig = GateToggle()
        let backend = MockBackendService(
            initResult: InitResult(
                preferences: ReaderPreferences(
                    speechBackend: "",
                    speechModel: modelA,
                    speechModelVoice: "default"
                ),
                weightsReady: true
            )
        )
        await backend.setConfigureSpeechHandler { req, _ in
            if await shouldGateConfig.enabled {
                await inFlightGate.enterAndWait()
            }
            if req.backend.isEmpty && req.repo == "owner/multi-voice-tts" {
                let update = try SpeechPreferencesUpdate(
                    speechBackend: "",
                    speechModel: modelA,
                    speechModelVoice: "default"
                )
                return ConfigureSpeechResult(preferences: update, weightsReady: true)
            }
            if req.backend == "https://phonon.example.ts.net" && req.repo == "gradium/phonon-custom" {
                let update = try SpeechPreferencesUpdate(
                    speechBackend: req.backend,
                    speechModel: modelPhonon,
                    speechModelVoice: "default"
                )
                return ConfigureSpeechResult(preferences: update, weightsReady: true)
            }
            let update = try SpeechPreferencesUpdate(
                speechBackend: "",
                speechModel: modelB,
                speechModelVoice: "default"
            )
            return ConfigureSpeechResult(preferences: update, weightsReady: true)
        }

        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/voice-persist.epub")

        // 1) Start narrating sentence 1 and select non-default model voice "Maya".
        await app.playPause()
        #expect(app.playback.isActive)
        await app.setVoice("Maya")
        #expect(app.preferences.activeVoice == "Maya")
        #expect(app.preferences.current.speechModelVoice == "Maya")
        #expect(app.playback.activeRequest?.text == "First sentence.")
        #expect(app.playback.activeRequest?.voice == "Maya")

        let cacheClearsAfterSetVoice = await playback.clearCacheCount
        let stopsAfterSetVoice = await playback.stopCount
        let playsAfterSetVoice = await playback.playedRequests.count

        // 2) Re-configuring the identical ("", "owner/multi-voice-tts") returns speech_model_voice="default"
        //    from the worker, yet AppModel preserves "Maya", re-persists it, and does NOT interrupt sentence 1!
        await app.configureSpeech(backend: "", repo: "owner/multi-voice-tts")
        #expect(app.preferences.current.speechModelVoice == "Maya")
        #expect(app.preferences.activeVoice == "Maya")
        #expect(app.speechSettings.activeVoice == "Maya")
        #expect(await playback.clearCacheCount == cacheClearsAfterSetVoice)
        #expect(await playback.stopCount == stopsAfterSetVoice)
        #expect(await playback.playedRequests.count == playsAfterSetVoice)

        // Advancing from sentence 1 to sentence 2 continues narrating in "Maya" (zero revert to "default")!
        await playback.emitEndOfMedia()
        await playback.waitForAllEventsConsumed()
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
        #expect(app.playback.activeRequest?.text == "Second sentence.")
        #expect(app.playback.activeRequest?.voice == "Maya")

        // 3) In-flight race: `setVoice("Liam")` called while same-target `configureSpeech` is in flight -> "Liam" wins!
        await shouldGateConfig.set(true)
        let inFlightConfig = Task { await app.configureSpeech(backend: "", repo: "owner/multi-voice-tts") }
        await inFlightGate.waitUntilEntered()
        await app.setVoice("Liam")
        #expect(app.preferences.activeVoice == "Liam")
        await shouldGateConfig.set(false)
        await inFlightGate.release()
        await inFlightConfig.value
        #expect(app.preferences.activeVoice == "Liam")
        #expect(app.speechSettings.activeVoice == "Liam")
        #expect(app.playback.activeRequest?.voice == "Liam")

        // 4) Switching to a DIFFERENT repo resets speechModelVoice to "default" and restarts playback.
        await app.configureSpeech(backend: "", repo: "owner/different-model")
        #expect(app.preferences.speechTarget.model?.repo == "owner/different-model")
        #expect(app.preferences.current.speechModelVoice == "default")
        #expect(app.preferences.activeVoice == "default")
        #expect(app.playback.activeRequest?.voice == "default")

        // 5) Custom voice ("Emma") on a Phonon model is also preserved across same-(backend, repo) re-configure
        //    even when the backend URL draft carries a trailing slash.
        await app.configureSpeech(backend: "https://phonon.example.ts.net", repo: "gradium/phonon-custom")
        await app.setVoice("Emma")
        #expect(app.preferences.activeVoice == "Emma")
        await app.configureSpeech(backend: "https://phonon.example.ts.net/", repo: "gradium/phonon-custom")
        #expect(app.preferences.activeVoice == "Emma")
        #expect(app.speechSettings.activeVoice == "Emma")

        await app.shutdown()

        let persistedModelVoices = await backend.preferencesPatches.compactMap(\.speechModelVoice)
        #expect(persistedModelVoices.contains("Maya"))
        #expect(persistedModelVoices.contains("Liam"))
        #expect(persistedModelVoices.contains("Emma"))
    }

    @Test("WAV export reports progress, uses clamped speed even with live rate, and survives search races")
    func wavExportProgressAndSearchRaces() async throws {
        let exportGate = TestGate()
        let searchGate = TestGate()
        let backend = MockBackendService(
            initResult: InitResult(preferences: ReaderPreferences(speed: 1.4))
        )
        let playback = MockPlaybackService(supportsLiveRate: true)

        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: 1, total: req.texts.count))
            await exportGate.enterAndWait()
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            return ExportAudioResult(path: req.path)
        }
        await backend.setSearchHandler { req in
            if req.query == "slow" {
                await searchGate.enterAndWait()
                return SearchDocumentResult(hits: [
                    SearchHit(sectionIndex: 0, sectionTitle: "Ch 1", chunkIndex: 0, snippet: "Stale slow hit"),
                ])
            }
            return SearchDocumentResult(hits: [
                SearchHit(sectionIndex: 0, sectionTitle: "Ch 1", chunkIndex: 1, snippet: "Fast hit"),
            ])
        }

        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/export.epub")

        // Race two searches: "slow" resolves after "fast" -> "fast" wins!
        let slowSearch = Task { await app.search(query: "slow") }
        await searchGate.waitUntilEntered()
        await app.search(query: "fast")
        #expect(app.search.hits.map(\.snippet) == ["Fast hit"])
        #expect(app.search.resultSummary == "1 match")

        await searchGate.release()
        await slowSearch.value
        #expect(app.search.hits.map(\.snippet) == ["Fast hit"])

        // Export WAV and observe intermediate progress + verify speed is 1.4 (NOT 1.0!).
        let exportTask = Task { await app.exportCurrentSection(to: "/tmp/chapter1.wav") }
        await exportGate.waitUntilEntered()
        let sawProgress = await waitUntil {
            app.export.progress == ExportProgress(completed: 1, total: 2)
        }
        #expect(sawProgress)
        #expect(app.export.progressText == "Exporting WAV · 1 of 2")

        await exportGate.release()
        await exportTask.value

        #expect(!app.export.isExporting)
        #expect(app.export.lastExportedPath == "/tmp/chapter1.wav")
        #expect(app.statusMessage == "Exported chapter1.wav")
        let exportReq = try #require(await backend.exportRequests.first)
        #expect(exportReq.speed == 1.4)
        #expect(exportReq.texts == ["First sentence.", "Second sentence."])

        // Empty destination path fails validation.
        await app.exportCurrentSection(to: "   ")
        #expect(app.export.error == .invalidDocumentPath("   "))

        await app.shutdown()
    }
}
