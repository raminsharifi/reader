import ReaderCore
import ReaderDesign
import SwiftUI

/// Resolves the effective ``ReaderThemeStyle`` for speech and export surfaces.
///
/// Preserves deliberately injected styles from `.readerThemeStyle(_:)` or `.readerTheme(_:fontSize:)`,
/// and when presented standalone (for example inside a macOS sheet window), resolves the user's
/// active theme and font size combined with live macOS accessibility preferences.
@propertyWrapper
struct ResolvedSpeechThemeStyle: DynamicProperty {
    let fallbackTheme: ReaderTheme?
    let fallbackFontSize: Int?

    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    init(fallbackTheme: ReaderTheme? = nil, fallbackFontSize: Int? = nil) {
        self.fallbackTheme = fallbackTheme
        self.fallbackFontSize = fallbackFontSize
    }

    var wrappedValue: ReaderThemeStyle {
        if let injectedStyle {
            return injectedStyle
        }
        let liveAccessibility = ReaderAccessibilityPreferences(
            contrast: ReaderContrastMode(colorSchemeContrast),
            reduceMotion: reduceMotion,
            differentiateWithoutColor: differentiateWithoutColor,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        return ReaderThemeStyle.resolved(
            injected: nil,
            themeOverride: fallbackTheme,
            fontSizeOverride: fallbackFontSize,
            liveAccessibility: liveAccessibility
        )
    }
}

/// Responsive layout tier for speech settings and export sheets based on width and Dynamic Type.
public enum SpeechLayoutTier: String, Hashable, Sendable, CaseIterable {
    case regular
    case compact

    public static let compactWidthThreshold: CGFloat = 520

    public static func resolve(
        width: CGFloat,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> SpeechLayoutTier {
        if dynamicTypeSize.isAccessibilitySize {
            return .compact
        }
        let effectiveWidth = (width.isFinite && width > 0) ? width : compactWidthThreshold
        let scale = ReaderTypography.dynamicTypeMultiplier(for: dynamicTypeSize)
        return effectiveWidth < compactWidthThreshold * max(scale, 1.0) ? .compact : .regular
    }
}

/// Non-intrusive width observer used to adapt sheet rows without forcing vertical growth.
struct SpeechContainerWidthObserver: ViewModifier {
    @Binding var width: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            update(proxy.size.width)
                        }
                        .onChange(of: proxy.size.width) { _, newValue in
                            update(newValue)
                        }
                }
            )
    }

    private func update(_ candidate: CGFloat) {
        guard candidate.isFinite, candidate > 0, abs(candidate - width) > 0.5 else {
            return
        }
        width = candidate
    }
}

extension View {
    func observeSpeechContainerWidth(_ width: Binding<CGFloat>) -> some View {
        modifier(SpeechContainerWidthObserver(width: width))
    }
}

/// Themed text field container ensuring readable surface contrast and accessible border width
/// across Obsidian Dark, Light, and Sepia themes including Increased Contrast.
struct SpeechInputFieldModifier: ViewModifier {
    let style: ReaderThemeStyle
    let isInvalid: Bool

    func body(content: Content) -> some View {
        let borderColor = isInvalid ? style.palette.badgeWarningForeground : style.palette.border
        content
            .textFieldStyle(.plain)
            .font(style.typography.uiBodyFont)
            .foregroundStyle(style.palette.text.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                    .fill(style.palette.surfaceAlt.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                    .strokeBorder(borderColor.color, lineWidth: isInvalid ? style.metrics.emphasizedBorderWidth : style.borderWidth)
            )
    }
}

extension View {
    func speechInputFieldStyle(_ style: ReaderThemeStyle, isInvalid: Bool = false) -> some View {
        modifier(SpeechInputFieldModifier(style: style, isInvalid: isInvalid))
    }
}
