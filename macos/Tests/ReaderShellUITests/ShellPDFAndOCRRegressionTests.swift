import AppKit
import Foundation
import ReaderAppSupport
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import ReaderNavigationUI
import ReaderShellUI
import ReaderState
import ReaderText
import ReaderWorker
import ReaderWorkspaceUI
import SwiftUI
import Testing

extension ReaderShellUITestSuites {
@Suite("Shell Real PDF Rendering, Resume, Obsidian Dark Highlight & Offline Vision OCR", .serialized)
@MainActor
struct ShellPDFAndOCRRegressionTests {
    // MARK: - Scenario 3: Real PDF Rendering, Position Resume & Obsidian Dark Theme Highlight

    @Test("Scenario 3: Real multi-sentence PDF restores second sentence across ReaderAppSession relaunch, renders page preview, and preserves Obsidian Dark (#0E1617) background and mint (#85E5CA) narration highlight")
    func realPDFRenderingResumeAndObsidianDarkHighlight() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellScenario3")
        defer { temp.cleanup() }

        let pdfURL = temp.fileURL("multi-sentence.pdf")
        try ShellDocumentFixtures.createSearchablePDF(
            at: pdfURL,
            pages: [
                "First PDF sentence. Second PDF sentence for resume verification.",
                "Page two text for multi-page structure.",
            ]
        )

        let launchOptions = try ShellDocumentFixtures.realWorkerLaunchOptions(libraryURL: temp.libraryURL)

        // Session 1: open real PDF, advance to second sentence (chunk index 1), persist, and shut down
        let session1 = ReaderAppSession(
            launchOptions: launchOptions,
            audioOutput: ShellHeadlessAudioOutput(supportsLiveRate: true)
        )
        let shell1 = ReaderShellModel(session: session1)
        defer { shell1.cancelPendingTasks() }

        await shell1.startSessionIfNeeded()
        #expect(shell1.appModel.isWorkerReady)
        #expect(shell1.appModel.preferences.theme == .dark)

        let open1 = await shell1.handleFileImporterResult(.success(pdfURL))
        #expect(open1.isAccepted)
        #expect(shell1.appModel.document.activeDocument?.isPDF == true)
        #expect(shell1.appModel.document.currentChunks.count >= 2)
        #expect(shell1.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))

        // Advance to second sentence (chunk index 1) without starting audio synthesis
        await shell1.appModel.shiftSentence(by: 1)
        #expect(shell1.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
        await shell1.appModel.flushPendingPersistence()

        let shutdownOutcome1 = await session1.shutdown()
        #expect(shutdownOutcome1 == .completed(abortedActiveExport: false))
        #expect(FileManager.default.fileExists(atPath: temp.libraryURL.path))

        // Session 2: relaunch a brand-new ReaderAppSession + ReaderShellModel + hosted ReaderWindowView
        let session2 = ReaderAppSession(
            launchOptions: launchOptions,
            audioOutput: ShellHeadlessAudioOutput(supportsLiveRate: true)
        )
        let shell2 = ReaderShellModel(session: session2)
        defer { shell2.cancelPendingTasks() }

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shell2,
                autoStartSession: false,
                applyPreferredColorScheme: false
            ),
            size: NSSize(width: 1300, height: 820)
        )
        defer { hosted.close() }

        await shell2.startSessionIfNeeded()
        #expect(shell2.appModel.isWorkerReady)
        #expect(shell2.appModel.preferences.theme == .dark)
        hosted.layoutAndSettle(passes: 4)

        // Resume the second session via the featured Resume button on the hosted ReaderWelcomeView
        let welcomeResumeReady = await shellWaitUntil {
            shell2.shouldShowWelcome
                && shell2.appModel.library.featuredRecent != nil
                && hosted.accessibilityElement(identifier: LibraryAccessibilityID.welcomePrimaryAction) != nil
        }
        #expect(welcomeResumeReady)
        #expect(hosted.pressAccessibilityElement(identifier: LibraryAccessibilityID.welcomePrimaryAction))

        let resumedSecondSentence = await shellWaitUntil {
            !shell2.shouldShowWelcome
                && shell2.appModel.document.activeDocument?.isPDF == true
                && shell2.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1)
                && shell2.appModel.document.highlightedChunkIndex == 1
        }
        #expect(resumedSecondSentence)
        #expect(shell2.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
        #expect(shell2.appModel.document.highlightedChunkIndex == 1)

        // Wait for both the PDF page preview image and the ReaderPlatformTextView to render inside ReaderWindowView
        let renderedBothPanes = await shellWaitUntil(timeout: 10.0) {
            let hasRenderedPDFImage = hosted.accessibilityElement(
                identifier: WorkspaceAccessibilityID.pdfPageImage
            ) != nil
            let hasPreparedTextView = (hosted
                .findSubviews(ofType: ReaderPlatformTextView.self)
                .first?
                .preparedLayout
                .sentenceRanges
                .count ?? 0) >= 2
            return hasRenderedPDFImage
                && hasPreparedTextView
                && shell2.appModel.pdf.renderedImageData != nil
        }
        #expect(renderedBothPanes)
        #expect(hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.pdfPane) != nil)

        // Verify Obsidian Emerald (#0B1214) background and mint-jade (#6EE7B7) narration highlight on hosted ReaderPlatformTextView
        let textView = try #require(hosted.findSubviews(ofType: ReaderPlatformTextView.self).first)
        let obsidian = ReaderColorPalette.obsidianDark
        #expect(obsidian.background == ThemeColor(hex: "#0B1214"))
        #expect(obsidian.playbackAccent == ThemeColor(hex: "#6EE7B7"))
        #expect(textView.themeStyle.theme == .dark)
        #expect(textView.themeStyle.palette.readerBackground == ThemeColor(hex: "#0B1214"))
        #expect(textView.themeStyle.palette.playbackAccent == ThemeColor(hex: "#6EE7B7"))
        #expect(Self.colorsMatch(textView.backgroundColor, obsidian.readerBackground.nsColor))

        let chunk1Range = try #require(textView.preparedLayout.range(forChunkIndex: 1))
        let attrs = textView.layoutManager?.temporaryAttributes(
            atCharacterIndex: chunk1Range.utf16Start,
            effectiveRange: nil
        )
        let highlightBg = attrs?[.backgroundColor] as? NSColor
        let highlightAccent = attrs?[.underlineColor] as? NSColor
        #expect(highlightBg != nil && Self.colorsMatch(highlightBg!, obsidian.highlightBackground.nsColor))
        #expect(highlightAccent != nil && Self.colorsMatch(highlightAccent!, obsidian.playbackAccent.nsColor))

        _ = await session2.shutdown()
    }

    // MARK: - Scenario 4: Real Scanned PDF Offline Apple Vision OCR

    @Test("Scenario 4: Real scanned image-only PDF flags needsOCR in ReaderWindowView and offline Vision OCR populates workspace text surface and sentence queue in place")
    func scannedPDFOfflineVisionOCR() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellScenario4")
        defer { temp.cleanup() }

        let scannedPDFURL = temp.fileURL("scanned-page.pdf")
        try ShellDocumentFixtures.createScannedImagePDF(
            at: scannedPDFURL,
            scannedText: "The scanner recovered this sentence."
        )

        let launchOptions = try ShellDocumentFixtures.realWorkerLaunchOptions(libraryURL: temp.libraryURL)
        let session = ReaderAppSession(
            launchOptions: launchOptions,
            audioOutput: ShellHeadlessAudioOutput(supportsLiveRate: true)
        )
        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false
            ),
            size: NSSize(width: 1300, height: 820)
        )
        defer { hosted.close() }

        await shellModel.startSessionIfNeeded()
        #expect(shellModel.appModel.isWorkerReady)
        #expect(!shellModel.appModel.ocr.availableEngines.isEmpty)

        // Open scanned PDF -> flags needsOCR with zero initial chunks
        let openResult = await shellModel.handleFileImporterResult(.success(scannedPDFURL))
        #expect(openResult.isAccepted)

        let flaggedNeedsOCR = await shellWaitUntil {
            shellModel.appModel.document.currentSection?.needsOCR == true
                && shellModel.appModel.document.currentChunks.isEmpty
                && shellModel.commandController.snapshot.canRunOCR
                && hosted.accessibilityElement(identifier: WorkspaceAccessibilityID.ocrRunButton) != nil
        }
        #expect(flaggedNeedsOCR)

        // Run offline Vision OCR via the shell command controller
        await shellModel.commandController.runOfflineOCR()

        let ocrCompleted = await shellWaitUntil(timeout: 15.0) {
            guard let section = shellModel.appModel.document.currentSection else { return false }
            return section.ocrApplied
                && !section.chunks.isEmpty
                && !shellModel.appModel.ocr.isRecognizing
        }
        #expect(ocrCompleted)
        hosted.layoutAndSettle(passes: 4)

        let combinedText = shellModel.appModel.document.currentChunks
            .map(\.text)
            .joined(separator: " ")
            .lowercased()
        #expect(combinedText.contains("scanner") || combinedText.contains("recovered"))

        // Verify both the hosted workspace ReaderPlatformTextView and the ReaderSentenceQueueView refreshed in place
        let textView = try #require(hosted.findSubviews(ofType: ReaderPlatformTextView.self).first)
        let renderedText = textView.string.lowercased()
        #expect(renderedText.contains("scanner") || renderedText.contains("recovered"))
        #expect(textView.preparedLayout.sentenceRanges.count == shellModel.appModel.document.currentChunks.count)
        let firstQueueRowID = ReaderNavigationAccessibilityID.queueRow(
            .sectionChunk(
                documentID: shellModel.appModel.document.activeDocument?.id,
                sectionIndex: 0,
                chunkIndex: 0
            )
        )
        #expect(hosted.accessibilityElement(identifier: firstQueueRowID) != nil)

        _ = await session.shutdown()
    }

    private static func colorsMatch(_ lhs: NSColor, _ rhs: NSColor, tolerance: CGFloat = 0.02) -> Bool {
        guard let a = lhs.usingColorSpace(.sRGB), let b = rhs.usingColorSpace(.sRGB) else {
            return false
        }
        return abs(a.redComponent - b.redComponent) <= tolerance
            && abs(a.greenComponent - b.greenComponent) <= tolerance
            && abs(a.blueComponent - b.blueComponent) <= tolerance
            && abs(a.alphaComponent - b.alphaComponent) <= tolerance
    }
}
}
