import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Accessible readiness pill bound directly to ``AppModel/speechSettings``.
///
/// Communicates offline readiness, missing local weights, startup, or remote speech server routing
/// with semantic theme colors, SF Symbols, and VoiceOver labels.
public struct SpeechStatusBadgeView: View {
    public let appModel: AppModel

    @ResolvedSpeechThemeStyle private var style

    public init(appModel: AppModel) {
        self.appModel = appModel
        _style = ResolvedSpeechThemeStyle(
            fallbackTheme: appModel.preferences.theme,
            fallbackFontSize: appModel.preferences.fontSize
        )
    }

    public var body: some View {
        let settings = appModel.speechSettings
        let badge = settings.readinessBadge

        ReaderStatusBadge(
            settings.readinessLabel,
            variant: badge.badgeVariant,
            symbolName: badge.symbolName
        )
        .help(tooltipText)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityIdentifier(SpeechAccessibilityID.statusBadge)
    }

    private var tooltipText: String {
        let settings = appModel.speechSettings
        let route = SpeechPrivacyRoute.resolveActive(from: settings)
        if route.usesConfiguredServer {
            return "\(settings.modelSummary)\n\(settings.activeTarget.backend)\n\(route.headline)"
        }
        return "\(settings.modelSummary)\n\(route.headline)"
    }

    private var accessibilityLabelText: String {
        let settings = appModel.speechSettings
        let route = SpeechPrivacyRoute.resolveActive(from: settings)
        if route.usesConfiguredServer {
            return "Speech status: \(settings.readinessLabel), \(settings.modelSummary), \(route.headline)"
        }
        return "Speech status: \(settings.readinessLabel), \(settings.modelSummary), \(route.headline)"
    }
}

/// Compact shell integration button opening the Speech Model and Backend sheet.
///
/// Reflects active configuration progress (`"Loading…"`) and worker readiness without duplicating
/// session logic. The enclosing app shell owns presentation of ``SpeechSettingsSheet``.
public struct SpeechSettingsTriggerButton: View {
    public let appModel: AppModel
    public let isCompact: Bool
    public let onOpenSettings: @MainActor @Sendable () -> Void

    @ResolvedSpeechThemeStyle private var style

    public init(
        appModel: AppModel,
        isCompact: Bool = false,
        onOpenSettings: @escaping @MainActor @Sendable () -> Void
    ) {
        self.appModel = appModel
        self.isCompact = isCompact
        self.onOpenSettings = onOpenSettings
        _style = ResolvedSpeechThemeStyle(
            fallbackTheme: appModel.preferences.theme,
            fallbackFontSize: appModel.preferences.fontSize
        )
    }

    public var body: some View {
        let settings = appModel.speechSettings
        let isConfiguring = settings.isConfiguring
        let canOpen = appModel.isWorkerReady && !appModel.isShutDown

        Button(action: onOpenSettings) {
            HStack(spacing: 6) {
                if isConfiguring {
                    if style.accessibility.reduceMotion {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityHidden(true)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityHidden(true)
                    }
                } else {
                    Image(systemName: settings.activeTarget.isRemote ? "network" : "waveform")
                        .accessibilityHidden(true)
                }

                if isCompact {
                    Text(isConfiguring ? "Loading…" : "Model…")
                        .lineLimit(1)
                } else {
                    Text(isConfiguring ? "Loading…" : "Model…")
                        .lineLimit(1)
                    if !isConfiguring {
                        Text(SpeechVoicePresentation.displayName(for: settings.activeVoice))
                            .font(style.typography.uiBadgeFont)
                            .foregroundStyle(style.palette.textMuted.color)
                            .lineLimit(1)
                    }
                }
            }
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary))
        .disabled(!canOpen)
        .help(tooltipText)
        .accessibilityLabel(isConfiguring ? "Speech model loading" : "Speech model and backend")
        .accessibilityValue("\(settings.modelSummary), voice \(SpeechVoicePresentation.displayName(for: settings.activeVoice))")
        .accessibilityHint("Opens speech voice, model, and server settings")
        .accessibilityIdentifier(SpeechAccessibilityID.settingsTriggerButton)
    }

    private var tooltipText: String {
        let settings = appModel.speechSettings
        var lines: [String] = [
            "Change speech model or backend",
            settings.modelSummary,
            "Voice: \(SpeechVoicePresentation.displayName(for: settings.activeVoice))",
        ]
        if settings.activeTarget.isRemote {
            lines.append("Server: \(settings.activeTarget.backend)")
        }
        return lines.joined(separator: "\n")
    }
}
