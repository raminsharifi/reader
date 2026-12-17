import ReaderCore
import SwiftUI

/// Structural spacing, radius, and reading-surface layout metrics matching `reader.qss` and `reader_view.cpp`.
public struct ReaderMetrics: Hashable, Sendable {
    public let readerHorizontalInset: CGFloat
    public let readerVerticalInset: CGFloat
    public let surfaceCornerRadius: CGFloat
    public let cardCornerRadius: CGFloat
    public let controlCornerRadius: CGFloat
    public let pillCornerRadius: CGFloat
    public let standardBorderWidth: CGFloat
    public let emphasizedBorderWidth: CGFloat
    public let highlightGutterIndicatorWidth: CGFloat

    public static let `default` = ReaderMetrics(
        readerHorizontalInset: 36,
        readerVerticalInset: 24,
        surfaceCornerRadius: 8,
        cardCornerRadius: 10,
        controlCornerRadius: 9,
        pillCornerRadius: 10,
        standardBorderWidth: 1,
        emphasizedBorderWidth: 1.5,
        highlightGutterIndicatorWidth: 3.5
    )

    public init(
        readerHorizontalInset: CGFloat,
        readerVerticalInset: CGFloat,
        surfaceCornerRadius: CGFloat,
        cardCornerRadius: CGFloat,
        controlCornerRadius: CGFloat,
        pillCornerRadius: CGFloat,
        standardBorderWidth: CGFloat,
        emphasizedBorderWidth: CGFloat,
        highlightGutterIndicatorWidth: CGFloat
    ) {
        self.readerHorizontalInset = readerHorizontalInset
        self.readerVerticalInset = readerVerticalInset
        self.surfaceCornerRadius = surfaceCornerRadius
        self.cardCornerRadius = cardCornerRadius
        self.controlCornerRadius = controlCornerRadius
        self.pillCornerRadius = pillCornerRadius
        self.standardBorderWidth = standardBorderWidth
        self.emphasizedBorderWidth = emphasizedBorderWidth
        self.highlightGutterIndicatorWidth = highlightGutterIndicatorWidth
    }

    public func borderWidth(for accessibility: ReaderAccessibilityPreferences) -> CGFloat {
        accessibility.prefersEmphasizedBorders ? emphasizedBorderWidth : standardBorderWidth
    }
}

/// Complete resolved design configuration passed through SwiftUI `EnvironmentValues` and reading views.
public struct ReaderThemeStyle: Hashable, Sendable {
    public let theme: ReaderTheme
    public let palette: ReaderColorPalette
    public let typography: ReaderTypography
    public let accessibility: ReaderAccessibilityPreferences
    public let metrics: ReaderMetrics

    public static let `default` = ReaderThemeStyle(
        theme: .light,
        fontSize: ReaderTypography.defaultFontSize,
        accessibility: .standard
    )

    public init(
        theme: ReaderTheme,
        fontSize: Int = ReaderTypography.defaultFontSize,
        accessibility: ReaderAccessibilityPreferences = .standard,
        metrics: ReaderMetrics = .default
    ) {
        self.theme = theme
        self.palette = ReaderColorPalette.palette(for: theme, contrast: accessibility.contrast)
        self.typography = ReaderTypography(
            baseFontSize: fontSize,
            dynamicTypeSize: accessibility.dynamicTypeSize,
            legibilityWeight: accessibility.legibilityWeight
        )
        self.accessibility = accessibility
        self.metrics = metrics
    }

    public var borderWidth: CGFloat {
        metrics.borderWidth(for: accessibility)
    }

    public func withFontSize(_ fontSize: Int) -> ReaderThemeStyle {
        ReaderThemeStyle(
            theme: theme,
            fontSize: fontSize,
            accessibility: accessibility,
            metrics: metrics
        )
    }

    public func withTheme(_ theme: ReaderTheme) -> ReaderThemeStyle {
        ReaderThemeStyle(
            theme: theme,
            fontSize: typography.baseFontSize,
            accessibility: accessibility,
            metrics: metrics
        )
    }

    /// Resolves the effective style for a reading view or component.
    ///
    /// - When `injected` is non-nil (from `.readerThemeStyle(_:)` or `.readerTheme(_:fontSize:)`),
    ///   the deliberately injected style is preserved (applying `themeOverride` / `fontSizeOverride`
    ///   only when provided while retaining the injected accessibility and metrics).
    /// - When `injected` is `nil` (standalone default), adapts the default theme and font size to
    ///   `liveAccessibility` (Dynamic Type, Increased Contrast, Bold Text, Reduce Motion, and
    ///   Differentiate Without Color).
    public static func resolved(
        injected: ReaderThemeStyle?,
        themeOverride: ReaderTheme? = nil,
        fontSizeOverride: Int? = nil,
        liveAccessibility: ReaderAccessibilityPreferences
    ) -> ReaderThemeStyle {
        if let injected {
            guard themeOverride != nil || fontSizeOverride != nil else {
                return injected
            }
            return ReaderThemeStyle(
                theme: themeOverride ?? injected.theme,
                fontSize: fontSizeOverride ?? injected.typography.baseFontSize,
                accessibility: injected.accessibility,
                metrics: injected.metrics
            )
        }
        return ReaderThemeStyle(
            theme: themeOverride ?? ReaderThemeStyle.default.theme,
            fontSize: fontSizeOverride ?? ReaderThemeStyle.default.typography.baseFontSize,
            accessibility: liveAccessibility,
            metrics: ReaderThemeStyle.default.metrics
        )
    }
}

private struct ReaderThemeStyleStorageKey: EnvironmentKey {
    static let defaultValue: ReaderThemeStyle? = nil
}

public extension EnvironmentValues {
    /// Active resolved ``ReaderThemeStyle`` for the view hierarchy.
    ///
    /// Returns ``ReaderThemeStyle/default`` when no ancestor has injected a style.
    /// Views that adapt standalone defaults to live accessibility preferences while preserving
    /// deliberately injected styles can inspect ``explicitReaderThemeStyle``.
    var readerThemeStyle: ReaderThemeStyle {
        get { self[ReaderThemeStyleStorageKey.self] ?? .default }
        set { self[ReaderThemeStyleStorageKey.self] = newValue }
    }

    /// The deliberately injected ``ReaderThemeStyle``, or `nil` when no ancestor injected one.
    var explicitReaderThemeStyle: ReaderThemeStyle? {
        self[ReaderThemeStyleStorageKey.self]
    }
}

/// Internal helper used by standalone `ReaderDesign` components so they adapt to live system
/// accessibility preferences when no style was explicitly injected, while preserving injected styles.
@propertyWrapper
struct ResolvedReaderThemeStyle: DynamicProperty {
    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    var wrappedValue: ReaderThemeStyle {
        let liveAccessibility = ReaderAccessibilityPreferences(
            contrast: ReaderContrastMode(colorSchemeContrast),
            reduceMotion: reduceMotion,
            differentiateWithoutColor: differentiateWithoutColor,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        return ReaderThemeStyle.resolved(
            injected: injectedStyle,
            liveAccessibility: liveAccessibility
        )
    }
}

private struct AdaptiveReaderThemeModifier: ViewModifier {
    let theme: ReaderTheme
    let fontSize: Int
    let applyPreferredColorScheme: Bool

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    func body(content: Content) -> some View {
        let accessibility = ReaderAccessibilityPreferences(
            contrast: ReaderContrastMode(colorSchemeContrast),
            reduceMotion: reduceMotion,
            differentiateWithoutColor: differentiateWithoutColor,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        let style = ReaderThemeStyle(
            theme: theme,
            fontSize: fontSize,
            accessibility: accessibility
        )

        if applyPreferredColorScheme {
            content
                .environment(\.readerThemeStyle, style)
                .preferredColorScheme(style.palette.colorScheme)
        } else {
            content
                .environment(\.readerThemeStyle, style)
        }
    }
}

public extension View {
    /// Injects an explicit ``ReaderThemeStyle`` directly into the SwiftUI environment.
    func readerThemeStyle(_ style: ReaderThemeStyle) -> some View {
        environment(\.readerThemeStyle, style)
    }

    /// Resolves and injects an adaptive ``ReaderThemeStyle`` that responds to Dynamic Type,
    /// Increased Contrast, Reduce Motion, Differentiate Without Color, and Bold Text.
    func readerTheme(
        _ theme: ReaderTheme,
        fontSize: Int = ReaderTypography.defaultFontSize,
        applyPreferredColorScheme: Bool = false
    ) -> some View {
        modifier(
            AdaptiveReaderThemeModifier(
                theme: theme,
                fontSize: fontSize,
                applyPreferredColorScheme: applyPreferredColorScheme
            )
        )
    }
}
