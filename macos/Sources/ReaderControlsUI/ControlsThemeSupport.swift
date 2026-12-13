import ReaderCore
import ReaderDesign
import SwiftUI

/// Resolves the effective ``ReaderThemeStyle`` for controls, preserving deliberately injected
/// styles while adapting standalone controls to live macOS accessibility preferences.
@propertyWrapper
struct ResolvedControlsThemeStyle: DynamicProperty {
    let themeOverride: ReaderTheme?
    let fontSizeOverride: Int?

    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    init(themeOverride: ReaderTheme? = nil, fontSizeOverride: Int? = nil) {
        self.themeOverride = themeOverride
        self.fontSizeOverride = fontSizeOverride
    }

    var wrappedValue: ReaderThemeStyle {
        let liveAccessibility = ReaderAccessibilityPreferences(
            contrast: ReaderContrastMode(colorSchemeContrast),
            reduceMotion: reduceMotion,
            differentiateWithoutColor: differentiateWithoutColor,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        return Self.resolve(
            injected: injectedStyle,
            themeOverride: themeOverride,
            fontSizeOverride: fontSizeOverride,
            liveAccessibility: liveAccessibility
        )
    }

    static func resolve(
        injected: ReaderThemeStyle?,
        themeOverride: ReaderTheme? = nil,
        fontSizeOverride: Int? = nil,
        liveAccessibility: ReaderAccessibilityPreferences
    ) -> ReaderThemeStyle {
        // An explicit theme can outlive a change to the system motion preference.
        let base = ReaderThemeStyle.resolved(
            injected: injected,
            themeOverride: themeOverride,
            fontSizeOverride: fontSizeOverride,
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
            theme: base.theme,
            fontSize: base.typography.baseFontSize,
            accessibility: accessibility,
            metrics: base.metrics
        )
    }
}

/// Responsive layout tier for playback and appearance control bars based on available width
/// and active Dynamic Type size.
public enum ControlsLayoutTier: String, Hashable, Sendable, CaseIterable {
    /// Wide desktop bar with inline primary transport and utility controls.
    case regular
    /// Medium width that groups secondary audio controls neatly onto a second row.
    case compact
    /// Narrow width or large accessibility Dynamic Type that stacks controls without clipping.
    case narrow

    /// Threshold below which regular layout collapses to compact (points).
    public static let compactWidthThreshold: CGFloat = 820
    /// Threshold below which compact layout collapses to narrow (points).
    public static let narrowWidthThreshold: CGFloat = 540

    /// Resolves the appropriate responsive tier for a container width and Dynamic Type size.
    public static func resolve(
        width: CGFloat,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> ControlsLayoutTier {
        let effectiveWidth: CGFloat
        if width.isFinite && width > 0 {
            effectiveWidth = width
        } else {
            effectiveWidth = compactWidthThreshold
        }

        if dynamicTypeSize.isAccessibilitySize {
            return .narrow
        }

        let scaleFactor = ReaderTypography.dynamicTypeMultiplier(for: dynamicTypeSize)
        let scaledNarrowThreshold = narrowWidthThreshold * max(scaleFactor, 1.0)
        let scaledCompactThreshold = compactWidthThreshold * max(scaleFactor, 1.0)

        if effectiveWidth < scaledNarrowThreshold {
            return .narrow
        }
        if effectiveWidth < scaledCompactThreshold {
            return .compact
        }
        return .regular
    }
}

/// Explicit layout mode option allowing callers to use responsive adaptation or force a layout tier.
public enum ControlsLayoutMode: Hashable, Sendable {
    case adaptive
    case fixed(ControlsLayoutTier)

    func resolvedTier(
        availableWidth: CGFloat,
        dynamicTypeSize: DynamicTypeSize
    ) -> ControlsLayoutTier {
        switch self {
        case .adaptive:
            ControlsLayoutTier.resolve(width: availableWidth, dynamicTypeSize: dynamicTypeSize)
        case let .fixed(tier):
            tier
        }
    }
}

/// Non-intrusive width observer that reports horizontal layout width without forcing vertical expansion.
struct ContainerWidthObserver: ViewModifier {
    @Binding var width: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            updateWidth(proxy.size.width)
                        }
                        .onChange(of: proxy.size.width) { _, newWidth in
                            updateWidth(newWidth)
                        }
                }
            )
    }

    private func updateWidth(_ candidate: CGFloat) {
        guard candidate.isFinite, candidate > 0, abs(candidate - width) > 0.5 else {
            return
        }
        width = candidate
    }
}

extension View {
    func observeContainerWidth(_ width: Binding<CGFloat>) -> some View {
        modifier(ContainerWidthObserver(width: width))
    }

    @ViewBuilder
    func accessibilityAdjustableActionIfEnabled(
        _ isEnabled: Bool,
        _ handler: @escaping (AccessibilityAdjustmentDirection) -> Void
    ) -> some View {
        if isEnabled {
            self.accessibilityAdjustableAction(handler)
        } else {
            self
        }
    }
}
