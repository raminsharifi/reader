import AppKit
import Foundation
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderSpeechUI
import ReaderState
import SwiftUI
import Testing

@Suite("Hosted SpeechSettingsSheet & Status Views", .serialized)
@MainActor
struct SpeechSettingsHostedTests {
    @Test("Bundled local default shows local processing notice, Easton/custom voice, unknown proposed HF cache state, and separate model voice preservation")
    func bundledVoiceUnknownProposedModelAndSeparateModelVoice() async {
        let backend = MockSpeechBackend(initResult: InitResult(weightsReady: true))
        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()

        let fixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(appModel: app),
            size: NSSize(width: 640, height: 760)
        )
        defer { fixture.close() }

        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.settingsSheetRoot) != nil)
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.statusBadge) != nil)
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.voicePicker) != nil)
        #if arch(arm64)
        #expect(fixture.accessibilityElement(identifier: "reader.speech.localCatalog.row.naklecha/caramel-2") != nil)
        #endif

        // Active privacy notice clearly communicates local processing on this Mac.
        let privacyElement = fixture.accessibilityElement(identifier: SpeechAccessibilityID.privacyNoticeBanner)
        let privacyLabel = privacyElement.flatMap { HostedSpeechFixture.accessibilityLabel(of: $0) } ?? ""
        #expect(privacyLabel.contains("Local processing on this Mac"))

        // Initially on bundled local default -> Reset button is disabled.
        if let resetBtn = fixture.accessibilityElement(identifier: SpeechAccessibilityID.resetLocalButton) {
            #expect(!HostedSpeechFixture.accessibilityEnabled(of: resetBtn))
        }

        // Persist a custom voice on the bundled Phonon model -> custom voice field appears with active custom voice.
        await app.setVoice("CustomNarrator42")
        fixture.layoutAndSettle()
        #expect(app.preferences.current.voice == "CustomNarrator42")
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.customVoiceField) != nil)

        // Typing an arbitrary proposed local HF model shows unknown cache status & setup-may-download notice!
        app.setSpeechModelRepoDraft("hf://owner/custom-phonon")
        fixture.layoutAndSettle()
        let proposedPendingBanner = fixture.accessibilityElement(identifier: SpeechAccessibilityID.privacyPendingChangeBanner)
        let proposedPendingText = proposedPendingBanner.flatMap { HostedSpeechFixture.accessibilityLabel(of: $0) } ?? ""
        #expect(proposedPendingText.contains("unknown"))
        #expect(proposedPendingText.contains("Hugging Face"))
        #expect(proposedPendingText.contains("download"))

        // Applying configures local HF model -> stays local, exposes separate model voice note, preserves bundled voice!
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.applyButton))
        let configuredLocal = await waitUntil {
            app.speechSettings.activeTarget.model?.repo == "owner/custom-phonon"
        }
        #expect(configuredLocal)
        fixture.layoutAndSettle()

        #expect(!app.speechSettings.activeTarget.isRemote)
        #expect(app.preferences.current.voice == "CustomNarrator42")
        #expect(app.preferences.current.speechModelVoice == "default")
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.voiceSeparationNote) != nil)

        // Proposing a DIFFERENT local HF model while owner/custom-phonon is cached still reports unknown cache state!
        app.setSpeechModelRepoDraft("owner/brand-new-model")
        fixture.layoutAndSettle()
        let secondPendingBanner = fixture.accessibilityElement(identifier: SpeechAccessibilityID.privacyPendingChangeBanner)
        let secondPendingText = secondPendingBanner.flatMap { HostedSpeechFixture.accessibilityLabel(of: $0) } ?? ""
        #expect(secondPendingText.contains("unknown"))
        #expect(secondPendingText.contains("owner/brand-new-model"))

        // Reset to local default button is now enabled and restores bundled voice "CustomNarrator42".
        if let resetBtn = fixture.accessibilityElement(identifier: SpeechAccessibilityID.resetLocalButton) {
            #expect(HostedSpeechFixture.accessibilityEnabled(of: resetBtn))
        }
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.resetLocalButton))
        let resetDone = await waitUntil { app.speechSettings.activeTarget.usesBundledModel }
        #expect(resetDone)
        #expect(app.preferences.activeVoice == "CustomNarrator42")

        await app.shutdown()
    }

    @Test("Remote audio.cpp server discovery, pending privacy disclosure, catalog choice, managed install progress, and automatic installed status refresh")
    func remoteAudioCppDiscoveryCatalogManagedInstallProgressAndRefresh() async throws {
        let installGate = SpeechTestGate()
        let installedModels = LockedStringSet(["pocket_tts_english_q8_0"])
        let backend = MockSpeechBackend(initResult: InitResult(weightsReady: false))
        await backend.setListSpeechModelsHandler { _ in
            let currentInstalled = installedModels.snapshot()
            return ListSpeechModelsResult(models: [
                SpeechCatalogEntry(id: "pocket_tts_english_q8_0", name: "PocketTTS English Q8_0 GGUF", isInstalled: currentInstalled.contains("pocket_tts_english_q8_0")),
                SpeechCatalogEntry(id: "kitten_tts_2_mini_f32", name: "KittenTTS 2 Mini F32 GGUF", isInstalled: currentInstalled.contains("kitten_tts_2_mini_f32")),
            ])
        }
        await backend.setConfigureSpeechHandler { req, onProgress in
            if req.backend.isEmpty && req.repo.isEmpty {
                return ConfigureSpeechResult(preferences: .localDefault, weightsReady: true)
            }
            onProgress(ModelConfigurationProgress(phase: .downloading, percent: 42))
            await installGate.enterAndWait()
            onProgress(ModelConfigurationProgress(phase: .loading, percent: nil))
            installedModels.insert(req.repo)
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

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()

        let fixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(appModel: app),
            size: NSSize(width: 680, height: 820)
        )
        defer { fixture.close() }

        // List server models button starts disabled while backend URL draft is empty.
        let listBtnInitial = try #require(fixture.accessibilityElement(identifier: SpeechAccessibilityID.listServerModelsButton))
        #expect(!HostedSpeechFixture.accessibilityEnabled(of: listBtnInitial))

        // Enter a loopback server URL -> distinguishes loopback configured server from physical location.
        app.setSpeechBackendDraft("http://127.0.0.1:18443")
        fixture.layoutAndSettle()
        let loopbackBanner = try #require(fixture.accessibilityElement(identifier: SpeechAccessibilityID.privacyPendingChangeBanner))
        let loopbackText = HostedSpeechFixture.accessibilityLabel(of: loopbackBanner) ?? ""
        #expect(loopbackText.contains("loopback"))
        #expect(loopbackText.contains("physical location"))

        // Enter an external remote speech server URL -> pending privacy change banner warns configured server!
        app.setSpeechBackendDraft("https://speech.example.ts.net")
        fixture.layoutAndSettle()

        let pendingBanner = try #require(fixture.accessibilityElement(identifier: SpeechAccessibilityID.privacyPendingChangeBanner))
        let pendingText = HostedSpeechFixture.accessibilityLabel(of: pendingBanner) ?? ""
        #expect(pendingText.contains("Configured speech server"))
        #expect(pendingText.contains("https://speech.example.ts.net"))
        #expect(pendingText.contains("physical location"))

        // Press "List Server Models" -> discovers catalog rows and exposes filter field.
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.listServerModelsButton))
        let catalogLoaded = await waitUntil { app.speechSettings.catalogModels.count == 2 }
        #expect(catalogLoaded)
        fixture.layoutAndSettle()
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.catalogFilterField) != nil)

        let installedRowID = SpeechAccessibilityID.catalogRow(for: "pocket_tts_english_q8_0")
        let downloadRowID = SpeechAccessibilityID.catalogRow(for: "kitten_tts_2_mini_f32")
        let installedRow = try #require(fixture.accessibilityElement(identifier: installedRowID))
        let downloadRow = try #require(fixture.accessibilityElement(identifier: downloadRowID))
        #expect((HostedSpeechFixture.accessibilityLabel(of: installedRow) ?? "").contains("Installed"))
        #expect((HostedSpeechFixture.accessibilityLabel(of: downloadRow) ?? "").contains("Download"))

        // Click the uninstalled model row -> triggers managed server install with live percentage progress!
        #expect(fixture.pressAccessibilityElement(identifier: downloadRowID))
        await installGate.waitUntilEntered()
        let sawDownloadProgress = await waitUntil {
            app.speechSettings.configurationProgress == ModelConfigurationProgress(phase: .downloading, percent: 42)
        }
        #expect(sawDownloadProgress)
        fixture.layoutAndSettle()

        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.configProgressCard) != nil)
        let progressBar = try #require(fixture.accessibilityElement(identifier: SpeechAccessibilityID.configProgressBar))
        let progressValue = HostedSpeechFixture.accessibilityValueString(of: progressBar) ?? ""
        #expect(progressValue == "0.42" || progressValue.contains("42"))

        // Apply button is disabled while configuring (no conflicting configure requests).
        if let applyBtn = fixture.accessibilityElement(identifier: SpeechAccessibilityID.applyButton) {
            #expect(!HostedSpeechFixture.accessibilityEnabled(of: applyBtn))
        }

        // Complete install -> active routing shows configured server AND catalog refreshes installed status!
        await installGate.release()
        let refreshedInstalled = await waitUntil {
            !app.speechSettings.isConfiguring
                && app.speechSettings.activeTarget.isRemote
                && app.speechSettings.catalogModels.first(where: { $0.id == "kitten_tts_2_mini_f32" })?.isInstalled == true
        }
        #expect(refreshedInstalled)
        fixture.layoutAndSettle()

        let refreshedRow = try #require(fixture.accessibilityElement(identifier: downloadRowID))
        #expect((HostedSpeechFixture.accessibilityLabel(of: refreshedRow) ?? "").contains("Installed"))

        let activePrivacy = fixture.accessibilityElement(identifier: SpeechAccessibilityID.privacyNoticeBanner)
        #expect((activePrivacy.flatMap { HostedSpeechFixture.accessibilityLabel(of: $0) } ?? "").contains("Configured speech server"))
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.privacyPendingChangeBanner) == nil)
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.configProgressCard) == nil)

        await app.shutdown()
    }

    @Test("Blocker 6: Failed Reset to Local Default retries local reset (never old remote draft), and failed config retries exact attempted target")
    func failedResetAndConfigRetryExactAttemptedIntent() async throws {
        let failNextReset = LockedFlag(true)
        let failNextServerA = LockedFlag(true)
        let remoteModel = SpeechModel(
            repo: "kitten_tts_2_mini_f32",
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            voices: ["default"],
            isManaged: true
        )
        let backend = MockSpeechBackend(
            initResult: InitResult(
                preferences: ReaderPreferences(
                    speechBackend: "https://remote.example.ts.net",
                    speechModel: remoteModel,
                    speechModelVoice: "default"
                ),
                weightsReady: true
            )
        )
        await backend.setConfigureSpeechHandler { req, _ in
            if req.backend.isEmpty && req.repo.isEmpty {
                if failNextReset.value {
                    failNextReset.value = false
                    throw ReaderError.modelConfigurationFailed(message: "Temporary local weights lock.")
                }
                return ConfigureSpeechResult(preferences: .localDefault, weightsReady: true)
            }
            if req.backend == "https://server-a.example.ts.net" && req.repo == "model_a" {
                if failNextServerA.value {
                    failNextServerA.value = false
                    throw ReaderError.modelConfigurationFailed(message: "Server A temporarily unreachable.")
                }
            }
            let model = SpeechModel(
                repo: req.repo.isEmpty ? "default-remote" : req.repo,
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
            return ConfigureSpeechResult(preferences: update, weightsReady: true)
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()

        let fixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(appModel: app),
            size: NSSize(width: 640, height: 780)
        )
        defer { fixture.close() }

        // Draft fields hold the active remote server & model.
        #expect(app.speechSettings.backendURLDraft == "https://remote.example.ts.net")
        #expect(app.speechSettings.modelRepoDraft == "kitten_tts_2_mini_f32")

        // Case 1: Press "Reset to Local Default" -> fails -> drafts STILL hold old remote server!
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.resetLocalButton))
        let sawResetError = await waitUntil { app.speechSettings.configurationError != nil }
        #expect(sawResetError)
        fixture.layoutAndSettle()

        #expect(app.speechSettings.backendURLDraft == "https://remote.example.ts.net")
        #expect(app.speechSettings.modelRepoDraft == "kitten_tts_2_mini_f32")
        let retryBtn = try #require(fixture.accessibilityElement(identifier: SpeechAccessibilityID.configRetryButton))
        #expect((HostedSpeechFixture.accessibilityLabel(of: retryBtn) ?? "").contains("Reset"))

        // Press Retry -> MUST replay local reset (backend="", repo=""), NEVER old remote draft!
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.configRetryButton))
        let resetRecovered = await waitUntil {
            !app.speechSettings.isConfiguring
                && app.speechSettings.configurationError == nil
                && app.speechSettings.activeTarget.usesBundledModel
        }
        #expect(resetRecovered)

        let requestsAfterReset = await backend.configureSpeechRequests
        #expect(requestsAfterReset.count == 2)
        #expect(requestsAfterReset[0].backend == "" && requestsAfterReset[0].repo == "")
        #expect(requestsAfterReset[1].backend == "" && requestsAfterReset[1].repo == "")

        // Case 2: Attempt to configure Server A / model_a -> fails -> edit drafts to Server B / model_b ->
        // pressing Retry in error banner MUST retry exact failed Server A / model_a target!
        app.setSpeechBackendDraft("https://server-a.example.ts.net")
        app.setSpeechModelRepoDraft("model_a")
        fixture.layoutAndSettle()
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.applyButton))
        let sawServerAError = await waitUntil { app.speechSettings.configurationError != nil }
        #expect(sawServerAError)
        fixture.layoutAndSettle()

        // Edit drafts to something else before clicking Retry.
        app.setSpeechBackendDraft("https://server-b.example.ts.net")
        app.setSpeechModelRepoDraft("model_b")
        fixture.layoutAndSettle()

        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.configRetryButton))
        let serverARecovered = await waitUntil {
            !app.speechSettings.isConfiguring
                && app.speechSettings.configurationError == nil
                && app.speechSettings.activeTarget.backend == "https://server-a.example.ts.net"
                && app.speechSettings.activeTarget.model?.repo == "model_a"
        }
        #expect(serverARecovered)

        let allRequests = await backend.configureSpeechRequests
        #expect(allRequests.count == 4)
        #expect(allRequests[2].backend == "https://server-a.example.ts.net" && allRequests[2].repo == "model_a")
        #expect(allRequests[3].backend == "https://server-a.example.ts.net" && allRequests[3].repo == "model_a")

        await app.shutdown()
    }

    @Test("Duplicate catalog model IDs receive unique row identifiers and keyboard shortcuts trigger Apply and Done")
    func duplicateCatalogIDsAndKeyboardShortcuts() async throws {
        let backend = MockSpeechBackend(initResult: InitResult(weightsReady: true))
        await backend.setListSpeechModelsHandler { _ in
            ListSpeechModelsResult(models: [
                SpeechCatalogEntry(id: "shared_model_id", name: "Shared Model Variant A", isInstalled: true),
                SpeechCatalogEntry(id: "shared_model_id", name: "Shared Model Variant B", isInstalled: false),
                SpeechCatalogEntry(id: "unique_model_id", name: "Unique Model", isInstalled: false),
            ])
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()

        var dismissedCount = 0
        var appliedCount = 0
        let fixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(
                appModel: app,
                onApplied: { appliedCount += 1 },
                onDismiss: { dismissedCount += 1 }
            ),
            size: NSSize(width: 660, height: 820)
        )
        defer { fixture.close() }

        app.setSpeechBackendDraft("https://catalog.example.ts.net")
        fixture.layoutAndSettle()
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.listServerModelsButton))
        let loaded = await waitUntil { app.speechSettings.catalogModels.count == 3 }
        #expect(loaded)
        fixture.layoutAndSettle()

        // Duplicate model IDs have distinct accessibility identifiers (occurrence 0 vs occurrence 1).
        let firstDupID = SpeechAccessibilityID.catalogRow(for: "shared_model_id", occurrence: 0)
        let secondDupID = SpeechAccessibilityID.catalogRow(for: "shared_model_id", occurrence: 1)
        let uniqueID = SpeechAccessibilityID.catalogRow(for: "unique_model_id", occurrence: 0)
        #expect(fixture.accessibilityElements(identifier: firstDupID).count == 1)
        #expect(fixture.accessibilityElements(identifier: secondDupID).count == 1)
        #expect(fixture.accessibilityElements(identifier: uniqueID).count == 1)

        // Filtering narrows rows cleanly, shows empty-filter message for non-matching queries, and Clear restores all rows.
        #expect(fixture.setAccessibilityText(identifier: SpeechAccessibilityID.catalogFilterField, value: "Unique"))
        #expect(fixture.accessibilityElement(identifier: uniqueID) != nil)
        #expect(fixture.accessibilityElement(identifier: firstDupID) == nil)
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.catalogClearFilterButton) != nil)

        #expect(fixture.setAccessibilityText(identifier: SpeechAccessibilityID.catalogFilterField, value: "NoSuchModelXYZ"))
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.catalogEmptyFilterMessage) != nil)
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.catalogClearFilterButton))
        #expect(fixture.accessibilityElement(identifier: firstDupID) != nil)
        #expect(fixture.accessibilityElement(identifier: secondDupID) != nil)
        #expect(fixture.accessibilityElement(identifier: uniqueID) != nil)

        // Keyboard Return triggers default action (Apply).
        app.setSpeechModelRepoDraft("unique_model_id")
        fixture.layoutAndSettle()
        #expect(fixture.performKeyEquivalent(characters: "\r", keyCode: 36))
        let appliedViaKeyboard = await waitUntil {
            appliedCount == 1 && app.speechSettings.activeTarget.model?.repo == "unique_model_id"
        }
        #expect(appliedViaKeyboard)

        // Keyboard Escape triggers cancel action (Done).
        #expect(fixture.performKeyEquivalent(characters: "\u{1b}", keyCode: 53))
        #expect(dismissedCount == 1)

        await app.shutdown()
    }

    @Test("Validation feedback, catalog errors, configuration errors with retry, and unavailable worker recovery")
    func validationErrorsRetryAndUnavailableRecovery() async {
        let shouldFailBootstrap = LockedFlag(true)
        let shouldFailCatalog = LockedFlag(true)
        let shouldFailConfig = LockedFlag(true)

        let backend = MockSpeechBackend(initResult: InitResult(weightsReady: true))
        await backend.setStartHandler {
            if shouldFailBootstrap.value {
                throw ReaderError.workerTerminated(detail: "Backend crashed during startup.")
            }
        }
        await backend.setListSpeechModelsHandler { _ in
            if shouldFailCatalog.value {
                throw ReaderError.modelConfigurationFailed(message: "This server does not provide an audio.cpp model list.")
            }
            return ListSpeechModelsResult(models: [
                SpeechCatalogEntry(id: "pocket_tts_english_q8_0", name: "PocketTTS English", isInstalled: true),
            ])
        }
        await backend.setConfigureSpeechHandler { req, _ in
            if shouldFailConfig.value {
                throw ReaderError.modelConfigurationFailed(message: "Temporary server timeout.")
            }
            let model = SpeechModel(
                repo: req.repo.isEmpty ? "legacy-default" : req.repo,
                engine: .phonon,
                path: nil,
                device: "cuda",
                voices: ["default", "warm"],
                isManaged: false
            )
            let update = try SpeechPreferencesUpdate(
                speechBackend: req.backend,
                speechModel: model,
                speechModelVoice: "default"
            )
            return ConfigureSpeechResult(preferences: update, weightsReady: true)
        }

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()
        #expect(!app.isWorkerReady)

        let fixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(appModel: app),
            size: NSSize(width: 640, height: 800)
        )
        defer { fixture.close() }

        // Unavailable banner with Retry Connection recovers bootstrap.
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.unavailableBanner) != nil)
        shouldFailBootstrap.value = false
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.unavailableRetryButton))
        let recovered = await waitUntil { app.isWorkerReady }
        #expect(recovered)
        fixture.layoutAndSettle()
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.unavailableBanner) == nil)

        // Inline validation appears for invalid backend URL and invalid local HF repo.
        app.setSpeechBackendDraft("ftp://bad.example.net")
        fixture.layoutAndSettle()
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.backendURLValidationMessage) != nil)

        app.setSpeechBackendDraft("")
        app.setSpeechModelRepoDraft("invalid_repo_without_slash")
        fixture.layoutAndSettle()
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.modelRepoValidationMessage) != nil)

        // Legacy server catalog error shows retry button and recovers on retry.
        app.setSpeechBackendDraft("https://legacy.example.ts.net")
        app.setSpeechModelRepoDraft("")
        fixture.layoutAndSettle()

        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.listServerModelsButton))
        let sawCatalogError = await waitUntil { app.speechSettings.catalogError != nil }
        #expect(sawCatalogError)
        fixture.layoutAndSettle()
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.catalogErrorBanner) != nil)

        shouldFailCatalog.value = false
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.catalogRetryButton))
        let catalogRecovered = await waitUntil { app.speechSettings.catalogModels.count == 1 }
        #expect(catalogRecovered)

        // Configuration error shows retry button and succeeds on retry.
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.applyButton))
        let sawConfigError = await waitUntil { app.speechSettings.configurationError != nil }
        #expect(sawConfigError)
        fixture.layoutAndSettle()
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.configErrorBanner) != nil)

        shouldFailConfig.value = false
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.configRetryButton))
        let configRecovered = await waitUntil { app.speechSettings.activeTarget.isRemote && app.speechSettings.configurationError == nil }
        #expect(configRecovered)

        await app.shutdown()
    }

    @Test("SpeechSettingsSheet and trigger button render cleanly across all themes, contrast, Reduce Motion, and Dynamic Type")
    func themesContrastDynamicTypeAndResponsiveWidths() async {
        let backend = MockSpeechBackend(initResult: InitResult(weightsReady: true))
        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()

        let themes: [ReaderTheme] = [.dark, .light, .sepia]
        let sizes: [NSSize] = [NSSize(width: 460, height: 680), NSSize(width: 720, height: 760)]
        let accessibilityConfigs: [ReaderAccessibilityPreferences] = [
            .standard,
            ReaderAccessibilityPreferences(
                contrast: .increased,
                reduceMotion: true,
                differentiateWithoutColor: true,
                dynamicTypeSize: .accessibility3,
                legibilityWeight: .bold
            ),
        ]

        var openedCount = 0
        let triggerFixture = HostedSpeechFixture(
            rootView: SpeechSettingsTriggerButton(appModel: app) {
                openedCount += 1
            },
            size: NSSize(width: 240, height: 60)
        )
        defer { triggerFixture.close() }
        #expect(triggerFixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.settingsTriggerButton))
        #expect(openedCount == 1)

        let sheetFixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(appModel: app),
            size: sizes[0]
        )
        defer { sheetFixture.close() }

        for theme in themes {
            for accessibility in accessibilityConfigs {
                let style = ReaderThemeStyle(theme: theme, fontSize: 18, accessibility: accessibility)
                for size in sizes {
                    sheetFixture.resize(to: size)
                    sheetFixture.update(rootView: SpeechSettingsSheet(appModel: app), style: style)
                    #expect(sheetFixture.accessibilityElement(identifier: SpeechAccessibilityID.settingsSheetRoot) != nil)
                    #expect(sheetFixture.accessibilityElement(identifier: SpeechAccessibilityID.applyButton) != nil)
                    #expect(sheetFixture.accessibilityElement(identifier: SpeechAccessibilityID.doneButton) != nil)
                    #expect(sheetFixture.fittingSize.width.isFinite)
                    #expect(sheetFixture.fittingSize.height.isFinite)
                }
            }
        }

        await app.shutdown()
    }

    @Test("Selecting non-default model voice or typing Custom voice while narrating sentence 1 persists onto sentence 2 across Apply, Return, and Done without redundant configureSpeech RPC")
    func voiceSelectionPersistsToNextSentenceAcrossApplyReturnAndDoneWithoutRedundantConfigureRPC() async throws {
        let remoteMultiVoiceModel = SpeechModel(
            repo: "pocket_tts_english_q8_0",
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            voices: ["default", "Maya", "Liam"],
            isManaged: true
        )
        let localPhononModel = SpeechModel(
            repo: "owner/custom-phonon",
            engine: .phonon,
            path: "/tmp/cached-hf-model",
            device: "mps",
            voices: ["default", "Maya"],
            isManaged: false
        )

        let backend = MockSpeechBackend(
            initResult: InitResult(
                preferences: ReaderPreferences(
                    speechBackend: "https://speech.example.ts.net",
                    speechModel: remoteMultiVoiceModel,
                    speechModelVoice: "default"
                ),
                weightsReady: true,
                selectedModelCached: true
            )
        )
        await backend.setConfigureSpeechHandler { req, _ in
            if req.backend.isEmpty && req.repo == "owner/custom-phonon" {
                let update = try SpeechPreferencesUpdate(
                    speechBackend: "",
                    speechModel: localPhononModel,
                    speechModelVoice: "default"
                )
                return ConfigureSpeechResult(preferences: update, weightsReady: true)
            }
            let update = try SpeechPreferencesUpdate(
                speechBackend: req.backend,
                speechModel: remoteMultiVoiceModel,
                speechModelVoice: "default"
            )
            return ConfigureSpeechResult(preferences: update, weightsReady: true)
        }

        let audioOutput = HeadlessAudioPlaybackOutput()
        let playbackService = AudioPlaybackService(speech: backend, output: audioOutput)
        let app = SpeechTestFixtures.makeAppModel(backend: backend, playback: playbackService)
        await app.bootstrap()
        await app.openDocument(path: "/tmp/sample.epub")

        // Start narrating sentence 1 in initial "default" voice.
        await app.playPause()
        let startedSentence1Default = await waitUntil {
            app.playback.state == PlaybackState.playing
                && audioOutput.playedCount() == 1
                && app.playback.activeRequest?.text == "First sentence."
                && app.playback.activeRequest?.voice == "default"
        }
        #expect(startedSentence1Default)

        var appliedCount = 0
        var dismissedCount = 0
        let fixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(
                appModel: app,
                onApplied: { appliedCount += 1 },
                onDismiss: { dismissedCount += 1 }
            ),
            size: NSSize(width: 660, height: 800)
        )
        defer { fixture.close() }

        // 1) Select non-default model voice "Maya" while sentence 1 is playing -> restarts sentence 1 in "Maya".
        await app.setVoice("Maya")
        fixture.layoutAndSettle()
        let switchedToMaya = await waitUntil {
            app.preferences.activeVoice == "Maya"
                && app.speechSettings.activeVoice == "Maya"
                && app.playback.state == PlaybackState.playing
                && audioOutput.playedCount() == 2
                && app.playback.activeRequest?.text == "First sentence."
                && app.playback.activeRequest?.voice == "Maya"
        }
        #expect(switchedToMaya)

        // Press Apply AND Return with unchanged (backend, repo) drafts -> ZERO redundant configureSpeech RPC!
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.applyButton))
        let appliedOnce = await waitUntil { appliedCount == 1 }
        #expect(appliedOnce)
        #expect(fixture.performKeyEquivalent(characters: "\r", keyCode: 36))
        let appliedTwice = await waitUntil { appliedCount == 2 }
        #expect(appliedTwice)
        #expect(await backend.configureSpeechRequests.isEmpty)
        #expect(app.preferences.activeVoice == "Maya")

        // Finish sentence 1 -> advances automatically to sentence 2 in "Maya" (never reverting to "default")!
        audioOutput.emitFinishedForLatest()
        let advancedToSentence2Maya = await waitUntil {
            app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1)
                && app.playback.state == PlaybackState.playing
                && audioOutput.playedCount() == 3
                && app.playback.activeRequest?.text == "Second sentence."
                && app.playback.activeRequest?.voice == "Maya"
        }
        #expect(advancedToSentence2Maya)
        let synthVoicesAfterSentence2 = await backend.synthesizeRequests.filter {
            $0.text == "Second sentence." && $0.voice == "Maya"
        }
        #expect(!synthVoicesAfterSentence2.isEmpty)

        // 2) Configure local Phonon model (1 explicit configureSpeech RPC), rewind to sentence 1,
        //    choose "Custom…", type "Emma" WITHOUT clicking "Apply Voice", and click main "Apply"!
        app.setSpeechBackendDraft("")
        app.setSpeechModelRepoDraft("owner/custom-phonon")
        fixture.layoutAndSettle()
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.applyButton))
        let configuredPhonon = await waitUntil {
            appliedCount == 3
                && !app.speechSettings.activeTarget.isRemote
                && app.speechSettings.activeTarget.model?.repo == "owner/custom-phonon"
        }
        #expect(configuredPhonon)
        #expect(await backend.configureSpeechRequests.count == 1)

        await app.readFrom(chunkIndex: 0)
        let playingPhononSentence1 = await waitUntil {
            app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0)
                && app.playback.state == PlaybackState.playing
                && app.playback.activeRequest?.voice == "default"
        }
        #expect(playingPhononSentence1)

        // Enter Custom… voice mode on the Phonon model, then type "Emma" into customVoiceField
        // WITHOUT clicking the secondary "Apply Voice" button, and click the main "Apply" button!
        await app.setVoice("InitialCustom")
        let enteredCustomMode = await waitUntil {
            app.preferences.activeVoice == "InitialCustom"
                && app.playback.state == PlaybackState.playing
                && app.playback.activeRequest?.voice == "InitialCustom"
        }
        #expect(enteredCustomMode)
        fixture.layoutAndSettle()
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.customVoiceField) != nil)
        #expect(fixture.setAccessibilityText(identifier: SpeechAccessibilityID.customVoiceField, value: "Emma"))

        // Click main Apply button directly -> commits "Emma", calls onApplied, fires ZERO redundant configureSpeech RPC!
        let playedBeforeEmma = audioOutput.playedCount()
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.applyButton))
        let committedEmmaViaApply = await waitUntil {
            appliedCount == 4
                && app.preferences.activeVoice == "Emma"
                && app.speechSettings.activeVoice == "Emma"
                && app.playback.state == PlaybackState.playing
                && audioOutput.playedCount() > playedBeforeEmma
                && app.playback.activeRequest?.text == "First sentence."
                && app.playback.activeRequest?.voice == "Emma"
        }
        #expect(committedEmmaViaApply)
        #expect(await backend.configureSpeechRequests.count == 1)

        // Finish sentence 1 -> sentence 2 plays in custom voice "Emma"!
        audioOutput.emitFinishedForLatest()
        let advancedToSentence2Emma = await waitUntil {
            app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1)
                && app.playback.state == PlaybackState.playing
                && app.playback.activeRequest?.text == "Second sentence."
                && app.playback.activeRequest?.voice == "Emma"
        }
        #expect(advancedToSentence2Emma)

        // 3) Type a new custom voice "Oliver" into the Custom… field and click "Done" -> commits "Oliver" and dismisses!
        fixture.layoutAndSettle()
        #expect(fixture.setAccessibilityText(identifier: SpeechAccessibilityID.customVoiceField, value: "Oliver"))
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.doneButton))
        #expect(dismissedCount == 1)
        let committedOliverViaDone = await waitUntil {
            app.preferences.activeVoice == "Oliver"
                && app.speechSettings.activeVoice == "Oliver"
                && app.playback.activeRequest?.voice == "Oliver"
        }
        #expect(committedOliverViaDone)
        #expect(await backend.configureSpeechRequests.count == 1)

        await app.shutdown()
    }

    @Test("Returning from a custom Phonon voice to a preset voice clears customVoiceDraft so opening Custom… and pressing Done or Escape never reverts to the old custom voice")
    func returningToPresetVoiceClearsCustomVoiceDraftOnDoneAndEscape() async throws {
        let localPhononModel = SpeechModel(
            repo: "owner/custom-phonon",
            engine: .phonon,
            path: "/tmp/cached-hf-model",
            device: "mps",
            voices: ["default"],
            isManaged: false
        )
        let backend = MockSpeechBackend(
            initResult: InitResult(
                preferences: ReaderPreferences(
                    speechBackend: "",
                    speechModel: localPhononModel,
                    speechModelVoice: "default"
                ),
                weightsReady: true,
                selectedModelCached: true
            )
        )

        let app = SpeechTestFixtures.makeAppModel(backend: backend)
        await app.bootstrap()

        var dismissedCount = 0
        let fixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(
                appModel: app,
                onDismiss: { dismissedCount += 1 }
            ),
            size: NSSize(width: 640, height: 760)
        )
        defer { fixture.close() }

        #expect(app.speechSettings.supportsCustomVoice)
        #expect(app.speechSettings.activeVoice == "default")
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.customVoiceField) == nil)

        // 1. Choose "Custom…" in the voice picker, enter "Emma", and commit it.
        #expect(selectPopUpItem(in: fixture, identifier: SpeechAccessibilityID.voicePicker, title: "Custom…"))
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.customVoiceField) != nil)
        #expect(fixture.setAccessibilityText(identifier: SpeechAccessibilityID.customVoiceField, value: "Emma"))
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.customVoiceApplyButton))

        let committedEmma = await waitUntil {
            app.preferences.activeVoice == "Emma"
                && app.speechSettings.activeVoice == "Emma"
                && app.speechSettings.isUsingCustomVoice
        }
        #expect(committedEmma)

        // 2. Switch back to preset voice "Default" ("default") via the voice picker.
        #expect(selectPopUpItem(in: fixture, identifier: SpeechAccessibilityID.voicePicker, title: "Default"))
        let switchedBackToDefault = await waitUntil {
            app.preferences.activeVoice == "default"
                && app.speechSettings.activeVoice == "default"
                && !app.speechSettings.isUsingCustomVoice
        }
        #expect(switchedBackToDefault)
        fixture.layoutAndSettle()
        #expect(fixture.accessibilityElement(identifier: SpeechAccessibilityID.customVoiceField) == nil)

        let patchesBeforeInspectingCustom = await backend.preferencesPatches.count

        // 3. Re-open the "Custom…" option without typing a new voice -> field starts empty and Apply Voice is disabled.
        #expect(selectPopUpItem(in: fixture, identifier: SpeechAccessibilityID.voicePicker, title: "Custom…"))
        let customField = try #require(fixture.accessibilityElement(identifier: SpeechAccessibilityID.customVoiceField))
        let draftText = (HostedSpeechFixture.accessibilityValueString(of: customField) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(draftText.isEmpty)
        if let applyVoiceBtn = fixture.accessibilityElement(identifier: SpeechAccessibilityID.customVoiceApplyButton) {
            #expect(!HostedSpeechFixture.accessibilityEnabled(of: applyVoiceBtn))
        }

        // 4. Press Done AND Escape without typing -> active preset voice stays "default" and never reverts to "Emma".
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.doneButton))
        #expect(dismissedCount == 1)
        #expect(fixture.performKeyEquivalent(characters: "\u{1b}", keyCode: 53))
        #expect(dismissedCount == 2)

        try? await Task.sleep(for: .milliseconds(40))
        #expect(app.preferences.activeVoice == "default")
        #expect(app.speechSettings.activeVoice == "default")
        #expect(await backend.preferencesPatches.count == patchesBeforeInspectingCustom)

        // 5. Also verify external model-driven voice sync (`syncCustomVoiceFromModel()`):
        //    commit "Emma" programmatically, switch back to "default" programmatically,
        //    open "Custom…" without typing, and press Done -> stays "default".
        await app.setVoice("Emma")
        fixture.layoutAndSettle()
        #expect(app.speechSettings.activeVoice == "Emma")
        await app.setVoice("default")
        fixture.layoutAndSettle()
        #expect(app.speechSettings.activeVoice == "default")

        let patchesAfterProgrammaticReset = await backend.preferencesPatches.count
        #expect(selectPopUpItem(in: fixture, identifier: SpeechAccessibilityID.voicePicker, title: "Custom…"))
        let customFieldAfterSync = try #require(
            fixture.accessibilityElement(identifier: SpeechAccessibilityID.customVoiceField)
        )
        let draftAfterSync = (HostedSpeechFixture.accessibilityValueString(of: customFieldAfterSync) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(draftAfterSync.isEmpty)
        #expect(fixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.doneButton))
        #expect(dismissedCount == 3)

        try? await Task.sleep(for: .milliseconds(40))
        #expect(app.preferences.activeVoice == "default")
        #expect(app.speechSettings.activeVoice == "default")
        #expect(await backend.preferencesPatches.count == patchesAfterProgrammaticReset)

        await app.shutdown()
    }
}

@MainActor
private final class MenuTrackingInterceptor: NSObject {
    let targetTitle: String
    var menu: NSMenu?
    var index: Int?

    init(targetTitle: String) {
        self.targetTitle = targetTitle
    }

    @objc func menuDidBeginTracking(_ notification: Notification) {
        guard let trackedMenu = notification.object as? NSMenu else { return }
        trackedMenu.update()
        if let idx = trackedMenu.items.firstIndex(where: { $0.title == targetTitle }) {
            menu = trackedMenu
            index = idx
        }
        // `didBeginTrackingNotification` fires right before AppKit enters `.eventTracking`
        // (`NSEventTrackingRunLoopMode`); firing on `.common` cancels tracking on the very first tick.
        let cancelTimer = Timer(
            timeInterval: 0.001,
            target: trackedMenu,
            selector: #selector(NSMenu.cancelTrackingWithoutAnimation),
            userInfo: nil,
            repeats: false
        )
        RunLoop.main.add(cancelTimer, forMode: .common)
    }
}

@MainActor
private func selectPopUpItem(
    in fixture: HostedSpeechFixture,
    identifier: String,
    title: String
) -> Bool {
    guard let pickerElement = fixture.accessibilityElement(identifier: identifier) else {
        return false
    }

    let interceptor = MenuTrackingInterceptor(targetTitle: title)
    NotificationCenter.default.addObserver(
        interceptor,
        selector: #selector(MenuTrackingInterceptor.menuDidBeginTracking(_:)),
        name: NSMenu.didBeginTrackingNotification,
        object: nil
    )
    defer {
        NotificationCenter.default.removeObserver(
            interceptor,
            name: NSMenu.didBeginTrackingNotification,
            object: nil
        )
    }

    if let popUp = pickerElement as? NSPopUpButton, let menu = popUp.menu {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        if let idx = menu.items.firstIndex(where: { $0.title == title }) {
            popUp.selectItem(at: idx)
            menu.performActionForItem(at: idx)
            fixture.layoutAndSettle(passes: 3)
            return true
        }
    }

    var candidates: [AnyObject] = [pickerElement]
    if let children = pickerElement.accessibilityChildren?() {
        for child in children {
            candidates.append(child as AnyObject)
        }
    }

    for candidate in candidates where interceptor.menu == nil {
        if candidate.accessibilityPerformPress?() == true, interceptor.menu != nil {
            break
        }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        if interceptor.menu == nil {
            _ = candidate.accessibilityPerformShowMenu?()
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    guard let menu = interceptor.menu, let idx = interceptor.index else {
        return false
    }
    menu.performActionForItem(at: idx)
    fixture.layoutAndSettle(passes: 3)
    return true
}

private final class LockedFlag: @unchecked Sendable {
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

private final class LockedStringSet: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Set<String>

    init(_ initial: Set<String>) {
        self.storage = initial
    }

    func insert(_ value: String) {
        lock.withLock { _ = storage.insert(value) }
    }

    func snapshot() -> Set<String> {
        lock.withLock { storage }
    }
}
