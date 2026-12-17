import AppKit
import ReaderCore
import ReaderDesign
import SwiftUI
import Testing

@Suite("ReaderDesign Themes, Contrast, Typography & Accessibility")
struct ReaderDesignTests {
    @Test("All 8 art-directed creative palettes expose expected display names, color schemes, and multi-tone graphic tokens")
    func canonicalThemeHexParity() {
        #expect(ReaderTheme.allCases.count == 8)

        let dark = ReaderTheme.dark.palette()
        #expect(dark.displayName == "Obsidian Emerald")
        #expect(dark.colorScheme == .dark)
        #expect(dark.background.hexString == "#0B1214")
        #expect(dark.readerBackground.hexString == "#0B1214")
        #expect(dark.accent.hexString == "#6EE7B7")
        #expect(dark.accentSecondary.hexString == "#2DD4BF")
        #expect(dark.playbackAccent.hexString == "#6EE7B7")

        let abyss = ReaderTheme.abyss.palette()
        #expect(abyss.displayName == "Bioluminescent Abyss")
        #expect(abyss.colorScheme == .dark)
        #expect(abyss.background.hexString == "#060A17")
        #expect(abyss.accent.hexString == "#00E5FF")
        #expect(abyss.accentSecondary.hexString == "#A855F7")

        let solaris = ReaderTheme.solaris.palette()
        #expect(solaris.displayName == "Solaris Sunset")
        #expect(solaris.colorScheme == .dark)
        #expect(solaris.background.hexString == "#190C14")
        #expect(solaris.accent.hexString == "#FF6B4A")
        #expect(solaris.accentSecondary.hexString == "#F472B6")
        #expect(solaris.auroraTertiary.hexString == "#FBBF24")
        #expect(solaris.readerForeground.hexString == "#FFF6F0")

        let sakura = ReaderTheme.sakura.palette()
        #expect(sakura.displayName == "Cyber-Sakura Dusk")
        #expect(sakura.colorScheme == .dark)
        #expect(sakura.background.hexString == "#110E22")
        #expect(sakura.accent.hexString == "#FF4D8D")
        #expect(sakura.accentSecondary.hexString == "#38BDF8")
        #expect(sakura.auroraTertiary.hexString == "#C084FC")
        #expect(sakura.readerForeground.hexString == "#FDF4FF")

        let matcha = ReaderTheme.matcha.palette()
        #expect(matcha.displayName == "Kyoto Moss & Gold")
        #expect(matcha.colorScheme == .dark)
        #expect(matcha.background.hexString == "#0C1712")
        #expect(matcha.accent.hexString == "#52D68A")
        #expect(matcha.accentSecondary.hexString == "#F4C95D")
        #expect(matcha.readerForeground.hexString == "#F4FAF5")

        let nordic = ReaderTheme.nordic.palette()
        #expect(nordic.displayName == "Nordic Glacier")
        #expect(nordic.colorScheme == .light)
        #expect(nordic.background.hexString == "#ECF3F9")
        #expect(nordic.auroraPrimary.hexString == "#0284C7")
        #expect(nordic.accentSecondary.hexString == "#0D9488")
        #expect(nordic.readerForeground.hexString == "#0F1D2D")

        let sepia = ReaderTheme.sepia.palette()
        #expect(sepia.displayName == "Illuminated Vellum")
        #expect(sepia.colorScheme == .light)
        #expect(sepia.readerBackground.hexString == "#F4EAD5")
        #expect(sepia.readerForeground.hexString == "#241A10")
        #expect(sepia.accent.hexString == "#9A4409")
        #expect(sepia.auroraPrimary.hexString == "#D97706")

        let light = ReaderTheme.light.palette()
        #expect(light.displayName == "Warm Editorial")
        #expect(light.colorScheme == .light)
        #expect(light.background.hexString == "#FAF6F0")
        #expect(light.surface.hexString == "#E8D8C8")
        #expect(light.primary.hexString == "#805747")
        #expect(light.progressAccent.hexString == "#C17C60")
        #expect(light.text.hexString == "#282321")
        #expect(light.readerBackground == light.background)
        #expect(light.readerForeground == light.text)
        #expect(light.accent.hexString == "#785040")
        #expect(light.accentSecondary.hexString == "#694234")
        #expect(light.accentForeground.contrastRatio(against: light.primary) >= 4.5)
    }

    @Test("All 8 themes satisfy strict WCAG AA/AAA contrast targets across standard and increased contrast modes")
    func contrastAndIncreasedContrastAdaptation() {
        for theme in ReaderTheme.allCases {
            let standard = theme.palette(contrast: .standard)
            let high = theme.palette(contrast: .increased)

            for palette in [standard, high] {
                // Core text & reading prose meet WCAG AAA (>= 7:1)
                #expect(
                    palette.readerForeground.contrastRatio(against: palette.readerBackground) >= 7.0,
                    "readerForeground vs readerBackground failed AAA for \(theme)/\(palette.contrast)"
                )
                #expect(
                    palette.highlightForeground.contrastRatio(against: palette.highlightBackground) >= 7.0,
                    "highlightForeground vs highlightBackground failed AAA for \(theme)/\(palette.contrast)"
                )
                #expect(
                    palette.text.contrastRatio(against: palette.background) >= 7.0,
                    "text vs background failed AAA for \(theme)/\(palette.contrast)"
                )
                #expect(
                    palette.text.contrastRatio(against: palette.surface) >= 7.0,
                    "text vs surface failed AAA for \(theme)/\(palette.contrast)"
                )
                #expect(
                    palette.text.contrastRatio(against: palette.surfaceAlt) >= 4.5,
                    "text vs surfaceAlt failed AA for \(theme)/\(palette.contrast)"
                )

                // Interactive accents & status badges meet WCAG AA (>= 4.5:1)
                #expect(
                    palette.accentForeground.contrastRatio(against: palette.accent) >= 4.5,
                    "accentForeground vs accent failed AA for \(theme)/\(palette.contrast)"
                )
                #expect(
                    palette.accentForeground.contrastRatio(against: palette.accentHover) >= 4.5,
                    "accentForeground vs accentHover failed AA for \(theme)/\(palette.contrast)"
                )
                #expect(
                    palette.badgeOKForeground.contrastRatio(against: palette.badgeOKBackground) >= 4.5,
                    "badgeOK failed AA for \(theme)/\(palette.contrast)"
                )
                #expect(
                    palette.badgeWarningForeground.contrastRatio(against: palette.badgeWarningBackground) >= 4.5,
                    "badgeWarning failed AA for \(theme)/\(palette.contrast)"
                )

                // Foil accent & CUDA topology active badge tokens meet strict >= 4.6:1 AA contrast
                // across background, surface, surfaceAlt, and readerBackground on all 16 palettes
                for (surfaceName, bg) in [
                    ("background", palette.background),
                    ("surface", palette.surface),
                    ("surfaceAlt", palette.surfaceAlt),
                    ("readerBackground", palette.readerBackground),
                ] {
                    #expect(
                        palette.foilAccent.contrastRatio(against: bg) >= 4.6,
                        "foilAccent vs \(surfaceName) failed >= 4.6 AA for \(theme)/\(palette.contrast)"
                    )
                }

                // Playback accent meets strict >= 4.6:1 AA contrast against highlightBackground,
                // surface, background, and readerBackground (e.g. Bookmark 'Current' badge & indicators)
                for (surfaceName, bg) in [
                    ("highlightBackground", palette.highlightBackground),
                    ("surface", palette.surface),
                    ("background", palette.background),
                    ("readerBackground", palette.readerBackground),
                ] {
                    #expect(
                        palette.playbackAccent.contrastRatio(against: bg) >= 4.6,
                        "playbackAccent vs \(surfaceName) failed >= 4.6 AA for \(theme)/\(palette.contrast)"
                    )
                }

                #expect(
                    palette.accent.contrastRatio(against: palette.surface) >= 4.6,
                    "accent vs surface failed >= 4.6 AA for \(theme)/\(palette.contrast)"
                )
            }

            // Increased contrast improves or maintains high text, muted, and border separation
            let stdReaderContrast = standard.readerForeground.contrastRatio(against: standard.readerBackground)
            let highReaderContrast = high.readerForeground.contrastRatio(against: high.readerBackground)
            #expect(highReaderContrast >= stdReaderContrast)
            #expect(highReaderContrast >= 12.0)

            let stdMutedContrast = standard.textMuted.contrastRatio(against: standard.readerBackground)
            let highMutedContrast = high.textMuted.contrastRatio(against: high.readerBackground)
            #expect(stdMutedContrast >= 4.5)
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

    @Test("FNV-1a generative cover hashing is deterministic and spans all 5 collectible cover motifs")
    func generativeCoverArtSeedAndMotifDistribution() {
        let hash1 = GenerativeCoverArtSeed.fnv1a64(title: "The Left Hand of Darkness", author: "Ursula K. Le Guin")
        let hash2 = GenerativeCoverArtSeed.fnv1a64(title: "  the left hand of darkness ", author: "URSULA K. LE GUIN ")
        let hashOther = GenerativeCoverArtSeed.fnv1a64(title: "Neuromancer", author: "William Gibson")
        #expect(hash1 == hash2)
        #expect(hash1 != hashOther)

        var discoveredMotifs: Set<GenerativeCoverMotif> = []
        for idx in 0..<60 {
            let motif = GenerativeCoverArtSeed.motif(title: "Collector Volume \(idx)", author: "Author \(idx * 7)")
            discoveredMotifs.insert(motif)
        }
        #expect(discoveredMotifs.count == GenerativeCoverMotif.allCases.count)
    }

    @Test("ReaderArtGraphics vector views render cleanly across all 8 creative themes and Reduce Motion modes")
    @MainActor
    func bespokeArtGraphicsRenderAcrossAllThemesAndMotionModes() throws {
        _ = NSApplication.shared

        for theme in ReaderTheme.allCases {
            for reduceMotion in [false, true] {
                let style = ReaderThemeStyle(
                    theme: theme,
                    fontSize: 16,
                    accessibility: ReaderAccessibilityPreferences(
                        contrast: reduceMotion ? .increased : .standard,
                        reduceMotion: reduceMotion
                    )
                )

                let galleryCanvas = VStack(spacing: 8) {
                    AmbientAuroraBackdropView(variant: .studio)
                        .frame(width: 240, height: 80)

                    HStack(spacing: 8) {
                        GenerativeBookCoverArtView(
                            title: "The Starry Messenger — \(theme.rawValue)",
                            author: "Galileo Galilei",
                            monogram: "SM",
                            formatLabel: "EPUB",
                            spineWidth: 7.5,
                            isCompact: false
                        )
                        .frame(width: 96, height: 132)

                        WelcomeAcousticBookSculptureView(opacityScale: 0.95)
                            .frame(width: 130, height: 100)
                    }

                    LiveHarmonicOscilloscopeView(playbackState: .playing, speed: 1.35, isMuted: false)
                        .frame(width: 200, height: 28)

                    LiveHarmonicOscilloscopeView(playbackState: .playing, speed: 1.0, isMuted: true)
                        .frame(width: 200, height: 24)

                    LiveHarmonicOscilloscopeView(playbackState: .buffering, speed: 1.0, isMuted: false)
                        .frame(width: 200, height: 24)

                    HStack(spacing: 8) {
                        EditorialChapterCrestView(progressFraction: 0.62, isRecognizingOCR: false)
                        MiniHarmonicWaveBadgeView(isAnimating: true)
                        MiniHarmonicWaveBadgeView(isAnimating: false)
                    }

                    OrnamentalFiligreeDivider()
                        .frame(width: 220)

                    HStack(spacing: 4) {
                        ForEach(IllustratedEmptySceneKind.allCases, id: \.self) { kind in
                            IllustratedEmptySceneView(kind: kind)
                        }
                    }

                    CudaTunnelTopologyGraphicView(
                        isRemoteActive: !reduceMotion,
                        isConnecting: reduceMotion,
                        isSSH: true
                    )
                    .frame(width: 440)

                    HolographicLaserScanBarView()
                        .frame(width: 220)

                    LiquidWaveProgressGraphicView(fraction: 0.58, isAnimating: true)
                        .frame(width: 220)
                }
                .padding(8)
                .readerThemeStyle(style)

                let renderer = ImageRenderer(content: galleryCanvas)
                let cgImage = try #require(
                    renderer.cgImage,
                    "Failed to render ReaderArtGraphics gallery for theme \(theme) reduceMotion=\(reduceMotion)"
                )
                #expect(cgImage.width > 0)
                #expect(cgImage.height > 0)
            }
        }
    }

    @Test("Oscilloscope and mini harmonic wave badge pause TimelineView at 0 fps when muted, idle, paused, or under Reduce Motion")
    func oscilloscopeAndMiniWaveBadgeTimelinePausePredicates() {
        // Active unmuted playback & buffering animate when Reduce Motion is off
        #expect(LiveHarmonicOscilloscopeView.shouldAnimateTimeline(playbackState: .playing, isMuted: false, reduceMotion: false))
        #expect(LiveHarmonicOscilloscopeView.shouldAnimateTimeline(playbackState: .buffering, isMuted: false, reduceMotion: false))
        #expect(LiveHarmonicOscilloscopeView.shouldAnimateTimeline(playbackState: .buffering, isMuted: true, reduceMotion: false))

        // Muted playback draws the static resting horizon at 0 fps (must NOT spin 60fps redraws)
        #expect(!LiveHarmonicOscilloscopeView.shouldAnimateTimeline(playbackState: .playing, isMuted: true, reduceMotion: false))

        // Idle, paused, and Reduce Motion always pause the oscilloscope timeline
        #expect(!LiveHarmonicOscilloscopeView.shouldAnimateTimeline(playbackState: .idle, isMuted: false, reduceMotion: false))
        #expect(!LiveHarmonicOscilloscopeView.shouldAnimateTimeline(playbackState: .paused, isMuted: false, reduceMotion: false))
        #expect(!LiveHarmonicOscilloscopeView.shouldAnimateTimeline(playbackState: .playing, isMuted: false, reduceMotion: true))
        #expect(!LiveHarmonicOscilloscopeView.shouldAnimateTimeline(playbackState: .buffering, isMuted: false, reduceMotion: true))

        // Mini harmonic wave badge animates only when isAnimating == true and Reduce Motion is off
        #expect(!MiniHarmonicWaveBadgeView.shouldAnimateTimeline(isAnimating: false, reduceMotion: false))
        #expect(!MiniHarmonicWaveBadgeView.shouldAnimateTimeline(isAnimating: false, reduceMotion: true))
        #expect(MiniHarmonicWaveBadgeView.shouldAnimateTimeline(isAnimating: true, reduceMotion: false))
        #expect(!MiniHarmonicWaveBadgeView.shouldAnimateTimeline(isAnimating: true, reduceMotion: true))
    }
}
