import ReaderCore
import ReaderDesign
import SwiftUI

/// Resolves the effective ``ReaderThemeStyle`` for library views, preserving explicitly injected
/// styles while adapting standalone views to live macOS accessibility preferences.
@propertyWrapper
struct ResolvedLibraryThemeStyle: DynamicProperty {
    let themeOverride: ReaderTheme?

    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    init(themeOverride: ReaderTheme? = nil) {
        self.themeOverride = themeOverride
    }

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
            themeOverride: themeOverride,
            liveAccessibility: liveAccessibility
        )
    }
}
