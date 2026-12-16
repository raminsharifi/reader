import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

// MARK: - Privacy & Network Routing Callout

/// Clear, always-visible callout explaining whether active narration and WAV export stay on this Mac
/// or send document text to a configured speech server, distinguishing local processing from network
/// model installation and showing a preview banner when unsaved draft edits would change routing.
struct SpeechPrivacyNoticeCard: View {
    let activeRoute: SpeechPrivacyRoute
    let draftRoute: SpeechPrivacyRoute
    let style: ReaderThemeStyle

    private var hasPendingRouteChange: Bool {
        activeRoute != draftRoute
    }

    private var pendingChangeEyebrow: String {
        switch draftRoute {
        case let .onDevice(cacheState, _):
            return cacheState == .cached
                ? "After Applying — Local Processing on This Mac"
                : "After Applying — Local Processing (Setup May Download)"
        case let .configuredServer(_, _, isLoopback):
            return isLoopback
                ? "After Applying — Text Sent to Loopback Speech Server"
                : "After Applying — Text Sent to Configured Speech Server"
        case .invalidServerURL:
            return "After Applying — Invalid Speech Server URL"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            routeBanner(
                route: activeRoute,
                eyebrow: "Active Narration Routing",
                identifier: SpeechAccessibilityID.privacyNoticeBanner
            )

            if hasPendingRouteChange {
                routeBanner(
                    route: draftRoute,
                    eyebrow: pendingChangeEyebrow,
                    identifier: SpeechAccessibilityID.privacyPendingChangeBanner
                )
            }
        }
    }

    private func routeBanner(
        route: SpeechPrivacyRoute,
        eyebrow: String,
        identifier: String
    ) -> some View {
        let palette = style.palette
        let isWarningStyle = route.usesConfiguredServer || route.badgeVariant == .warning
        let background = isWarningStyle ? palette.badgeWarningBackground : palette.badgeOKBackground
        let foreground = isWarningStyle ? palette.badgeWarningForeground : palette.badgeOKForeground
        let border = isWarningStyle
            ? palette.badgeWarningForeground
            : (style.accessibility.prefersEmphasizedBorders ? palette.badgeOKForeground : palette.border)

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: route.symbolName)
                .font(style.typography.detailFont.weight(.semibold))
                .foregroundStyle(foreground.color)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(eyebrow)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(foreground.color.opacity(0.92))
                    Text("·")
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(foreground.color.opacity(0.7))
                        .accessibilityHidden(true)
                    Text(route.headline)
                        .font(style.typography.uiBadgeFont.weight(.bold))
                        .foregroundStyle(foreground.color)
                }
                .fixedSize(horizontal: false, vertical: true)

                Text(route.detailText)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.text.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(background.color.opacity(isWarningStyle ? 0.55 : 0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(border.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(eyebrow): \(route.headline). \(route.detailText)")
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Voice Selection Section

/// Voice picker preserving Easton, Default, model-reported voices, Custom voice ID entry for
/// Phonon models, and separate persistence of bundled vs model voices.
struct SpeechVoiceSectionView: View {
    let appModel: AppModel
    let style: ReaderThemeStyle
    let layoutTier: SpeechLayoutTier
    @Binding var isShowingCustomVoiceInput: Bool
    @Binding var customVoiceDraft: String
    var focusedField: FocusState<SpeechSettingsFocusField?>.Binding

    private var target: SpeechTarget {
        appModel.speechSettings.activeTarget
    }

    private var options: [SpeechVoiceOption] {
        SpeechVoicePresentation.options(for: target)
    }

    private var canInteract: Bool {
        appModel.isWorkerReady && !appModel.isShutDown && !appModel.speechSettings.isConfiguring
    }

    private var canSelectVoice: Bool {
        canInteract && SpeechVoicePresentation.canSelectVoice(for: target)
    }

    private var selectedOption: SpeechVoiceOption {
        if isShowingCustomVoiceInput && target.supportsCustomVoice {
            return .custom
        }
        return SpeechVoicePresentation.selectedOption(
            activeVoice: appModel.speechSettings.activeVoice,
            target: target
        )
    }

    private var trimmedCustomDraft: String {
        customVoiceDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canApplyCustomVoice: Bool {
        canInteract
            && target.supportsCustomVoice
            && !trimmedCustomDraft.isEmpty
            && trimmedCustomDraft != appModel.speechSettings.activeVoice
    }

    var body: some View {
        let palette = style.palette

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Narration Voice")
                    .font(style.typography.uiTitleFont)
                    .foregroundStyle(palette.text.color)

                Spacer(minLength: 8)

                Text(SpeechVoicePresentation.displayName(for: appModel.speechSettings.activeVoice))
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(1)
            }

            voicePickerRow

            if isShowingCustomVoiceInput && target.supportsCustomVoice {
                customVoiceInputRow
            }

            if !SpeechVoicePresentation.canSelectVoice(for: target) {
                Text("This model only exposes its default voice. Custom voice IDs are supported for Phonon models.")
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !target.supportsCustomVoice {
                Text("Select from the voices reported by this model. Custom voice IDs are supported for Phonon models.")
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if target.model != nil {
                let bundledVoiceName = SpeechVoicePresentation.displayName(for: appModel.preferences.current.voice)
                Text("Model voice is stored separately from your bundled Phonon voice (\(bundledVoiceName)).")
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(SpeechAccessibilityID.voiceSeparationNote)
            }
        }
        .padding(14)
        .readerSurfaceCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.voiceSection)
    }

    @ViewBuilder
    private var voicePickerRow: some View {
        let pickerBinding = Binding<SpeechVoiceOption>(
            get: { selectedOption },
            set: { newValue in
                handleVoiceSelection(newValue)
            }
        )

        if layoutTier == .compact {
            VStack(alignment: .leading, spacing: 6) {
                Text("Voice")
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(style.palette.text.color)

                Picker("Narration voice", selection: pickerBinding) {
                    ForEach(options) { option in
                        Text(option.displayTitle)
                            .tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(!canSelectVoice)
                .accessibilityLabel("Narration voice")
                .accessibilityIdentifier(SpeechAccessibilityID.voicePicker)
            }
        } else {
            HStack(spacing: 12) {
                Text("Voice")
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(style.palette.text.color)
                    .frame(width: 110, alignment: .leading)

                Picker("Narration voice", selection: pickerBinding) {
                    ForEach(options) { option in
                        Text(option.displayTitle)
                            .tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(!canSelectVoice)
                .accessibilityLabel("Narration voice")
                .accessibilityIdentifier(SpeechAccessibilityID.voicePicker)

                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private var customVoiceInputRow: some View {
        let content = Group {
            TextField("Voice ID", text: $customVoiceDraft)
                .speechInputFieldStyle(style, isInvalid: false)
                .disabled(!canInteract)
                .focused(focusedField, equals: .customVoice)
                .onSubmit {
                    commitCustomVoice()
                }
                .accessibilityLabel("Custom voice ID")
                .accessibilityIdentifier(SpeechAccessibilityID.customVoiceField)

            Button("Apply Voice") {
                commitCustomVoice()
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .disabled(!canApplyCustomVoice)
            .accessibilityIdentifier(SpeechAccessibilityID.customVoiceApplyButton)
        }

        if layoutTier == .compact {
            VStack(alignment: .leading, spacing: 8) {
                content
            }
        } else {
            HStack(spacing: 8) {
                Color.clear
                    .frame(width: 110, height: 1)
                    .accessibilityHidden(true)
                content
            }
        }
    }

    private func handleVoiceSelection(_ option: SpeechVoiceOption) {
        switch option {
        case let .preset(rawValue, _):
            isShowingCustomVoiceInput = false
            customVoiceDraft = ""
            Task {
                await appModel.setVoice(rawValue)
            }
        case .custom:
            isShowingCustomVoiceInput = true
            customVoiceDraft = appModel.speechSettings.isUsingCustomVoice
                ? appModel.speechSettings.activeVoice
                : ""
            focusedField.wrappedValue = .customVoice
        }
    }

    private func commitCustomVoice() {
        let trimmed = trimmedCustomDraft
        guard canInteract, target.supportsCustomVoice, !trimmed.isEmpty else { return }
        Task {
            await appModel.setVoice(trimmed)
        }
    }
}

// MARK: - Server Catalog Section

/// Displays remote server model discovery loading, errors/retry, filtering, and uniquely-keyed
/// selectable rows.
struct SpeechCatalogSectionView: View {
    private struct IndexedCatalogEntry: Identifiable {
        let entry: SpeechCatalogEntry
        let assessment: SpeechModelAssessment
        let occurrence: Int

        var id: String {
            occurrence == 0 ? entry.id : "\(entry.id)#\(occurrence)"
        }

        var accessibilityID: String {
            SpeechAccessibilityID.catalogRow(for: entry.id, occurrence: occurrence)
        }
    }

    let appModel: AppModel
    let style: ReaderThemeStyle
    @Binding var filterText: String
    var focusedField: FocusState<SpeechSettingsFocusField?>.Binding
    let onSelectEntry: @MainActor (SpeechCatalogEntry) -> Void

    private var settings: SpeechSettingsModel {
        appModel.speechSettings
    }

    private var hardwareProfile: SpeechModelHardwareProfile {
        let trimmedDraft = settings.backendURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDraft.isEmpty {
            return .localMac()
        }
        let remoteDevice = settings.activeTarget.isRemote ? settings.activeTarget.model?.device : nil
        return .remoteServer(device: remoteDevice)
    }

    private var sortedCatalogModels: [SpeechCatalogEntry] {
        SpeechModelCatalogScorer.sortedDownloadedFirst(
            settings.catalogModels,
            activeID: activeModelID,
            hardware: hardwareProfile
        )
    }

    private var indexedModels: [IndexedCatalogEntry] {
        let hw = hardwareProfile
        var counts: [String: Int] = [:]
        return sortedCatalogModels.map { entry in
            let occurrence = counts[entry.id, default: 0]
            counts[entry.id] = occurrence + 1
            let assessment = SpeechModelCatalogScorer.assess(entry, hardware: hw)
            return IndexedCatalogEntry(entry: entry, assessment: assessment, occurrence: occurrence)
        }
    }

    private var filteredModels: [IndexedCatalogEntry] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return indexedModels }
        return indexedModels.filter { item in
            let entry = item.entry
            let statusWord = entry.isInstalled ? "installed downloaded" : "download"
            return entry.name.localizedCaseInsensitiveContains(query)
                || entry.id.localizedCaseInsensitiveContains(query)
                || item.assessment.releaseDate.localizedCaseInsensitiveContains(query)
                || item.assessment.fitLabel.localizedCaseInsensitiveContains(query)
                || statusWord.localizedCaseInsensitiveContains(query)
        }
    }

    private var activeModelID: String? {
        guard settings.activeTarget.isRemote else { return nil }
        let draftKey = (try? SpeechTarget.normalizeComputeBackend(settings.backendURLDraft))
            ?? settings.backendURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draftKey == settings.activeTarget.backend else { return nil }
        return settings.activeTarget.model?.repo
    }

    var body: some View {
        let palette = style.palette

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Server Models")
                    .font(style.typography.uiTitleFont)
                    .foregroundStyle(palette.text.color)

                if !settings.catalogModels.isEmpty {
                    Text("\(filteredModels.count) of \(settings.catalogModels.count)")
                        .font(style.typography.uiBadgeFont)
                        .monospacedDigit()
                        .foregroundStyle(palette.textMuted.color)
                }

                Spacer(minLength: 0)
            }

            if settings.isLoadingCatalog {
                HStack(spacing: 8) {
                    if style.accessibility.reduceMotion {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(palette.accent.color)
                            .accessibilityHidden(true)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    }
                    Text("Loading server models…")
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.textMuted.color)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Loading server models")
                .accessibilityIdentifier(SpeechAccessibilityID.catalogLoadingIndicator)
            } else if let error = settings.catalogError {
                catalogErrorView(error)
            } else if !settings.catalogModels.isEmpty {
                if settings.catalogModels.count > 1 || !filterText.isEmpty {
                    HStack(spacing: 8) {
                        TextField("Filter server models", text: $filterText)
                            .speechInputFieldStyle(style, isInvalid: false)
                            .focused(focusedField, equals: .catalogFilter)
                            .accessibilityLabel("Filter server models")
                            .accessibilityIdentifier(SpeechAccessibilityID.catalogFilterField)

                        if !filterText.isEmpty {
                            Button("Clear") {
                                filterText = ""
                            }
                            .buttonStyle(ReaderButtonStyle(variant: .secondary))
                            .accessibilityIdentifier(SpeechAccessibilityID.catalogClearFilterButton)
                        }
                    }
                }

                if filteredModels.isEmpty {
                    Text("No server models match \"\(filterText)\".")
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.textMuted.color)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier(SpeechAccessibilityID.catalogEmptyFilterMessage)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(filteredModels) { item in
                                catalogRow(for: item)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(minHeight: 120, maxHeight: 240)
                }
            }
        }
        .padding(14)
        .readerSurfaceCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.catalogSection)
    }

    private func catalogErrorView(_ error: ReaderError) -> some View {
        let palette = style.palette

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(palette.badgeWarningForeground.color)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(error.localizedDescription)
                        .font(style.typography.uiBodyFont)
                        .foregroundStyle(palette.text.color)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("If you are connecting to a legacy Phonon speech server, enter a model ID or leave the model field empty and choose Apply.")
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Button("Retry") {
                    Task {
                        await appModel.listSpeechModels()
                    }
                }
                .buttonStyle(ReaderButtonStyle(variant: .secondary))
                .disabled(!settings.canListCatalog || !appModel.canConfigureSpeech)
                .accessibilityIdentifier(SpeechAccessibilityID.catalogRetryButton)

                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                .fill(palette.badgeWarningBackground.color.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                .strokeBorder(palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.catalogErrorBanner)
    }

    private func catalogRow(for item: IndexedCatalogEntry) -> some View {
        let entry = item.entry
        let assessment = item.assessment
        let palette = style.palette
        let isActive = activeModelID == entry.id && item.occurrence == 0
        let statusLabel = entry.isInstalled ? "Installed" : "Download"
        let statusVariant: ReaderBadgeVariant = entry.isInstalled ? .ok : .neutral
        let statusSymbol = entry.isInstalled ? "checkmark.circle.fill" : "arrow.down.circle"

        return Button {
            onSelectEntry(entry)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                ModelRunScoreBadgeView(
                    score: assessment.score,
                    fitLabel: assessment.fitLabel,
                    style: style
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.name)
                            .font(style.typography.uiBodyFont.weight(isActive ? .semibold : .medium))
                            .foregroundStyle(palette.text.color)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)

                        if isActive {
                            Image(systemName: "checkmark")
                                .font(style.typography.uiBadgeFont.weight(.bold))
                                .foregroundStyle(palette.accent.color)
                                .accessibilityHidden(true)
                        }
                    }

                    Text("Released \(assessment.releaseDate) · ~\(assessment.sizeMB) MB")
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)

                    if entry.id != entry.name {
                        Text(entry.id)
                            .font(.system(size: (11.0 * style.typography.dynamicTypeScale).rounded(), design: .monospaced))
                            .foregroundStyle(palette.textMuted.color)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                ReaderStatusBadge(statusLabel, variant: statusVariant, symbolName: statusSymbol)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                    .fill((isActive ? palette.highlightBackground : palette.surfaceAlt).color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                    .strokeBorder(
                        (isActive ? palette.accent : palette.border).color,
                        lineWidth: isActive ? style.metrics.emphasizedBorderWidth : style.borderWidth
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(!appModel.canConfigureSpeech)
        .accessibilityLabel(
            catalogRowAccessibilityLabel(
                entry: entry,
                assessment: assessment,
                isActive: isActive
            )
        )
        .accessibilityHint("Configures this model on the speech server")
        .accessibilityIdentifier(item.accessibilityID)
    }

    private func catalogRowAccessibilityLabel(
        entry: SpeechCatalogEntry,
        assessment: SpeechModelAssessment,
        isActive: Bool
    ) -> String {
        var parts: [String] = [
            "Score \(assessment.score) out of 100 (\(assessment.fitLabel))",
            entry.name,
            "Released \(assessment.releaseDate)",
        ]
        parts.append(entry.isInstalled ? "Installed" : "Download on demand")
        if isActive {
            parts.append("Currently active")
        }
        return parts.joined(separator: ", ")
    }
}

/// Pre-download hardware compatibility score badge placed directly in front of each model row.
struct ModelRunScoreBadgeView: View {
    let score: Int
    let fitLabel: String
    let style: ReaderThemeStyle

    var body: some View {
        let palette = style.palette
        let isHighFit = score >= 80
        let bgColor = isHighFit ? palette.badgeOKBackground.color : palette.badgeWarningBackground.color
        let fgColor = isHighFit ? palette.badgeOKForeground.color : palette.badgeWarningForeground.color

        VStack(spacing: 1) {
            Text("\(score)/100")
                .font(style.typography.uiBadgeFont.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(fgColor)
                .lineLimit(1)

            Text(fitLabel)
                .font(.system(size: (10.0 * style.typography.dynamicTypeScale).rounded(), weight: .semibold))
                .foregroundStyle(fgColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(minWidth: 62)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .fill(bgColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .strokeBorder(fgColor.opacity(0.35), lineWidth: style.borderWidth)
        )
        .accessibilityHidden(true)
    }
}

/// Curated Local Mac Hugging Face model list displayed when `Backend URL` is blank, showing
/// downloaded models first, live Mac hardware runnability scores in front of each model, and release dates.
struct LocalMacModelsQuickSectionView: View {
    let appModel: AppModel
    let style: ReaderThemeStyle
    let onSelectRepo: @MainActor (String) -> Void

    private var settings: SpeechSettingsModel {
        appModel.speechSettings
    }

    private var hardwareProfile: SpeechModelHardwareProfile {
        .localMac()
    }

    private var activeLocalRepo: String {
        guard !settings.activeTarget.isRemote else { return "" }
        return settings.activeTarget.model?.repo ?? "gradium/phonon-31m-en"
    }

    private static func isHuggingFaceRepoCached(_ repo: String) -> Bool {
        let env = ProcessInfo.processInfo.environment
        let hubPath: String
        if let explicit = env["HF_HUB_CACHE"], !explicit.isEmpty {
            hubPath = (explicit as NSString).expandingTildeInPath
        } else if let hfHome = env["HF_HOME"], !hfHome.isEmpty {
            hubPath = ((hfHome as NSString).expandingTildeInPath as NSString).appendingPathComponent("hub")
        } else {
            hubPath = (NSHomeDirectory() as NSString).appendingPathComponent(".cache/huggingface/hub")
        }
        let folder = "models--" + repo.replacingOccurrences(of: "/", with: "--")
        let snapshotsPath = ((hubPath as NSString).appendingPathComponent(folder) as NSString)
            .appendingPathComponent("snapshots")
        if repo == "naklecha/caramel-2" {
            let snapshot = URL(fileURLWithPath: snapshotsPath)
                .appendingPathComponent("c9d3330b16626cbbf49339387c67386326aed792")
            return ["config.json", "tokenizer.json", "model.safetensors", "vocoder.safetensors", "voices.safetensors"]
                .allSatisfy { FileManager.default.isReadableFile(atPath: snapshot.appendingPathComponent($0).path) }
        }
        guard let children = try? FileManager.default.contentsOfDirectory(atPath: snapshotsPath) else {
            return false
        }
        return children.contains { !$0.hasPrefix(".") }
    }

    private var sortedLocalEntries: [(entry: SpeechCatalogEntry, assessment: SpeechModelAssessment)] {
        let hw = hardwareProfile
        var candidates: [SpeechCatalogEntry] = [
            SpeechCatalogEntry(
                id: "gradium/phonon-31m-en",
                name: "Gradium Phonon 31M English",
                isInstalled: settings.defaultWeightsReady || Self.isHuggingFaceRepoCached("gradium/phonon-31m-en"),
                releaseDate: "Nov 2025",
                sizeMB: 128
            ),
            SpeechCatalogEntry(
                id: "facebook/mms-tts-eng",
                name: "Meta MMS-TTS English (VITS)",
                isInstalled: Self.isHuggingFaceRepoCached("facebook/mms-tts-eng")
                    || (!settings.activeTarget.isRemote && settings.activeTarget.model?.repo == "facebook/mms-tts-eng"),
                releaseDate: "May 2023",
                sizeMB: 142
            ),
            SpeechCatalogEntry(
                id: "hexgrad/Kokoro-82M",
                name: "Kokoro 82M Neural TTS",
                isInstalled: Self.isHuggingFaceRepoCached("hexgrad/Kokoro-82M")
                    || (!settings.activeTarget.isRemote && settings.activeTarget.model?.repo == "hexgrad/Kokoro-82M"),
                releaseDate: "Jan 2025",
                sizeMB: 168
            ),
        ]

        #if arch(arm64)
        candidates.append(SpeechCatalogEntry(
            id: "naklecha/caramel-2",
            name: "Caramel 2 · English (MLX)",
            isInstalled: Self.isHuggingFaceRepoCached("naklecha/caramel-2"),
            releaseDate: "Dec 2026",
            sizeMB: 2280
        ))
        #endif

        if !settings.activeTarget.isRemote,
           let customModel = settings.activeTarget.model,
           !candidates.contains(where: { $0.id == customModel.repo })
        {
            candidates.append(
                SpeechCatalogEntry(
                    id: customModel.repo,
                    name: customModel.repo,
                    isInstalled: settings.selectedModelCached,
                    releaseDate: nil,
                    sizeMB: nil
                )
            )
        }

        let ordered = SpeechModelCatalogScorer.sortedDownloadedFirst(
            candidates,
            activeID: activeLocalRepo,
            hardware: hw
        )
        return ordered.map { ($0, SpeechModelCatalogScorer.assess($0, hardware: hw)) }
    }

    var body: some View {
        let palette = style.palette

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Local Mac Models")
                    .font(style.typography.uiTitleFont)
                    .foregroundStyle(palette.text.color)

                Text(hardwareProfile.deviceKind == "metal" ? "Scored for Apple Silicon Metal" : "Scored for This Mac")
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)

                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(sortedLocalEntries, id: \.entry.id) { pair in
                    let entry = pair.entry
                    let assessment = pair.assessment
                    let isActive = !settings.activeTarget.isRemote && activeLocalRepo == entry.id
                    let statusLabel = entry.isInstalled ? "Downloaded" : "Download"
                    let statusVariant: ReaderBadgeVariant = entry.isInstalled ? .ok : .neutral
                    let statusSymbol = entry.isInstalled ? "checkmark.circle.fill" : "arrow.down.circle"

                    Button {
                        onSelectRepo(entry.id)
                    } label: {
                        HStack(alignment: .center, spacing: 10) {
                            ModelRunScoreBadgeView(
                                score: assessment.score,
                                fitLabel: assessment.fitLabel,
                                style: style
                            )

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(entry.name)
                                        .font(style.typography.uiBodyFont.weight(isActive ? .semibold : .medium))
                                        .foregroundStyle(palette.text.color)
                                        .multilineTextAlignment(.leading)

                                    if isActive {
                                        Image(systemName: "checkmark")
                                            .font(style.typography.uiBadgeFont.weight(.bold))
                                            .foregroundStyle(palette.accent.color)
                                            .accessibilityHidden(true)
                                    }
                                }

                                Text("Released \(assessment.releaseDate) · ~\(assessment.sizeMB) MB · \(entry.id)")
                                    .font(style.typography.uiBadgeFont)
                                    .foregroundStyle(palette.textMuted.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            ReaderStatusBadge(statusLabel, variant: statusVariant, symbolName: statusSymbol)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                                .fill((isActive ? palette.highlightBackground : palette.surfaceAlt).color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                                .strokeBorder(
                                    (isActive ? palette.accent : palette.border).color,
                                    lineWidth: isActive ? style.metrics.emphasizedBorderWidth : style.borderWidth
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!appModel.canConfigureSpeech)
                    .accessibilityLabel(
                        "Score \(assessment.score) out of 100 (\(assessment.fitLabel)), \(entry.name), Released \(assessment.releaseDate), \(entry.isInstalled ? "Downloaded" : "Download on demand")"
                    )
                    .accessibilityIdentifier("reader.speech.localCatalog.row.\(entry.id)")
                }
            }
        }
        .padding(14)
        .readerSurfaceCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.speech.localCatalog.section")
    }
}

// MARK: - Managed Install & Configuration Progress Card

/// Displays truthful non-cancellable configuration and managed server download progress.
struct SpeechConfigurationProgressCard: View {
    let message: String
    let progress: ModelConfigurationProgress?
    let style: ReaderThemeStyle

    var body: some View {
        let palette = style.palette

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if style.accessibility.reduceMotion {
                    Image(systemName: progress?.phase == .downloading ? "arrow.down.circle.fill" : "gearshape.2.fill")
                        .foregroundStyle(palette.accent.color)
                        .accessibilityHidden(true)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(palette.accent.color)
                        .accessibilityHidden(true)
                }

                Text(message)
                    .font(style.typography.uiBodyFont.weight(.semibold))
                    .foregroundStyle(palette.text.color)
                    .accessibilityIdentifier(SpeechAccessibilityID.configProgressMessage)

                Spacer(minLength: 8)

                if let percent = progress?.percent {
                    Text("\(percent)%")
                        .font(style.typography.uiBadgeFont)
                        .monospacedDigit()
                        .foregroundStyle(palette.accent.color)
                }
            }

            if let percent = progress?.percent {
                ProgressView(value: Double(percent), total: 100.0)
                    .progressViewStyle(.linear)
                    .tint(palette.accent.color)
                    .accessibilityLabel(message)
                    .accessibilityValue("\(percent)%")
                    .accessibilityIdentifier(SpeechAccessibilityID.configProgressBar)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(palette.accent.color)
                    .accessibilityLabel(message)
                    .accessibilityValue("In progress")
                    .accessibilityIdentifier(SpeechAccessibilityID.configProgressBar)
            }

            Text(progress?.phase == .downloading
                 ? "The speech server is downloading and registering this model. Setup completes automatically once ready."
                 : "Preparing and validating the selected speech model. This runs to completion.")
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(palette.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.surfaceAlt.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.accent.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.configProgressCard)
    }
}

/// Focusable inputs inside ``SpeechSettingsSheet``.
enum SpeechSettingsFocusField: Hashable {
    case backendURL
    case modelRepo
    case customVoice
    case catalogFilter
}
