import ReaderCore
import ReaderDesign
import SwiftUI

/// Resolves the effective ``ReaderThemeStyle`` for `ReaderWorkspaceUI` views.
///
/// Honors `AppModel.preferences.theme` and `AppModel.preferences.fontSize` while preserving
/// any explicitly injected accessibility preferences (such as high contrast, reduced motion,
/// bold text, or Dynamic Type overrides from tests or parent containers).
public enum WorkspaceThemeResolver: Sendable {
    public static func resolve(
        injected: ReaderThemeStyle?,
        theme: ReaderTheme,
        fontSize: Int,
        liveAccessibility: ReaderAccessibilityPreferences
    ) -> ReaderThemeStyle {
        // A live change to Reduce Motion must also reach the embedded text view.
        let base = ReaderThemeStyle.resolved(
            injected: injected,
            themeOverride: theme,
            fontSizeOverride: fontSize,
            liveAccessibility: liveAccessibility
        )
        let source = base.accessibility
        guard liveAccessibility.reduceMotion, !source.reduceMotion else { return base }
        let accessibility = ReaderAccessibilityPreferences(
            contrast: source.contrast,
            reduceMotion: true,
            differentiateWithoutColor: source.differentiateWithoutColor,
            dynamicTypeSize: source.dynamicTypeSize,
            legibilityWeight: source.legibilityWeight
        )
        return ReaderThemeStyle(
            theme: theme,
            fontSize: fontSize,
            accessibility: accessibility,
            metrics: base.metrics
        )
    }
}

/// Property wrapper resolving the effective ``ReaderThemeStyle`` inside child workspace views.
@propertyWrapper
struct ResolvedWorkspaceThemeStyle: DynamicProperty {
    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    var wrappedValue: ReaderThemeStyle {
        if let injectedStyle, !reduceMotion || injectedStyle.accessibility.reduceMotion {
            return injectedStyle
        }
        let liveAccessibility = ReaderAccessibilityPreferences(
            contrast: ReaderContrastMode(colorSchemeContrast),
            reduceMotion: reduceMotion,
            differentiateWithoutColor: differentiateWithoutColor,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        let base = injectedStyle ?? .default
        return WorkspaceThemeResolver.resolve(
            injected: injectedStyle,
            theme: base.theme,
            fontSize: base.typography.baseFontSize,
            liveAccessibility: liveAccessibility
        )
    }
}

/// Shared themed empty/status placeholder matching `ReaderDesign` tokens.
struct WorkspacePlaceholderView: View {
    let symbolName: String
    let title: String
    let message: String
    let badgeText: String?
    let badgeVariant: ReaderBadgeVariant
    let showsProgress: Bool
    let actionTitle: String?
    let actionEnabled: Bool
    let actionAccessibilityID: String?
    let action: (() -> Void)?
    let accessibilityIdentifier: String

    @ResolvedWorkspaceThemeStyle private var style

    init(
        symbolName: String,
        title: String,
        message: String,
        badgeText: String? = nil,
        badgeVariant: ReaderBadgeVariant = .neutral,
        showsProgress: Bool = false,
        actionTitle: String? = nil,
        actionEnabled: Bool = true,
        actionAccessibilityID: String? = nil,
        action: (() -> Void)? = nil,
        accessibilityIdentifier: String
    ) {
        self.symbolName = symbolName
        self.title = title
        self.message = message
        self.badgeText = badgeText
        self.badgeVariant = badgeVariant
        self.showsProgress = showsProgress
        self.actionTitle = actionTitle
        self.actionEnabled = actionEnabled
        self.actionAccessibilityID = actionAccessibilityID
        self.action = action
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    var body: some View {
        let palette = style.palette

        VStack(spacing: 12) {
            if showsProgress {
                if style.accessibility.reduceMotion {
                    Image(systemName: "ellipsis.circle")
                        .font(
                            .system(
                                size: (26.0 * min(style.typography.dynamicTypeScale, 1.4)).rounded(),
                                weight: .medium
                            )
                        )
                        .foregroundStyle(palette.accent.color)
                        .accessibilityHidden(true)
                } else {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(palette.accent.color)
                }
            } else {
                Image(systemName: symbolName)
                    .font(
                        .system(
                            size: (26.0 * min(style.typography.dynamicTypeScale, 1.4)).rounded(),
                            weight: .medium
                        )
                    )
                    .foregroundStyle(palette.textMuted.color)
                    .accessibilityHidden(true)
            }

            if let badgeText {
                ReaderStatusBadge(badgeText, variant: badgeVariant)
            }

            Text(title)
                .font(style.typography.uiTitleFont)
                .foregroundStyle(palette.text.color)
                .multilineTextAlignment(.center)

            Text(message)
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.textMuted.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(ReaderButtonStyle(variant: .primary))
                    .disabled(!actionEnabled)
                    .accessibilityIdentifier(actionAccessibilityID ?? "")
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.color)
        .accessibilityElement(children: action == nil ? .combine : .contain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
