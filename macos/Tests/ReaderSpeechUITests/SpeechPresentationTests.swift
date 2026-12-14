import Foundation
import ReaderCore
import ReaderDesign
import ReaderSpeechUI
import ReaderState
import SwiftUI
import Testing

@Suite("Speech Settings & WAV Export Presentation Helpers")
struct SpeechPresentationTests {
    @Test("Privacy routing distinguishes local processing, Hugging Face setup downloads, unknown cache state, and configured server vs physical location")
    func privacyRouteClassification() {
        let bundledReady = SpeechPrivacyRoute.resolve(
            backend: "",
            repo: nil,
            isDefaultWeightsReady: true,
            selectedModelCacheState: .cached
        )
        #expect(!bundledReady.usesConfiguredServer)
        #expect(!bundledReady.leavesMac)
        #expect(!bundledReady.mayDownloadDuringSetup)
        #expect(bundledReady.headline == "Local processing on this Mac")
        #expect(bundledReady.badgeVariant == .ok)

        let bundledUncached = SpeechPrivacyRoute.resolve(
            backend: "",
            repo: "",
            isDefaultWeightsReady: false,
            selectedModelCacheState: .notCached
        )
        #expect(!bundledUncached.usesConfiguredServer)
        #expect(!bundledUncached.leavesMac)
        #expect(bundledUncached.mayDownloadDuringSetup)
        #expect(bundledUncached.badgeVariant == .warning)

        let localHFCached = SpeechPrivacyRoute.resolve(
            backend: "",
            repo: "owner/local-tts",
            isDefaultWeightsReady: false,
            selectedModelCacheState: .cached
        )
        #expect(!localHFCached.usesConfiguredServer)
        #expect(!localHFCached.leavesMac)
        #expect(!localHFCached.mayDownloadDuringSetup)
        #expect(localHFCached.detailText.contains("owner/local-tts"))
        #expect(localHFCached.detailText.contains("Hugging Face"))
        #expect(localHFCached.badgeVariant == .ok)

        let localHFUncached = SpeechPrivacyRoute.resolve(
            backend: "",
            repo: "owner/local-tts",
            isDefaultWeightsReady: false,
            selectedModelCacheState: .notCached
        )
        #expect(!localHFUncached.usesConfiguredServer)
        #expect(!localHFUncached.leavesMac)
        #expect(localHFUncached.mayDownloadDuringSetup)
        #expect(localHFUncached.detailText.contains("download"))
        #expect(localHFUncached.detailText.contains("Hugging Face"))
        #expect(!localHFUncached.detailText.contains("must already be cached offline"))
        #expect(localHFUncached.badgeVariant == .warning)

        let localHFUnknown = SpeechPrivacyRoute.resolve(
            backend: "",
            repo: "owner/proposed-model",
            isDefaultWeightsReady: true,
            selectedModelCacheState: .unknown
        )
        #expect(!localHFUnknown.usesConfiguredServer)
        #expect(!localHFUnknown.leavesMac)
        #expect(localHFUnknown.mayDownloadDuringSetup)
        #expect(localHFUnknown.headline.contains("unknown"))
        #expect(localHFUnknown.detailText.contains("unknown"))
        #expect(localHFUnknown.detailText.contains("Hugging Face"))
        #expect(localHFUnknown.badgeVariant == .warning)

        // Loopback configured server: sends text to configured server process, distinguished from external hosts & physical location.
        let loopbackIPv4 = SpeechPrivacyRoute.resolve(
            backend: "http://127.0.0.1:18443/",
            repo: "pocket_tts_english_q8_0",
            isDefaultWeightsReady: true,
            selectedModelCacheState: .cached
        )
        #expect(loopbackIPv4.usesConfiguredServer)
        #expect(loopbackIPv4.isLoopbackServer)
        #expect(!loopbackIPv4.leavesMac)
        #expect(loopbackIPv4.headline.contains("loopback"))
        #expect(loopbackIPv4.detailText.contains("http://127.0.0.1:18443"))
        #expect(loopbackIPv4.detailText.contains("physical location"))
        #expect(loopbackIPv4.badgeVariant == .warning)

        #expect(SpeechPrivacyRoute.isLoopbackHost("localhost"))
        #expect(SpeechPrivacyRoute.isLoopbackHost("speech.localhost"))
        #expect(SpeechPrivacyRoute.isLoopbackHost("127.0.0.1"))
        #expect(SpeechPrivacyRoute.isLoopbackHost("127.12.34.56"))
        #expect(SpeechPrivacyRoute.isLoopbackHost("::1"))
        #expect(SpeechPrivacyRoute.isLoopbackHost("[::1]"))
        #expect(SpeechPrivacyRoute.isLoopbackHost("::ffff:127.0.0.1"))
        #expect(!SpeechPrivacyRoute.isLoopbackHost("reader.example.ts.net"))
        #expect(!SpeechPrivacyRoute.isLoopbackHost("192.168.1.5"))

        let externalServer = SpeechPrivacyRoute.resolve(
            backend: "https://reader.example.ts.net/",
            repo: "pocket_tts_english_q8_0",
            isDefaultWeightsReady: true,
            selectedModelCacheState: .cached
        )
        #expect(externalServer.usesConfiguredServer)
        #expect(!externalServer.isLoopbackServer)
        #expect(externalServer.leavesMac)
        #expect(externalServer.headline == "Configured speech server")
        #expect(externalServer.detailText.contains("https://reader.example.ts.net"))
        #expect(externalServer.detailText.contains("physical location"))
        #expect(externalServer.badgeVariant == .warning)

        let invalidRemote = SpeechPrivacyRoute.resolve(
            backend: "ftp://bad.example.net",
            repo: nil,
            isDefaultWeightsReady: true,
            selectedModelCacheState: .cached
        )
        #expect(invalidRemote.usesConfiguredServer)
        #expect(invalidRemote.leavesMac)
        #expect(invalidRemote.headline.contains("URL invalid"))
    }

    @Test("Draft privacy route reports unknown cache state for arbitrary proposed local HF models")
    @MainActor
    func draftPrivacyRouteUnknownCacheStateForArbitraryProposedModel() async {
        let activeLocalModel = SpeechModel(
            repo: "owner/active-cached",
            engine: .phonon,
            path: "/tmp/cached-model",
            device: "mps"
        )
        let backend = MockSpeechBackend(
            initResult: InitResult(
                preferences: ReaderPreferences(speechBackend: "", speechModel: activeLocalModel),
                weightsReady: true,
                selectedModelCached: true
            )
        )
        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()

        // Active target is cached -> draft matching the active model (even via hf:// URI) is known cached.
        #expect(SpeechPrivacyRoute.resolveActive(from: app.speechSettings) == .onDevice(cacheState: .cached, customLocalModelRepo: "owner/active-cached"))
        app.setSpeechModelRepoDraft("hf://owner/active-cached")
        #expect(SpeechPrivacyRoute.resolveDraft(from: app.speechSettings) == .onDevice(cacheState: .cached, customLocalModelRepo: "owner/active-cached"))

        // Arbitrary proposed model does NOT inherit active model's cached status!
        app.setSpeechModelRepoDraft("owner/unverified-other")
        let proposedDraftRoute = SpeechPrivacyRoute.resolveDraft(from: app.speechSettings)
        #expect(proposedDraftRoute == .onDevice(cacheState: .unknown, customLocalModelRepo: "owner/unverified-other"))
        #expect(proposedDraftRoute.mayDownloadDuringSetup)

        await app.shutdown()
    }

    @Test("Draft validation mirrors ReaderCore backend URL and Hugging Face repo rules")
    func draftValidationRules() {
        #expect(SpeechDraftValidation.validate(backend: "", repo: "").isValid)
        #expect(SpeechDraftValidation.validate(backend: "", repo: "owner/model").isValid)
        #expect(SpeechDraftValidation.validate(backend: "", repo: "hf://owner/model").isValid)
        #expect(SpeechDraftValidation.validate(backend: "", repo: "https://huggingface.co/owner/model").isValid)
        #expect(SpeechDraftValidation.validate(backend: "https://reader.example.ts.net", repo: "").isValid)
        #expect(SpeechDraftValidation.validate(backend: "https://reader.example.ts.net", repo: "pocket_tts_english_q8_0").isValid)

        let badLocalRepo = SpeechDraftValidation.validate(backend: "", repo: "not_a_repo")
        #expect(!badLocalRepo.isValid)
        #expect(badLocalRepo.backendError == nil)
        #expect(badLocalRepo.repoError == .invalidModelRepository("not_a_repo"))

        let badBackend = SpeechDraftValidation.validate(backend: "ftp://bad.host", repo: "x")
        #expect(!badBackend.isValid)
        #expect(badBackend.backendError == .invalidBackendURL("ftp://bad.host"))
    }

    @Test("Voice presentation preserves Easton, Default, model voices, and Phonon custom voice eligibility")
    func voicePresentationOptions() {
        let bundledOptions = SpeechVoicePresentation.options(for: .localDefault)
        #expect(bundledOptions.map(\.displayTitle) == ["Easton", "Default", "Custom…"])
        #expect(SpeechVoicePresentation.canSelectVoice(for: .localDefault))
        #expect(SpeechVoicePresentation.selectedOption(activeVoice: "Easton", target: .localDefault).displayTitle == "Easton")
        #expect(SpeechVoicePresentation.selectedOption(activeVoice: "custom-speaker", target: .localDefault) == .custom)

        let audioCppModel = SpeechModel(
            repo: "pocket_tts_english_q8_0",
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            voices: ["default"],
            isManaged: true
        )
        let audioCppTarget = SpeechTarget(backend: "https://reader.example.ts.net", model: audioCppModel)
        let audioCppOptions = SpeechVoicePresentation.options(for: audioCppTarget)
        #expect(audioCppOptions.map(\.displayTitle) == ["Default"])
        #expect(!SpeechVoicePresentation.canSelectVoice(for: audioCppTarget))

        let multiVoiceAudioCpp = SpeechModel(
            repo: "kokoro_82m_q8_0",
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            voices: ["default", "af_heart", "bm_george"],
            isManaged: true
        )
        let multiTarget = SpeechTarget(backend: "https://reader.example.ts.net", model: multiVoiceAudioCpp)
        #expect(SpeechVoicePresentation.options(for: multiTarget).map(\.displayTitle) == ["Default", "af_heart", "bm_george"])
        #expect(SpeechVoicePresentation.canSelectVoice(for: multiTarget))

        let localPhononModel = SpeechModel(
            repo: "owner/phonon-custom",
            engine: .phonon,
            path: "/tmp/model",
            device: "mps",
            voices: ["default", "studio"]
        )
        let localPhononTarget = SpeechTarget(backend: "", model: localPhononModel)
        #expect(SpeechVoicePresentation.options(for: localPhononTarget).map(\.displayTitle) == ["Default", "studio", "Custom…"])
    }

    @Test("Target mode classification distinguishes bundled, local HF, legacy server, and audio.cpp")
    func targetModeClassification() {
        #expect(SpeechTargetModeSummary.classify(.localDefault) == .bundledLocal)

        let localHF = SpeechTarget(
            backend: "",
            model: SpeechModel(repo: "owner/model", engine: .transformers, path: "/tmp/m")
        )
        #expect(SpeechTargetModeSummary.classify(localHF) == .localHuggingFace(engine: .transformers))

        let legacyRemote = SpeechTarget(
            backend: "https://legacy.example.ts.net",
            model: SpeechModel(repo: "owner/model", engine: .phonon, path: nil, device: "cuda")
        )
        #expect(SpeechTargetModeSummary.classify(legacyRemote) == .legacyReaderServer)

        let nativeManaged = SpeechTarget(
            backend: "https://audio.example.ts.net",
            model: SpeechModel(repo: "pocket_tts_english_q8_0", engine: .audioCpp, path: nil, device: "cuda", isManaged: true)
        )
        #expect(SpeechTargetModeSummary.classify(nativeManaged) == .nativeAudioCppServer(isManaged: true))
    }

    @Test("WAV filename sanitization, URL normalization, canonical alias matching, speed formatting, layout tiers, and unique catalog IDs")
    func wavFormattingCanonicalAliasesAndLayoutTiers() throws {
        #expect(WAVExportFormatting.normalizedWAVFilename("Chapter 1 / Part: 2") == "Chapter 1 _ Part_ 2.wav")
        #expect(WAVExportFormatting.normalizedWAVFilename("Chapter 1.WAV") == "Chapter 1.wav")
        #expect(WAVExportFormatting.normalizedWAVFilename("   ") == "section.wav")
        #expect(WAVExportFormatting.normalizedWAVFilename("...wav") == "section.wav")

        let noExt = URL(fileURLWithPath: "/tmp/chapter1")
        #expect(WAVExportFormatting.normalizedWAVURL(noExt).path == "/tmp/chapter1.wav")
        let withExt = URL(fileURLWithPath: "/tmp/chapter1.wav")
        #expect(WAVExportFormatting.normalizedWAVURL(withExt).path == "/tmp/chapter1.wav")

        // Canonical alias comparisons across symlinks, dangling symlinks, directory symlinks, and hardlinks.
        let tempDir = try TemporarySpeechTestDirectory(prefix: "CanonicalAlias")
        defer { tempDir.cleanup() }
        let realDir = tempDir.fileURL("real")
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let sourceFile = realDir.appendingPathComponent("book.wav")
        try Data("SOURCE".utf8).write(to: sourceFile)

        let dirSymlink = tempDir.fileURL("alias_dir")
        try FileManager.default.createSymbolicLink(at: dirSymlink, withDestinationURL: realDir)
        let fileSymlink = tempDir.fileURL("link.wav")
        try FileManager.default.createSymbolicLink(at: fileSymlink, withDestinationURL: sourceFile)
        let hardlink = tempDir.fileURL("hardlink.wav")
        try FileManager.default.linkItem(at: sourceFile, to: hardlink)

        let nonExistentTarget = realDir.appendingPathComponent("future.wav")
        let danglingLink = tempDir.fileURL("dangling.wav")
        try FileManager.default.createSymbolicLink(at: danglingLink, withDestinationURL: nonExistentTarget)

        #expect(WAVExportFormatting.urlsReferToSameLocation(sourceFile, dirSymlink.appendingPathComponent("book.wav")))
        #expect(WAVExportFormatting.urlsReferToSameLocation(sourceFile, fileSymlink))
        #expect(WAVExportFormatting.urlsReferToSameLocation(sourceFile, hardlink))
        #expect(WAVExportFormatting.urlsReferToSameLocation(nonExistentTarget, danglingLink))
        #expect(WAVExportFormatting.urlsReferToSameLocation(nonExistentTarget, dirSymlink.appendingPathComponent("future.wav")))
        #expect(!WAVExportFormatting.urlsReferToSameLocation(sourceFile, nonExistentTarget))

        #expect(WAVExportFormatting.formattedSpeed(1.45) == "1.45×")
        #expect(WAVExportFormatting.formattedSpeed(0.1) == "0.50×")
        #expect(WAVExportFormatting.formattedSpeed(5.0) == "2.00×")
        #expect(WAVExportFormatting.formattedSpeed(.nan) == "1.00×")

        #expect(WAVExportFormatting.savePanelTitle(for: .pdf) == "Export Page Audio")
        #expect(WAVExportFormatting.savePanelTitle(for: .epub) == "Export Chapter Audio")
        #expect(WAVExportFormatting.savePanelTitle(for: nil) == "Export Chapter or Page Audio")

        #expect(SpeechLayoutTier.resolve(width: 640, dynamicTypeSize: .large) == .regular)
        #expect(SpeechLayoutTier.resolve(width: 460, dynamicTypeSize: .large) == .compact)
        #expect(SpeechLayoutTier.resolve(width: 800, dynamicTypeSize: .accessibility2) == .compact)

        #expect(SpeechAccessibilityID.catalogRow(for: "dup_model", occurrence: 0) != SpeechAccessibilityID.catalogRow(for: "dup_model", occurrence: 1))
    }

    @Test("SpeechModelCatalogScorer scores hardware fit before download, resolves release dates, and sorts downloaded models first")
    func catalogScorerDownloadedFirstScoresAndReleaseDates() {
        let cuda12GB = SpeechModelHardwareProfile.remoteServer(device: "cuda", usableMemoryMB: 12_227)
        let entries: [SpeechCatalogEntry] = [
            SpeechCatalogEntry(id: "voxtral_4b_tts_2603_bf16", name: "Voxtral 4B TTS 2603 BF16 GGUF", isInstalled: false),
            SpeechCatalogEntry(id: "kokoro_82m_generator_rk3588", name: "Kokoro 82M NPU Generator RKNN (RK3588)", isInstalled: false),
            SpeechCatalogEntry(id: "pocket_tts_english_q8_0", name: "PocketTTS English Q8_0 GGUF", isInstalled: true),
            SpeechCatalogEntry(id: "kitten_tts2_20261021_q8_0", name: "Kitten TTS 2 2026-10-21 Q8 GGUF", isInstalled: false),
            SpeechCatalogEntry(id: "gradium_phonon_31m_en_q8_0", name: "Phonon 31m English Q8_0 GGUF", isInstalled: true),
        ]

        let sorted = SpeechModelCatalogScorer.sortedDownloadedFirst(
            entries,
            activeID: "pocket_tts_english_q8_0",
            hardware: cuda12GB
        )

        // Downloaded (`isInstalled == true`) models appear FIRST (active installed model at index 0)
        #expect(sorted[0].id == "pocket_tts_english_q8_0")
        #expect(sorted[1].id == "gradium_phonon_31m_en_q8_0")
        #expect(sorted[0].isInstalled && sorted[1].isInstalled)
        #expect(sorted.dropFirst(2).allSatisfy { !$0.isInstalled })

        // Un-downloaded models are ordered from best hardware score to lowest
        #expect(sorted[2].id == "kitten_tts2_20261021_q8_0")
        #expect(sorted.last?.id == "kokoro_82m_generator_rk3588")

        let phononA = SpeechModelCatalogScorer.assess(entries[4], hardware: cuda12GB)
        let kittenA = SpeechModelCatalogScorer.assess(entries[3], hardware: cuda12GB)
        let voxtralA = SpeechModelCatalogScorer.assess(entries[0], hardware: cuda12GB)
        let rkA = SpeechModelCatalogScorer.assess(entries[1], hardware: cuda12GB)

        #expect(phononA.score >= 95)
        #expect(phononA.releaseDate == "Nov 2025")
        #expect(kittenA.releaseDate == "Oct 2026")
        #expect(voxtralA.releaseDate == "Mar 2026")
        #expect(phononA.score > voxtralA.score)
        #expect(rkA.score == 15)
        #expect(rkA.fitLabel == "NPU Only")
    }
}
