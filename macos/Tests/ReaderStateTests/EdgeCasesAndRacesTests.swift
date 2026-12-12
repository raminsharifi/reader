import Foundation
import ReaderCore
import ReaderState
import Testing

@Suite("Additional Edge Cases, Failure Paths & Cross-Domain Races")
@MainActor
struct EdgeCasesAndRacesTests {
    @Test("Export progress dismissal keeps tracking job, disallows conflicting export, empty section fails validation, and switching documents does not abort export")
    func exportEdgeCases() async {
        let exportGate = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            if req.path == "/books/empty-sec.epub" {
                return TestFixtures.makeDocument(
                    id: req.document,
                    path: req.path,
                    sections: [TestFixtures.makeSection(index: 0, title: "Cover", texts: [])]
                )
            }
            return TestFixtures.makeDocument(id: req.document, path: req.path)
        }
        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: 1, total: req.texts.count))
            await exportGate.enterAndWait()
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            return ExportAudioResult(path: req.path)
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()

        // Empty section fails validation without calling backend
        await app.openDocument(path: "/books/empty-sec.epub")
        #expect(!app.canExportSection)
        await app.exportCurrentSection(to: "/tmp/empty.wav")
        #expect(app.export.error == .emptyExportText)
        #expect(await backend.exportRequests.isEmpty)

        // Start export, then dismiss progress while in flight -> job keeps running, conflicting exports blocked, completion still surfaced!
        await app.openDocument(path: "/books/normal.epub")
        let trackedExport = Task { await app.exportCurrentSection(to: "/tmp/background.wav") }
        await exportGate.waitUntilEntered()
        #expect(app.export.isExporting)
        #expect(app.export.isProgressPresented)
        app.dismissExportProgress()
        #expect(app.export.isExporting)
        #expect(!app.export.isProgressPresented)
        #expect(app.export.isProgressDismissed)
        #expect(!app.canExportSection)

        await app.exportCurrentSection(to: "/tmp/conflict.wav")
        #expect(await backend.exportRequests.count == 1)

        await exportGate.release()
        await trackedExport.value
        #expect(!app.export.isExporting)
        #expect(!app.export.isProgressPresented)
        #expect(app.export.lastExportedPath == "/tmp/background.wav")
        #expect(app.statusMessage == "Exported background.wav")
        #expect(app.canExportSection)

        // Start export, switch documents mid-export -> export finishes cleanly on its own lane!
        let exportGate2 = TestGate()
        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: 1, total: req.texts.count))
            await exportGate2.enterAndWait()
            return ExportAudioResult(path: req.path)
        }
        let survivingExport = Task { await app.exportCurrentSection(to: "/tmp/survives.wav") }
        await exportGate2.waitUntilEntered()
        await app.openDocument(path: "/books/other.epub")
        #expect(app.document.activeDocument?.path == "/books/other.epub")
        await exportGate2.release()
        await survivingExport.value
        #expect(app.export.lastExportedPath == "/tmp/survives.wav")

        await app.shutdown()
    }

    @Test("OCR rejects mismatched section index, ignores stale OCR across document switch, and triggers when enabling auto-OCR on a scanned page")
    func ocrMismatchedAndStaleAndToggleAutoOCR() async {
        let ocrGate = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                format: .pdf,
                sections: [
                    TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Original."], pageNumber: 1, needsOCR: true),
                ]
            )
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/scan1.pdf")

        // Mismatched section index from worker must fail and preserve original section!
        await backend.setOCRHandler { _ in
            OCRSectionResult(
                section: TestFixtures.makeSection(index: 99, title: "Wrong", texts: ["Corrupt."], ocrApplied: true, isOCRChunks: true)
            )
        }
        await app.runOCR()
        #expect(app.ocr.error != nil)
        #expect(app.document.currentChunks.map(\.text) == ["Original."])

        // Stale OCR across document switch must be discarded!
        await backend.setOCRHandler { _ in
            await ocrGate.enterAndWait()
            return OCRSectionResult(
                section: TestFixtures.makeSection(index: 0, title: "Stale", texts: ["From scan1."], ocrApplied: true, isOCRChunks: true)
            )
        }
        let staleOCR = Task { await app.runOCR() }
        await ocrGate.waitUntilEntered()
        await app.openDocument(path: "/books/scan2.pdf")
        await ocrGate.release()
        await staleOCR.value
        #expect(app.document.activeDocument?.path == "/books/scan2.pdf")
        #expect(app.document.currentChunks.map(\.text) == ["Original."])

        // Enabling auto-OCR on a scanned PDF page triggers OCR immediately!
        await backend.setOCRHandler(nil)
        await app.setAutoOCRScannedPDF(true)
        #expect(app.document.currentSection?.ocrApplied == true)
        #expect(app.document.currentChunks.map(\.text) == ["Recovered sentence one.", "Recovered sentence two."])

        await app.shutdown()
    }

    @Test("Playback failure event surfaces error while armed, and stale failure after stop is ignored")
    func playbackFailureEventHandling() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/audio.epub")

        await app.playPause()
        #expect(app.playback.isActive)

        await playback.emit(.failed(.speechSynthesisFailed(message: "Model offline.")))
        let sawFailure = await waitUntil {
            app.playback.error == .speechSynthesisFailed(message: "Model offline.")
                && app.playback.state == .idle
        }
        #expect(sawFailure)
        #expect(app.lastError == .speechSynthesisFailed(message: "Model offline."))

        app.dismissError()
        #expect(app.lastError == nil)

        // Late failure while stopped/disarmed must be ignored!
        await playback.emit(.failed(.playbackFailed(message: "Stale audio error.")))
        await Task.yield()
        await Task.yield()
        #expect(app.lastError == nil)

        await app.shutdown()
    }

    @Test("Voice change during selection narration restarts current selection chunk with new voice without changing reading position")
    func voiceChangeDuringSelectionNarration() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/selvoice.epub")
        await app.navigate(toSection: 1, chunk: 0, highlight: true)
        await app.flushPendingPersistence()
        let positionWritesBefore = await backend.positionRequests.count

        await app.readSelection("First selection. Second selection.")
        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.activeRequest?.voice == "Easton")

        await app.setVoice("Nova")
        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.selectionIndex == 0)
        #expect(app.playback.activeRequest?.text == "First selection.")
        #expect(app.playback.activeRequest?.voice == "Nova")
        #expect(app.playback.prefetchedRequest?.voice == "Nova")
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(await backend.positionRequests.count == positionWritesBefore)

        await app.shutdown()
    }

    @Test("Rapid switch where both queued opens fail preserves original document and reports latest error")
    func rapidSwitchBothFailPreservesOriginal() async {
        let gateB = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            switch req.path {
            case "/books/fail1.epub":
                await gateB.enterAndWait()
                throw ReaderError.workerFailure(operation: .open, message: "Fail 1")
            case "/books/fail2.epub":
                throw ReaderError.workerFailure(operation: .open, message: "Fail 2")
            default:
                return TestFixtures.makeDocument(id: req.document, path: req.path, title: "Original")
            }
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/original.epub")

        let t1 = Task { await app.openDocument(path: "/books/fail1.epub") }
        await gateB.waitUntilEntered()
        let t2 = Task { await app.openDocument(path: "/books/fail2.epub") }
        await Task.yield()
        await gateB.release()
        await t1.value
        await t2.value

        #expect(app.document.activeDocument?.path == "/books/original.epub")
        #expect(app.document.activeDocument?.id == 1)
        #expect(app.document.openError == .workerFailure(operation: .open, message: "Fail 2"))

        await app.shutdown()
    }

    @Test("Document with zero sections handles navigation, playback, OCR, and export safely")
    func zeroSectionDocumentSafety() async {
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(id: req.document, path: req.path, title: "Empty", sections: [], toc: [])
        }
        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/zero.epub")

        #expect(app.document.hasDocument)
        #expect(!app.document.hasSections)
        #expect(!app.canPlay)
        #expect(!app.canRunOCR)
        #expect(!app.canExportSection)
        #expect(app.document.sectionProgressText.isEmpty)
        #expect(app.document.queueCountText == "0 / 0")

        await app.navigate(toSection: 0, chunk: 0)
        await app.playPause()
        await app.shiftSection(by: 1)
        await app.shiftSentence(by: 1)
        await app.runOCR()
        await app.exportCurrentSection(to: "/tmp/nope.wav")
        #expect(app.document.position == .start)

        await app.shutdown()
    }
}
