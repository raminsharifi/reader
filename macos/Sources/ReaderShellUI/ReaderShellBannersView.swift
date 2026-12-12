import ReaderCore
import ReaderDesign
import ReaderSpeechUI
import SwiftUI

/// Inline shell banner stack presenting active/completed WAV export status, file-intake errors,
/// and worker recovery prompts without overlapping reading prose or blocking navigation.
public struct ReaderShellBannersView: View {
    private let shellModel: ReaderShellModel

    @Environment(\.readerThemeStyle) private var style

    public init(shellModel: ReaderShellModel) {
        self.shellModel = shellModel
    }

    private var hasExportBanner: Bool {
        shellModel.appModel.export.isProgressDismissed
            || (!shellModel.appModel.export.isExporting && shellModel.exportController.presentedOutcome != nil)
    }

    private var hasAnyBanner: Bool {
        hasExportBanner
            || shellModel.intakeErrorMessage != nil
            || shellModel.shouldShowWorkerFailureBanner
    }

    public var body: some View {
        if hasAnyBanner {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    if shellModel.shouldShowWorkerFailureBanner, let message = shellModel.workerFailureMessage {
                        workerErrorBanner(message: message)
                    }

                    if let intakeMessage = shellModel.intakeErrorMessage {
                        intakeErrorBanner(message: intakeMessage)
                    }

                    WAVExportStatusBanner(
                        appModel: shellModel.appModel,
                        controller: shellModel.exportController,
                        defaultDirectory: shellModel.defaultExportDirectory
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                Divider()
                    .overlay(style.palette.border.color)
            }
            .background(
                style.palette.background.color
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Status banners")
                    .accessibilityIdentifier(ShellAccessibilityID.statusBannerStack)
            )
        }
    }

    private func workerErrorBanner(message: String) -> some View {
        let palette = style.palette

        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.badgeWarningForeground.color)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Reader backend unavailable")
                    .font(style.typography.uiBodyFont.weight(.semibold))
                    .foregroundStyle(palette.text.color)

                Text(message)
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button("Retry Backend") {
                shellModel.retryWorker()
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .accessibilityIdentifier(ShellAccessibilityID.workerRetryButton)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.badgeWarningBackground.color.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reader backend error")
        .accessibilityIdentifier(ShellAccessibilityID.workerErrorBanner)
    }

    private func intakeErrorBanner(message: String) -> some View {
        let palette = style.palette

        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "doc.badge.ellipsis")
                .foregroundStyle(palette.badgeWarningForeground.color)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Could not open file")
                    .font(style.typography.uiBodyFont.weight(.semibold))
                    .foregroundStyle(palette.text.color)

                Text(message)
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button("Dismiss") {
                shellModel.dismissIntakeError()
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .accessibilityIdentifier(ShellAccessibilityID.intakeErrorDismissButton)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.badgeWarningBackground.color.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("File open error")
        .accessibilityIdentifier(ShellAccessibilityID.intakeErrorBanner)
    }
}
