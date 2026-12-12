import AppKit
import ReaderCore
import ReaderDesign
import SwiftUI
import Testing

@Suite("ReaderDesign Themes, Contrast, Typography & Accessibility")
struct ReaderDesignTests {
    @Test("Obsidian Dark, Light, and Sepia palettes match desktop/theme.cpp hex definitions")
    func canonicalThemeHexParity() {
        let dark = ReaderTheme.dark.palette()
        #expect(dark.displayName == "Obsidian Dark")
        #expect(dark.colorScheme == .dark)
        #expect(dark.background.hexString == "#0E1617")
        #expect(dark.surface.hexString == "#172223")
        #expect(dark.surfaceAlt.hexString == "#223031")
        #expect(dark.border.hexString == "#354446")
        #expect(dark.text.hexString == "#F8FAFC")
        #expect(dark.textMuted.hexString == "#A8B9BB")
        #expect(dark.accent.hexString == "#85E5CA")
        #expect(dark.accentHover.hexString == "#A7F6DC")
        #expect(dark.accentForeground.hexString == "#0E1617")
        #expect(dark.playbackAccent.hexString == "#85E5CA")
        #expect(dark.highlightBackground.hexString == "#224840")
        #expect(dark.highlightForeground.hexString == "#F8FAFC")
        #expect(dark.readerBackground.hexString == "#0E1617")
        #expect(dark.readerForeground.hexString == "#F8FAFC")
        #expect(dark.badgeOKBackground.hexString == "#204039")
        #expect(dark.badgeOKForeground.hexString == "#A7F6DC")
        #expect(dark.badgeWarningBackground.hexString == "#3C2A12")
        #expect(dark.badgeWarningForeground.hexString == "#FCD34D")

        let light = ReaderTheme.light.palette()
        #expect(light.displayName == "Light")
        #expect(light.colorScheme == .light)
        #expect(light.background.hexString == "#F5F6F1")
        #expect(light.readerBackground.hexString == "#FFFFFF")
        #expect(light.readerForeground.hexString == "#1E293B")
        #expect(light.accent.hexString == "#086853")
        #expect(light.highlightBackground.hexString == "#CBEFDE")
        #expect(light.highlightForeground.hexString == "#103F35")

        let sepia = ReaderTheme.sepia.palette()
        #expect(sepia.displayName == "Sepia")
        #expect(sepia.colorScheme == .light)
        #expect(sepia.background.hexString == "#EDE3D1")
        #expect(sepia.readerBackground.hexString == "#FAF4E8")
        #expect(sepia.readerForeground.hexString == "#34281C")
        #expect(sepia.accent.hexString == "#A35229")
        #expect(sepia.highlightBackground.hexString == "#F1D29B")
        #expect(sepia.highlightForeground.hexString == "#261A0E")
    }

    @Test("All themes satisfy WCAG contrast targets and increased contrast boosts separation")
    func contrastAndIncreasedContrastAdaptation() {
        for theme in ReaderTheme.allCases {
            let standard = theme.palette(contrast: .standard)
            let high = theme.palette(contrast: .increased)

            // Standard reader text & highlight meet WCAG AAA (>= 7:1)
            #expect(standard.readerForeground.contrastRatio(against: standard.readerBackground) >= 7.0)
            #expect(standard.highlightForeground.contrastRatio(against: standard.highlightBackground) >= 7.0)
            #expect(standard.accentForeground.contrastRatio(against: standard.accent) >= 4.5)

            // Increased contrast improves or maintains high text, muted, and border separation
            let stdReaderContrast = standard.readerForeground.contrastRatio(against: standard.readerBackground)
            let highReaderContrast = high.readerForeground.contrastRatio(against: high.readerBackground)
            #expect(highReaderContrast >= stdReaderContrast)
            #expect(highReaderContrast >= 12.0)

            let stdMutedContrast = standard.textMuted.contrastRatio(against: standard.readerBackground)
            let highMutedContrast = high.textMuted.contrastRatio(against: high.readerBackground)
            #expect(highMutedContrast > stdMutedContrast)
            #expect(highMutedContrast >= 7.0)

            let stdBorderContrast = standard.border.contrastRatio(against: standard.surface)
            let highBorderContrast = high.border.contrastRatio(against: high.surface)
            #expect(highBorderContrast > stdBorderContrast)
        }
    }

    @Test("Typography steps font size in 2-point increments clamped to 11...32")
    func fontSizeSteppingAndClamping() {
        #expect(ReaderTypography.minimumFontSize == 11)
        #expect(ReaderTypography.maximumFontSize == 32)
        #expect(ReaderTypography.defaultFontSize == 16)
        #expect(ReaderTypography.fontSizeStep == 2)

        #expect(ReaderTypography.increasedFontSize(from: 16) == 18)
        #expect(ReaderTypography.decreasedFontSize(from: 16) == 14)

        // Clamping at bounds
        #expect(ReaderTypography.decreasedFontSize(from: 12) == 11)
        #expect(ReaderTypography.decreasedFontSize(from: 11) == 11)
        #expect(!ReaderTypography.canDecreaseFontSize(from: 11))
        #expect(ReaderTypography.canDecreaseFontSize(from: 12))

        #expect(ReaderTypography.increasedFontSize(from: 31) == 32)
        #expect(ReaderTypography.increasedFontSize(from: 32) == 32)
        #expect(!ReaderTypography.canIncreaseFontSize(from: 32))
        #expect(ReaderTypography.canIncreaseFontSize(from: 30))

        // Out-of-bounds clamping
        #expect(ReaderTypography.clampedFontSize(4) == 11)
        #expect(ReaderTypography.clampedFontSize(99) == 32)
        #expect(ReaderTypography.steppedFontSize(from: 16, deltaSteps: 3) == 22)
        #expect(ReaderTypography.steppedFontSize(from: 16, deltaSteps: -10) == 11)
    }

    @Test("Typography scales with Dynamic Type, heading levels 1...6, and Bold Text legibility")
    func dynamicTypeHeadingScalesAndLegibility() {
        let base = ReaderTypography(baseFontSize: 16, dynamicTypeSize: .large, legibilityWeight: nil)
        #expect(base.bodyPointSize == 16)

        // Heading hierarchy strictly descends from H1 to H6
        let sizes = (1...6).map { base.headingPointSize(level: $0) }
        for index in 0..<(sizes.count - 1) {
            #expect(sizes[index] > sizes[index + 1])
        }
        #expect(base.headingPointSize(level: 0) == base.headingPointSize(level: 1))
        #expect(base.headingPointSize(level: 9) == base.headingPointSize(level: 6))

        // Dynamic Type scaling
        let small = ReaderTypography(baseFontSize: 16, dynamicTypeSize: .xSmall)
        let large = ReaderTypography(baseFontSize: 16, dynamicTypeSize: .large)
        let extraLarge = ReaderTypography(baseFontSize: 16, dynamicTypeSize: .xxLarge)
        let accessibility3 = ReaderTypography(baseFontSize: 16, dynamicTypeSize: .accessibility3)
        #expect(small.bodyPointSize < large.bodyPointSize)
        #expect(large.bodyPointSize < extraLarge.bodyPointSize)
        #expect(extraLarge.bodyPointSize < accessibility3.bodyPointSize)

        // Bold text legibility preference elevates regular reader NSFont to bold traits
        let boldTypo = ReaderTypography(baseFontSize: 16, dynamicTypeSize: .large, legibilityWeight: .bold)
        let boldFont = boldTypo.readerNSFont(size: 16, bold: false, italic: false)
        let traits = NSFontManager.shared.traits(of: boldFont)
        #expect(traits.contains(.boldFontMask))
    }

    @Test("Accessibility preferences govern Reduce Motion, non-color cues, and border emphasis")
    func accessibilityPreferencesBehavior() {
        let standard = ReaderAccessibilityPreferences.standard
        #expect(!standard.reduceMotion)
        #expect(standard.scrollAnimationDuration > 0)
        #expect(standard.transitionAnimation != nil)
        #expect(!standard.highlightUsesThickUnderline)
        #expect(!standard.prefersEmphasizedBorders)

        let reduced = ReaderAccessibilityPreferences(
            contrast: .increased,
            reduceMotion: true,
            differentiateWithoutColor: true,
            dynamicTypeSize: .accessibility2,
            legibilityWeight: .bold
        )
        #expect(reduced.scrollAnimationDuration == 0)
        #expect(reduced.transitionAnimation == nil)
        #expect(reduced.highlightUsesThickUnderline)
        #expect(reduced.prefersEmphasizedBorders)

        let style = ReaderThemeStyle(theme: .dark, fontSize: 18, accessibility: reduced)
        #expect(style.borderWidth == style.metrics.emphasizedBorderWidth)
        #expect(style.palette.contrast == .increased)

        // Non-color cues for status badges
        let symbols = Set(ReaderBadgeVariant.allCases.map(\.defaultSymbolName))
        #expect(symbols.count == ReaderBadgeVariant.allCases.count)
    }

    @Test("Standalone default style adapts to live accessibility while deliberately injected styles are preserved")
    func standaloneDefaultAdaptationVsInjectedStylePreservation() {
        let liveAccessibility = ReaderAccessibilityPreferences(
            contrast: .increased,
            reduceMotion: true,
            differentiateWithoutColor: true,
            dynamicTypeSize: .accessibility2,
            legibilityWeight: .bold
        )

        // Standalone default (no injected style) adapts to all live accessibility preferences
        let standalone = ReaderThemeStyle.resolved(
            injected: nil,
            liveAccessibility: liveAccessibility
        )
        #expect(standalone.theme == ReaderThemeStyle.default.theme)
        #expect(standalone.typography.baseFontSize == ReaderTypography.defaultFontSize)
        #expect(standalone.accessibility == liveAccessibility)
        #expect(standalone.palette.contrast == .increased)
        #expect(standalone.typography.isBoldTextEnabled)
        #expect(standalone.typography.bodyPointSize > CGFloat(ReaderTypography.defaultFontSize))
        #expect(standalone.accessibility.scrollAnimationDuration == 0)

        // Standalone with theme/font overrides still adapts to live accessibility
        let standaloneOverride = ReaderThemeStyle.resolved(
            injected: nil,
            themeOverride: .sepia,
            fontSizeOverride: 20,
            liveAccessibility: liveAccessibility
        )
        #expect(standaloneOverride.theme == .sepia)
        #expect(standaloneOverride.typography.baseFontSize == 20)
        #expect(standaloneOverride.accessibility == liveAccessibility)
        #expect(standaloneOverride.palette.contrast == .increased)

        // Deliberately injected .default style is preserved verbatim even when live accessibility differs
        let injectedDefault = ReaderThemeStyle.resolved(
            injected: .default,
            liveAccessibility: liveAccessibility
        )
        #expect(injectedDefault == .default)
        #expect(injectedDefault.palette.contrast == .standard)
        #expect(!injectedDefault.typography.isBoldTextEnabled)
        #expect(!injectedDefault.accessibility.reduceMotion)

        // Deliberately injected custom style with theme override keeps injected accessibility & metrics
        let customAccessibility = ReaderAccessibilityPreferences(
            contrast: .standard,
            reduceMotion: true,
            differentiateWithoutColor: false,
            dynamicTypeSize: .medium,
            legibilityWeight: nil
        )
        let injectedCustom = ReaderThemeStyle(
            theme: .light,
            fontSize: 18,
            accessibility: customAccessibility
        )
        let injectedWithOverride = ReaderThemeStyle.resolved(
            injected: injectedCustom,
            themeOverride: .sepia,
            liveAccessibility: liveAccessibility
        )
        #expect(injectedWithOverride.theme == .sepia)
        #expect(injectedWithOverride.typography.baseFontSize == 18)
        #expect(injectedWithOverride.accessibility == customAccessibility)

        // EnvironmentValues distinguishes unset standalone default from explicit .default injection
        var env = EnvironmentValues()
        #expect(env.explicitReaderThemeStyle == nil)
        #expect(env.readerThemeStyle == .default)
        env.readerThemeStyle = .default
        #expect(env.explicitReaderThemeStyle == .default)
    }
}
