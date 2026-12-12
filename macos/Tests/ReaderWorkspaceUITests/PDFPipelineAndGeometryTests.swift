import CoreGraphics
import Darwin
import Foundation
import os
import ReaderCore
import ReaderDesign
import ReaderState
import ReaderWorkspaceUI
import Testing

private func isCurrentThreadMain() -> Bool {
    pthread_main_np() != 0
}

@Suite("PDF Image Pipeline, Layout Geometry & OCR Presentation")
struct PDFPipelineAndGeometryTests {
    @MainActor
    @Test("Live PDFPageImagePreparer decodes PNG off the main thread and computes base dimensions")
    func decodesPNGOffMainThread() async throws {
        let pngData = try WorkspaceTestFixtures.makePNGData(width: 1224, height: 1584)
        let fingerprint = PDFPayloadFingerprint.compute(for: pngData)
        let identity = PDFRenderIdentity(
            documentID: 1,
            sectionIndex: 0,
            renderedScale: 2.0,
            fingerprint: fingerprint
        )

        #expect(isCurrentThreadMain() == true)

        let decodedOffMain = OSAllocatedUnfairLock<Bool>(initialState: false)
        let preparer = PDFPageImagePreparer { data in
            let image = try await PDFPageImagePreparer.decodePNGOffMain(data)
            let onBackground = await Task.detached(priority: .userInitiated) {
                !isCurrentThreadMain()
            }.value
            decodedOffMain.withLock { $0 = onBackground }
            return image
        }

        let prepared = try await preparer.prepare(data: pngData, identity: identity)
        #expect(decodedOffMain.withLock { $0 } == true)
        #expect(prepared.pixelWidth == 1224)
        #expect(prepared.pixelHeight == 1584)
        #expect(prepared.baseSizePoints.width == 612)
        #expect(prepared.baseSizePoints.height == 792)
        #expect(abs(prepared.aspectRatio - (612.0 / 792.0)) < 0.001)

        // Also exercise the live preparer directly from @MainActor.
        let livePrepared = try await PDFPageImagePreparer.live.prepare(data: pngData, identity: identity)
        #expect(livePrepared.pixelWidth == 1224)
        #expect(livePrepared.pixelHeight == 1584)
    }

    @Test("Live PDFPageImagePreparer rejects corrupt PNG data with ReaderError.malformedPayload")
    func rejectsCorruptPNGData() async {
        let corrupt = Data("not-a-valid-png".utf8)
        let identity = PDFRenderIdentity(
            documentID: 1,
            sectionIndex: 0,
            renderedScale: 2.0,
            fingerprint: PDFPayloadFingerprint.compute(for: corrupt)
        )

        do {
            _ = try await PDFPageImagePreparer.live.prepare(data: corrupt, identity: identity)
            Issue.record("Expected corrupt PNG bytes to throw ReaderError.malformedPayload.")
        } catch let error as ReaderError {
            guard case .malformedPayload = error else {
                Issue.record("Expected malformedPayload, got \(error)")
                return
            }
        } catch {
            Issue.record("Expected ReaderError, got \(error)")
        }
    }

    @MainActor
    @Test("PDFPageImageController rejects stale out-of-order decode results and keeps newer page")
    func rejectsStaleOutOfOrderDecode() async throws {
        let page0Data = try WorkspaceTestFixtures.makePNGData(width: 200, height: 300, red: 0.9, green: 0.2, blue: 0.2)
        let page1Data = try WorkspaceTestFixtures.makePNGData(width: 400, height: 500, red: 0.2, green: 0.9, blue: 0.2)
        let page0Gate = WorkspaceTestGate()

        let preparer = PDFPageImagePreparer { data in
            if data == page0Data {
                await page0Gate.enterAndWait()
            }
            return try await PDFPageImagePreparer.decodePNGOffMain(data)
        }

        let controller = PDFPageImageController(preparer: preparer)

        // Start slow page 0 decode.
        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 2.0,
            imageData: page0Data
        )
        await page0Gate.waitUntilEntered()
        #expect(controller.isPreparing == true)

        // Navigate to page 1 and finish fast decode.
        controller.sync(
            documentID: 1,
            sectionIndex: 1,
            renderedSectionIndex: 1,
            renderedScale: 2.0,
            imageData: page1Data
        )

        let ready = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.preparedImage?.identity.sectionIndex == 1 && !controller.isPreparing
        }
        #expect(ready)
        #expect(controller.preparedImage?.pixelWidth == 400)

        // Release slow page 0 decode and verify it is rejected rather than overwriting page 1.
        await page0Gate.release()
        let rejected = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.rejectedStaleResultCount >= 1
        }
        #expect(rejected)
        #expect(controller.preparedImage?.identity.sectionIndex == 1)
        #expect(controller.preparedImage?.pixelWidth == 400)
    }

    @MainActor
    @Test("PDFPageImageController keeps same-section image visible during higher-res upgrade and swaps cleanly")
    func zeroFlickerHigherResolutionUpgrade() async throws {
        let lowRes = try WorkspaceTestFixtures.makePNGData(width: 612, height: 792)
        let highRes = try WorkspaceTestFixtures.makePNGData(width: 1224, height: 1584)
        let highResGate = WorkspaceTestGate()

        let preparer = PDFPageImagePreparer { data in
            if data == highRes {
                await highResGate.enterAndWait()
            }
            return try await PDFPageImagePreparer.decodePNGOffMain(data)
        }

        let controller = PDFPageImageController(preparer: preparer)

        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 2.0,
            imageData: lowRes
        )
        let loadedLow = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.preparedImage?.pixelWidth == 612
        }
        #expect(loadedLow)

        // Start 4.0x upgrade on the same section: 2.0x image must remain visible while decoding.
        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 4.0,
            imageData: highRes
        )
        await highResGate.waitUntilEntered()
        #expect(controller.isPreparing == true)
        #expect(controller.preparedImage?.pixelWidth == 612)

        await highResGate.release()
        let upgraded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.preparedImage?.pixelWidth == 1224 && !controller.isPreparing
        }
        #expect(upgraded)
        #expect(controller.preparedImage?.renderedScale == 4.0)
    }

    @MainActor
    @Test("PDFPageImageController clears image on section change and rejects mismatched renderedSectionIndex")
    func clearsOnSectionMismatch() async throws {
        let png = try WorkspaceTestFixtures.makePNGData(width: 300, height: 400)
        let controller = PDFPageImageController(preparer: .live)

        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 2.0,
            imageData: png
        )
        let loaded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.preparedImage?.identity.sectionIndex == 0
        }
        #expect(loaded)

        // Move to section 1 while worker still holds section 0 bytes -> stale image cleared immediately.
        controller.sync(
            documentID: 1,
            sectionIndex: 1,
            renderedSectionIndex: 0,
            renderedScale: 2.0,
            imageData: png
        )
        #expect(controller.preparedImage == nil)
        #expect(controller.isPreparing == false)
    }

    @MainActor
    @Test("PDFPageLayoutGeometry matches zoom 50%-300%, Fit Width, centering, and viewport deduplication")
    func pdfLayoutGeometryRules() {
        // Fixed zoom clamping and exact aspect ratio.
        let zoom100 = PDFPageLayoutGeometry.displaySize(
            baseWidth: 600,
            baseHeight: 800,
            zoom: 1.0,
            isFitWidth: false,
            viewportWidth: 500
        )
        #expect(zoom100 == CGSize(width: 600, height: 800))

        let zoomMinClamped = PDFPageLayoutGeometry.displaySize(
            baseWidth: 600,
            baseHeight: 800,
            zoom: 0.1,
            isFitWidth: false,
            viewportWidth: 500
        )
        #expect(zoomMinClamped == CGSize(width: 300, height: 400))

        let zoomMaxClamped = PDFPageLayoutGeometry.displaySize(
            baseWidth: 600,
            baseHeight: 800,
            zoom: 5.0,
            isFitWidth: false,
            viewportWidth: 500
        )
        #expect(zoomMaxClamped == CGSize(width: 1800, height: 2400))

        // Fit width subtracts 18pt inset with 100pt minimum.
        let fitted = PDFPageLayoutGeometry.displaySize(
            baseWidth: 600,
            baseHeight: 800,
            zoom: 1.0,
            isFitWidth: true,
            viewportWidth: 418
        )
        #expect(fitted == CGSize(width: 400, height: 533))

        let narrowFitted = PDFPageLayoutGeometry.displaySize(
            baseWidth: 600,
            baseHeight: 800,
            zoom: 1.0,
            isFitWidth: true,
            viewportWidth: 60
        )
        #expect(Double(narrowFitted.width) == PDFViewerModel.minimumFittedWidth)

        // Canvas and centering.
        let canvas = PDFPageLayoutGeometry.canvasSize(
            displaySize: CGSize(width: 300, height: 400),
            viewportSize: CGSize(width: 500, height: 600)
        )
        #expect(canvas == CGSize(width: 500, height: 600))
        let frame = PDFPageLayoutGeometry.imageFrame(
            displaySize: CGSize(width: 300, height: 400),
            canvasSize: canvas
        )
        #expect(frame == CGRect(x: 100, y: 100, width: 300, height: 400))

        // Viewport deduplication thresholds.
        #expect(
            PDFPageLayoutGeometry.shouldReportViewport(
                width: 480.4,
                backingScale: 2.0,
                lastWidth: 480.0,
                lastBackingScale: 2.0
            ) == false
        )
        #expect(
            PDFPageLayoutGeometry.shouldReportViewport(
                width: 482.0,
                backingScale: 2.0,
                lastWidth: 480.0,
                lastBackingScale: 2.0
            ) == true
        )
        #expect(
            PDFPageLayoutGeometry.shouldReportViewport(
                width: 480.0,
                backingScale: 2.0,
                lastWidth: 480.0,
                lastBackingScale: 1.0
            ) == true
        )
    }

    @MainActor
    @Test("WorkspaceOCRPresentation formats scanned PDF, EPUB figure OCR, unavailable, and applied states")
    func ocrPresentationStates() {
        let scannedSection = WorkspaceTestFixtures.makeSection(
            index: 0,
            title: "Page 1",
            texts: [],
            pageNumber: 1,
            needsOCR: true,
            ocrApplied: false
        )
        let unavailableOCR = OCRModel()
        let unavailablePresentation = WorkspaceOCRPresentation(
            isPDF: true,
            section: scannedSection,
            ocr: unavailableOCR,
            autoOCREnabled: false,
            canRunOCR: false,
            canToggleAutoOCR: true
        )
        #expect(unavailablePresentation.isAvailable == false)
        #expect(unavailablePresentation.buttonTitle == "Run OCR")
        if case .unavailable = unavailablePresentation.banner {
            // expected
        } else {
            Issue.record("Expected .unavailable banner when scanned PDF lacks OCR engines.")
        }

        let epubFigureSection = WorkspaceTestFixtures.makeSection(
            index: 0,
            title: "Chapter 1",
            texts: ["Body text before figure."],
            needsOCR: true,
            ocrApplied: false
        )
        let availableModel = AppModel(
            services: ReaderServices(
                backend: WorkspaceMockBackend(initResult: InitResult(ocrEngines: [.macOSVision, .tesseract])),
                playback: WorkspaceMockPlayback()
            )
        )
        let epubAppliedSection = WorkspaceTestFixtures.makeSection(
            index: 0,
            title: "Chapter 1",
            texts: ["Recognized figure caption."],
            needsOCR: false,
            ocrApplied: true,
            isOCRChunks: true
        )
        let appliedPresentation = WorkspaceOCRPresentation(
            isPDF: false,
            section: epubAppliedSection,
            ocr: availableModel.ocr,
            autoOCREnabled: false,
            canRunOCR: false,
            canToggleAutoOCR: false
        )
        #expect(appliedPresentation.buttonTitle == "OCR Figures")
        #expect(WorkspaceOCRPresentation.formatEngineList([.macOSVision, .tesseract]) == "macOS Vision, Tesseract")
        #expect(epubFigureSection.needsOCR == true)
        if case let .applied(badge, variant, detail) = appliedPresentation.banner {
            #expect(badge == "OCR Applied")
            #expect(variant == .ok)
            #expect(detail.contains("1 figure sentence"))
        } else {
            Issue.record("Expected .applied banner for OCR-applied EPUB chapter.")
        }
    }

    @MainActor
    @Test("Fit Width horizontal inset matches canvas horizontal padding with zero overflow across widths")
    func fitWidthZeroHorizontalOverflowGeometry() {
        #expect(Double(PDFPageLayoutGeometry.horizontalCanvasPadding * 2.0) == PDFViewerModel.fitWidthHorizontalInset)

        for width in [260.0, 418.0, 500.0, 639.7, 960.25] {
            let display = PDFPageLayoutGeometry.displaySize(
                baseWidth: 612,
                baseHeight: 792,
                zoom: 1.0,
                isFitWidth: true,
                viewportWidth: width
            )
            let canvas = PDFPageLayoutGeometry.canvasSize(
                displaySize: display,
                viewportSize: CGSize(width: width, height: 600)
            )
            #expect(Double(canvas.width) == width)
            #expect(Double(display.width) <= width - PDFViewerModel.fitWidthHorizontalInset + 0.001)
            let frame = PDFPageLayoutGeometry.imageFrame(displaySize: display, canvasSize: canvas)
            #expect(frame.minX >= 0)
            #expect(frame.maxX <= canvas.width)
        }
    }

    @MainActor
    @Test("PDFPageImageController explicit retry re-prepares identical PNG bytes after transient decode error")
    func explicitRetryRePreparesIdenticalPNGBytes() async throws {
        let identicalPNG = try WorkspaceTestFixtures.makePNGData(width: 612, height: 792)
        let attempts = OSAllocatedUnfairLock<Int>(initialState: 0)

        let preparer = PDFPageImagePreparer { data in
            let attempt = attempts.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                throw ReaderError.malformedPayload(detail: "Transient PNG decode failure")
            }
            return try await PDFPageImagePreparer.decodePNGOffMain(data)
        }

        let controller = PDFPageImageController(preparer: preparer)

        // First attempt fails transiently.
        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 2.0,
            imageData: identicalPNG
        )
        let failedFirst = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            !controller.isPreparing && controller.decodeError != nil
        }
        #expect(failedFirst)
        #expect(controller.preparedImage == nil)
        #expect(controller.decodeErrorIdentity?.documentID == 1)
        #expect(controller.decodeErrorIdentity?.sectionIndex == 0)
        #expect(
            controller.scopedDecodeError(
                documentID: 1,
                sectionIndex: 0,
                renderedSectionIndex: 0,
                renderedScale: 2.0,
                imageData: identicalPNG
            ) != nil
        )
        #expect(
            controller.scopedDecodeError(
                documentID: 1,
                sectionIndex: 1,
                renderedSectionIndex: 1,
                renderedScale: 2.0,
                imageData: identicalPNG
            ) == nil
        )

        // Non-forced sync with identical bytes does not spin in an auto-retry loop.
        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 2.0,
            imageData: identicalPNG,
            force: false
        )
        #expect(attempts.withLock { $0 } == 1)

        // Explicit retry with identical PNG bytes re-prepares and succeeds.
        controller.clearDecodeErrorForRetry()
        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 2.0,
            imageData: identicalPNG,
            force: true
        )
        let succeededRetry = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            !controller.isPreparing && controller.preparedImage?.pixelWidth == 612 && controller.decodeError == nil
        }
        #expect(succeededRetry)
        #expect(attempts.withLock { $0 } == 2)
        #expect(controller.decodeErrorIdentity == nil)
    }

    @MainActor
    @Test("PDFPageImageController cancel releases retained bitmap and obsolete decode error, and errors stay render-identity scoped")
    func cancelReleasesBitmapAndObsoleteError() async throws {
        let lowRes = try WorkspaceTestFixtures.makePNGData(width: 612, height: 792)
        let failingHighRes = Data("corrupt-high-res".utf8)
        let controller = PDFPageImageController(preparer: .live)

        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 2.0,
            imageData: lowRes
        )
        let loaded = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            controller.preparedImage?.pixelWidth == 612
        }
        #expect(loaded)

        // Trigger failing higher-res upgrade: existing 2.0x image stays visible (zero flicker),
        // decode error is scoped to 4.0x failingHighRes identity only.
        controller.sync(
            documentID: 1,
            sectionIndex: 0,
            renderedSectionIndex: 0,
            renderedScale: 4.0,
            imageData: failingHighRes
        )
        let highResFailed = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            !controller.isPreparing && controller.decodeError != nil
        }
        #expect(highResFailed)
        #expect(controller.preparedImage?.pixelWidth == 612)
        #expect(
            controller.scopedDecodeError(
                documentID: 1,
                sectionIndex: 0,
                renderedSectionIndex: 0,
                renderedScale: 4.0,
                imageData: failingHighRes
            ) != nil
        )
        #expect(
            controller.scopedDecodeError(
                documentID: 1,
                sectionIndex: 0,
                renderedSectionIndex: 0,
                renderedScale: 2.0,
                imageData: lowRes
            ) == nil
        )

        // Leaving pane (`cancel()`) must release bitmap and obsolete decode error immediately.
        controller.cancel()
        #expect(controller.preparedImage == nil)
        #expect(controller.decodeError == nil)
        #expect(controller.decodeErrorIdentity == nil)
        #expect(controller.isPreparing == false)
    }

    @Test("PDFPageImagePreparer bounds decode concurrency and propagates cancellation to waiting and active decodes")
    func boundedConcurrencyAndCancellationPropagation() async throws {
        let pngData = try WorkspaceTestFixtures.makePNGData(width: 200, height: 300)
        let gate = WorkspaceTestGate()
        let stats = OSAllocatedUnfairLock<(active: Int, peak: Int, cancelled: Int)>(
            initialState: (active: 0, peak: 0, cancelled: 0)
        )

        let preparer = PDFPageImagePreparer(maxConcurrentDecodes: 2) { data in
            stats.withLock { s in
                s.active += 1
                s.peak = max(s.peak, s.active)
            }
            defer {
                stats.withLock { s in
                    s.active -= 1
                }
            }
            do {
                try await withTaskCancellationHandler {
                    await gate.enterAndWait()
                    try Task.checkCancellation()
                } onCancel: {
                    stats.withLock { $0.cancelled += 1 }
                }
                return try await PDFPageImagePreparer.decodePNGOffMain(data)
            } catch {
                throw error
            }
        }

        let identity = PDFRenderIdentity(
            documentID: 1,
            sectionIndex: 0,
            renderedScale: 2.0,
            fingerprint: PDFPayloadFingerprint.compute(for: pngData)
        )

        // Launch 5 concurrent decode tasks with maxConcurrentDecodes == 2.
        let tasks = (0..<5).map { _ in
            Task {
                try await preparer.prepare(data: pngData, identity: identity)
            }
        }

        await gate.waitUntilEntered()
        try await Task.sleep(for: .milliseconds(60))
        #expect(stats.withLock { $0.peak } <= 2)
        #expect(stats.withLock { $0.active } <= 2)

        // Cancel one waiting task (index 4) -> must throw CancellationError immediately while gate is still held.
        tasks[4].cancel()
        do {
            _ = try await tasks[4].value
            Issue.record("Expected cancelled waiting decode task to throw CancellationError.")
        } catch is CancellationError {
            // expected
        }

        // Cancel one active task (index 0) -> onCancel must observe cancellation propagation.
        tasks[0].cancel()
        await gate.release()

        var succeededCount = 0
        var cancelledCount = 0
        for task in tasks {
            do {
                _ = try await task.value
                succeededCount += 1
            } catch is CancellationError {
                cancelledCount += 1
            }
        }

        #expect(stats.withLock { $0.peak } <= 2)
        #expect(cancelledCount >= 2)
        #expect(succeededCount == 3)
        #expect(stats.withLock { $0.cancelled } >= 1)
    }

    @MainActor
    @Test("WorkspaceOCRPresentation scopes EPUB progress title to recognizing chapter and scopes errors to originating document/section")
    func ocrPresentationCrossChapterTitleAndErrorScoping() async throws {
        let backend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [.macOSVision], weightsReady: true))
        let playback = WorkspaceMockPlayback()
        let ocrGate = WorkspaceTestGate()

        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Two Chapters",
                format: .epub,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Prologue", texts: ["Chapter one."], needsOCR: true),
                    WorkspaceTestFixtures.makeSection(index: 1, title: "The Voyage", texts: ["Chapter two."], needsOCR: false),
                ]
            )
        }
        await backend.setOCRHandler { _ in
            await ocrGate.enterAndWait()
            throw ReaderError.ocrFailed(message: "Prologue figure OCR failed")
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/two-chapters.epub")
        let doc = try #require(model.document.activeDocument)
        let chapter0 = try #require(doc.section(at: 0))
        let chapter1 = try #require(doc.section(at: 1))

        let ocrTask = Task { @MainActor in
            await model.runOCR()
        }
        await ocrGate.waitUntilEntered()
        #expect(model.ocr.isRecognizing == true)
        #expect(model.ocr.recognizingSectionIndex == 0)

        // While viewing Chapter 1 ("The Voyage"), progress banner must name "Prologue", not "The Voyage".
        let crossChapterProgress = WorkspaceOCRPresentation(
            isPDF: false,
            section: chapter1,
            ocr: model.ocr,
            autoOCREnabled: false,
            canRunOCR: model.canRunOCR,
            canToggleAutoOCR: true,
            documentID: doc.id,
            recognizingSection: chapter0,
            errorOrigin: nil
        )
        if case let .recognizing(_, detail) = crossChapterProgress.banner {
            #expect(detail.contains("Prologue"))
            #expect(!detail.contains("The Voyage"))
        } else {
            Issue.record("Expected .recognizing banner while OCR is in progress.")
        }

        // Release OCR to fail -> error is scoped strictly to (doc.id, section 0).
        await ocrGate.release()
        await ocrTask.value
        #expect(model.ocr.error != nil)

        let origin0 = WorkspaceOCRSectionOrigin(documentID: doc.id, sectionIndex: 0)
        let matchingError = WorkspaceOCRPresentation(
            isPDF: false,
            section: chapter0,
            ocr: model.ocr,
            autoOCREnabled: false,
            canRunOCR: model.canRunOCR,
            canToggleAutoOCR: true,
            documentID: doc.id,
            recognizingSection: nil,
            errorOrigin: origin0
        )
        if case .error = matchingError.banner {
            // expected
        } else {
            Issue.record("Expected .error banner on originating section 0.")
        }

        let wrongSection = WorkspaceOCRPresentation(
            isPDF: false,
            section: chapter1,
            ocr: model.ocr,
            autoOCREnabled: false,
            canRunOCR: model.canRunOCR,
            canToggleAutoOCR: true,
            documentID: doc.id,
            recognizingSection: nil,
            errorOrigin: origin0
        )
        if case .error = wrongSection.banner {
            Issue.record("Did not expect .error banner on non-originating section 1.")
        }

        let wrongDocument = WorkspaceOCRPresentation(
            isPDF: false,
            section: chapter0,
            ocr: model.ocr,
            autoOCREnabled: false,
            canRunOCR: model.canRunOCR,
            canToggleAutoOCR: true,
            documentID: doc.id.next(),
            recognizingSection: nil,
            errorOrigin: origin0
        )
        if case .error = wrongDocument.banner {
            Issue.record("Did not expect .error banner on different document.")
        }

        await model.shutdown()
    }

    @MainActor
    @Test("WorkspaceOCRPresentation derives failure origin directly from OCRModel.failedDocumentID and failedSectionIndex for sync unavailable and pre-mount auto OCR failures")
    func ocrPresentationDerivesAuthoritativeFailureOriginFromReaderState() async throws {
        // 1. Synchronous AppModel.runOCR() failure when no OCR engine is available.
        let unavailableBackend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [], weightsReady: true))
        await unavailableBackend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Sync Unavailable PDF",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: [], pageNumber: 1, needsOCR: true),
                    WorkspaceTestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Text page 2."], pageNumber: 2, needsOCR: false),
                ]
            )
        }
        let unavailableModel = AppModel(services: ReaderServices(backend: unavailableBackend, playback: WorkspaceMockPlayback()))
        await unavailableModel.bootstrap()
        await unavailableModel.openDocument(path: "/tmp/sync-unavailable.pdf")
        let unavailableDoc = try #require(unavailableModel.document.activeDocument)
        let unavailableSec0 = try #require(unavailableDoc.section(at: 0))
        let unavailableSec1 = try #require(unavailableDoc.section(at: 1))

        await unavailableModel.runOCR()
        #expect(unavailableModel.ocr.error == .ocrUnavailable)
        #expect(unavailableModel.ocr.failedDocumentID == unavailableDoc.id)
        #expect(unavailableModel.ocr.failedSectionIndex == 0)

        // Presentation constructed with default errorOrigin == nil must derive failure origin from ReaderState.
        let syncFailedOnSec0 = WorkspaceOCRPresentation(
            isPDF: true,
            section: unavailableSec0,
            ocr: unavailableModel.ocr,
            autoOCREnabled: false,
            canRunOCR: unavailableModel.canRunOCR,
            canToggleAutoOCR: true,
            documentID: unavailableDoc.id
        )
        if case let .error(message, canRetry) = syncFailedOnSec0.banner {
            #expect(!message.isEmpty)
            #expect(canRetry == false)
        } else {
            Issue.record("Expected .error banner derived from OCRModel.failedDocumentID/failedSectionIndex on section 0.")
        }

        let syncHiddenOnSec1 = WorkspaceOCRPresentation(
            isPDF: true,
            section: unavailableSec1,
            ocr: unavailableModel.ocr,
            autoOCREnabled: false,
            canRunOCR: unavailableModel.canRunOCR,
            canToggleAutoOCR: true,
            documentID: unavailableDoc.id
        )
        if case .error = syncHiddenOnSec1.banner {
            Issue.record("Did not expect .error banner on non-failed section 1.")
        }

        await unavailableModel.shutdown()

        // 2. Failed automatic OCR completed before WorkspaceOCRPresentation is constructed,
        // and cleared once section.ocrApplied becomes true.
        let autoFailBackend = WorkspaceMockBackend(initResult: InitResult(ocrEngines: [.macOSVision], weightsReady: true))
        await autoFailBackend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Pre-Mount Auto Fail PDF",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: [], pageNumber: 1, needsOCR: true),
                    WorkspaceTestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Clean text."], pageNumber: 2, needsOCR: false),
                ]
            )
        }
        await autoFailBackend.setOCRHandler { _ in
            throw ReaderError.ocrFailed(message: "Pre-mount auto OCR failed")
        }
        let autoModel = AppModel(services: ReaderServices(backend: autoFailBackend, playback: WorkspaceMockPlayback()))
        await autoModel.bootstrap()
        await autoModel.setAutoOCRScannedPDF(true)
        await autoModel.openDocument(path: "/tmp/pre-mount-auto-fail.pdf")

        let autoSettled = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            !autoModel.ocr.isRecognizing && autoModel.ocr.error != nil
        }
        #expect(autoSettled)
        let autoDoc = try #require(autoModel.document.activeDocument)
        let autoSec0 = try #require(autoDoc.section(at: 0))
        let autoSec1 = try #require(autoDoc.section(at: 1))
        #expect(autoModel.ocr.failedDocumentID == autoDoc.id)
        #expect(autoModel.ocr.failedSectionIndex == 0)

        let autoErrorSec0 = WorkspaceOCRPresentation(
            isPDF: true,
            section: autoSec0,
            ocr: autoModel.ocr,
            autoOCREnabled: true,
            canRunOCR: autoModel.canRunOCR,
            canToggleAutoOCR: true,
            documentID: autoDoc.id
        )
        if case let .error(message, canRetry) = autoErrorSec0.banner {
            #expect(message.contains("Pre-mount auto OCR failed"))
            #expect(canRetry == true)
        } else {
            Issue.record("Expected .error banner with Retry enabled on pre-mount failed section 0.")
        }

        let autoErrorSec1 = WorkspaceOCRPresentation(
            isPDF: true,
            section: autoSec1,
            ocr: autoModel.ocr,
            autoOCREnabled: true,
            canRunOCR: autoModel.canRunOCR,
            canToggleAutoOCR: true,
            documentID: autoDoc.id
        )
        if case .error = autoErrorSec1.banner {
            Issue.record("Did not expect .error banner on non-failed section 1.")
        }

        let appliedSec0 = WorkspaceTestFixtures.makeSection(
            index: 0,
            title: "Page 1",
            texts: ["Recovered sentence."],
            pageNumber: 1,
            needsOCR: false,
            ocrApplied: true,
            isOCRChunks: true
        )
        let hiddenWhenApplied = WorkspaceOCRPresentation(
            isPDF: true,
            section: appliedSec0,
            ocr: autoModel.ocr,
            autoOCREnabled: true,
            canRunOCR: autoModel.canRunOCR,
            canToggleAutoOCR: true,
            documentID: autoDoc.id
        )
        if case .error = hiddenWhenApplied.banner {
            Issue.record("Did not expect .error banner once section.ocrApplied is true.")
        }

        await autoModel.shutdown()
    }

    @MainActor
    @Test("PreparedPDFPageImage effectiveZoomPercentage normalizes against prepared bitmap base width during mixed-scale Fit Width")
    func mixedScaleFitWidthEffectiveZoomNormalization() async throws {
        // Prepare a 2.0x bitmap whose base point width is 612pt (1224px / 2.0).
        let png2x = try WorkspaceTestFixtures.makePNGData(width: 1224, height: 1584)
        let identity2x = PDFRenderIdentity(
            documentID: 1,
            sectionIndex: 0,
            renderedScale: 2.0,
            fingerprint: PDFPayloadFingerprint.compute(for: png2x)
        )
        let prepared2x = try await PDFPageImagePreparer.live.prepare(data: png2x, identity: identity2x)
        #expect(prepared2x.baseSizePoints.width == 612)

        // Drive AppModel.pdf to renderedScale == 4.0 while Fit Width is enabled at viewportWidth == 630pt
        // (displayed width = 630 - 18 = 612pt => true Fit Width zoom is 100%, NOT 200%).
        let backend = WorkspaceMockBackend()
        await backend.setOpenHandler { request in
            WorkspaceTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Mixed Scale Fit Width",
                format: .pdf,
                sections: [
                    WorkspaceTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Text."], pageNumber: 1),
                ]
            )
        }
        let appModel = AppModel(services: ReaderServices(backend: backend, playback: WorkspaceMockPlayback()))
        await appModel.bootstrap()
        await appModel.openDocument(path: "/tmp/mixed-scale.pdf")
        await appModel.setPDFZoom(2.0) // 2.0 * 2.0 backingScale => renderedScale == 4.0
        let reached4x = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 2.0) {
            abs(appModel.pdf.renderedScale - 4.0) < 0.01
        }
        #expect(reached4x)

        await appModel.setPDFFitWidth(true)
        await appModel.updatePDFViewport(width: 630.0, backingScale: 2.0)
        #expect(appModel.pdf.isFitWidth == true)
        #expect(abs(appModel.pdf.renderedScale - 4.0) < 0.01)

        // Direct model.pdf.effectiveZoomPercentage(forRenderedPixelWidth: 1224) would wrongly divide by 4.0 -> 200%.
        // PreparedPDFPageImage.effectiveZoomPercentage(using:) normalizes by prepared2x.renderedScale (2.0) -> 100%!
        #expect(prepared2x.effectiveZoomPercentage(using: appModel.pdf) == 100)

        await appModel.shutdown()
    }
}
