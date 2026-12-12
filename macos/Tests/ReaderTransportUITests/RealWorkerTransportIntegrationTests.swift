import CoreGraphics
import CoreText
import Foundation
import ReaderAudio
import ReaderCore
import ReaderState
import ReaderTransportUI
import ReaderWorker
import Testing

/// Zero-hardware audio output double for real `ReaderWorker` + `AudioPlaybackService` smoke tests.
private final class HeadlessTransportAudioOutput: AudioPlaybackOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var lastRateValue: Double = 1.0
    private var lastVolumeValue: Double = 1.0

    var supportsLiveRate: Bool { true }

    func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void) {}
    func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws {}
    func pause() {}
    func resume() throws {}
    func stop() {}

    func setRate(_ rate: Double) {
        lock.lock()
        lastRateValue = rate
        lock.unlock()
    }

    func setVolume(_ volume: Double) {
        lock.lock()
        lastVolumeValue = volume
        lock.unlock()
    }

    var lastRate: Double {
        lock.lock()
        defer { lock.unlock() }
        return lastRateValue
    }

    var lastVolume: Double {
        lock.lock()
        defer { lock.unlock() }
        return lastVolumeValue
    }
}

extension ReaderTransportUITestSuites {
@MainActor
@Suite(.serialized)
struct RealWorkerTransportIntegrationTests {
    private static func createTemporaryPDF(at url: URL, pages: [String]) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ReaderError.workerFailure(operation: nil, message: "Could not create PDF at \(url.path)")
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        for text in pages {
            context.beginPDFPage(nil)
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(mediaBox)
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.textMatrix = .identity
            let attributed = NSAttributedString(
                string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 48, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    @Test("Live transport, appearance, and command controllers persist preferences round-trip via isolated real ReaderWorker")
    func realWorkerPreferencesAndAudioRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderTransportUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let libraryURL = tempDir.appendingPathComponent("library.json")
        let samplePDFURL = tempDir.appendingPathComponent("sample.pdf")
        try Self.createTemporaryPDF(
            at: samplePDFURL,
            pages: ["First page sentence. Second page sentence.", "Second page text."]
        )

        let resolvedFileURL = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        let repoRoot = resolvedFileURL
            .deletingLastPathComponent() // ReaderTransportUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
        let candidateBackend = repoRoot.appendingPathComponent("backend", isDirectory: true)
        let backendDir: URL
        if FileManager.default.fileExists(atPath: candidateBackend.path) {
            backendDir = candidateBackend
        } else if let discovered = BackendLocator.discoverBackendDirectory() {
            backendDir = discovered
        } else {
            return
        }
        let pythonURL = backendDir.appendingPathComponent(".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            return
        }

        let config = WorkerConfiguration(
            backendDirectory: backendDir,
            pythonExecutable: pythonURL,
            libraryPath: libraryURL,
            gracefulShutdownTimeout: .milliseconds(500),
            terminateEscalationTimeout: .milliseconds(500)
        )

        // Session 1: open temporary PDF and mutate transport, appearance, and command state
        let output1 = HeadlessTransportAudioOutput()
        let worker1 = ReaderWorker(configuration: config)
        let playback1 = AudioPlaybackService(speech: worker1, output: output1)
        let appModel1 = AppModel(services: ReaderServices(backend: worker1, playback: playback1))

        await appModel1.bootstrap()
        #expect(appModel1.isWorkerReady)
        await appModel1.openDocument(path: samplePDFURL.path)
        #expect(appModel1.document.hasDocument)

        let transport1 = ReaderTransportController(
            appModel: appModel1,
            liveRatePreview: { rate in
                await playback1.setRate(rate)
            }
        )
        let appearance1 = ReaderAppearanceController(appModel: appModel1)
        let commands1 = ReaderCommandController(appModel: appModel1)

        await appearance1.selectTheme(.sepia)
        await commands1.increaseFontSize() // 16 -> 18
        await commands1.setAutoOCRScannedPDF(true)
        await transport1.setAutoAdvanceSections(false)

        // Live speed preview & commit
        transport1.previewSpeed(1.20)
        await transport1.waitForPendingSpeedUpdates()
        #expect(abs(output1.lastRate - 1.20) < 0.01)
        transport1.commitSpeed(1.35)
        await transport1.waitForPendingSpeedUpdates()

        // Volume commit + mute -> unmute restoration round-trip
        transport1.commitVolume(0.65)
        await transport1.waitForPendingVolumeUpdates()
        transport1.toggleMute()
        await transport1.waitForPendingVolumeUpdates()
        #expect(transport1.isMuted)
        transport1.toggleMute()
        await transport1.waitForPendingVolumeUpdates()
        #expect(!transport1.isMuted)

        await appModel1.flushPendingPersistence()
        #expect(abs(output1.lastRate - 1.35) < 0.01)
        #expect(abs(output1.lastVolume - 0.65) < 0.01)

        await appModel1.shutdown()
        #expect(FileManager.default.fileExists(atPath: libraryURL.path))

        // Session 2: verify isolated library.json persisted every change without touching ~/.document_reader
        let output2 = HeadlessTransportAudioOutput()
        let worker2 = ReaderWorker(configuration: config)
        let playback2 = AudioPlaybackService(speech: worker2, output: output2)
        let appModel2 = AppModel(services: ReaderServices(backend: worker2, playback: playback2))

        await appModel2.bootstrap()
        #expect(appModel2.isWorkerReady)
        #expect(appModel2.preferences.theme == .sepia)
        #expect(appModel2.preferences.fontSize == 18)
        #expect(appModel2.preferences.autoOCRScannedPDF == true)
        #expect(appModel2.preferences.autoAdvanceSections == false)
        #expect(abs(appModel2.preferences.speed - 1.35) < 0.01)
        #expect(abs(appModel2.preferences.volume - 0.65) < 0.01)

        await appModel2.shutdown()
    }
}
}
