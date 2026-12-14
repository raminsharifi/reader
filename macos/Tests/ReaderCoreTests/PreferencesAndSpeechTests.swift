import Foundation
import ReaderCore
import Testing

@Suite("Preferences, Speech Model, and Speech Target")
struct PreferencesAndSpeechTests {
    @Test("Decodes default and remote init fixtures with OCR engines and readiness flags")
    func decodeInitFixtures() throws {
        let localInit = try FixtureLoader.decode(InitResult.self, named: "init_default")
        #expect(localInit.preferences == .default)
        #expect(localInit.recent.isEmpty)
        #expect(localInit.ocrEngines == [.macOSVision, .tesseract])
        #expect(localInit.isOCRAvailable)
        #expect(localInit.weightsReady)
        #expect(!localInit.selectedModelCached)
        #expect(localInit.isSelectedSpeechModelCached)
        #expect(localInit.preferences.speechTarget.usesBundledModel)
        #expect(localInit.preferences.activeVoice == "Easton")
        #expect(localInit.preferences.activeVoicePreferenceKey == .voice)

        let remoteInit = try FixtureLoader.decode(InitResult.self, named: "init_remote_speech")
        #expect(remoteInit.preferences.theme == .sepia)
        #expect(remoteInit.preferences.fontSize == 20)
        #expect(remoteInit.preferences.pdfViewMode == .text)
        #expect(remoteInit.preferences.autoOCRScannedPDF)
        #expect(remoteInit.preferences.speechTarget.isRemote)
        #expect(remoteInit.preferences.speechModel?.engine == .audioCpp)
        #expect(remoteInit.preferences.speechModel?.isManaged == true)
        #expect(remoteInit.preferences.activeVoice == "narrator_warm")
        #expect(remoteInit.preferences.activeVoicePreferenceKey == .speechModelVoice)
        #expect(remoteInit.preferences.speechTarget.availableVoices == ["default", "narrator_warm"])
        #expect(!remoteInit.preferences.speechTarget.supportsCustomVoice)
        #expect(remoteInit.recent.count == 1)
        #expect(remoteInit.recent[0].title == "Café & 日本語 — Notes")
    }

    @Test("Partial preferences patch omits unchanged keys and leaves speech backend/model untouched")
    func preferencesPatchEncodingAndApplication() throws {
        let patch = PreferencesPatch(theme: .light, fontSize: 22, speechModelVoice: "default")
        #expect(!patch.isEmpty)

        let data = try ReaderJSON.makeEncoder(sortedKeys: true).encode(patch)
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(dict.keys) == ["font_size", "speech_model_voice", "theme"])
        #expect((dict["theme"] as? String) == "light")
        #expect((dict["font_size"] as? Int) == 22)
        #expect((dict["speech_model_voice"] as? String) == "default")
        #expect(dict["speech_backend"] == nil)
        #expect(dict["speech_model"] == nil)

        let initial = try FixtureLoader.decode(InitResult.self, named: "init_remote_speech").preferences
        let updated = initial.applying(patch)
        #expect(updated.theme == .light)
        #expect(updated.fontSize == 22)
        #expect(updated.speechBackend == initial.speechBackend)
        #expect(updated.speechModel == initial.speechModel)
        #expect(updated.speechModelVoice == "default")
        #expect(updated.activeVoicePreferenceKey == .speechModelVoice)
        #expect(updated.activeVoice == "default")
    }

    @Test("Generic PreferencesPatch rejects speech_backend and speech_model mutations")
    func preferencesPatchRejectsSpeechBackendAndModel() {
        let decoder = ReaderJSON.makeDecoder()
        let clearBackendOnly = Data(#"{"speech_backend": ""}"#.utf8)
        let clearModelOnly = Data(#"{"speech_model": {}}"#.utf8)
        let setBackendAndModel = Data(#"{"speech_backend": "https://reader.example.ts.net", "speech_model": {"repo": "kitten_tts_2_mini_f32"}}"#.utf8)

        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: clearBackendOnly)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: clearModelOnly)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: setBackendAndModel)
        }
    }

    @Test("Remote-to-local reset through configure_speech produces coherent state for subsequent init")
    func remoteToLocalResetAndSubsequentInit() throws {
        let remoteInit = try FixtureLoader.decode(InitResult.self, named: "init_remote_speech")
        #expect(remoteInit.preferences.speechTarget.isRemote)
        #expect(remoteInit.preferences.speechModel?.isManaged == true)
        #expect(remoteInit.preferences.speechModel?.path == nil)
        #expect(remoteInit.preferences.speechModel?.isCompatibleWithLocalBackend == false)

        // Reset request explicitly clears both backend and repo via configure_speech
        let resetRequest = try ConfigureSpeechRequest.localDefault.validated()
        let resetReqData = try ReaderJSON.makeEncoder(sortedKeys: true).encode(resetRequest)
        let resetReqDict = try #require(try JSONSerialization.jsonObject(with: resetReqData) as? [String: Any])
        #expect(Set(resetReqDict.keys) == ["backend", "repo"])
        #expect((resetReqDict["backend"] as? String) == "")
        #expect((resetReqDict["repo"] as? String) == "")

        // Apply coherent configure_speech reset response
        let resetResult = try FixtureLoader.decode(ConfigureSpeechResult.self, named: "configure_speech_local_default")
        let persistedPrefs = remoteInit.preferences.applying(resetResult.preferences)
        #expect(persistedPrefs.speechBackend.isEmpty)
        #expect(persistedPrefs.speechModel == nil)
        #expect(persistedPrefs.speechModelVoice == "default")
        #expect(persistedPrefs.speechTarget == .localDefault)
        #expect(persistedPrefs.speechTarget.isCoherentWithBackend)
        #expect(persistedPrefs.activeVoicePreferenceKey == .voice)
        #expect(persistedPrefs.activeVoice == "Easton")

        // Verify persisted preferences encode speech_backend="" and speech_model={} and round-trip through init
        let encodedPrefs = try ReaderJSON.makeEncoder(sortedKeys: true).encode(persistedPrefs)
        let prefsDict = try #require(try JSONSerialization.jsonObject(with: encodedPrefs) as? [String: Any])
        #expect((prefsDict["speech_backend"] as? String) == "")
        #expect((prefsDict["speech_model"] as? [String: Any])?.isEmpty == true)

        let subsequentInitPayload: [String: Any] = [
            "preferences": prefsDict,
            "recent": [],
            "ocr_engines": ["macos_vision"],
            "weights_ready": true,
            "selected_model_cached": false,
        ]
        let subsequentInitData = try JSONSerialization.data(withJSONObject: subsequentInitPayload)
        let subsequentInit = try ReaderJSON.makeDecoder().decode(InitResult.self, from: subsequentInitData)
        #expect(subsequentInit.preferences == persistedPrefs)
        #expect(subsequentInit.preferences.speechTarget.usesBundledModel)
        #expect(subsequentInit.isSelectedSpeechModelCached)

        // Remote-to-local custom Hugging Face model transition also remains coherent on subsequent init
        let localModel = SpeechModel(
            repo: "owner/local-tts",
            engine: .phonon,
            path: "/Users/reader/.cache/hf/owner-local-tts",
            device: "cpu",
            revision: "abc123",
            languages: ["en"],
            voices: ["default", "Easton"],
            isManaged: false
        )
        #expect(localModel.isCompatibleWithLocalBackend)
        let localUpdate = try SpeechPreferencesUpdate(speechBackend: "", speechModel: localModel)
        let localPrefs = remoteInit.preferences.applying(localUpdate)
        let localPrefsData = try ReaderJSON.makeEncoder(sortedKeys: true).encode(localPrefs)
        let localPrefsDict = try #require(try JSONSerialization.jsonObject(with: localPrefsData) as? [String: Any])
        let localModelDict = try #require(localPrefsDict["speech_model"] as? [String: Any])
        #expect((localModelDict["path"] as? String) == "/Users/reader/.cache/hf/owner-local-tts")
        #expect(localModelDict["managed"] == nil)

        let localInitData = try JSONSerialization.data(withJSONObject: [
            "preferences": localPrefsDict,
            "recent": [],
            "ocr_engines": [],
            "weights_ready": false,
            "selected_model_cached": true,
        ])
        let localInit = try ReaderJSON.makeDecoder().decode(InitResult.self, from: localInitData)
        #expect(localInit.preferences == localPrefs)
        #expect(localInit.isSelectedSpeechModelCached)
    }

    @Test("Rejects incoherent local backend paired with remote model descriptors across speech and preference types")
    func rejectsIncoherentLocalBackendWithRemoteModel() {
        let decoder = ReaderJSON.makeDecoder()
        let remoteManagedModel = SpeechModel(
            repo: "kitten_tts_2_mini_f32",
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            revision: "0.9.8",
            voices: ["default"],
            isManaged: true
        )
        let pathlessModel = SpeechModel(
            repo: "owner/remote-model",
            engine: .phonon,
            path: nil,
            device: "cuda",
            revision: "rev1",
            voices: ["default"],
            isManaged: false
        )
        let managedWithPath = SpeechModel(
            repo: "owner/managed-model",
            engine: .audioCpp,
            path: "/tmp/model",
            device: "cuda",
            revision: "rev1",
            voices: ["default"],
            isManaged: true
        )

        #expect(!remoteManagedModel.isCompatibleWithLocalBackend)
        #expect(!pathlessModel.isCompatibleWithLocalBackend)
        #expect(!managedWithPath.isCompatibleWithLocalBackend)
        #expect(!SpeechTarget(backend: "", model: remoteManagedModel).isCoherentWithBackend)

        #expect(throws: ReaderError.self) {
            _ = try SpeechPreferencesUpdate(speechBackend: "", speechModel: remoteManagedModel)
        }
        #expect(throws: ReaderError.self) {
            _ = try SpeechPreferencesUpdate(speechBackend: "", speechModel: pathlessModel)
        }
        #expect(throws: ReaderError.self) {
            _ = try SpeechPreferencesUpdate(speechBackend: "https://reader.example.ts.net", speechModel: nil)
        }

        let incoherentPrefsJSON = Data(#"""
        {
          "speech_backend": "",
          "speech_model": {
            "repo": "kitten_tts_2_mini_f32",
            "engine": "audio.cpp",
            "device": "cuda",
            "revision": "0.9.8",
            "voices": ["default"],
            "managed": true
          }
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderPreferences.self, from: incoherentPrefsJSON)
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(SpeechPreferencesUpdate.self, from: incoherentPrefsJSON)
        }

        let incoherentTargetJSON = Data(#"""
        {
          "backend": "",
          "model": {
            "repo": "kitten_tts_2_mini_f32",
            "engine": "audio.cpp",
            "device": "cuda",
            "revision": "0.9.8",
            "managed": true
          }
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(SpeechTarget.self, from: incoherentTargetJSON)
        }

        let incoherentSynthJSON = Data(#"""
        {
          "text": "Hello.",
          "voice": "default",
          "lang": "en",
          "speed": 1.0,
          "backend": "",
          "model": {
            "repo": "kitten_tts_2_mini_f32",
            "engine": "audio.cpp",
            "device": "cuda",
            "revision": "0.9.8",
            "managed": true
          }
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(SynthesizeSpeechRequest.self, from: incoherentSynthJSON)
        }

        let incoherentExportJSON = Data(#"""
        {
          "path": "/tmp/out.wav",
          "texts": ["Hello."],
          "voice": "default",
          "lang": "en",
          "speed": 1.0,
          "backend": "",
          "model": {
            "repo": "kitten_tts_2_mini_f32",
            "engine": "audio.cpp",
            "device": "cuda",
            "revision": "0.9.8",
            "managed": true
          }
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ExportAudioRequest.self, from: incoherentExportJSON)
        }
    }

    @Test("SpeechModel encoding matches Python SpeechModel.from_dict and remote server contracts")
    func speechModelWireEncodingSafety() throws {
        // Local model MUST include `path` and MUST omit `managed` (Python SpeechModel dataclass has no `managed` kwarg)
        let localModel = SpeechModel(
            repo: "owner/model",
            engine: .phonon,
            path: "/tmp/hf-cache/snapshot",
            device: "cpu",
            revision: "rev123",
            languages: ["en"],
            voices: ["default", "Easton"],
            isManaged: false
        )
        let localJSON = try ReaderJSON.makeEncoder().encode(localModel)
        let localDict = try #require(try JSONSerialization.jsonObject(with: localJSON) as? [String: Any])
        #expect((localDict["path"] as? String) == "/tmp/hf-cache/snapshot")
        #expect(localDict["managed"] == nil)

        // Remote managed audio.cpp model omits `path` and includes `managed: true`
        let remoteManaged = SpeechModel(
            repo: "kitten_tts_2_mini_f32",
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            revision: "0.9.8",
            voices: ["default"],
            isManaged: true
        )
        let remoteJSON = try ReaderJSON.makeEncoder().encode(remoteManaged)
        let remoteDict = try #require(try JSONSerialization.jsonObject(with: remoteJSON) as? [String: Any])
        #expect(remoteDict["path"] == nil)
        #expect((remoteDict["managed"] as? Bool) == true)
    }

    @Test("Decodes configure_speech fixtures for managed audio.cpp and bundled local reset")
    func configureSpeechFixtures() throws {
        let audioCpp = try FixtureLoader.decode(ConfigureSpeechResult.self, named: "configure_speech_audio_cpp")
        #expect(audioCpp.weightsReady)
        #expect(audioCpp.preferences.speechBackend == "https://reader.example.ts.net")
        #expect(audioCpp.preferences.speechModel?.repo == "kitten_tts_2_mini_f32")
        #expect(audioCpp.preferences.speechModel?.isManaged == true)
        #expect(audioCpp.preferences.speechModelVoice == "default")

        let reset = try FixtureLoader.decode(ConfigureSpeechResult.self, named: "configure_speech_local_default")
        #expect(reset.weightsReady)
        #expect(reset.preferences.speechBackend.isEmpty)
        #expect(reset.preferences.speechModel == nil)
        #expect(reset.preferences.speechModelVoice == "default")

        let applied = ReaderPreferences.default.applying(audioCpp.preferences)
        #expect(applied.speechBackend == "https://reader.example.ts.net")
        #expect(applied.speechModel?.repo == "kitten_tts_2_mini_f32")

        let catalog = try FixtureLoader.decode(ListSpeechModelsResult.self, named: "list_speech_models")
        #expect(catalog.models.count == 2)
        #expect(catalog.models[0].isInstalled)
        #expect(!catalog.models[1].isInstalled)
        #expect(catalog.models[1].name == "KittenTTS 2 Mini F32")
    }

    @Test("Backend URL and Hugging Face repo normalization match desktop_reader.speech rules")
    func backendAndRepoNormalization() throws {
        #expect(try SpeechTarget.normalizeBackendURL("   ") == "")
        #expect(try SpeechTarget.normalizeBackendURL("https://reader.example.ts.net/") == "https://reader.example.ts.net")
        #expect(try SpeechTarget.normalizeBackendURL("http://127.0.0.1:8765/api/") == "http://127.0.0.1:8765/api")

        for badURL in [
            "ftp://reader.example.ts.net",
            "https://user:pass@reader.example.ts.net",
            "https://reader.example.ts.net?token=abc",
            "https://reader.example.ts.net#section",
            "https://reader.example.ts.net/has space",
            "reader.example.ts.net",
            "http://",
        ] {
            #expect(throws: ReaderError.self) {
                _ = try SpeechTarget.normalizeBackendURL(badURL)
            }
        }

        #expect(try SpeechTarget.normalizeHuggingFaceRepo(" owner/model ") == "owner/model")
        #expect(try SpeechTarget.normalizeHuggingFaceRepo("hf://owner/model") == "owner/model")
        #expect(try SpeechTarget.normalizeHuggingFaceRepo("https://huggingface.co/owner/model?library=transformers") == "owner/model")
        #expect(try SpeechTarget.normalizeHuggingFaceRepo("https://www.huggingface.co/owner/model/") == "owner/model")

        for badRepo in [
            "owner/model/extra",
            "../model",
            "http://elsewhere/owner/model",
            "owner/model@rev",
            "owner/bad--name",
            "owner/bad..name",
            "owner/-leading",
        ] {
            #expect(throws: ReaderError.self) {
                _ = try SpeechTarget.normalizeHuggingFaceRepo(badRepo)
            }
        }

        #expect(SpeechTarget.normalizeSpeechLanguage("en-US") == "en")
        #expect(SpeechTarget.normalizeSpeechLanguage("fr_CA") == "fr")
        #expect(SpeechTarget.normalizeSpeechLanguage("   ") == "en")
    }

    @Test("ModelConfigurationProgress and ExportProgress match wire formats")
    func progressPayloads() throws {
        let indeterminate = try ReaderJSON.makeDecoder().decode(
            ModelConfigurationProgress.self,
            from: Data(#"{"phase":"downloading","percent":-1}"#.utf8)
        )
        #expect(indeterminate.phase == .downloading)
        #expect(indeterminate.isIndeterminate)
        #expect(indeterminate.percent == nil)

        let determinate = try ReaderJSON.makeDecoder().decode(
            ModelConfigurationProgress.self,
            from: Data(#"{"phase":"downloading","percent":38}"#.utf8)
        )
        #expect(!determinate.isIndeterminate)
        #expect(determinate.percent == 38)

        let exportProgress = try ReaderJSON.makeDecoder().decode(
            ExportProgress.self,
            from: Data("[1, 2]".utf8)
        )
        #expect(exportProgress.completed == 1)
        #expect(exportProgress.total == 2)
        #expect(exportProgress.fractionCompleted == 0.5)
        #expect(!exportProgress.isComplete)
    }

    @Test("Request validation helpers and clamped preference patch factories enforce bounds")
    func requestValidationAndPreferenceClamping() throws {
        let localValidated = try ConfigureSpeechRequest(backend: "  ", repo: "hf://owner/model").validated()
        #expect(localValidated.backend.isEmpty)
        #expect(localValidated.repo == "owner/model")

        let remoteValidated = try ConfigureSpeechRequest(
            backend: "https://reader.example.ts.net/",
            repo: "kitten_tts_2_mini_f32"
        ).validated()
        #expect(remoteValidated.backend == "https://reader.example.ts.net")
        #expect(remoteValidated.repo == "kitten_tts_2_mini_f32")

        #expect(throws: ReaderError.self) {
            _ = try ListSpeechModelsRequest(backend: "   ").validated()
        }

        let clampedFont = PreferencesPatch.fontSize(99)
        let clampedSpeed = PreferencesPatch.speed(5.0)
        let clampedVolume = PreferencesPatch.volume(-1.0)
        #expect(clampedFont.fontSize == ReaderPreferences.fontSizeRange.upperBound)
        #expect(clampedSpeed.speed == ReaderPreferences.speedRange.upperBound)
        #expect(clampedVolume.volume == ReaderPreferences.volumeRange.lowerBound)

        let err = ReaderError.documentChanged(expected: 2, message: "The document has changed.")
        #expect(err.errorDescription == "The document has changed.")
    }

    @Test("Public preference write paths block invalid global speed, font size, volume, and incoherent speech state while preserving valid speeds")
    func outgoingPreferenceWritePathsPreventInvalidValues() throws {
        let encoder = ReaderJSON.makeEncoder(sortedKeys: true)
        let decoder = ReaderJSON.makeDecoder()

        // 1. Direct PreferencesPatch construction drops nonfinite, zero, and negative global speeds
        for invalidSpeed in [0.0, -0.0, -0.5, -10.0, Double.nan, Double.infinity, -Double.infinity] {
            let patch = PreferencesPatch(speed: invalidSpeed)
            #expect(patch.speed == nil)
            #expect(patch.isEmpty)

            let encoded = try encoder.encode(patch)
            let dict = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            #expect(dict.isEmpty)
            #expect(dict["speed"] == nil)
        }

        // Mixed patch preserves valid fields while omitting invalid speed, font_size, and volume
        let mixedPatch = PreferencesPatch(
            theme: .sepia,
            fontSize: 0,
            speed: -1.5,
            volume: .nan,
            autoOCRScannedPDF: true
        )
        #expect(mixedPatch.theme == .sepia)
        #expect(mixedPatch.fontSize == nil)
        #expect(mixedPatch.speed == nil)
        #expect(mixedPatch.volume == nil)
        #expect(mixedPatch.autoOCRScannedPDF == true)
        let mixedData = try encoder.encode(mixedPatch)
        let mixedDict = try #require(try JSONSerialization.jsonObject(with: mixedData) as? [String: Any])
        #expect(Set(mixedDict.keys) == ["auto_ocr_scanned_pdf", "theme"])

        // Applying invalid numeric patch leaves existing valid ReaderPreferences numeric values intact
        let existing = ReaderPreferences(fontSize: 20, speed: 1.5, volume: 0.75)
        let afterMixed = existing.applying(mixedPatch)
        #expect(afterMixed.theme == .sepia)
        #expect(afterMixed.fontSize == 20)
        #expect(afterMixed.speed == 1.5)
        #expect(afterMixed.volume == 0.75)
        #expect(afterMixed.autoOCRScannedPDF)

        // Valid speeds (including unclamped finite positive speeds) and mute volume (0.0) remain intact
        for validSpeed in [0.25, 0.5, 1.0, 1.25, 2.0, 2.5] {
            let patch = PreferencesPatch(speed: validSpeed, volume: 0.0)
            #expect(patch.speed == validSpeed)
            #expect(patch.volume == 0.0)
            let roundTripped = try decoder.decode(PreferencesPatch.self, from: try encoder.encode(patch))
            #expect(roundTripped == patch)
        }

        // 2. Clamped static factories reject nonfinite values and clamp finite out-of-range values safely
        for nonFinite in [Double.nan, Double.infinity, -Double.infinity] {
            let speedPatch = PreferencesPatch.speed(nonFinite)
            #expect(speedPatch.speed == nil)
            #expect(speedPatch.isEmpty)
            let speedDict = try #require(try JSONSerialization.jsonObject(with: try encoder.encode(speedPatch)) as? [String: Any])
            #expect(speedDict.isEmpty)

            let volumePatch = PreferencesPatch.volume(nonFinite)
            #expect(volumePatch.volume == nil)
            #expect(volumePatch.isEmpty)
        }
        #expect(PreferencesPatch.speed(0.0).speed == ReaderPreferences.speedRange.lowerBound)
        #expect(PreferencesPatch.speed(-2.0).speed == ReaderPreferences.speedRange.lowerBound)
        #expect(PreferencesPatch.fontSize(0).fontSize == ReaderPreferences.fontSizeRange.lowerBound)
        #expect(PreferencesPatch.fontSize(-10).fontSize == ReaderPreferences.fontSizeRange.lowerBound)

        // 3. Direct ReaderPreferences construction normalizes invalid speed, font size, volume, and incoherent speech model
        let remoteManagedModel = SpeechModel(
            repo: "kitten_tts_2_mini_f32",
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            revision: "0.9.8",
            voices: ["default"],
            isManaged: true
        )
        for invalidSpeed in [0.0, -0.0, -1.0, Double.nan, Double.infinity, -Double.infinity] {
            let prefs = ReaderPreferences(
                fontSize: 0,
                speed: invalidSpeed,
                volume: -0.5,
                speechBackend: "",
                speechModel: remoteManagedModel
            )
            #expect(prefs.fontSize == ReaderPreferences.defaultFontSize)
            #expect(prefs.speed == ReaderPreferences.defaultSpeed)
            #expect(prefs.clampedSpeed == ReaderPreferences.defaultSpeed)
            #expect(prefs.volume == ReaderPreferences.defaultVolume)
            #expect(prefs.speechBackend.isEmpty)
            #expect(prefs.speechModel == nil)
            let decoded = try decoder.decode(ReaderPreferences.self, from: try encoder.encode(prefs))
            #expect(decoded == prefs)
        }
        let validPrefs = ReaderPreferences(speed: 2.5, volume: 0.0)
        #expect(validPrefs.speed == 2.5)
        #expect(validPrefs.clampedSpeed == ReaderPreferences.speedRange.upperBound)
        #expect(validPrefs.volume == 0.0)

        // 4. Worker-shaped persistence simulation (worker.py:163 merges encoded patch dict into preferences)
        let remoteInit = try FixtureLoader.decode(InitResult.self, named: "init_remote_speech")
        var storedPrefs = try #require(
            try JSONSerialization.jsonObject(with: try encoder.encode(remoteInit.preferences)) as? [String: Any]
        )
        for outgoingPatch in [
            PreferencesPatch(speed: 0.0),
            PreferencesPatch(speed: -1.0),
            PreferencesPatch(speed: .nan),
            PreferencesPatch(speed: .infinity),
            PreferencesPatch.speed(.nan),
            PreferencesPatch(theme: .light, speed: 0.0),
        ] {
            let patchDict = try #require(
                try JSONSerialization.jsonObject(with: try encoder.encode(outgoingPatch)) as? [String: Any]
            )
            storedPrefs.merge(patchDict) { _, updated in updated }
        }
        let nextInitData = try JSONSerialization.data(withJSONObject: [
            "preferences": storedPrefs,
            "recent": [],
            "ocr_engines": ["macos_vision"],
            "weights_ready": true,
            "selected_model_cached": false,
        ])
        let nextInit = try decoder.decode(InitResult.self, from: nextInitData)
        #expect(nextInit.preferences.theme == .light)
        #expect(nextInit.preferences.speed == 1.25)
        #expect(nextInit.preferences.speechBackend == remoteInit.preferences.speechBackend)
        #expect(nextInit.preferences.speechModel == remoteInit.preferences.speechModel)
    }

    @Test("InitResult and LibrarySnapshot recover existing nonpositive stored global speed while preserving other fields and speech protections")
    func initResultRecoversNonPositiveStoredGlobalSpeed() throws {
        let decoder = ReaderJSON.makeDecoder()
        let remoteFixture = try FixtureLoader.decode(InitResult.self, named: "init_remote_speech")

        for storedSpeed in [0.0, -0.0, -0.75, -2.5] {
            let workerInitPayload: [String: Any] = [
                "preferences": [
                    "theme": "sepia",
                    "font_size": 20,
                    "voice": "Emma",
                    "speed": storedSpeed,
                    "volume": 0.85,
                    "auto_advance_sections": false,
                    "auto_ocr_scanned_pdf": true,
                    "pdf_view_mode": "text",
                    "speech_backend": "https://reader.example.ts.net",
                    "speech_model": [
                        "repo": "kitten_tts_2_mini_f32",
                        "engine": "audio.cpp",
                        "device": "cuda",
                        "revision": "0.9.8",
                        "voices": ["default", "narrator_warm"],
                        "managed": true,
                    ],
                    "speech_model_voice": "narrator_warm",
                ],
                "recent": [
                    [
                        "file_path": "/Users/reader/Books/Café_日本語.epub",
                        "title": "Café & 日本語 — Notes",
                        "author": "Dr. O’Connor & 山田太郎",
                        "format": "epub",
                        "last_section_index": 2,
                        "last_chunk_index": 4,
                        "total_sections": 12,
                        "voice": "Easton",
                        "speed": 1.25,
                        "last_opened_iso": "2026-12-12T16:18:53.953983+00:00",
                        "bookmarks": [],
                        "speech_index_version": 0,
                    ],
                ],
                "ocr_engines": ["macos_vision", "tesseract"],
                "weights_ready": true,
                "selected_model_cached": false,
            ]
            let data = try JSONSerialization.data(withJSONObject: workerInitPayload)
            let recovered = try decoder.decode(InitResult.self, from: data)

            // Nonpositive global speed recovers to safe normal speed (1.0)
            #expect(recovered.preferences.speed == ReaderPreferences.defaultSpeed)

            // Every other preference field is preserved intact
            #expect(recovered.preferences.theme == .sepia)
            #expect(recovered.preferences.fontSize == 20)
            #expect(recovered.preferences.voice == "Emma")
            #expect(recovered.preferences.volume == 0.85)
            #expect(recovered.preferences.autoAdvanceSections == false)
            #expect(recovered.preferences.autoOCRScannedPDF == true)
            #expect(recovered.preferences.pdfViewMode == .text)
            #expect(recovered.preferences.speechBackend == remoteFixture.preferences.speechBackend)
            #expect(recovered.preferences.speechModel == remoteFixture.preferences.speechModel)
            #expect(recovered.preferences.speechModelVoice == "narrator_warm")

            // Every non-preference InitResult field is preserved intact
            #expect(recovered.recent.count == 1)
            #expect(recovered.recent[0].title == "Café & 日本語 — Notes")
            #expect(recovered.recent[0].speed == 1.25)
            #expect(recovered.ocrEngines == [.macOSVision, .tesseract])
            #expect(recovered.weightsReady == true)
            #expect(recovered.selectedModelCached == false)
        }

        // LibrarySnapshot (library.json) also recovers nonpositive stored global speed preserving other fields
        let snapshotData = Data(#"""
        {
          "version": 1,
          "preferences": {
            "theme": "light",
            "font_size": 19,
            "voice": "Emma",
            "speed": 0,
            "volume": 0.6,
            "auto_advance_sections": false,
            "auto_ocr_scanned_pdf": true,
            "pdf_view_mode": "page"
          },
          "entries": [
            {
              "file_path": "/Users/reader/Books/book.epub",
              "title": "Book",
              "format": "epub",
              "speed": 1.4,
              "last_opened_iso": "2026-12-12T10:00:00+00:00"
            }
          ]
        }
        """#.utf8)
        let snapshot = try decoder.decode(LibrarySnapshot.self, from: snapshotData)
        #expect(snapshot.preferences.speed == ReaderPreferences.defaultSpeed)
        #expect(snapshot.preferences.theme == .light)
        #expect(snapshot.preferences.fontSize == 19)
        #expect(snapshot.preferences.voice == "Emma")
        #expect(snapshot.preferences.volume == 0.6)
        #expect(snapshot.preferences.autoAdvanceSections == false)
        #expect(snapshot.preferences.autoOCRScannedPDF == true)
        #expect(snapshot.preferences.pdfViewMode == .page)
        #expect(snapshot.entries.count == 1)
        #expect(snapshot.entries[0].speed == 1.4)

        // Prior protections remain intact: incoherent local backend + remote model and wrong-typed speed still fail InitResult decoding
        let incoherentInitData = Data(#"""
        {
          "preferences": {
            "speed": 0,
            "speech_backend": "",
            "speech_model": {
              "repo": "kitten_tts_2_mini_f32",
              "engine": "audio.cpp",
              "managed": true
            }
          },
          "recent": [],
          "ocr_engines": [],
          "weights_ready": false,
          "selected_model_cached": false
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(InitResult.self, from: incoherentInitData)
        }

        let wrongTypedSpeedInitData = Data(#"""
        {
          "preferences": {
            "speed": "fast"
          },
          "recent": [],
          "ocr_engines": [],
          "weights_ready": false,
          "selected_model_cached": false
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(InitResult.self, from: wrongTypedSpeedInitData)
        }

        // Direct strict ReaderPreferences and PreferencesPatch decoding still reject nonpositive speeds
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderPreferences.self, from: Data(#"{"speed": -1.0}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: Data(#"{"speed": -1.0}"#.utf8))
        }
    }

    @Test("All 8 creative ReaderTheme palettes round-trip JSON encoding/decoding while 'midnight' remains rejected")
    func eightCreativeThemesJSONRoundTripAndMidnightRejection() throws {
        let encoder = ReaderJSON.makeEncoder(sortedKeys: true)
        let decoder = ReaderJSON.makeDecoder()

        let expectedRawValues = ["dark", "abyss", "solaris", "sakura", "matcha", "nordic", "sepia", "light"]
        #expect(ReaderTheme.allCases.map(\.rawValue) == expectedRawValues)
        #expect(!ReaderTheme.allCases.map(\.rawValue).contains("midnight"))

        for theme in ReaderTheme.allCases {
            #expect(!theme.displayName.isEmpty)
            #expect(!theme.shortDisplayName.isEmpty)
            #expect(!theme.moodSubtitle.isEmpty)

            // Direct enum round-trip + case/whitespace tolerance
            let encodedTheme = try encoder.encode(theme)
            let decodedTheme = try decoder.decode(ReaderTheme.self, from: encodedTheme)
            #expect(decodedTheme == theme)

            let paddedUpper = try encoder.encode("  \(theme.rawValue.uppercased())\n")
            #expect(try decoder.decode(ReaderTheme.self, from: paddedUpper) == theme)

            // ReaderPreferences & PreferencesPatch round-trip
            let prefs = ReaderPreferences(theme: theme, fontSize: 18)
            let roundTrippedPrefs = try decoder.decode(ReaderPreferences.self, from: try encoder.encode(prefs))
            #expect(roundTrippedPrefs.theme == theme)

            let patch = PreferencesPatch.theme(theme)
            let roundTrippedPatch = try decoder.decode(PreferencesPatch.self, from: try encoder.encode(patch))
            #expect(roundTrippedPatch.theme == theme)
        }

        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderTheme.self, from: Data(#""midnight""#.utf8))
        }
    }
}
