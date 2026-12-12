import AppKit
import Foundation
import ReaderCore
import ReaderDesign
import ReaderSpeechUI
import ReaderState
import SwiftUI
import Testing

@Suite("Hosted WAV Export Flow, Overwrite Confirmation & Background Continuation", .serialized)
@MainActor
struct WAVExportHostedTests {
    @Test("Overwrite confirmation protects existing temporary file until explicitly confirmed")
    func overwriteConfirmationForExistingFile() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVOverwrite")
        defer { tempDir.cleanup() }

        let existingFile = tempDir.fileURL("Chapter 1 _ Intro.wav")
        try Data("EXISTING-SENTINEL".utf8).write(to: existingFile)

        let backend = MockSpeechBackend(initResult: InitResult(preferences: ReaderPreferences(speed: 1.35), weightsReady: true))
        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            try SpeechTestFixtures.makeMinimalWAVData().write(to: URL(fileURLWithPath: req.path))
            return ExportAudioResult(path: req.path)
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        await app.openDocument(path: tempDir.fileURL("book.epub").path)

        let presenter = StubWAVSavePanelPresenter(
            result: .selected(existingFile, overwriteConfirmed: false)
        )
        let controller = WAVExportFlowController(
            savePanelPresenter: presenter,
            revealInFinder: { _ in }
        )

        // Step 1: Selecting an existing path without overwrite confirmation halts before writing.
        await controller.beginExport(using: app, defaultDirectory: tempDir.rootURL)
        #expect(controller.pendingOverwriteURL == existingFile)
        #expect(await backend.exportRequests.isEmpty)
        #expect(try Data(contentsOf: existingFile) == Data("EXISTING-SENTINEL".utf8))

        // Verify suggested filename sanitized '/' to '_'.
        #expect(presenter.invocations.count == 1)
        #expect(presenter.invocations[0].suggestedFilename == "Chapter 1 _ Intro.wav")
        #expect(presenter.invocations[0].documentFormat == .epub)

        // Step 2: Cancelling overwrite preserves original file untouched.
        controller.cancelPendingOverwrite()
        #expect(controller.pendingOverwriteURL == nil)
        #expect(try Data(contentsOf: existingFile) == Data("EXISTING-SENTINEL".utf8))

        // Step 3: Selecting again and confirming overwrite writes WAV with selected speed (1.35×).
        await controller.beginExport(using: app, defaultDirectory: tempDir.rootURL)
        #expect(controller.pendingOverwriteURL == existingFile)
        await controller.confirmPendingOverwrite(using: app)

        #expect(controller.pendingOverwriteURL == nil)
        #expect(controller.presentedOutcome?.destinationURL == existingFile)
        #expect(controller.presentedOutcome?.job?.speed == 1.35)
        let requests = await backend.exportRequests
        #expect(requests.count == 1)
        #expect(requests[0].speed == 1.35)
        #expect(requests[0].texts == ["First sentence.", "Second sentence."])
        let written = try Data(contentsOf: existingFile)
        #expect(SynthesizeSpeechResult(wavData: written).isValidRIFFWave)

        await app.shutdown()
    }

    @Test("Extension normalization colliding with existing .wav file still requires overwrite confirmation")
    func extensionNormalizationCollisionRequiresConfirmation() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVExtCollision")
        defer { tempDir.cleanup() }

        let existingWithWav = tempDir.fileURL("chapter.wav")
        let returnedWithoutWav = tempDir.fileURL("chapter")
        try Data("OLD".utf8).write(to: existingWithWav)

        let backend = MockSpeechBackend()
        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        await app.openDocument(path: tempDir.fileURL("book.epub").path)

        // Even if presenter claimed overwriteConfirmed == true for "chapter", normalizing to "chapter.wav"
        // changed the target path so overwrite MUST be confirmed explicitly.
        let presenter = StubWAVSavePanelPresenter(
            result: .selected(returnedWithoutWav, overwriteConfirmed: true)
        )
        let controller = WAVExportFlowController(
            savePanelPresenter: presenter,
            revealInFinder: { _ in }
        )

        await controller.beginExport(using: app)
        #expect(controller.pendingOverwriteURL == existingWithWav)
        #expect(await backend.exportRequests.isEmpty)

        controller.cancelPendingOverwrite()
        await app.shutdown()
    }

    @Test("Blocker 1: Retry preserves failed job snapshot, rejects changed doc/section/route, and requires fresh overwrite approval")
    func retryPreservesSnapshotRejectsChangesAndRequiresFreshOverwrite() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVRetrySafety")
        defer { tempDir.cleanup() }

        let destination = tempDir.fileURL("retry_target.wav")
        let shouldFail = LockedExportFlag(true)

        let backend = MockSpeechBackend(initResult: InitResult(weightsReady: true))
        await backend.setOpenHandler { req in
            if req.path.hasSuffix("second.epub") {
                return SpeechTestFixtures.makeDocument(
                    id: req.document,
                    path: req.path,
                    title: "Second Book",
                    format: .epub,
                    sections: [
                        SpeechTestFixtures.makeSection(index: 0, title: "Other Ch 1", texts: ["Other sentence."]),
                    ]
                )
            }
            return SpeechTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "First Book",
                format: .epub,
                sections: [
                    SpeechTestFixtures.makeSection(index: 0, title: "Chapter 1", texts: ["Sentence A."]),
                    SpeechTestFixtures.makeSection(index: 1, title: "Chapter 2", texts: ["Sentence B."]),
                ]
            )
        }
        await backend.setExportAudioHandler { req, onProgress in
            if shouldFail.value {
                throw ReaderError.exportFailed(message: "Temporary write failure.")
            }
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            try SpeechTestFixtures.makeMinimalWAVData().write(to: URL(fileURLWithPath: req.path))
            return ExportAudioResult(path: req.path)
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        let firstBookPath = tempDir.fileURL("first.epub").path
        let secondBookPath = tempDir.fileURL("second.epub").path
        await app.openDocument(path: firstBookPath)

        let controller = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(result: .selected(destination, overwriteConfirmed: true)),
            revealInFinder: { _ in }
        )

        // Initial export fails -> snapshot preserved on lastFailedJob.
        await controller.beginExport(using: app)
        #expect(await backend.exportRequests.count == 1)
        #expect(controller.lastFailedJob?.documentTitle == "First Book")
        #expect(controller.lastFailedJob?.sectionIndex == 0)
        #expect(controller.lastFailedJob?.destinationURL == destination)
        #expect(controller.lastFailedJob?.speechTarget == .localDefault)

        shouldFail.value = false

        // 1) Section changed -> retry rejected without hitting backend.
        await app.navigate(toSection: 1, chunk: 0)
        await controller.retryLastExport(using: app)
        if case let .interrupted(message) = controller.presentedOutcome {
            #expect(message.contains("changed"))
        } else {
            Issue.record("Expected .interrupted when retrying after section changed")
        }
        #expect(await backend.exportRequests.count == 1)

        // 2) Route changed (local -> remote) -> retry rejected even on original section!
        await app.navigate(toSection: 0, chunk: 0)
        await app.configureSpeech(backend: "https://remote.example.ts.net", repo: "pocket_tts_english_q8_0")
        #expect(app.speechSettings.activeTarget.isRemote)
        await controller.retryLastExport(using: app)
        if case let .interrupted(message) = controller.presentedOutcome {
            #expect(message.contains("backend") || message.contains("routing"))
        } else {
            Issue.record("Expected .interrupted when retrying after speech route changed")
        }
        #expect(await backend.exportRequests.count == 1)

        // Restore local route, then switch document -> retry rejected!
        await app.resetSpeechToLocalDefault()
        await app.openDocument(path: secondBookPath)
        await controller.retryLastExport(using: app)
        if case let .interrupted(message) = controller.presentedOutcome {
            #expect(message.contains("changed"))
        } else {
            Issue.record("Expected .interrupted when retrying after document changed")
        }
        #expect(await backend.exportRequests.count == 1)

        // 3) Re-fail on Second Book, then create a NEW file at destination after the failure ->
        // retry MUST require fresh overwrite approval instead of clobbering the newly created file!
        shouldFail.value = true
        let secondDest = tempDir.fileURL("newly_created_before_retry.wav")
        let retryController = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(result: .selected(secondDest, overwriteConfirmed: true)),
            revealInFinder: { _ in }
        )
        await retryController.beginExport(using: app)
        #expect(await backend.exportRequests.count == 2)
        #expect(retryController.lastFailedJob?.destinationURL == secondDest)

        // Simulate another process creating a file at secondDest after failure.
        try Data("NEWLY-CREATED-USER-FILE".utf8).write(to: secondDest)
        shouldFail.value = false

        await retryController.retryLastExport(using: app)
        #expect(retryController.pendingOverwriteURL == secondDest)
        #expect(await backend.exportRequests.count == 2)
        #expect(try Data(contentsOf: secondDest) == Data("NEWLY-CREATED-USER-FILE".utf8))

        // Cancelling keeps sentinel untouched and preserves lastFailedJob.
        retryController.cancelPendingOverwrite()
        #expect(retryController.pendingOverwriteURL == nil)
        #expect(try Data(contentsOf: secondDest) == Data("NEWLY-CREATED-USER-FILE".utf8))

        // Retrying again and explicitly confirming overwrite writes valid WAV.
        await retryController.retryLastExport(using: app)
        #expect(retryController.pendingOverwriteURL == secondDest)
        await retryController.confirmPendingOverwrite(using: app)
        #expect(await backend.exportRequests.count == 3)
        #expect(retryController.presentedOutcome?.destinationURL == secondDest)
        #expect(SynthesizeSpeechResult(wavData: try Data(contentsOf: secondDest)).isValidRIFFWave)

        await app.shutdown()
    }

    @Test("Blocker 1: Source document is protected before every submission including canonicalized aliases and extension collisions")
    func sourceDocumentProtectionAcrossAliasesAndNormalizedExtensions() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVSourceProtect")
        defer { tempDir.cleanup() }

        let realDir = tempDir.fileURL("real")
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let dirSymlink = tempDir.fileURL("alias_dir")
        try FileManager.default.createSymbolicLink(at: dirSymlink, withDestinationURL: realDir)

        // Case 1: Source file with .wav extension + normalized extension collision & symlinked directory alias.
        let sourceWavDoc = realDir.appendingPathComponent("source_doc.wav")
        try Data("PROTECTED-SOURCE-WAV".utf8).write(to: sourceWavDoc)

        let backend = MockSpeechBackend()
        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        await app.openDocument(path: sourceWavDoc.path)

        // Selecting without ".wav" normalizes to source_doc.wav -> must be blocked BEFORE overwrite prompt or submission!
        let extCollisionController = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(
                result: .selected(realDir.appendingPathComponent("source_doc"), overwriteConfirmed: true)
            ),
            revealInFinder: { _ in }
        )
        await extCollisionController.beginExport(using: app)
        #expect(extCollisionController.pendingOverwriteURL == nil)
        #expect(await backend.exportRequests.isEmpty)
        if case let .interrupted(message) = extCollisionController.presentedOutcome {
            #expect(message.contains("source document"))
        } else {
            Issue.record("Expected .interrupted for normalized extension collision with source document")
        }
        #expect(try Data(contentsOf: sourceWavDoc) == Data("PROTECTED-SOURCE-WAV".utf8))

        // Selecting via symlinked directory alias without extension -> also blocked!
        let dirAliasController = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(
                result: .selected(dirSymlink.appendingPathComponent("source_doc"), overwriteConfirmed: true)
            ),
            revealInFinder: { _ in }
        )
        await dirAliasController.beginExport(using: app)
        #expect(dirAliasController.pendingOverwriteURL == nil)
        #expect(await backend.exportRequests.isEmpty)
        if case .interrupted = dirAliasController.presentedOutcome {} else {
            Issue.record("Expected .interrupted for symlinked directory alias collision")
        }

        // Case 2: Standard EPUB source file protected against symlinked .wav alias, hardlink .wav alias,
        // and late symlink swap during overwrite confirmation!
        let epubSource = realDir.appendingPathComponent("novel.epub")
        try Data("PROTECTED-EPUB-BYTES".utf8).write(to: epubSource)
        await app.openDocument(path: epubSource.path)

        let symlinkAlias = tempDir.fileURL("novel_alias.wav")
        try FileManager.default.createSymbolicLink(at: symlinkAlias, withDestinationURL: epubSource)
        let symlinkController = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(
                result: .selected(symlinkAlias, overwriteConfirmed: true)
            ),
            revealInFinder: { _ in }
        )
        await symlinkController.beginExport(using: app)
        #expect(symlinkController.pendingOverwriteURL == nil)
        #expect(await backend.exportRequests.isEmpty)
        if case .interrupted = symlinkController.presentedOutcome {} else {
            Issue.record("Expected .interrupted for symlinked .wav alias to source document")
        }

        let hardlinkAlias = tempDir.fileURL("novel_hardlink.wav")
        try FileManager.default.linkItem(at: epubSource, to: hardlinkAlias)
        let hardlinkController = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(
                result: .selected(hardlinkAlias, overwriteConfirmed: true)
            ),
            revealInFinder: { _ in }
        )
        await hardlinkController.beginExport(using: app)
        #expect(hardlinkController.pendingOverwriteURL == nil)
        #expect(await backend.exportRequests.isEmpty)
        if case .interrupted = hardlinkController.presentedOutcome {} else {
            Issue.record("Expected .interrupted for hardlinked .wav alias to source document")
        }

        // Late alias swap: destination starts as a separate file, overwrite prompt opens,
        // file is swapped to symlink pointing at epubSource before confirmation -> blocked before submission!
        let swappedTarget = tempDir.fileURL("swapped_before_confirm.wav")
        try Data("OLD-AUDIO".utf8).write(to: swappedTarget)
        let swapController = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(
                result: .selected(swappedTarget, overwriteConfirmed: false)
            ),
            revealInFinder: { _ in }
        )
        await swapController.beginExport(using: app)
        #expect(swapController.pendingOverwriteURL == swappedTarget)

        try FileManager.default.removeItem(at: swappedTarget)
        try FileManager.default.createSymbolicLink(at: swappedTarget, withDestinationURL: epubSource)

        await swapController.confirmPendingOverwrite(using: app)
        #expect(await backend.exportRequests.isEmpty)
        if case let .interrupted(message) = swapController.presentedOutcome {
            #expect(message.contains("source document"))
        } else {
            Issue.record("Expected .interrupted when destination became an alias to source document before confirmation")
        }
        #expect(try Data(contentsOf: epubSource) == Data("PROTECTED-EPUB-BYTES".utf8))

        await app.shutdown()
    }

    @Test("Blocker 2: Actual wavExportPresentation modifier alert Replace & Cancel actions work without dismissal race and revalidate document changes")
    func actualPresentationModifierAlertActionsAndDocumentChange() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVPresentationAlert")
        defer { tempDir.cleanup() }

        let existingFile = tempDir.fileURL("existing_export.wav")
        try Data("SENTINEL-BEFORE-REPLACE".utf8).write(to: existingFile)

        let backend = MockSpeechBackend(initResult: InitResult(weightsReady: true))
        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            try SpeechTestFixtures.makeMinimalWAVData().write(to: URL(fileURLWithPath: req.path))
            return ExportAudioResult(path: req.path)
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        let doc1 = tempDir.fileURL("book_one.epub").path
        let doc2 = tempDir.fileURL("book_two.epub").path
        await app.openDocument(path: doc1)

        var successCount = 0
        let controller = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(
                result: .selected(existingFile, overwriteConfirmed: false)
            ),
            revealInFinder: { _ in },
            onExportSucceeded: { _ in successCount += 1 }
        )

        let fixture = HostedSpeechFixture(
            rootView: VStack {
                Text("Reader Host")
                WAVExportStatusBanner(appModel: app, controller: controller)
            }
            .frame(width: 480, height: 220)
            .wavExportPresentation(appModel: app, controller: controller),
            size: NSSize(width: 520, height: 260)
        )
        defer { fixture.close() }

        // Action 1: Cancel on the real SwiftUI .alert sheet leaves file untouched.
        await controller.beginExport(using: app)
        #expect(controller.pendingOverwriteURL == existingFile)
        fixture.layoutAndSettle()

        let cancelSheetAppeared = await waitUntil {
            fixture.layoutAndSettle(passes: 1)
            return !fixture.presentedSheetWindows().isEmpty
        }
        #expect(cancelSheetAppeared)
        #expect(fixture.pressSheetButton(titled: "Cancel"))
        let cancelDismissed = await waitUntil {
            controller.pendingOverwriteURL == nil && fixture.presentedSheetWindows().isEmpty
        }
        #expect(cancelDismissed)
        #expect(await backend.exportRequests.isEmpty)
        #expect(try Data(contentsOf: existingFile) == Data("SENTINEL-BEFORE-REPLACE".utf8))

        // Action 2: Replace on the real SwiftUI .alert sheet consumes destination synchronously before
        // alert dismissal sets isPresented=false, so export actually runs and completes!
        await controller.beginExport(using: app)
        #expect(controller.pendingOverwriteURL == existingFile)
        fixture.layoutAndSettle()

        let replaceSheetAppeared = await waitUntil {
            fixture.layoutAndSettle(passes: 1)
            return !fixture.presentedSheetWindows().isEmpty
        }
        #expect(replaceSheetAppeared)
        #expect(fixture.pressSheetButton(titled: "Replace"))

        let replaceCompleted = await waitUntil {
            fixture.layoutAndSettle(passes: 1)
            return controller.presentedOutcome?.destinationURL == existingFile && !app.export.isExporting
        }
        #expect(replaceCompleted)
        #expect(await backend.exportRequests.count == 1)
        #expect(successCount == 1)
        #expect(SynthesizeSpeechResult(wavData: try Data(contentsOf: existingFile)).isValidRIFFWave)

        // Action 3: Change document while the real alert is presented -> pressing Replace rejects cleanly!
        try Data("SENTINEL-DOC-CHANGE".utf8).write(to: existingFile)
        await controller.beginExport(using: app)
        #expect(controller.pendingOverwriteURL == existingFile)
        fixture.layoutAndSettle()

        let thirdSheetAppeared = await waitUntil {
            fixture.layoutAndSettle(passes: 1)
            return !fixture.presentedSheetWindows().isEmpty
        }
        #expect(thirdSheetAppeared)

        // Open a different document before user clicks Replace!
        await app.openDocument(path: doc2)
        #expect(fixture.pressSheetButton(titled: "Replace"))

        let docChangeRejected = await waitUntil {
            fixture.layoutAndSettle(passes: 1)
            if case .interrupted = controller.presentedOutcome { return true }
            return false
        }
        #expect(docChangeRejected)
        #expect(await backend.exportRequests.count == 1)
        #expect(try Data(contentsOf: existingFile) == Data("SENTINEL-DOC-CHANGE".utf8))

        await app.shutdown()
    }

    @Test("Blocker 3: Progress sheet, reopening, and outcomes preserve immutable submission metadata even after remote-to-local and document changes; preflight revalidates changes")
    func immutableJobMetadataAcrossDismissalReopenOutcomeAndPreflightRevalidation() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVImmutableMeta")
        defer { tempDir.cleanup() }
        let destination = tempDir.fileURL("remote_chapter.wav")

        let exportGate = SpeechTestGate()
        let remoteModel = SpeechModel(
            repo: "kokoro_82m_q8_0",
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            voices: ["default", "narrator_remote"],
            isManaged: true
        )
        let backend = MockSpeechBackend(
            initResult: InitResult(
                preferences: ReaderPreferences(
                    speed: 1.65,
                    speechBackend: "https://remote-speech.example.ts.net",
                    speechModel: remoteModel,
                    speechModelVoice: "narrator_remote"
                ),
                weightsReady: true
            )
        )
        await backend.setOpenHandler { req in
            if req.path.hasSuffix("other.pdf") {
                return SpeechTestFixtures.makeDocument(
                    id: req.document,
                    path: req.path,
                    title: "Other Manual",
                    format: .pdf,
                    sections: [
                        SpeechTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["PDF page one."], pageNumber: 1),
                    ]
                )
            }
            return SpeechTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Remote Book",
                format: .epub,
                sections: [
                    SpeechTestFixtures.makeSection(index: 0, title: "Chapter One", texts: ["Alpha.", "Beta."]),
                ]
            )
        }
        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: 1, total: req.texts.count))
            await exportGate.enterAndWait()
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            return ExportAudioResult(path: req.path)
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        await app.openDocument(path: tempDir.fileURL("remote_book.epub").path)

        let controller = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(result: .selected(destination, overwriteConfirmed: true)),
            revealInFinder: { _ in }
        )

        let exportTask = Task {
            await controller.beginExport(using: app)
        }
        await exportGate.waitUntilEntered()
        let enteredProgress = await waitUntil {
            app.export.isExporting && app.export.progress == ExportProgress(completed: 1, total: 2)
        }
        #expect(enteredProgress)

        // Dismiss progress sheet, then mutate EVERYTHING while the remote export is still in-flight:
        // switch speech settings from remote server -> local default, change speed & voice, open a PDF!
        app.dismissExportProgress()
        await app.resetSpeechToLocalDefault()
        await app.setSpeed(0.75)
        await app.openDocument(path: tempDir.fileURL("other.pdf").path)

        #expect(!app.speechSettings.activeTarget.isRemote)
        #expect(app.document.activeDocument?.title == "Other Manual")

        // Background banner while dismissed must still describe the immutable remote job!
        let bannerFixture = HostedSpeechFixture(
            rootView: WAVExportStatusBanner(appModel: app, controller: controller).padding(),
            size: NSSize(width: 660, height: 180)
        )
        defer { bannerFixture.close() }
        let bgBannerText = bannerFixture.allAccessibilityText().joined(separator: " | ")
        #expect(bgBannerText.contains("Remote Book"))
        #expect(bgBannerText.contains("Chapter One"))
        #expect(bgBannerText.contains("https://remote-speech.example.ts.net"))

        // Reopen progress sheet -> MUST STILL show immutable remote metadata and NEVER describe it as local!
        app.presentExportProgress()
        let reopenedSheet = HostedSpeechFixture(
            rootView: WAVExportProgressSheet(appModel: app, controller: controller),
            size: NSSize(width: 520, height: 400)
        )
        defer { reopenedSheet.close() }

        let summaryEl = try #require(reopenedSheet.accessibilityElement(identifier: SpeechAccessibilityID.exportProgressSummary))
        let summaryText = HostedSpeechFixture.accessibilityLabel(of: summaryEl)
            ?? HostedSpeechFixture.accessibilityValueString(of: summaryEl) ?? ""
        #expect(summaryText.contains("Remote Book"))
        #expect(summaryText.contains("Chapter One"))
        #expect(summaryText.contains("1.65×"))
        #expect(summaryText.contains("narrator_remote"))
        #expect(summaryText.contains("https://remote-speech.example.ts.net"))
        #expect(!summaryText.contains("Other Manual"))
        #expect(!summaryText.contains("0.75×"))

        let privacyEl = try #require(reopenedSheet.accessibilityElement(identifier: SpeechAccessibilityID.exportProgressPrivacyNote))
        let privacyText = HostedSpeechFixture.accessibilityLabel(of: privacyEl) ?? ""
        #expect(privacyText.contains("https://remote-speech.example.ts.net"))
        #expect(!privacyText.contains("synthesized locally on this Mac"))

        // Complete the export -> outcome banner preserves immutable remote job metadata!
        app.dismissExportProgress()
        await exportGate.release()
        await exportTask.value
        bannerFixture.layoutAndSettle()

        #expect(controller.presentedOutcome?.job?.documentTitle == "Remote Book")
        #expect(controller.presentedOutcome?.job?.sectionTitle == "Chapter One")
        #expect(controller.presentedOutcome?.job?.speed == 1.65)
        #expect(controller.presentedOutcome?.job?.voice == "narrator_remote")
        #expect(controller.presentedOutcome?.job?.speechTarget.backend == "https://remote-speech.example.ts.net")

        let outcomeMetaEl = try #require(bannerFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeMetadata))
        let outcomeMetaText = HostedSpeechFixture.accessibilityLabel(of: outcomeMetaEl)
            ?? HostedSpeechFixture.accessibilityValueString(of: outcomeMetaEl) ?? ""
        #expect(outcomeMetaText.contains("Remote Book"))
        #expect(outcomeMetaText.contains("1.65×"))
        #expect(outcomeMetaText.contains("narrator_remote"))
        #expect(outcomeMetaText.contains("https://remote-speech.example.ts.net"))

        // Preflight revalidation: changing speech route while save panel is open aborts safely!
        let panelGate = SpeechTestGate()
        let gatedController = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter { _ in
                await panelGate.enterAndWait()
                return .selected(tempDir.fileURL("route_changed.wav"), overwriteConfirmed: true)
            },
            revealInFinder: { _ in }
        )
        let beginTask = Task {
            await gatedController.beginExport(using: app)
        }
        await panelGate.waitUntilEntered()
        await app.configureSpeech(backend: "https://changed-mid-panel.example.ts.net", repo: "pocket_tts_english_q8_0")
        await panelGate.release()
        await beginTask.value

        if case let .interrupted(message) = gatedController.presentedOutcome {
            #expect(message.contains("backend") || message.contains("routing"))
        } else {
            Issue.record("Expected .interrupted when speech backend changed while choosing destination")
        }
        #expect(await backend.exportRequests.count == 1)

        // Preflight revalidation: changing speed while overwrite confirmation is pending aborts safely!
        let existingForSpeedCheck = tempDir.fileURL("speed_change_confirm.wav")
        try Data("KEEP".utf8).write(to: existingForSpeedCheck)
        let speedCheckController = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(
                result: .selected(existingForSpeedCheck, overwriteConfirmed: false)
            ),
            revealInFinder: { _ in }
        )
        await speedCheckController.beginExport(using: app)
        #expect(speedCheckController.pendingOverwriteURL == existingForSpeedCheck)
        await app.setSpeed(1.9)
        await speedCheckController.confirmPendingOverwrite(using: app)
        if case let .interrupted(message) = speedCheckController.presentedOutcome {
            #expect(message.contains("speed") || message.contains("voice"))
        } else {
            Issue.record("Expected .interrupted when narration speed changed before confirming overwrite")
        }
        #expect(await backend.exportRequests.count == 1)

        await app.shutdown()
    }

    @Test("Blocker 5: Idempotent terminal callbacks across SwiftUI observation and retained destination for externally initiated failures")
    func idempotentCallbacksAndExternalFailureDestinationRetention() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVIdempotent")
        defer { tempDir.cleanup() }

        let managedSuccessURL = tempDir.fileURL("managed_ok.wav")
        let managedFailURL = tempDir.fileURL("managed_fail.wav")
        let externalFailURL = tempDir.fileURL("external_fail.wav")
        let externalSuccessURL = tempDir.fileURL("external_ok.wav")

        let failMode = LockedExportFlag(false)
        let backend = MockSpeechBackend(initResult: InitResult(weightsReady: true))
        await backend.setExportAudioHandler { req, onProgress in
            if failMode.value {
                throw ReaderError.exportFailed(message: "Synthetic export failure for \(URL(fileURLWithPath: req.path).lastPathComponent)")
            }
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            return ExportAudioResult(path: req.path)
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        await app.openDocument(path: tempDir.fileURL("book.epub").path)

        var succeededURLs: [URL] = []
        var failedErrors: [ReaderError] = []
        let nextSelection = LockedURLBox(managedSuccessURL)

        let controller = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter { _ in
                .selected(nextSelection.value, overwriteConfirmed: true)
            },
            revealInFinder: { _ in },
            onExportSucceeded: { url in succeededURLs.append(url) },
            onExportFailed: { err in failedErrors.append(err) }
        )

        // Mount actual wavExportPresentation modifier so SwiftUI .onChange AND Observation both run!
        let fixture = HostedSpeechFixture(
            rootView: Text("Export Observer Host")
                .frame(width: 320, height: 120)
                .wavExportPresentation(appModel: app, controller: controller),
            size: NSSize(width: 360, height: 160)
        )
        defer { fixture.close() }

        // 1) Managed success: callback fires EXACTLY once even after SwiftUI settles & manual sync.
        failMode.value = false
        nextSelection.value = managedSuccessURL
        await controller.beginExport(using: app)
        fixture.layoutAndSettle(passes: 5)
        controller.synchronizeExternalCompletion(from: app)
        #expect(succeededURLs == [managedSuccessURL])
        #expect(failedErrors.isEmpty)

        // 2) Managed failure: callback fires EXACTLY once even after SwiftUI settles & manual sync.
        failMode.value = true
        nextSelection.value = managedFailURL
        await controller.beginExport(using: app)
        fixture.layoutAndSettle(passes: 5)
        controller.synchronizeExternalCompletion(from: app)
        #expect(succeededURLs.count == 1)
        #expect(failedErrors.count == 1)
        #expect(controller.presentedOutcome?.destinationURL == managedFailURL)

        // 3) Externally initiated failure (bypasses controller.beginExport):
        // destinationURL MUST be retained as externalFailURL (NOT nil and NOT stale managedFailURL!),
        // and callback MUST fire EXACTLY once!
        failMode.value = true
        await app.exportCurrentSection(to: externalFailURL.path)
        let sawExternalFailure = await waitUntil {
            fixture.layoutAndSettle(passes: 1)
            return failedErrors.count >= 2 && controller.presentedOutcome?.destinationURL == externalFailURL
        }
        #expect(sawExternalFailure)
        fixture.layoutAndSettle(passes: 5)
        controller.synchronizeExternalCompletion(from: app)
        #expect(failedErrors.count == 2)
        #expect(controller.presentedOutcome?.destinationURL == externalFailURL)
        #expect(controller.lastFailedJob?.destinationURL == externalFailURL)

        // 4) Externally initiated success: callback fires EXACTLY once!
        failMode.value = false
        await app.exportCurrentSection(to: externalSuccessURL.path)
        let sawExternalSuccess = await waitUntil {
            fixture.layoutAndSettle(passes: 1)
            return succeededURLs.count >= 2 && controller.presentedOutcome?.destinationURL == externalSuccessURL
        }
        #expect(sawExternalSuccess)
        fixture.layoutAndSettle(passes: 5)
        controller.synchronizeExternalCompletion(from: app)
        #expect(succeededURLs == [managedSuccessURL, externalSuccessURL])
        #expect(failedErrors.count == 2)

        await app.shutdown()
    }

    @Test("Progress sheet has no misleading Cancel button, supports background dismissal, keyboard Return, reopening, no conflicting writes, and final success")
    func progressDismissalReopeningAndNoConflictingWrites() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVProgress")
        defer { tempDir.cleanup() }
        let destination = tempDir.fileURL("chapter1.wav")

        let exportGate = SpeechTestGate()
        let backend = MockSpeechBackend(
            initResult: InitResult(preferences: ReaderPreferences(speed: 1.5), weightsReady: true)
        )
        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: 1, total: req.texts.count))
            await exportGate.enterAndWait()
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            return ExportAudioResult(path: req.path)
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        await app.openDocument(path: tempDir.fileURL("book.epub").path)

        var revealedURLs: [URL] = []
        let presenter = StubWAVSavePanelPresenter(
            result: .selected(destination, overwriteConfirmed: true)
        )
        let controller = WAVExportFlowController(
            savePanelPresenter: presenter,
            revealInFinder: { url in revealedURLs.append(url) }
        )

        let exportTask = Task {
            await controller.beginExport(using: app, defaultDirectory: tempDir.rootURL)
        }
        await exportGate.waitUntilEntered()
        let sawIntermediate = await waitUntil {
            app.export.isExporting
                && app.export.isProgressPresented
                && app.export.progress == ExportProgress(completed: 1, total: 2)
        }
        #expect(sawIntermediate)

        // Host the progress sheet and verify truthful progress, speed readout, and NO Cancel button.
        let progressFixture = HostedSpeechFixture(
            rootView: WAVExportProgressSheet(appModel: app, controller: controller),
            size: NSSize(width: 500, height: 380)
        )
        defer { progressFixture.close() }
        let progressTexts = progressFixture.allAccessibilityText().joined(separator: " | ")
        #expect(progressTexts.contains("1.50×") || progressTexts.contains("Exporting WAV · 1 of 2"))
        #expect(progressFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportProgressBar) != nil)
        #expect(progressFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportProgressNonCancelNote) != nil)
        #expect(progressFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportHideProgressButton) != nil)
        let hasCancelButton = progressFixture.allAccessibilityElements().contains { element in
            guard let label = HostedSpeechFixture.accessibilityLabel(of: element) else { return false }
            return label.caseInsensitiveCompare("Cancel") == .orderedSame
                || label.caseInsensitiveCompare("Cancel Export") == .orderedSame
        }
        #expect(!hasCancelButton)

        // Keyboard Return triggers default action ("Continue in Background").
        #expect(progressFixture.performKeyEquivalent(characters: "\r", keyCode: 36))
        #expect(app.export.isExporting)
        #expect(app.export.isProgressDismissed)
        #expect(!app.canExportSection)

        // Shell capabilities reflect background export and reopen progress without starting a second export!
        let capabilities = SpeechShellCapabilities(appModel: app, exportController: controller)
        #expect(capabilities.canTriggerExportCommand)
        #expect(capabilities.exportCommandTitle == "Show WAV Export Progress…")

        // Attempting to start another export while one is active reopens progress instead of calling save panel!
        await controller.beginExport(using: app)
        #expect(presenter.invocations.count == 1)
        #expect(app.export.isProgressPresented)

        // Dismiss again and verify WAVExportStatusBanner shows background banner + Show Progress button.
        app.dismissExportProgress()
        let bannerFixture = HostedSpeechFixture(
            rootView: VStack(spacing: 12) {
                WAVExportButton(appModel: app, controller: controller)
                WAVExportStatusBanner(appModel: app, controller: controller)
            }.padding(),
            size: NSSize(width: 620, height: 180)
        )
        defer { bannerFixture.close() }
        #expect(bannerFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportBackgroundBanner) != nil)
        #expect(bannerFixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.exportReopenProgressButton))
        #expect(app.export.isProgressPresented)

        // Dismiss progress once more, then let export finish in the background -> final success banner appears!
        app.dismissExportProgress()
        await exportGate.release()
        await exportTask.value

        #expect(!app.export.isExporting)
        #expect(controller.presentedOutcome?.destinationURL == destination)
        bannerFixture.layoutAndSettle()

        #expect(bannerFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeBanner) != nil)
        #expect(bannerFixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeRevealButton))
        #expect(revealedURLs == [destination])

        #expect(bannerFixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeDismissButton))
        #expect(controller.presentedOutcome == nil)

        await app.shutdown()
    }

    @Test("Export failure surfaces error banner with working Retry, hides obsolete Retry Connection after reconnect, and section change during save panel aborts safely")
    func exportFailureRetryReconnectVisibilityAndSectionChangeGuard() async throws {
        let tempDir = try TemporarySpeechTestDirectory(prefix: "WAVErrorRetry")
        defer { tempDir.cleanup() }
        let destination = tempDir.fileURL("page1.wav")

        let failMode = LockedExportMode(.workerCrash)
        let backend = MockSpeechBackend()
        await backend.setOpenHandler { req in
            SpeechTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Scanned Manual",
                format: .pdf,
                sections: [
                    SpeechTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Page one."], pageNumber: 1),
                    SpeechTestFixtures.makeSection(index: 1, title: "Page 2", texts: ["Page two."], pageNumber: 2),
                ]
            )
        }
        await backend.setExportAudioHandler { req, _ in
            switch failMode.value {
            case .workerCrash:
                throw ReaderError.workerTerminated(detail: "Worker exited unexpectedly.")
            case .transientError:
                failMode.value = .succeed
                throw ReaderError.exportFailed(message: "Disk temporarily unavailable.")
            case .succeed:
                return ExportAudioResult(path: req.path)
            }
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        await app.openDocument(path: tempDir.fileURL("manual.pdf").path)

        let capabilities = SpeechShellCapabilities(
            appModel: app,
            exportController: WAVExportFlowController(
                savePanelPresenter: StubWAVSavePanelPresenter(result: .cancelled),
                revealInFinder: { _ in }
            )
        )
        #expect(capabilities.exportCommandTitle == "Export Page WAV…")

        // Case A: Worker crash during export shows Retry Connection, then hides obsolete Retry Connection
        // immediately after worker reconnects!
        let controller = WAVExportFlowController(
            savePanelPresenter: StubWAVSavePanelPresenter(result: .selected(destination, overwriteConfirmed: true)),
            revealInFinder: { _ in }
        )
        await controller.beginExport(using: app)
        #expect(!app.isWorkerReady)
        if case .failed(.workerTerminated, destinationURL: destination, job: _) = controller.presentedOutcome {} else {
            Issue.record("Expected workerTerminated failure outcome")
        }

        let bannerFixture = HostedSpeechFixture(
            rootView: WAVExportStatusBanner(appModel: app, controller: controller).padding(),
            size: NSSize(width: 640, height: 140)
        )
        defer { bannerFixture.close() }
        #expect(bannerFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeReconnectButton) != nil)
        #expect(bannerFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeRetryButton) == nil)

        // Reconnect worker -> obsolete "Retry Connection" disappears and normal Retry/Choose Destination appear!
        failMode.value = .succeed
        #expect(bannerFixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeReconnectButton))
        let reconnected = await waitUntil { app.isWorkerReady && app.canExportSection }
        #expect(reconnected)
        bannerFixture.layoutAndSettle()

        #expect(bannerFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeReconnectButton) == nil)
        #expect(bannerFixture.accessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeRetryButton) != nil)

        // Pressing Retry now succeeds to the same destination.
        #expect(bannerFixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeRetryButton))
        let retriedSuccess = await waitUntil {
            controller.presentedOutcome?.destinationURL == destination && controller.presentedOutcome?.error == nil
        }
        #expect(retriedSuccess)
        #expect(await backend.exportRequests.count == 2)

        // Case B: Switching section while save panel is open refuses to export the wrong section.
        let panelGate = SpeechTestGate()
        let gatedPresenter = StubWAVSavePanelPresenter { _ in
            await panelGate.enterAndWait()
            return .selected(tempDir.fileURL("wrong_section.wav"), overwriteConfirmed: true)
        }
        let guardedController = WAVExportFlowController(
            savePanelPresenter: gatedPresenter,
            revealInFinder: { _ in }
        )

        let beginTask = Task {
            await guardedController.beginExport(using: app)
        }
        await panelGate.waitUntilEntered()
        #expect(guardedController.isChoosingDestination)

        // Double-invocation while save panel is open does not open a second panel!
        await guardedController.beginExport(using: app)
        #expect(gatedPresenter.invocations.count == 1)

        // Navigate to page 2 while panel is open, then return a URL from panel.
        await app.navigate(toSection: 1, chunk: 0)
        await panelGate.release()
        await beginTask.value

        if case let .interrupted(message) = guardedController.presentedOutcome {
            #expect(message.contains("changed"))
        } else {
            Issue.record("Expected .interrupted outcome when section changed while save panel was open")
        }
        #expect(await backend.exportRequests.count == 2)

        await app.shutdown()
    }
}

private enum ExportTestFailMode: Sendable {
    case workerCrash
    case transientError
    case succeed
}

private final class LockedExportMode: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: ExportTestFailMode

    init(_ initial: ExportTestFailMode) {
        self.storage = initial
    }

    var value: ExportTestFailMode {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

private final class LockedExportFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ initial: Bool) {
        self.storage = initial
    }

    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

private final class LockedURLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: URL

    init(_ initial: URL) {
        self.storage = initial
    }

    var value: URL {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}
