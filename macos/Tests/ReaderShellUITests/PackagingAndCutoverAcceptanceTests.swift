import AppKit
import Dispatch
import Foundation
import ReaderAppSupport
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderShellUI
import ReaderSpeechUI
import ReaderState
import ReaderText
import ReaderWorker
import SwiftUI
import Testing

extension ReaderShellUITestSuites {
@Suite("Module 8 Packaging, Clean-Environment Cutover & Performance Acceptance Tests", .serialized)
struct PackagingAndCutoverAcceptanceTests {
    // MARK: - Subprocess & Workspace Helpers

    private struct SubprocessOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func repositoryRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .resolvingSymlinksInPath()
            .deletingLastPathComponent() // ReaderShellUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repository root
            .standardizedFileURL
    }

    private static func makeIsolatedTmpDirectory(prefix: String) throws -> URL {
        let baseTmp = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let dir = baseTmp.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Runs a command with concurrent pipe draining so large build logs never deadlock pipe buffers.
    private static func runSubprocess(
        executableURL: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL = URL(fileURLWithPath: "/tmp", isDirectory: true)
    ) async throws -> SubprocessOutput {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.currentDirectoryURL = currentDirectoryURL
            if let environment {
                process.environment = environment
            }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            try process.run()

            async let stdoutData = Task.detached {
                stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            }.value
            async let stderrData = Task.detached {
                stderrPipe.fileHandleForReading.readDataToEndOfFile()
            }.value

            let (outBytes, errBytes) = await (stdoutData, stderrData)
            process.waitUntilExit()

            return SubprocessOutput(
                exitCode: process.terminationStatus,
                stdout: String(decoding: outBytes, as: UTF8.self),
                stderr: String(decoding: errBytes, as: UTF8.self)
            )
        }.value
    }

    private static func medianMilliseconds(_ samples: [Double]) -> Double {
        precondition(!samples.isEmpty)
        let sorted = samples.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }

    private static func durationToMilliseconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return (Double(seconds) * 1_000.0) + (Double(attoseconds) / 1_000_000_000_000_000.0)
    }

    // MARK: - 1. Bundle Build, Info.plist & Code-Signature Contract

    @Test("1. run_gui.sh --build-only builds into isolated /tmp PHONON_BUILD_DIR, produces valid signed phonon-reader.app, and declares full Info.plist contract")
    func bundleBuildInfoPlistAndCodeSignatureContract() async throws {
        let repoRoot = Self.repositoryRootURL()
        let runGuiScript = repoRoot.appendingPathComponent("run_gui.sh")
        let trackedInfoPlist = repoRoot.appendingPathComponent("macos/Packaging/Info.plist")
        let expectedBackendDir = repoRoot.appendingPathComponent("backend", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL

        #expect(FileManager.default.isExecutableFile(atPath: runGuiScript.path))
        #expect(FileManager.default.fileExists(atPath: trackedInfoPlist.path))

        let tempRoot = try Self.makeIsolatedTmpDirectory(prefix: "PhononMod8Build")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let isolatedBuildDir = tempRoot.appendingPathComponent("isolated-build", isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        env["PHONON_BUILD_DIR"] = isolatedBuildDir.path

        let buildResult = try await Self.runSubprocess(
            executableURL: runGuiScript,
            arguments: ["--build-only"],
            environment: env,
            currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true)
        )
        #expect(
            buildResult.exitCode == 0,
            "run_gui.sh --build-only failed (exit \(buildResult.exitCode)): \(buildResult.stderr)"
        )

        // Custom PHONON_BUILD_DIR must keep SwiftPM scratch artifacts self-contained under $BUILD_DIR/swiftpm
        let isolatedScratchDir = isolatedBuildDir.appendingPathComponent("swiftpm", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: isolatedScratchDir.path))

        let appBundleURL = isolatedBuildDir.appendingPathComponent("phonon-reader.app", isDirectory: true)
        let contentsURL = appBundleURL.appendingPathComponent("Contents", isDirectory: true)
        let executableURL = contentsURL.appendingPathComponent("MacOS/phonon-reader")
        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist")
        let pkgInfoURL = contentsURL.appendingPathComponent("PkgInfo")

        #expect(FileManager.default.isExecutableFile(atPath: executableURL.path))
        #expect(FileManager.default.fileExists(atPath: infoPlistURL.path))
        #expect(FileManager.default.fileExists(atPath: pkgInfoURL.path))
        #expect(try String(contentsOf: pkgInfoURL, encoding: .utf8) == "APPL????")

        // Validate Info.plist syntax via plutil -lint
        let plutilResult = try await Self.runSubprocess(
            executableURL: URL(fileURLWithPath: "/usr/bin/plutil"),
            arguments: ["-lint", infoPlistURL.path]
        )
        #expect(plutilResult.exitCode == 0, "plutil -lint failed: \(plutilResult.stderr)")

        // Validate ad-hoc code signature via codesign --verify --verbose=2
        let codesignResult = try await Self.runSubprocess(
            executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["--verify", "--verbose=2", appBundleURL.path]
        )
        #expect(codesignResult.exitCode == 0, "codesign --verify failed: \(codesignResult.stderr)")

        // Inspect assembled Info.plist keys & document type registrations
        let plistData = try Data(contentsOf: infoPlistURL)
        let rawPlist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
        let info = try #require(rawPlist as? [String: Any])

        #expect(info["CFBundleIdentifier"] as? String == "local.phonon.document-reader")
        #expect(info["CFBundleName"] as? String == "Phonon Document Reader")
        #expect(info["CFBundleDisplayName"] as? String == "Phonon Document Reader")
        #expect(info["CFBundleExecutable"] as? String == "phonon-reader")
        #expect(info["CFBundlePackageType"] as? String == "APPL")
        #expect(info["CFBundleShortVersionString"] as? String == "1.0.0")
        #expect(info["CFBundleVersion"] as? String == "1")
        #expect(info["LSMinimumSystemVersion"] as? String == "14.0")
        #expect(info["NSHighResolutionCapable"] as? Bool == true)
        #expect(info["NSPrincipalClass"] as? String == "NSApplication")

        let embeddedBackendPath = try #require(info[ReaderLaunchResolver.bundleBackendDirectoryInfoKey] as? String)
        let resolvedEmbeddedBackend = URL(fileURLWithPath: embeddedBackendPath)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        #expect(resolvedEmbeddedBackend == expectedBackendDir)

        let docTypes = try #require(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let epubType = docTypes.first { entry in
            let utis = entry["LSItemContentTypes"] as? [String] ?? []
            let exts = entry["CFBundleTypeExtensions"] as? [String] ?? []
            return utis.contains("org.idpf.epub-container") && exts.contains("epub")
        }
        let pdfType = docTypes.first { entry in
            let utis = entry["LSItemContentTypes"] as? [String] ?? []
            let exts = entry["CFBundleTypeExtensions"] as? [String] ?? []
            return utis.contains("com.adobe.pdf") && exts.contains("pdf")
        }

        let unwrappedEPUB = try #require(epubType)
        #expect(unwrappedEPUB["CFBundleTypeRole"] as? String == "Viewer")
        #expect(unwrappedEPUB["LSHandlerRank"] as? String == "Alternate")

        let unwrappedPDF = try #require(pdfType)
        #expect(unwrappedPDF["CFBundleTypeRole"] as? String == "Viewer")
        #expect(unwrappedPDF["LSHandlerRank"] as? String == "Alternate")
    }

    // MARK: - 2. Clean-Environment cwd=/tmp Bundle Backend Discovery & Two-Session Persistence

    @Test("2. Relocated /tmp phonon-reader.app Bundle discovers backend via Info.plist from cwd=/tmp without PHONON_BACKEND_DIR and persists EPUB/PDF positions + preferences across relaunch")
    @MainActor
    func cleanEnvironmentBundleBackendDiscoveryAndTwoSessionPersistence() async throws {
        let repoRoot = Self.repositoryRootURL()
        let expectedBackendDir = repoRoot.appendingPathComponent("backend", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL

        let tempRoot = try Self.makeIsolatedTmpDirectory(prefix: "PhononMod8Relocated")
        let tempLibraryURL = tempRoot.appendingPathComponent("library.json")
        let relocatedAppsDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        let relocatedAppURL = relocatedAppsDir.appendingPathComponent("phonon-reader.app", isDirectory: true)
        try FileManager.default.createDirectory(at: relocatedAppsDir, withIntermediateDirectories: true)

        var sessionsToCleanUp: [ReaderAppSession] = []
        defer {
            try? FileManager.default.removeItem(at: tempRoot)
        }

        // Copy an assembled phonon-reader.app into /tmp/.../Applications/phonon-reader.app
        // (building into an isolated temp build dir first if macos/build/phonon-reader.app isn't already on disk).
        let prebuiltBundleURL = repoRoot.appendingPathComponent("macos/build/phonon-reader.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: prebuiltBundleURL.appendingPathComponent("Contents/Info.plist").path) {
            try FileManager.default.copyItem(at: prebuiltBundleURL, to: relocatedAppURL)
        } else {
            let fallbackBuildDir = tempRoot.appendingPathComponent("fallback-build", isDirectory: true)
            var env = ProcessInfo.processInfo.environment
            env["PHONON_BUILD_DIR"] = fallbackBuildDir.path
            let buildResult = try await Self.runSubprocess(
                executableURL: repoRoot.appendingPathComponent("run_gui.sh"),
                arguments: ["--build-only"],
                environment: env
            )
            try #require(buildResult.exitCode == 0)
            try FileManager.default.copyItem(
                at: fallbackBuildDir.appendingPathComponent("phonon-reader.app", isDirectory: true),
                to: relocatedAppURL
            )
        }

        // Load a real Foundation Bundle pointing at the relocated /tmp/.../Applications/phonon-reader.app
        let simulatedBundle = try #require(Bundle(url: relocatedAppURL))
        #expect(simulatedBundle.bundleIdentifier == "local.phonon.document-reader")
        let bundleExecPath = try #require(simulatedBundle.executableURL?.path)

        // Verify defaultSearchAnchors places Info.plist PhononBackendDirectory AFTER bundle-relative anchors
        // and BEFORE the #filePath source-checkout anchor.
        let fullAnchors = ReaderLaunchResolver.defaultSearchAnchors(
            bundle: simulatedBundle,
            executableArgument: bundleExecPath,
            includeSourceFileAnchor: true
        )
        let bundleOnlyAnchors = ReaderLaunchResolver.defaultSearchAnchors(
            bundle: simulatedBundle,
            executableArgument: bundleExecPath,
            includeSourceFileAnchor: false
        )
        let infoPlistIndex = try #require(fullAnchors.firstIndex {
            $0.resolvingSymlinksInPath().standardizedFileURL == expectedBackendDir
        })
        let execParentURL = URL(fileURLWithPath: bundleExecPath).standardizedFileURL.deletingLastPathComponent()
        let execAnchorIndex = try #require(fullAnchors.firstIndex {
            $0.resolvingSymlinksInPath().standardizedFileURL == execParentURL.resolvingSymlinksInPath().standardizedFileURL
        })
        #expect(infoPlistIndex > execAnchorIndex)
        #expect(fullAnchors.count > bundleOnlyAnchors.count)
        // Because #filePath is appended after PhononBackendDirectory, PhononBackendDirectory precedes #filePath.
        #expect(infoPlistIndex < bundleOnlyAnchors.count)

        // Create real EPUB and PDF fixtures in the temporary workspace
        let epubURL = tempRoot.appendingPathComponent("cutover-voyage.epub")
        let pdfURL = tempRoot.appendingPathComponent("cutover-paper.pdf")
        try ShellDocumentFixtures.createSixtySentenceEPUB(
            at: epubURL,
            title: "Cutover Voyage",
            author: "Katherine Johnson"
        )
        try ShellDocumentFixtures.createSearchablePDF(
            at: pdfURL,
            pages: [
                "Page one first sentence. Page one second sentence.",
                "Page two opening sentence. Page two closing sentence.",
            ]
        )

        // Clean environment with stripped PHONON_BACKEND_DIR, cwd=/tmp, and #filePath anchor excluded
        // so backend discovery MUST succeed strictly via the relocated bundle's Info.plist!
        let cleanEnvironment: [String: String] = [
            BackendLocator.libraryPathEnvironmentKey: tempLibraryURL.path,
        ]
        #expect(cleanEnvironment[BackendLocator.backendDirEnvironmentKey] == nil)

        do {
            let launchOptions1 = ReaderLaunchOptions(
                arguments: [
                    bundleExecPath,
                    "-psn_0_778899",
                    epubURL.path,
                ],
                environment: cleanEnvironment,
                currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
                searchAnchors: bundleOnlyAnchors,
                gracefulShutdownTimeout: .milliseconds(500),
                terminateEscalationTimeout: .milliseconds(500),
                bundleURL: relocatedAppURL
            )

            // Also confirm ReaderLaunchOptions(bundleURL:) without explicit searchAnchors resolves the exact same backend
            let bundleResolvedContext = ReaderLaunchResolver.resolve(
                options: ReaderLaunchOptions(
                    arguments: [bundleExecPath],
                    environment: cleanEnvironment,
                    currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
                    bundleURL: relocatedAppURL
                ),
                validator: SyntacticDocumentIntakeValidator()
            )
            #expect(
                bundleResolvedContext.discoveredBackendDirectory?.resolvingSymlinksInPath().standardizedFileURL
                    == expectedBackendDir
            )

            let session1 = ReaderAppSession(
                launchOptions: launchOptions1,
                audioOutput: ShellHeadlessAudioOutput()
            )
            sessionsToCleanUp.append(session1)

            #expect(
                session1.launchContext.discoveredBackendDirectory?.resolvingSymlinksInPath().standardizedFileURL
                    == expectedBackendDir
            )

            await session1.start()
            #expect(session1.appModel.bootstrapState == .ready)
            #expect(session1.appModel.isWorkerReady)
            #expect(session1.appModel.document.activeDocument?.title == "Cutover Voyage")
            #expect(session1.appModel.document.activeDocument?.format == .epub)

            // Navigate inside EPUB and update preferences
            await session1.appModel.navigate(to: ReadingPosition(sectionIndex: 0, chunkIndex: 14))
            await session1.appModel.setTheme(.sepia)
            await session1.appModel.setFontSize(21)
            await session1.appModel.setSpeed(1.35)
            await session1.appModel.setVolume(0.65, persist: false)

            // Open real PDF in the same session and advance to page 2, sentence 2
            let pdfOpenOutcome = await session1.openDroppedURLs([pdfURL])
            #expect(pdfOpenOutcome.isAccepted)
            #expect(session1.appModel.document.activeDocument?.format == .pdf)
            #expect(session1.appModel.document.sectionCount == 2)
            await session1.appModel.navigate(to: ReadingPosition(sectionIndex: 1, chunkIndex: 1))

            // Bounded termination flushes pending volume + positions to tempLibraryURL and stops worker cleanly
            let coordinator = ReaderTerminationCoordinator(session: session1)
            var didTerminate: Bool?
            #expect(coordinator.beginTermination { didTerminate = $0 } == .terminateLater)
            await coordinator.waitForActiveTermination()
            #expect(didTerminate == true)
            #expect(coordinator.lastDecision == .terminate(.completed(abortedActiveExport: false)))
            #expect(session1.appModel.isShutDown)
            #expect(FileManager.default.fileExists(atPath: tempLibraryURL.path))

            // Session 2: cold Finder launch from cwd=/tmp with stripped PHONON_BACKEND_DIR restores everything
            let launchOptions2 = ReaderLaunchOptions(
                arguments: [bundleExecPath, "-psn_0_778900"],
                environment: cleanEnvironment,
                currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
                searchAnchors: bundleOnlyAnchors,
                gracefulShutdownTimeout: .milliseconds(500),
                terminateEscalationTimeout: .milliseconds(500),
                bundleURL: relocatedAppURL
            )
            let session2 = ReaderAppSession(
                launchOptions: launchOptions2,
                audioOutput: ShellHeadlessAudioOutput()
            )
            sessionsToCleanUp.append(session2)

            await session2.start()
            #expect(session2.appModel.bootstrapState == .ready)
            #expect(session2.appModel.preferences.theme == .sepia)
            #expect(session2.appModel.preferences.fontSize == 21)
            #expect(abs(session2.appModel.preferences.speed - 1.35) < 0.001)
            #expect(abs(session2.appModel.preferences.volume - 0.65) < 0.001)
            #expect(session2.appModel.library.recent.count == 2)

            let resolvedPDFPath = pdfURL.resolvingSymlinksInPath().path
            let resolvedEPUBPath = epubURL.resolvingSymlinksInPath().path

            let pdfRecent = try #require(session2.appModel.library.recent.first {
                URL(fileURLWithPath: $0.filePath).resolvingSymlinksInPath().path == resolvedPDFPath
            })
            let epubRecent = try #require(session2.appModel.library.recent.first {
                URL(fileURLWithPath: $0.filePath).resolvingSymlinksInPath().path == resolvedEPUBPath
            })
            #expect(pdfRecent.lastPosition == ReadingPosition(sectionIndex: 1, chunkIndex: 1))
            #expect(epubRecent.lastPosition == ReadingPosition(sectionIndex: 0, chunkIndex: 14))

            // Reopen both documents and verify active reading positions resume accurately
            await session2.appModel.openDocument(path: epubURL.path)
            #expect(session2.appModel.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 14))

            await session2.appModel.openDocument(path: pdfURL.path)
            #expect(session2.appModel.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 1))

            let shutdown2 = await session2.shutdown()
            #expect(shutdown2 == .completed(abortedActiveExport: false))
        } catch {
            for session in sessionsToCleanUp.reversed() {
                _ = await session.shutdown(forceAbortActiveExport: true)
            }
            throw error
        }

        for session in sessionsToCleanUp.reversed() where !session.appModel.isShutDown {
            _ = await session.shutdown(forceAbortActiveExport: true)
        }
    }

    // MARK: - 3. Performance & Responsiveness Acceptance Checks

    private actor DeterministicCountingSpeechService: SpeechServicing {
        private let wavPayloads: [String: Data]
        private let fallbackWAV: Data
        private(set) var synthesizeCallCount: Int = 0

        init(wavPayloads: [String: Data]) {
            self.wavPayloads = wavPayloads
            self.fallbackWAV = ShellDocumentFixtures.makeDeterministicPCM24kWAV(sampleCount: 48_000)
        }

        func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
            synthesizeCallCount += 1
            return SynthesizeSpeechResult(wavData: wavPayloads[request.text] ?? fallbackWAV)
        }
    }

    @Test("3. Performance & responsiveness thresholds hold for 600-sentence layout + attributed rendering, cached audio transition, and real ReaderWorker init + open round-trips")
    @MainActor
    func performanceAndResponsivenessAcceptanceChecks() async throws {
        let clock = ContinuousClock()

        // (a) Large-book (600-sentence chapter across 150 diverse paragraphs with Unicode/emoji)
        //     ReaderTextLayoutBuilder + ReaderAttributedTextRenderer responsiveness
        let sentenceCount = 600
        let sentencesPerParagraph = 4
        let paragraphCount = sentenceCount / sentencesPerParagraph

        var chunks: [SpeechChunk] = []
        chunks.reserveCapacity(sentenceCount)
        var paragraphs: [ParagraphBlock] = []
        paragraphs.reserveCapacity(paragraphCount)

        for pIdx in 0..<paragraphCount {
            let baseChunk = pIdx * sentencesPerParagraph
            var blockIndices: [Int] = []
            blockIndices.reserveCapacity(sentencesPerParagraph)
            let isOCRBlock = (pIdx % 25 == 24)
            for offset in 0..<sentencesPerParagraph {
                let cIdx = baseChunk + offset
                let text = "Sentence \(cIdx + 1) — “Phonon’s café signal 🚀” maintains exact UTF-16 alignment across paragraph \(pIdx + 1)."
                chunks.append(SpeechChunk(index: cIdx, text: text, isOCR: isOCRBlock))
                blockIndices.append(cIdx)
            }
            let kind: ParagraphKind
            let headingLevel: Int
            if pIdx % 30 == 0 {
                kind = .heading
                headingLevel = 2
            } else if pIdx % 12 == 4 {
                kind = .quote
                headingLevel = 0
            } else if pIdx % 10 == 7 {
                kind = .listItem
                headingLevel = 0
            } else if isOCRBlock {
                kind = .ocr
                headingLevel = 0
            } else if pIdx % 18 == 11 {
                kind = .caption
                headingLevel = 0
            } else {
                kind = .paragraph
                headingLevel = 0
            }
            paragraphs.append(
                ParagraphBlock(
                    index: pIdx,
                    kind: kind,
                    headingLevel: headingLevel,
                    chunkIndices: blockIndices
                )
            )
        }

        let largeSection = DocumentSection(
            index: 0,
            title: "Chapter 1: High-Volume Responsiveness",
            paragraphs: paragraphs,
            chunks: chunks,
            ocrApplied: true
        )
        let themeStyle = ReaderThemeStyle(theme: .dark, fontSize: 18)

        // Warm up once and verify exact UTF-16 mapping across all 600 sentences
        let warmLayout = try await ReaderTextLayoutBuilder.buildAsync(
            section: largeSection,
            documentID: DocumentID(1)
        )
        #expect(warmLayout.sentenceRanges.count == sentenceCount)
        let nsPlain = warmLayout.plainText as NSString
        for rangeEntry in warmLayout.sentenceRanges {
            #expect(nsPlain.substring(with: rangeEntry.utf16Range) == chunks[rangeEntry.chunkIndex].text)
        }
        let warmAttributed = ReaderAttributedTextRenderer.render(layout: warmLayout, style: themeStyle)
        #expect(warmAttributed.length == warmLayout.utf16Length)

        var layoutSamplesMs: [Double] = []
        var combinedRenderSamplesMs: [Double] = []
        for _ in 0..<5 {
            let t0 = clock.now
            let built = ReaderTextLayoutBuilder.build(section: largeSection, documentID: DocumentID(1))
            let t1 = clock.now
            let rendered = ReaderAttributedTextRenderer.render(layout: built, style: themeStyle)
            let t2 = clock.now
            #expect(rendered.length == built.utf16Length)
            layoutSamplesMs.append(Self.durationToMilliseconds(t0.duration(to: t1)))
            combinedRenderSamplesMs.append(Self.durationToMilliseconds(t0.duration(to: t2)))
        }

        let medianLayoutMs = Self.medianMilliseconds(layoutSamplesMs)
        let medianCombinedRenderMs = Self.medianMilliseconds(combinedRenderSamplesMs)
        #expect(
            medianLayoutMs < 150.0,
            "Expected 600-sentence layout build < 150 ms, measured \(String(format: "%.2f", medianLayoutMs)) ms"
        )
        #expect(
            medianCombinedRenderMs < 300.0,
            "Expected 600-sentence layout + NSAttributedString render < 300 ms, measured \(String(format: "%.2f", medianCombinedRenderMs)) ms"
        )

        // (b) WAVDecoder (2.0s 24 kHz mono PCM = 48,000 frames) + AudioPlaybackService cached transition latency
        let wavSentence1 = ShellDocumentFixtures.makeDeterministicPCM24kWAV(sampleCount: 48_000)
        let wavSentence2 = ShellDocumentFixtures.makeDeterministicPCM24kWAV(sampleCount: 48_000)

        var decodeSamplesMs: [Double] = []
        for _ in 0..<5 {
            let d0 = clock.now
            let decoded = try WAVDecoder.decode(wavSentence1)
            let d1 = clock.now
            #expect(decoded.sampleRate == 24_000)
            #expect(decoded.frameCount == 48_000)
            decodeSamplesMs.append(Self.durationToMilliseconds(d0.duration(to: d1)))
        }
        let medianDecodeMs = Self.medianMilliseconds(decodeSamplesMs)
        #expect(
            medianDecodeMs < 80.0,
            "Expected 2.0s 24 kHz WAV decode < 80 ms, measured \(String(format: "%.2f", medianDecodeMs)) ms"
        )

        let req1 = SynthesizeSpeechRequest(text: "First cached narration sentence.", voice: "Easton")
        let req2 = SynthesizeSpeechRequest(text: "Second prefetched narration sentence.", voice: "Easton")
        let speechService = DeterministicCountingSpeechService(wavPayloads: [
            req1.text: wavSentence1,
            req2.text: wavSentence2,
        ])
        let headlessOutput = ShellHeadlessAudioOutput(supportsLiveRate: true)
        let playbackService = AudioPlaybackService(speech: speechService, output: headlessOutput)

        await playbackService.play(req1)
        await playbackService.prefetch(req2)

        // Wait until sentence 1 is playing and sentence 2 is decoded in the LRU cache
        let prefetchCompleted = await shellWaitUntil(timeout: 3.0) {
            headlessOutput.playCalls == 1
        }
        #expect(prefetchCompleted)
        for _ in 0..<50 {
            if await speechService.synthesizeCallCount >= 2, await playbackService.state == .playing {
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        // Allow AudioPlaybackService actor to insert the prefetched DecodedAudio into cache
        try? await Task.sleep(for: .milliseconds(15))
        let synthCallsBeforeTransition = await speechService.synthesizeCallCount
        #expect(synthCallsBeforeTransition == 2)

        let transitionStart = clock.now
        await playbackService.play(req2)
        let transitionEnd = clock.now
        let cachedTransitionMs = Self.durationToMilliseconds(transitionStart.duration(to: transitionEnd))

        #expect(await playbackService.state == .playing)
        #expect(headlessOutput.playCalls == 2)
        #expect(await speechService.synthesizeCallCount == synthCallsBeforeTransition)
        #expect(
            cachedTransitionMs < 50.0,
            "Expected cached sentence playback transition < 50 ms, measured \(String(format: "%.2f", cachedTransitionMs)) ms"
        )
        await playbackService.stop()

        // (c) Real ReaderWorker init + EPUB/PDF open round-trip latency on temporary fixtures
        let temp = try ShellTemporaryWorkspace(prefix: "PhononMod8Perf")
        defer { temp.cleanup() }

        let epubURL = temp.fileURL("perf-book.epub")
        let pdfURL = temp.fileURL("perf-doc.pdf")
        try ShellDocumentFixtures.createSixtySentenceEPUB(at: epubURL)
        try ShellDocumentFixtures.createSearchablePDF(
            at: pdfURL,
            pages: (1...12).map { "Page \($0) first performance sentence. Page \($0) second performance sentence." }
        )

        let workerConfig = try ShellDocumentFixtures.realWorkerConfiguration(libraryURL: temp.libraryURL)
        let worker = ReaderWorker(configuration: workerConfig)

        do {
            let bootStart = clock.now
            try await worker.start()
            let initResult = try await worker.initialize()
            let bootEnd = clock.now
            let coldInitMs = Self.durationToMilliseconds(bootStart.duration(to: bootEnd))
            #expect(initResult.recent.isEmpty)
            #expect(
                coldInitMs < 4_000.0,
                "Expected real ReaderWorker cold start + init < 4000 ms, measured \(String(format: "%.2f", coldInitMs)) ms"
            )

            let epubOpenStart = clock.now
            let openedEPUB = try await worker.openDocument(OpenDocumentRequest(path: epubURL.path, document: DocumentID(1)))
            let epubOpenEnd = clock.now
            let epubOpenMs = Self.durationToMilliseconds(epubOpenStart.duration(to: epubOpenEnd))
            #expect(openedEPUB.sections.count == 2)
            #expect(openedEPUB.sections[0].chunks.count == 60)
            #expect(
                epubOpenMs < 1_500.0,
                "Expected 60-sentence EPUB open < 1500 ms, measured \(String(format: "%.2f", epubOpenMs)) ms"
            )

            let pdfOpenStart = clock.now
            let openedPDF = try await worker.openDocument(OpenDocumentRequest(path: pdfURL.path, document: DocumentID(2)))
            let pdfOpenEnd = clock.now
            let firstPDFOpenMs = Self.durationToMilliseconds(pdfOpenStart.duration(to: pdfOpenEnd))
            #expect(openedPDF.sections.count == 12)
            #expect(
                firstPDFOpenMs < 1_500.0,
                "Expected 12-page PDF open < 1500 ms, measured \(String(format: "%.2f", firstPDFOpenMs)) ms"
            )

            var warmReopenSamplesMs: [Double] = []
            for idx in 0..<3 {
                let docID = DocumentID(rawValue: 10 + idx)
                let r0 = clock.now
                let reopened = try await worker.openDocument(OpenDocumentRequest(path: pdfURL.path, document: docID))
                let r1 = clock.now
                #expect(reopened.sections.count == 12)
                warmReopenSamplesMs.append(Self.durationToMilliseconds(r0.duration(to: r1)))
            }
            let medianWarmReopenMs = Self.medianMilliseconds(warmReopenSamplesMs)
            #expect(
                medianWarmReopenMs < 600.0,
                "Expected warm PDF reopen < 600 ms, measured \(String(format: "%.2f", medianWarmReopenMs)) ms"
            )

            await worker.stop()
        } catch {
            await worker.stop()
            throw error
        }
    }

    // MARK: - 4. Module 6G Polish Regression: Inline Export Banner Forwards defaultExportDirectory

    private actor BannerExportTestBackend: ReaderBackendServicing {
        private var shouldFailNextExport = true

        func start() async throws {}
        func initialize() async throws -> InitResult { InitResult() }
        func stop() async {}

        func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
            let section = DocumentSection(
                index: 0,
                title: "Chapter 1",
                paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
                chunks: [SpeechChunk(index: 0, text: "Export banner directory forwarding check.")]
            )
            let entry = LibraryEntry(
                filePath: request.path,
                title: "Banner Export Book",
                author: "Test",
                format: .epub,
                totalSections: 1
            )
            return OpenedDocument(
                id: request.document,
                path: request.path,
                title: "Banner Export Book",
                author: "Test",
                format: .epub,
                sections: [section],
                toc: [TOCEntry(title: "Chapter 1", sectionIndex: 0)],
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
            OCRSectionResult(section: DocumentSection(index: request.section, title: "OCR"))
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
            ConfigureSpeechResult(preferences: SpeechPreferencesUpdate(), weightsReady: true)
        }

        func exportAudio(
            _ request: ExportAudioRequest,
            onProgress: @escaping @Sendable (ExportProgress) -> Void
        ) async throws -> ExportAudioResult {
            if shouldFailNextExport {
                shouldFailNextExport = false
                throw ReaderError.workerFailure(operation: nil, message: "Simulated transient write failure")
            }
            onProgress(ExportProgress(completed: request.texts.count, total: request.texts.count))
            try ShellDocumentFixtures.makeDeterministicPCM24kWAV().write(to: URL(fileURLWithPath: request.path))
            return ExportAudioResult(path: request.path)
        }
    }

    @Test("4. ReaderShellBannersView forwards shellModel.defaultExportDirectory into WAVExportStatusBanner Choose Destination re-selection")
    @MainActor
    func inlineExportOutcomeBannerForwardsDefaultExportDirectory() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellBannerDefaultDir")
        defer { temp.cleanup() }

        let customExportDir = temp.rootURL.appendingPathComponent("custom-exports", isDirectory: true)
        try FileManager.default.createDirectory(at: customExportDir, withIntermediateDirectories: true)

        let backend = BannerExportTestBackend()
        let playback = AudioPlaybackService(speech: backend, output: ShellHeadlessAudioOutput())
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            launchContext: ReaderLaunchContext(initialDocumentURL: temp.fileURL("banner-book.epub")),
            validator: SyntacticDocumentIntakeValidator()
        )

        let firstDest = customExportDir.appendingPathComponent("first-attempt.wav")
        let secondDest = customExportDir.appendingPathComponent("reselected.wav")
        let savePanel = ShellStubSavePanelPresenter(
            result: .selected(firstDest, overwriteConfirmed: true)
        )
        let shellModel = ReaderShellModel(
            session: session,
            savePanelPresenter: savePanel,
            revealInFinder: { _ in },
            exportDefaultDirectory: customExportDir
        )
        defer { shellModel.cancelPendingTasks() }
        #expect(shellModel.defaultExportDirectory == customExportDir)

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false
            )
        )
        defer { hosted.close() }

        await shellModel.startSessionIfNeeded()
        #expect(shellModel.appModel.document.hasSections)

        // Initial export fails, surfacing WAVExportStatusBanner inside ReaderShellBannersView
        await shellModel.triggerExportSectionWAVAsync()
        #expect(savePanel.requestCount == 1)
        #expect(savePanel.lastDefaultDirectory == customExportDir)
        #expect(shellModel.exportController.presentedOutcome?.error != nil)

        hosted.layoutAndSettle(passes: 3)
        #expect(hosted.accessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeBanner) != nil)
        #expect(hosted.accessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeChooseDestinationButton) != nil)

        // Re-select destination from the inline outcome banner and verify defaultExportDirectory is forwarded
        savePanel.nextResult = .selected(secondDest, overwriteConfirmed: true)
        #expect(hosted.pressAccessibilityElement(identifier: SpeechAccessibilityID.exportOutcomeChooseDestinationButton))

        let reselectCompleted = await shellWaitUntil {
            savePanel.requestCount == 2
                && !shellModel.appModel.export.isExporting
                && shellModel.exportController.presentedOutcome?.destinationURL == secondDest
        }
        #expect(reselectCompleted)
        #expect(savePanel.lastDefaultDirectory == customExportDir)
        #expect(FileManager.default.fileExists(atPath: secondDest.path))

        _ = await session.shutdown()
    }
}
}
