import AppKit
import Foundation
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderState
import ReaderText
import ReaderWorker
import ReaderWorkspaceUI
import SwiftUI
import Testing

@Suite("Real ReaderWorker Workspace Integration (Temporary Library Only)", .serialized)
@MainActor
struct RealWorkerWorkspaceIntegrationTests {
    @Test("Real ReaderWorker opens generated PDF, renders page PNG, persists sentence position & bookmark, and restores highlighted sentence on reopen")
    func realWorkerPDFRenderingAndRestoredSentence() async throws {
        let workspace = try TemporaryWorkspaceDirectory(prefix: "WorkspaceRealPDF")
        defer { workspace.cleanup() }

        let pdfURL = workspace.fileURL("Native Reader Test.pdf")
        try WorkspaceTestFixtures.createSearchablePDF(
            at: pdfURL,
            pages: [
                "First sentence. Second sentence.",
                "A different page.",
            ]
        )

        // Session 1: open PDF, verify text & real PNG render, activate sentence 1, bookmark, persist & shut down.
        do {
            let workerConfig = try WorkspaceTestFixtures.realWorkerConfiguration(libraryURL: workspace.libraryURL)
            let worker = ReaderWorker(configuration: workerConfig)
            let audioOutput = HeadlessMockAudioOutput()
            let playback = AudioPlaybackService(speech: worker, output: audioOutput)
            let appModel = AppModel(services: ReaderServices(backend: worker, playback: playback))

            await appModel.bootstrap()
            #expect(appModel.isWorkerReady)

            await appModel.openDocument(path: pdfURL.path)
            #expect(appModel.document.activeDocument?.format == .pdf)
            #expect(appModel.document.sectionCount == 2)

            let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
                rootView: ReadingWorkspace(model: appModel)
                    .environment(\.displayScale, 2.0),
                size: NSSize(width: 1020, height: 680)
            )
            defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

            let loadedAndRendered = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 10.0) {
                let tv = HostedWorkspaceHelpers.findTextViews(in: hosting).first
                let hasText = tv?.string.contains("Second sentence.") == true
                let hasPageImage = HostedWorkspaceHelpers.findElement(
                    in: hosting,
                    identifier: WorkspaceAccessibilityID.pdfPageImage
                ) != nil
                let hasPNG = (appModel.pdf.renderedImageData?.count ?? 0) > 64
                return hasText && hasPageImage && hasPNG
            }
            #expect(loadedAndRendered)

            // Verify real worker returned a valid PNG signature.
            let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            #expect(Array((appModel.pdf.renderedImageData ?? Data()).prefix(8)) == pngSignature)

            // Navigate/highlight sentence 1 ("Second sentence.") and add a bookmark via ReaderTextView callback.
            await appModel.navigate(toSection: 0, chunk: 1, highlight: true)
            let highlighted = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 3.0) {
                HostedWorkspaceHelpers.findTextViews(in: hosting).first?.highlightedChunkIndex == 1
            }
            #expect(highlighted)

            let textView = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
            textView.actions.onBookmarkChunk(1)
            let bookmarked = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 5.0) {
                appModel.library.bookmarks.count == 1
            }
            #expect(bookmarked)

            await appModel.flushPendingPersistence()
            await appModel.shutdown()
            #expect(FileManager.default.fileExists(atPath: workspace.libraryURL.path))
        }

        // Session 2: brand new ReaderWorker + AppModel reading the SAME temporary library.json.
        // Reopening the PDF must restore sentence 1 highlighted in ReadingWorkspace AND render page 1 again.
        do {
            let workerConfig = try WorkspaceTestFixtures.realWorkerConfiguration(libraryURL: workspace.libraryURL)
            let worker = ReaderWorker(configuration: workerConfig)
            let playback = WorkspaceMockPlayback()
            let appModel = AppModel(services: ReaderServices(backend: worker, playback: playback))

            await appModel.bootstrap()
            #expect(appModel.library.recent.count == 1)
            #expect(appModel.library.recent.first?.lastChunkIndex == 1)

            await appModel.openDocument(path: pdfURL.path)

            let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
                rootView: ReadingWorkspace(model: appModel)
                    .environment(\.displayScale, 2.0),
                size: NSSize(width: 1020, height: 680)
            )
            defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

            let restored = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 10.0) {
                guard let tv = HostedWorkspaceHelpers.findTextViews(in: hosting).first else {
                    return false
                }
                let hasHighlightedChunk = tv.highlightedChunkIndex == 1
                let hasRenderedPage = HostedWorkspaceHelpers.findElement(
                    in: hosting,
                    identifier: WorkspaceAccessibilityID.pdfPageImage
                ) != nil
                return hasHighlightedChunk && hasRenderedPage
            }
            #expect(restored)

            let textView = try #require(HostedWorkspaceHelpers.findTextViews(in: hosting).first)
            let highlightedRange = try #require(textView.highlightedUTF16Range)
            let highlightedText = (textView.string as NSString).substring(with: highlightedRange)
            #expect(highlightedText == "Second sentence.")
            #expect(appModel.library.bookmarks.count == 1)

            await appModel.shutdown()
        }
    }

    @Test("Real ReaderWorker executes local offline OCR on generated scanned PDF when a local OCR engine is available")
    func realWorkerLocalOCROnScannedPDF() async throws {
        let workspace = try TemporaryWorkspaceDirectory(prefix: "WorkspaceRealOCR")
        defer { workspace.cleanup() }

        let scannedPDF = workspace.fileURL("Scanned.pdf")
        try WorkspaceTestFixtures.createScannedImagePDF(
            at: scannedPDF,
            scannedText: "The scanner recovered this sentence."
        )

        let workerConfig = try WorkspaceTestFixtures.realWorkerConfiguration(libraryURL: workspace.libraryURL)
        let worker = ReaderWorker(configuration: workerConfig)
        let playback = WorkspaceMockPlayback()
        let appModel = AppModel(services: ReaderServices(backend: worker, playback: playback))

        await appModel.bootstrap()
        #expect(appModel.isWorkerReady)

        await appModel.openDocument(path: scannedPDF.path)
        #expect(appModel.document.currentSection?.needsOCR == true)

        let (window, hosting) = HostedWorkspaceHelpers.makeHostedWindow(
            rootView: ReadingWorkspace(model: appModel),
            size: NSSize(width: 980, height: 660)
        )
        defer { HostedWorkspaceHelpers.tearDownHostedWindow(window) }

        let placeholderVisible = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 5.0) {
            HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string.contains("Use offline OCR") == true
        }
        #expect(placeholderVisible)

        let runOCRButton = try #require(
            HostedWorkspaceHelpers.findElement(in: hosting, identifier: WorkspaceAccessibilityID.ocrRunButton)
        )

        if !appModel.ocr.isAvailable {
            // Machine has no local OCR engine installed; confirm unavailable UI is cleanly surfaced.
            #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(runOCRButton) == false)
            #expect(
                HostedWorkspaceHelpers.findElement(
                    in: hosting,
                    identifier: WorkspaceAccessibilityID.ocrAvailabilityBadge
                ) != nil
            )
            await appModel.shutdown()
            return
        }

        // Local OCR engine is available (e.g. macOS Vision or Tesseract): run real OCR via hosted button.
        #expect(HostedWorkspaceHelpers.isAccessibilityEnabled(runOCRButton) == true)
        #expect(HostedWorkspaceHelpers.performAccessibilityPress(on: runOCRButton))

        let ocrFinished = await HostedWorkspaceHelpers.pumpMainRunLoop(timeout: 45.0) {
            guard !appModel.ocr.isRecognizing,
                  appModel.document.currentSection?.ocrApplied == true,
                  let text = HostedWorkspaceHelpers.findTextViews(in: hosting).first?.string else {
                return false
            }
            return text.localizedCaseInsensitiveContains("scanner recovered this sentence")
        }
        #expect(ocrFinished)
        #expect(appModel.ocr.error == nil)
        #expect((appModel.document.currentSection?.recognizedOCRChunkCount ?? 0) >= 1)

        await appModel.shutdown()
    }
}
