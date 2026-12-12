import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Resolves the effective ``ReaderThemeStyle`` for `ReaderSidebarUI` views.
///
/// Preserves deliberately injected styles from `.readerThemeStyle(_:)` or `.readerTheme(_:fontSize:)`,
/// and otherwise derives the theme and font size from ``PreferencesModel`` combined with live macOS
/// accessibility preferences (Increased Contrast, Reduce Motion, Differentiate Without Color,
/// Dynamic Type, and Bold Text).
@MainActor
@propertyWrapper
struct ResolvedSidebarThemeStyle: DynamicProperty {
    let preferences: PreferencesModel

    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    init(preferences: PreferencesModel) {
        self.preferences = preferences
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
        return ReaderThemeStyle(
            theme: preferences.theme,
            fontSize: preferences.fontSize,
            accessibility: liveAccessibility
        )
    }
}

extension View {
    /// Applies `style` into the environment and optionally sets `.preferredColorScheme`
    /// when a sidebar or welcome view is presented standalone outside an app shell.
    @ViewBuilder
    func applySidebarTheme(
        _ style: ReaderThemeStyle,
        applyPreferredColorScheme: Bool
    ) -> some View {
        if applyPreferredColorScheme {
            self
                .readerThemeStyle(style)
                .preferredColorScheme(style.palette.colorScheme)
        } else {
            self
                .readerThemeStyle(style)
        }
    }
}
