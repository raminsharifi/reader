import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Explicit intent captured whenever the user starts a speech configuration or local reset so a
/// failed attempt's **Retry** button always replays that exact attempted target rather than stale
/// draft text fields.
enum SpeechConfigurationAttempt: Hashable, Sendable {
    case resetToLocalDefault
    case configure(backend: String, repo: String)
}

/// Production reusable SwiftUI speech model, voice, and server configuration sheet bound
/// directly to an injected ``AppModel``.
///
/// Supports:
/// - Bundled local Phonon voice (`Easton`, `Default`, custom voice IDs)
/// - Separate persisted model voice (`speech_model_voice`) when using local Hugging Face or server models
/// - Local Hugging Face models (`owner/model`, `hf://…`, `https://huggingface.co/…`)
/// - Legacy Phonon reader speech servers and native `audio.cpp` servers with model catalog discovery
/// - Managed server model download/install progress, catalog status refresh, inline validation,
///   unavailable/error/retry states preserving attempted reset vs config intent
/// - Reset to local default and explicit privacy routing disclosure distinguishing local processing
///   from network model setup and configured server URLs from physical location
///
/// The enclosing app shell owns global menu commands and presentation of this sheet.
public struct SpeechSettingsSheet: View {
    public let appModel: AppModel
    public let onApplied: (@MainActor @Sendable () -> Void)?
    public let onDismiss: (@MainActor @Sendable () -> Void)?

    @ResolvedSpeechThemeStyle private var style
    @FocusState private var focusedField: SpeechSettingsFocusField?
    @State private var measuredWidth: CGFloat = 560
    @State private var isShowingCustomVoiceInput: Bool = false
    @State private var customVoiceDraft: String = ""
    @State private var catalogFilterText: String = ""
    @State private var lastAttemptedConfiguration: SpeechConfigurationAttempt?

    public init(
        appModel: AppModel,
        onApplied: (@MainActor @Sendable () -> Void)? = nil,
        onDismiss: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.appModel = appModel
        self.onApplied = onApplied
        self.onDismiss = onDismiss
        _style = ResolvedSpeechThemeStyle(
            fallbackTheme: appModel.preferences.theme,
            fallbackFontSize: appModel.preferences.fontSize
        )
    }

    private var settings: SpeechSettingsModel {
        appModel.speechSettings
    }

    private var layoutTier: SpeechLayoutTier {
        SpeechLayoutTier.resolve(
            width: measuredWidth,
            dynamicTypeSize: style.accessibility.dynamicTypeSize
        )
    }

    private var draftValidation: SpeechDraftValidation {
        SpeechDraftValidation.validate(
            backend: settings.backendURLDraft,
            repo: settings.modelRepoDraft
        )
    }

    private var activePrivacyRoute: SpeechPrivacyRoute {
        SpeechPrivacyRoute.resolveActive(from: settings)
    }

    private var draftPrivacyRoute: SpeechPrivacyRoute {
        SpeechPrivacyRoute.resolveDraft(from: settings)
    }

    private var activeModeSummary: SpeechTargetModeSummary {
        SpeechTargetModeSummary.classify(settings.activeTarget)
    }

    private var hasNonEmptyDrafts: Bool {
        !settings.backendURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !settings.modelRepoDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canResetToLocalDefault: Bool {
        appModel.canConfigureSpeech && (!settings.activeTarget.usesBundledModel || hasNonEmptyDrafts)
    }

    private var shouldShowCatalogSection: Bool {
        settings.isLoadingCatalog || settings.catalogError != nil || !settings.catalogModels.isEmpty
    }

    /// Non-empty trimmed custom voice draft waiting to be committed when the `Custom…` voice field
    /// is visible on a custom-voice-capable target and differs from the active voice.
    private var pendingCustomVoiceToCommit: String? {
        guard isShowingCustomVoiceInput, settings.supportsCustomVoice else {
            return nil
        }
        let trimmed = customVoiceDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != settings.activeVoice else {
            return nil
        }
        return trimmed
    }

    /// True when the validated `(backendURLDraft, modelRepoDraft)` pair already matches the ready,
    /// error-free active speech target, so pressing **Apply** or `Return` after selecting a voice
    /// does not fire a redundant `configure_speech` RPC that could clobber the chosen voice.
    private var draftMatchesReadyActiveTarget: Bool {
        let validation = draftValidation
        guard validation.isValid,
              let normalizedBackend = validation.normalizedBackend,
              let normalizedRepo = validation.normalizedRepo,
              settings.configurationError == nil,
              (settings.activeTarget.isRemote || settings.isSelectedModelCached)
        else {
            return false
        }

        if normalizedBackend.isEmpty {
            return !settings.activeTarget.isRemote
                && (settings.activeTarget.model?.repo ?? "") == normalizedRepo
        } else {
            let activeBackend = (try? SpeechTarget.normalizeComputeBackend(settings.activeTarget.backend))
                ?? settings.activeTarget.backend.trimmingCharacters(in: .whitespacesAndNewlines)
            return settings.activeTarget.isRemote
                && activeBackend == normalizedBackend
                && !normalizedRepo.isEmpty
                && settings.activeTarget.model?.repo == normalizedRepo
        }
    }

    public var body: some View {
        let palette = style.palette

        VStack(spacing: 0) {
            headerBar

            Divider()
                .overlay(palette.border.color)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !appModel.isWorkerReady || appModel.isShutDown {
                        unavailableBanner
                    }

                    SpeechPrivacyNoticeCard(
                        activeRoute: activePrivacyRoute,
                        draftRoute: draftPrivacyRoute,
                        style: style
                    )

                    SpeechVoiceSectionView(
                        appModel: appModel,
                        style: style,
                        layoutTier: layoutTier,
                        isShowingCustomVoiceInput: $isShowingCustomVoiceInput,
                        customVoiceDraft: $customVoiceDraft,
                        focusedField: $focusedField
                    )

                    engineConfigurationSection

                    if shouldShowCatalogSection {
                        SpeechCatalogSectionView(
                            appModel: appModel,
                            style: style,
                            filterText: $catalogFilterText,
                            focusedField: $focusedField,
                            onSelectEntry: { entry in
                                selectCatalogEntry(entry)
                            }
                        )
                    } else if settings.backendURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        LocalMacModelsQuickSectionView(
                            appModel: appModel,
                            style: style,
                            onSelectRepo: { repo in
                                if repo == "gradium/phonon-31m-en" && settings.activeTarget.model == nil {
                                    resetToLocalDefault()
                                } else {
                                    appModel.setSpeechModelRepoDraft(repo)
                                    performConfigurationAttempt(.configure(backend: "", repo: repo))
                                }
                            }
                        )
                    }

                    if settings.isConfiguring {
                        SpeechConfigurationProgressCard(
                            message: settings.progressMessage ?? "Preparing speech model…",
                            progress: settings.configurationProgress,
                            style: style
                        )
                    } else if let configError = settings.configurationError {
                        configurationErrorBanner(configError)
                    }
                }
                .padding(20)
            }

            Divider()
                .overlay(palette.border.color)

            footerBar
        }
        .background(palette.background.color)
        .preferredColorScheme(palette.colorScheme)
        .frame(minWidth: 460, idealWidth: shouldShowCatalogSection ? 640 : 560, minHeight: 460)
        .observeSpeechContainerWidth($measuredWidth)
        .onAppear {
            syncCustomVoiceFromModel()
            if settings.isUsingCustomVoice {
                focusedField = .customVoice
            } else if settings.activeTarget.usesBundledModel && settings.availableVoices.count <= 1 {
                focusedField = .modelRepo
            }
        }
        .onChange(of: settings.activeTarget) { _, _ in
            syncCustomVoiceFromModel()
        }
        .onChange(of: settings.activeVoice) { _, _ in
            syncCustomVoiceFromModel()
        }
        .onChange(of: settings.backendURLDraft) { _, _ in
            catalogFilterText = ""
        }
        .onChange(of: settings.configurationError) { _, newError in
            if newError == nil && !settings.isConfiguring {
                lastAttemptedConfiguration = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Speech Model and Backend Settings")
        .accessibilityIdentifier(SpeechAccessibilityID.settingsSheetRoot)
    }

    // MARK: - Header

    private var headerBar: some View {
        let palette = style.palette

        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10) {
                    titleStack
                    Spacer(minLength: 8)
                    badgeCluster
                }

                VStack(alignment: .leading, spacing: 8) {
                    titleStack
                    badgeCluster
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(palette.surface.color)
    }

    private var titleStack: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Speech Model and Backend")
                .font(style.typography.uiSectionTitleFont)
                .foregroundStyle(style.palette.text.color)
                .accessibilityIdentifier(SpeechAccessibilityID.settingsHeaderTitle)

            Text(settings.modelSummary)
                .font(style.typography.uiMutedFont)
                .foregroundStyle(style.palette.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(SpeechAccessibilityID.settingsModelSummary)
        }
    }

    private var badgeCluster: some View {
        HStack(spacing: 6) {
            ReaderStatusBadge(
                activeModeSummary.badgeTitle,
                variant: .neutral,
                symbolName: activeModeSummary.symbolName
            )
            .accessibilityIdentifier(SpeechAccessibilityID.settingsModeChip)

            SpeechStatusBadgeView(appModel: appModel)
        }
    }

    // MARK: - Unavailable / Recovery Banner

    private var unavailableBanner: some View {
        let palette = style.palette
        let bootstrapError = appModel.bootstrapState.failureError

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                if appModel.bootstrapState.isBootstrapping && !style.accessibility.reduceMotion {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.badgeWarningForeground.color)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(unavailableHeadline)
                        .font(style.typography.uiBodyFont.weight(.semibold))
                        .foregroundStyle(palette.text.color)

                    Text(unavailableDetail(bootstrapError: bootstrapError))
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if bootstrapError != nil && !appModel.isShutDown {
                Button("Retry Connection") {
                    Task {
                        await appModel.retryBootstrap()
                    }
                }
                .buttonStyle(ReaderButtonStyle(variant: .secondary))
                .accessibilityIdentifier(SpeechAccessibilityID.unavailableRetryButton)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.badgeWarningBackground.color.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.unavailableBanner)
    }

    private var unavailableHeadline: String {
        if appModel.isShutDown {
            return "Reader session stopped"
        }
        if appModel.bootstrapState.isBootstrapping {
            return "Starting speech backend…"
        }
        return "Speech backend unavailable"
    }

    private func unavailableDetail(bootstrapError: ReaderError?) -> String {
        if appModel.isShutDown {
            return "Restart the reader to configure speech models or voices."
        }
        if let bootstrapError {
            return bootstrapError.localizedDescription
        }
        if appModel.bootstrapState.isBootstrapping {
            return "Speech configuration becomes available as soon as the background worker finishes starting."
        }
        return "The reader backend is not ready yet."
    }

    // MARK: - Engine & Server Section

    private var engineConfigurationSection: some View {
        let palette = style.palette
        let backendBinding = Binding<String>(
            get: { settings.backendURLDraft },
            set: { appModel.setSpeechBackendDraft($0) }
        )
        let repoBinding = Binding<String>(
            get: { settings.modelRepoDraft },
            set: { appModel.setSpeechModelRepoDraft($0) }
        )

        return VStack(alignment: .leading, spacing: 12) {
            Text("Narration Engine")
                .font(style.typography.uiTitleFont)
                .foregroundStyle(palette.text.color)

            backendURLRow(binding: backendBinding)

            if let backendError = draftValidation.backendError {
                validationMessage(
                    backendError.localizedDescription,
                    identifier: SpeechAccessibilityID.backendURLValidationMessage
                )
            }

            modelRepoRow(binding: repoBinding)

            if let repoError = draftValidation.repoError {
                validationMessage(
                    repoError.localizedDescription,
                    identifier: SpeechAccessibilityID.modelRepoValidationMessage
                )
            }

            Text("Leave both fields empty for the bundled Phonon voice. For another local model, enter its Hugging Face ID (owner/model, hf://…, or huggingface.co/…); narration runs locally on this Mac, while initial setup may download files from Hugging Face. For a legacy Phonon speech server or native audio.cpp server, enter its HTTP/HTTPS URL; audio.cpp server models can be discovered and download on demand.")
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .readerSurfaceCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.engineSection)
    }

    @ViewBuilder
    private func backendURLRow(binding: Binding<String>) -> some View {
        let field = TextField("https://reader.example.ts.net", text: binding)
            .speechInputFieldStyle(style, isInvalid: draftValidation.backendError != nil)
            .disabled(!appModel.canConfigureSpeech)
            .focused($focusedField, equals: .backendURL)
            .onSubmit {
                focusedField = .modelRepo
            }
            .accessibilityLabel("Backend URL")
            .accessibilityHint("Leave empty for local processing on this Mac, or enter an HTTP or HTTPS speech server URL")
            .accessibilityIdentifier(SpeechAccessibilityID.backendURLField)

        if layoutTier == .compact {
            VStack(alignment: .leading, spacing: 6) {
                Text("Backend URL")
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(style.palette.text.color)
                field
            }
        } else {
            HStack(spacing: 12) {
                Text("Backend URL")
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(style.palette.text.color)
                    .frame(width: 110, alignment: .leading)
                field
            }
        }
    }

    @ViewBuilder
    private func modelRepoRow(binding: Binding<String>) -> some View {
        let field = TextField("Model ID", text: binding)
            .speechInputFieldStyle(style, isInvalid: draftValidation.repoError != nil)
            .disabled(!appModel.canConfigureSpeech)
            .focused($focusedField, equals: .modelRepo)
            .onSubmit {
                applyConfiguration()
            }
            .accessibilityLabel("Speech model ID")
            .accessibilityHint("Hugging Face repository ID for local models, or model ID on a speech server")
            .accessibilityIdentifier(SpeechAccessibilityID.modelRepoField)

        let listButton = Button("List Server Models") {
            Task {
                await appModel.listSpeechModels()
            }
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary))
        .disabled(!settings.canListCatalog || !appModel.canConfigureSpeech)
        .help("Discover available offline TTS models from the configured audio.cpp speech server")
        .accessibilityIdentifier(SpeechAccessibilityID.listServerModelsButton)

        if layoutTier == .compact {
            VStack(alignment: .leading, spacing: 8) {
                Text("Speech Model")
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(style.palette.text.color)
                field
                listButton
            }
        } else {
            HStack(spacing: 12) {
                Text("Speech Model")
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(style.palette.text.color)
                    .frame(width: 110, alignment: .leading)
                field
                listButton
            }
        }
    }

    private func validationMessage(_ text: String, identifier: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(style.palette.badgeWarningForeground.color)
                .padding(.top, 2)
                .accessibilityHidden(true)

            Text(text)
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(style.palette.badgeWarningForeground.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Validation error: \(text)")
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Configuration Error Banner

    private func configurationErrorBanner(_ error: ReaderError) -> some View {
        let palette = style.palette
        let isFailedReset = lastAttemptedConfiguration == .resetToLocalDefault

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(palette.badgeWarningForeground.color)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(isFailedReset ? "Could Not Reset to Local Default" : "Could Not Configure Speech Model")
                        .font(style.typography.uiBodyFont.weight(.semibold))
                        .foregroundStyle(palette.text.color)

                    Text(error.localizedDescription)
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.text.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Button(isFailedReset ? "Retry Local Reset" : "Retry") {
                    retryFailedConfiguration()
                }
                .buttonStyle(ReaderButtonStyle(variant: .secondary))
                .disabled(!appModel.canConfigureSpeech)
                .accessibilityIdentifier(SpeechAccessibilityID.configRetryButton)

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.badgeWarningBackground.color.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.configErrorBanner)
    }

    // MARK: - Footer

    private var footerBar: some View {
        let palette = style.palette

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                resetLocalButton
                Spacer(minLength: 12)
                doneButton
                applyButton
            }

            VStack(alignment: .leading, spacing: 8) {
                resetLocalButton
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    doneButton
                    applyButton
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(palette.surface.color)
    }

    private var resetLocalButton: some View {
        Button("Reset to Local Default") {
            resetToLocalDefault()
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary))
        .disabled(!canResetToLocalDefault)
        .help("Switch back to the bundled Phonon model on this Mac")
        .accessibilityIdentifier(SpeechAccessibilityID.resetLocalButton)
    }

    private var doneButton: some View {
        Button("Done") {
            if appModel.canConfigureSpeech, let pendingVoice = pendingCustomVoiceToCommit {
                let model = appModel
                Task {
                    await model.setVoice(pendingVoice)
                }
            }
            onDismiss?()
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary))
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier(SpeechAccessibilityID.doneButton)
    }

    private var applyButton: some View {
        Button(settings.isConfiguring ? "Applying…" : "Apply") {
            applyConfiguration()
        }
        .buttonStyle(ReaderButtonStyle(variant: .primary))
        .disabled(!appModel.canConfigureSpeech)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier(SpeechAccessibilityID.applyButton)
    }

    // MARK: - Actions

    private func applyConfiguration() {
        guard appModel.canConfigureSpeech else { return }
        if draftMatchesReadyActiveTarget {
            let pendingVoice = pendingCustomVoiceToCommit
            let model = appModel
            let callback = onApplied
            Task {
                if let pendingVoice {
                    await model.setVoice(pendingVoice)
                }
                callback?()
            }
            return
        }
        performConfigurationAttempt(
            .configure(backend: settings.backendURLDraft, repo: settings.modelRepoDraft)
        )
    }

    private func resetToLocalDefault() {
        performConfigurationAttempt(.resetToLocalDefault)
    }

    private func selectCatalogEntry(_ entry: SpeechCatalogEntry) {
        let backend = settings.backendURLDraft
        appModel.setSpeechModelRepoDraft(entry.id)
        performConfigurationAttempt(.configure(backend: backend, repo: entry.id))
    }

    private func retryFailedConfiguration() {
        if let attempt = lastAttemptedConfiguration {
            performConfigurationAttempt(attempt)
        } else {
            applyConfiguration()
        }
    }

    private func performConfigurationAttempt(_ attempt: SpeechConfigurationAttempt) {
        guard appModel.canConfigureSpeech else { return }
        lastAttemptedConfiguration = attempt

        let shouldRefreshCatalogOnSuccess: Bool = {
            guard case let .configure(backend, _) = attempt,
                  !settings.catalogModels.isEmpty else {
                return false
            }
            let attemptedKey = (try? SpeechTarget.normalizeComputeBackend(backend))
                ?? backend.trimmingCharacters(in: .whitespacesAndNewlines)
            let draftKey = (try? SpeechTarget.normalizeComputeBackend(settings.backendURLDraft))
                ?? settings.backendURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            return !attemptedKey.isEmpty && attemptedKey == draftKey
        }()

        Task {
            switch attempt {
            case .resetToLocalDefault:
                await appModel.resetSpeechToLocalDefault()
            case let .configure(backend, repo):
                await appModel.configureSpeech(backend: backend, repo: repo)
            }

            let succeeded = settings.configurationError == nil
                && !settings.isConfiguring
                && appModel.isWorkerReady
                && !appModel.isShutDown

            if succeeded {
                if lastAttemptedConfiguration == attempt {
                    lastAttemptedConfiguration = nil
                }

                if shouldRefreshCatalogOnSuccess,
                   settings.activeTarget.isRemote,
                   settings.activeTarget.model?.isManaged == true {
                    let activeKey = settings.activeTarget.backend
                    let draftKey = (try? SpeechTarget.normalizeComputeBackend(settings.backendURLDraft))
                        ?? settings.backendURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if activeKey == draftKey {
                        await appModel.listSpeechModels()
                    }
                }

                if case .configure = attempt {
                    onApplied?()
                }
            }
        }
    }

    private func syncCustomVoiceFromModel() {
        if settings.isUsingCustomVoice {
            isShowingCustomVoiceInput = true
            customVoiceDraft = settings.activeVoice
        } else {
            isShowingCustomVoiceInput = false
            customVoiceDraft = ""
        }
    }
}
