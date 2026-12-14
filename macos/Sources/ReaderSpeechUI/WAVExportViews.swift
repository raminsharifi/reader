import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

// MARK: - Export Trigger Button

/// Reusable toolbar/action button bound to ``AppModel`` and ``WAVExportFlowController``.
///
/// - When idle: launches native WAV destination selection for the current section/page.
/// - When an export is continuing in the background (`isProgressDismissed`): transforms into a
///   reopen-progress trigger so users can check live progress without starting conflicting writes.
/// - When progress is already presented: disables to prevent conflicting writes.
public struct WAVExportButton: View {
    public let appModel: AppModel
    public let controller: WAVExportFlowController
    public let isCompact: Bool

    @ResolvedSpeechThemeStyle private var style

    public init(
        appModel: AppModel,
        controller: WAVExportFlowController,
        isCompact: Bool = false
    ) {
        self.appModel = appModel
        self.controller = controller
        self.isCompact = isCompact
        _style = ResolvedSpeechThemeStyle(
            fallbackTheme: appModel.preferences.theme,
            fallbackFontSize: appModel.preferences.fontSize
        )
    }

    private var isBackgroundExporting: Bool {
        appModel.export.isProgressDismissed
    }

    private var isButtonEnabled: Bool {
        if isBackgroundExporting {
            return true
        }
        return appModel.canExportSection && !controller.hasPendingDestinationInteraction
    }

    private var buttonTitle: String {
        if isBackgroundExporting {
            if let progress = appModel.export.progress, progress.total > 0 {
                return isCompact
                    ? "\(progress.completed)/\(progress.total)"
                    : "Exporting \(progress.completed)/\(progress.total)…"
            }
            return isCompact ? "Export…" : "Export Progress…"
        }
        if appModel.export.isExporting {
            return isCompact ? "Export…" : "Exporting…"
        }
        return isCompact ? "Export" : "Export WAV…"
    }

    private var tooltipText: String {
        if isBackgroundExporting {
            return "Show active WAV export progress"
        }
        if appModel.export.isExporting {
            return "A WAV export is already in progress"
        }
        if !appModel.isWorkerReady || appModel.isShutDown {
            return "Reader backend is not ready"
        }
        if !appModel.document.hasSections {
            return "Open a document to export WAV audio"
        }
        if appModel.document.currentChunks.isEmpty {
            return "There is no readable text in this section to export"
        }
        let unit = WAVExportFormatting.sectionUnitName(for: appModel.document.activeDocument?.format).lowercased()
        let speed = WAVExportFormatting.formattedSpeed(appModel.preferences.speed)
        return "Export the current \(unit) to a WAV file at \(speed)"
    }

    public var body: some View {
        Button {
            if isBackgroundExporting {
                appModel.presentExportProgress()
            } else {
                Task {
                    await controller.beginExport(using: appModel)
                }
            }
        } label: {
            HStack(spacing: 6) {
                if appModel.export.isExporting {
                    if style.accessibility.reduceMotion {
                        Image(systemName: "waveform.badge.magnifyingglass")
                            .accessibilityHidden(true)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityHidden(true)
                    }
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .accessibilityHidden(true)
                }

                Text(buttonTitle)
                    .lineLimit(1)
                    .monospacedDigit()
            }
        }
        .buttonStyle(ReaderButtonStyle(variant: isBackgroundExporting ? .primary : .secondary))
        .disabled(!isButtonEnabled)
        .help(tooltipText)
        .accessibilityLabel(isBackgroundExporting ? "Show WAV export progress" : "Export WAV")
        .accessibilityValue(appModel.export.progressText ?? "")
        .accessibilityHint(tooltipText)
        .accessibilityIdentifier(SpeechAccessibilityID.exportButton)
    }
}

// MARK: - Export Progress Sheet

/// Reusable modal/sheet view displaying live WAV export progress anchored to immutable job metadata
/// captured when the export was submitted.
///
/// Truthfully communicates that exports run to completion inside the worker without a misleading
/// Cancel button, preserves the original document, section, voice, speed, and backend routing even
/// if the user navigates or changes speech settings mid-export, and allows dismissing progress while
/// export continues in the background.
public struct WAVExportProgressSheet: View {
    public let appModel: AppModel
    public let controller: WAVExportFlowController?
    public let jobMetadata: WAVExportJobMetadata?
    public let onDismiss: (@MainActor @Sendable () -> Void)?

    @ResolvedSpeechThemeStyle private var style
    @State private var fallbackJobMetadata: WAVExportJobMetadata?

    public init(
        appModel: AppModel,
        controller: WAVExportFlowController? = nil,
        jobMetadata: WAVExportJobMetadata? = nil,
        onDismiss: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.appModel = appModel
        self.controller = controller
        self.jobMetadata = jobMetadata
        self.onDismiss = onDismiss
        _style = ResolvedSpeechThemeStyle(
            fallbackTheme: appModel.preferences.theme,
            fallbackFontSize: appModel.preferences.fontSize
        )
        let destination = (appModel.export.destinationPath ?? appModel.export.lastExportedPath).flatMap { path -> URL? in
            path.isEmpty ? nil : URL(fileURLWithPath: path)
        }
        let initialFallback = jobMetadata
            ?? controller?.activeJob
            ?? controller?.presentedOutcome?.job
            ?? WAVExportJobMetadata.capture(from: appModel, destinationURL: destination)
        _fallbackJobMetadata = State(initialValue: initialFallback)
    }

    private var exportState: ExportModel {
        appModel.export
    }

    private var effectiveJob: WAVExportJobMetadata? {
        if let jobMetadata {
            return jobMetadata
        }
        if exportState.isExporting, let activeJob = controller?.activeJob {
            return activeJob
        }
        if !exportState.isExporting, let outcomeJob = controller?.presentedOutcome?.job {
            return outcomeJob
        }
        return controller?.activeJob ?? fallbackJobMetadata
    }

    private var destinationURL: URL? {
        if let jobURL = effectiveJob?.destinationURL {
            return jobURL
        }
        guard let path = exportState.destinationPath ?? exportState.lastExportedPath,
              !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    private var sectionSummary: String {
        if let job = effectiveJob {
            let count = (exportState.progress?.total ?? 0) > 0 ? exportState.progress?.total : job.sentenceCount
            return job.summaryText(sentenceCountOverride: count)
        }
        var parts: [String] = []
        if let title = appModel.document.currentSection?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            parts.append(title)
        } else if !appModel.document.sectionProgressText.isEmpty {
            parts.append(appModel.document.sectionProgressText)
        }
        if let total = exportState.progress?.total, total > 0 {
            parts.append(WAVExportFormatting.sentenceCountText(total))
        }
        parts.append("Speed \(WAVExportFormatting.formattedSpeed(appModel.preferences.speed))")
        parts.append("Voice \(SpeechVoicePresentation.displayName(for: appModel.speechSettings.activeVoice))")
        return parts.joined(separator: " · ")
    }

    private var jobPrivacyRoute: SpeechPrivacyRoute {
        if let job = effectiveJob {
            return job.privacyRoute
        }
        return SpeechPrivacyRoute.resolveActive(from: appModel.speechSettings)
    }

    public var body: some View {
        let palette = style.palette

        VStack(alignment: .leading, spacing: 16) {
            headerSection

            if let destinationURL {
                destinationCard(url: destinationURL)
            }

            if exportState.isExporting {
                activeProgressSection
            } else if let error = exportState.error {
                terminalErrorSection(error)
            } else if let exportedPath = exportState.lastExportedPath {
                terminalSuccessSection(URL(fileURLWithPath: exportedPath))
            }

            privacyNoteRow

            Divider()
                .overlay(palette.border.color)

            footerRow
        }
        .padding(20)
        .background(palette.background.color)
        .preferredColorScheme(palette.colorScheme)
        .frame(minWidth: 420, idealWidth: 480)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("WAV Audio Export Progress")
        .accessibilityIdentifier(SpeechAccessibilityID.exportProgressSheetRoot)
    }

    private var headerSection: some View {
        let palette = style.palette
        let unit = WAVExportFormatting.sectionUnitName(
            for: effectiveJob?.documentFormat ?? appModel.document.activeDocument?.format
        )

        return VStack(alignment: .leading, spacing: 4) {
            Text(exportState.isExporting ? "Exporting \(unit) Audio" : "WAV Audio Export")
                .font(style.typography.uiSectionTitleFont)
                .foregroundStyle(palette.text.color)

            Text(sectionSummary)
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(SpeechAccessibilityID.exportProgressSummary)
        }
    }

    private func destinationCard(url: URL) -> some View {
        let palette = style.palette

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "waveform.path.ecg.rectangle")
                .font(style.typography.detailFont)
                .foregroundStyle(palette.accent.color)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(style.typography.uiBodyFont.weight(.semibold))
                    .foregroundStyle(palette.text.color)
                    .fixedSize(horizontal: false, vertical: true)

                Text(url.deletingLastPathComponent().path)
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .readerSurfaceCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Destination file \(url.lastPathComponent) in \(url.deletingLastPathComponent().path)")
        .accessibilityIdentifier(SpeechAccessibilityID.exportProgressDestination)
    }

    private var activeProgressSection: some View {
        let palette = style.palette
        let progress = exportState.progress
        let statusText = exportState.progressText ?? "Exporting WAV…"
        let percentageText = WAVExportFormatting.progressPercentageText(for: progress)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(statusText)
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.text.color)
                    .accessibilityIdentifier(SpeechAccessibilityID.exportProgressText)

                Spacer(minLength: 8)

                if let percentageText {
                    Text(percentageText)
                        .font(style.typography.uiBadgeFont)
                        .monospacedDigit()
                        .foregroundStyle(palette.accent.color)
                }
            }

            LiquidWaveProgressGraphicView(
                fraction: (progress?.total ?? 0) > 0 ? progress?.fractionCompleted : nil,
                isAnimating: exportState.isExporting
            )
            .readerThemeStyle(style)

            if let progress, progress.total > 0 {
                ProgressView(value: progress.fractionCompleted, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(palette.accent.color)
                    .accessibilityLabel("WAV export progress")
                    .accessibilityValue("\(progress.completed) of \(progress.total) sentences, \(percentageText ?? "0%")")
                    .accessibilityIdentifier(SpeechAccessibilityID.exportProgressBar)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(palette.accent.color)
                    .accessibilityLabel("WAV export progress")
                    .accessibilityValue("In progress")
                    .accessibilityIdentifier(SpeechAccessibilityID.exportProgressBar)
            }

            Text("Export runs to completion and writes the WAV file atomically. Hiding this sheet keeps the export running in the background; you can reopen progress at any time.")
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(palette.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(SpeechAccessibilityID.exportProgressNonCancelNote)
        }
        .padding(12)
        .readerSurfaceCard()
    }

    private func terminalSuccessSection(_ url: URL) -> some View {
        HStack(spacing: 8) {
            ReaderStatusBadge("Exported", variant: .ok)
            Text("Saved \(url.lastPathComponent)")
                .font(style.typography.uiBodyFont)
                .foregroundStyle(style.palette.text.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .readerSurfaceCard()
    }

    private func terminalErrorSection(_ error: ReaderError) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(style.palette.badgeWarningForeground.color)
                .accessibilityHidden(true)
            Text(error.localizedDescription)
                .font(style.typography.uiBodyFont)
                .foregroundStyle(style.palette.text.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(style.palette.badgeWarningBackground.color.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(style.palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
    }

    private var privacyNoteRow: some View {
        let route = jobPrivacyRoute
        let palette = style.palette
        let text = effectiveJob?.privacyNoteText ?? route.exportDisclosureText
        let usesWarningTone = route.usesConfiguredServer

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: route.symbolName)
                .font(style.typography.uiBadgeFont)
                .foregroundStyle((usesWarningTone ? palette.badgeWarningForeground : palette.badgeOKForeground).color)
                .padding(.top, 2)
                .accessibilityHidden(true)

            Text(text)
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(palette.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier(SpeechAccessibilityID.exportProgressPrivacyNote)
    }

    private var footerRow: some View {
        HStack {
            Spacer(minLength: 0)

            if exportState.isExporting {
                Button("Continue in Background") {
                    appModel.dismissExportProgress()
                    onDismiss?()
                }
                .buttonStyle(ReaderButtonStyle(variant: .primary))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(SpeechAccessibilityID.exportHideProgressButton)
            } else {
                Button("Done") {
                    onDismiss?()
                }
                .buttonStyle(ReaderButtonStyle(variant: .primary))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(SpeechAccessibilityID.exportHideProgressButton)
            }
        }
    }
}

// MARK: - Background Progress & Outcome Banner

/// Reusable inline status banner for the workspace shell:
/// - Displays live background WAV export progress with immutable job metadata and a
///   **Show Progress** button when dismissed.
/// - Displays final export success (with **Reveal in Finder**) or failure (with **Retry** /
///   **Choose Destination…** / **Retry Connection** when disconnected) once complete.
public struct WAVExportStatusBanner: View {
    public let appModel: AppModel
    public let controller: WAVExportFlowController
    public let defaultDirectory: URL?

    @ResolvedSpeechThemeStyle private var style

    public init(
        appModel: AppModel,
        controller: WAVExportFlowController,
        defaultDirectory: URL? = nil
    ) {
        self.appModel = appModel
        self.controller = controller
        self.defaultDirectory = defaultDirectory
        _style = ResolvedSpeechThemeStyle(
            fallbackTheme: appModel.preferences.theme,
            fallbackFontSize: appModel.preferences.fontSize
        )
    }

    public var body: some View {
        if appModel.export.isProgressDismissed {
            backgroundExportBanner
        } else if !appModel.export.isExporting, let outcome = controller.presentedOutcome {
            outcomeBanner(outcome)
        }
    }

    private var backgroundExportBanner: some View {
        let palette = style.palette
        let progress = appModel.export.progress
        let text = appModel.export.progressText ?? "Exporting WAV…"
        let activeJob = controller.activeJob
        let filename = activeJob?.destinationURL?.lastPathComponent
            ?? appModel.export.destinationPath.map { URL(fileURLWithPath: $0).lastPathComponent }
        let contextText = activeJob?.outcomeContextText

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                backgroundExportLabel(
                    text: text,
                    filename: filename,
                    contextText: contextText,
                    progress: progress
                )
                Spacer(minLength: 8)
                reopenProgressButton
            }

            VStack(alignment: .leading, spacing: 8) {
                backgroundExportLabel(
                    text: text,
                    filename: filename,
                    contextText: contextText,
                    progress: progress
                )
                reopenProgressButton
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.surface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.accent.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.exportBackgroundBanner)
    }

    private func backgroundExportLabel(
        text: String,
        filename: String?,
        contextText: String?,
        progress: ExportProgress?
    ) -> some View {
        let palette = style.palette

        return HStack(spacing: 10) {
            if style.accessibility.reduceMotion {
                Image(systemName: "waveform")
                    .foregroundStyle(palette.accent.color)
                    .accessibilityHidden(true)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.accent.color)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(filename.map { "\(text) · \($0)" } ?? text)
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.text.color)
                    .fixedSize(horizontal: false, vertical: true)

                if let contextText {
                    Text(contextText)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let progress, progress.total > 0 {
                    LiquidWaveProgressGraphicView(
                        fraction: progress.fractionCompleted,
                        isAnimating: true
                    )
                    .readerThemeStyle(style)
                    .frame(maxWidth: 220, maxHeight: 16)
                }
            }
        }
    }

    private var reopenProgressButton: some View {
        Button("Show Progress") {
            appModel.presentExportProgress()
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary))
        .accessibilityIdentifier(SpeechAccessibilityID.exportReopenProgressButton)
    }

    private func outcomeBanner(_ outcome: WAVExportOutcome) -> some View {
        let palette = style.palette
        let isSuccess: Bool
        if case .succeeded = outcome {
            isSuccess = true
        } else {
            isSuccess = false
        }
        let background = isSuccess ? palette.badgeOKBackground : palette.badgeWarningBackground
        let foreground = isSuccess ? palette.badgeOKForeground : palette.badgeWarningForeground

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                outcomeTextBlock(outcome: outcome, foreground: foreground)
                Spacer(minLength: 8)
                outcomeActionButtons(outcome: outcome)
            }

            VStack(alignment: .leading, spacing: 8) {
                outcomeTextBlock(outcome: outcome, foreground: foreground)
                outcomeActionButtons(outcome: outcome)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(background.color.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(foreground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SpeechAccessibilityID.exportOutcomeBanner)
    }

    private func outcomeTextBlock(outcome: WAVExportOutcome, foreground: ThemeColor) -> some View {
        let palette = style.palette

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: outcomeSymbolName(outcome))
                .foregroundStyle(foreground.color)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(outcomeHeadline(outcome))
                    .font(style.typography.uiBodyFont.weight(.semibold))
                    .foregroundStyle(palette.text.color)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail = outcomeDetail(outcome) {
                    Text(detail)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let jobContext = outcome.job?.outcomeContextText {
                    Text(jobContext)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(SpeechAccessibilityID.exportOutcomeMetadata)
                }
            }
        }
    }

    private func outcomeActionButtons(outcome: WAVExportOutcome) -> some View {
        HStack(spacing: 8) {
            switch outcome {
            case let .succeeded(url, _):
                Button("Reveal in Finder") {
                    controller.revealInFinder(url)
                }
                .buttonStyle(ReaderButtonStyle(variant: .secondary))
                .accessibilityIdentifier(SpeechAccessibilityID.exportOutcomeRevealButton)

            case let .failed(error, destinationURL, _):
                let needsWorkerReconnect: Bool = {
                    if case .workerTerminated = error {
                        return !appModel.isWorkerReady
                            && !appModel.bootstrapState.isBootstrapping
                            && !appModel.isShutDown
                    }
                    return false
                }()

                if needsWorkerReconnect {
                    Button("Retry Connection") {
                        Task {
                            await appModel.retryBootstrap()
                        }
                    }
                    .buttonStyle(ReaderButtonStyle(variant: .secondary))
                    .accessibilityIdentifier(SpeechAccessibilityID.exportOutcomeReconnectButton)
                } else {
                    if destinationURL != nil && appModel.canExportSection {
                        Button("Retry") {
                            Task {
                                await controller.retryLastExport(
                                    using: appModel,
                                    defaultDirectory: defaultDirectory
                                )
                            }
                        }
                        .buttonStyle(ReaderButtonStyle(variant: .secondary))
                        .accessibilityIdentifier(SpeechAccessibilityID.exportOutcomeRetryButton)
                    }

                    if appModel.canExportSection {
                        Button("Choose Destination…") {
                            Task {
                                await controller.beginExport(
                                    using: appModel,
                                    defaultDirectory: defaultDirectory
                                )
                            }
                        }
                        .buttonStyle(ReaderButtonStyle(variant: .secondary))
                        .accessibilityIdentifier(SpeechAccessibilityID.exportOutcomeChooseDestinationButton)
                    }
                }

            case .interrupted:
                if appModel.canExportSection {
                    Button("Export WAV…") {
                        Task {
                            await controller.beginExport(
                                using: appModel,
                                defaultDirectory: defaultDirectory
                            )
                        }
                    }
                    .buttonStyle(ReaderButtonStyle(variant: .secondary))
                    .accessibilityIdentifier(SpeechAccessibilityID.exportOutcomeChooseDestinationButton)
                }
            }

            Button("Dismiss") {
                controller.dismissOutcome()
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .accessibilityIdentifier(SpeechAccessibilityID.exportOutcomeDismissButton)
        }
    }

    private func outcomeSymbolName(_ outcome: WAVExportOutcome) -> String {
        switch outcome {
        case .succeeded: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .interrupted: "info.circle.fill"
        }
    }

    private func outcomeHeadline(_ outcome: WAVExportOutcome) -> String {
        switch outcome {
        case let .succeeded(url, _):
            "Exported \(url.lastPathComponent)"
        case .failed:
            "WAV export failed"
        case .interrupted:
            "WAV export paused before starting"
        }
    }

    private func outcomeDetail(_ outcome: WAVExportOutcome) -> String? {
        switch outcome {
        case let .succeeded(url, _):
            url.deletingLastPathComponent().path
        case let .failed(error, _, _):
            error.localizedDescription
        case let .interrupted(message):
            message
        }
    }
}
