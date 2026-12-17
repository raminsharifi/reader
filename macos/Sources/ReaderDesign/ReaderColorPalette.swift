import ReaderCore
import SwiftUI

/// Contrast level for semantic theme resolution.
public enum ReaderContrastMode: String, Hashable, Sendable, CaseIterable {
    case standard
    case increased

    public init(_ contrast: ColorSchemeContrast) {
        switch contrast {
        case .increased:
            self = .increased
        default:
            self = .standard
        }
    }
}

private enum WarmEditorial {
    static let background = ThemeColor(hex: "#FAF6F0")
    static let surface = ThemeColor(hex: "#E8D8C8")
    static let accent = ThemeColor(hex: "#C17C60")
    static let primary = ThemeColor(hex: "#805747")
    static let textPrimary = ThemeColor(hex: "#282321")
}

/// Complete art-directed semantic color palette with multi-tone creative graphic tokens
/// and WCAG AA/AAA-validated standard and increased-contrast adaptations across all 8 themes.
public struct ReaderColorPalette: Hashable, Sendable {
    public let theme: ReaderTheme
    public let contrast: ReaderContrastMode
    public let displayName: String
    public let colorScheme: ColorScheme

    // Core structural roles
    public let background: ThemeColor
    public let surface: ThemeColor
    public let surfaceAlt: ThemeColor
    public let border: ThemeColor

    // Text roles
    public let text: ThemeColor
    public let textMuted: ThemeColor

    // Interactive & playback accent roles
    public let accent: ThemeColor
    public let accentHover: ThemeColor
    public let accentForeground: ThemeColor
    public let playbackAccent: ThemeColor

    // Reading highlight roles
    public let highlightBackground: ThemeColor
    public let highlightForeground: ThemeColor

    // Reading surface roles
    public let readerBackground: ThemeColor
    public let readerForeground: ThemeColor

    // Semantic status badge roles
    public let badgeOKBackground: ThemeColor
    public let badgeOKForeground: ThemeColor
    public let badgeWarningBackground: ThemeColor
    public let badgeWarningForeground: ThemeColor

    // Creative multi-tone graphic & generative art tokens
    public let accentSecondary: ThemeColor
    public let auroraPrimary: ThemeColor
    public let auroraSecondary: ThemeColor
    public let auroraTertiary: ThemeColor
    public let foilAccent: ThemeColor
    public let glassHighlight: ThemeColor

    public init(
        theme: ReaderTheme,
        contrast: ReaderContrastMode,
        displayName: String,
        colorScheme: ColorScheme,
        background: ThemeColor,
        surface: ThemeColor,
        surfaceAlt: ThemeColor,
        border: ThemeColor,
        text: ThemeColor,
        textMuted: ThemeColor,
        accent: ThemeColor,
        accentHover: ThemeColor,
        accentForeground: ThemeColor,
        playbackAccent: ThemeColor,
        highlightBackground: ThemeColor,
        highlightForeground: ThemeColor,
        readerBackground: ThemeColor,
        readerForeground: ThemeColor,
        badgeOKBackground: ThemeColor,
        badgeOKForeground: ThemeColor,
        badgeWarningBackground: ThemeColor,
        badgeWarningForeground: ThemeColor,
        accentSecondary: ThemeColor? = nil,
        auroraPrimary: ThemeColor? = nil,
        auroraSecondary: ThemeColor? = nil,
        auroraTertiary: ThemeColor? = nil,
        foilAccent: ThemeColor? = nil,
        glassHighlight: ThemeColor? = nil
    ) {
        self.theme = theme
        self.contrast = contrast
        self.displayName = displayName
        self.colorScheme = colorScheme
        self.background = background
        self.surface = surface
        self.surfaceAlt = surfaceAlt
        self.border = border
        self.text = text
        self.textMuted = textMuted
        self.accent = accent
        self.accentHover = accentHover
        self.accentForeground = accentForeground
        self.playbackAccent = playbackAccent
        self.highlightBackground = highlightBackground
        self.highlightForeground = highlightForeground
        self.readerBackground = readerBackground
        self.readerForeground = readerForeground
        self.badgeOKBackground = badgeOKBackground
        self.badgeOKForeground = badgeOKForeground
        self.badgeWarningBackground = badgeWarningBackground
        self.badgeWarningForeground = badgeWarningForeground

        let resolvedSecondary = accentSecondary ?? accentHover
        self.accentSecondary = resolvedSecondary
        self.auroraPrimary = auroraPrimary ?? accent
        self.auroraSecondary = auroraSecondary ?? resolvedSecondary
        self.auroraTertiary = auroraTertiary ?? accent.blended(toward: resolvedSecondary, fraction: 0.5)
        self.foilAccent = foilAccent ?? accentHover
        self.glassHighlight = glassHighlight ?? text
    }

    // Derived reading-surface semantic roles matching `reader_view.cpp` and `reader.qss`
    /// Filled actions and non-text indicators can use lighter colors than small labels on sand.
    public var primary: ThemeColor {
        theme == .light && contrast == .standard ? WarmEditorial.primary : accent
    }
    public var progressAccent: ThemeColor {
        theme == .light && contrast == .standard ? WarmEditorial.accent : accent
    }

    public var selectionBackground: ThemeColor { primary }
    public var selectionForeground: ThemeColor { accentForeground }
    public var quoteBackground: ThemeColor { surfaceAlt }
    public var quoteMarker: ThemeColor { accent }
    public var listMarker: ThemeColor { accent }
    public var captionForeground: ThemeColor { textMuted }
    public var ocrTagBackground: ThemeColor { badgeOKBackground }
    public var ocrTagForeground: ThemeColor { badgeOKForeground }
    public var focusRing: ThemeColor { accent }

    // MARK: - 1. Obsidian Emerald (.dark)

    public static let obsidianDark = ReaderColorPalette(
        theme: .dark,
        contrast: .standard,
        displayName: ReaderTheme.dark.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#0B1214"),
        surface: ThemeColor(hex: "#121D20"),
        surfaceAlt: ThemeColor(hex: "#1B2A2E"),
        border: ThemeColor(hex: "#32484E"),
        text: ThemeColor(hex: "#F4FBF9"),
        textMuted: ThemeColor(hex: "#A3BEB8"),
        accent: ThemeColor(hex: "#6EE7B7"),
        accentHover: ThemeColor(hex: "#A7F3D0"),
        accentForeground: ThemeColor(hex: "#071310"),
        playbackAccent: ThemeColor(hex: "#6EE7B7"),
        highlightBackground: ThemeColor(hex: "#173F35"),
        highlightForeground: ThemeColor(hex: "#F4FBF9"),
        readerBackground: ThemeColor(hex: "#0B1214"),
        readerForeground: ThemeColor(hex: "#F4FBF9"),
        badgeOKBackground: ThemeColor(hex: "#133B31"),
        badgeOKForeground: ThemeColor(hex: "#99F6E0"),
        badgeWarningBackground: ThemeColor(hex: "#3B2810"),
        badgeWarningForeground: ThemeColor(hex: "#FCD34D"),
        accentSecondary: ThemeColor(hex: "#2DD4BF"),
        auroraPrimary: ThemeColor(hex: "#10B981"),
        auroraSecondary: ThemeColor(hex: "#2DD4BF"),
        auroraTertiary: ThemeColor(hex: "#34D399"),
        foilAccent: ThemeColor(hex: "#A7F3D0"),
        glassHighlight: ThemeColor(hex: "#CCFBF1")
    )

    public static let obsidianDarkHighContrast = ReaderColorPalette(
        theme: .dark,
        contrast: .increased,
        displayName: ReaderTheme.dark.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#05090A"),
        surface: ThemeColor(hex: "#0B1416"),
        surfaceAlt: ThemeColor(hex: "#152428"),
        border: ThemeColor(hex: "#6E9096"),
        text: ThemeColor(hex: "#FFFFFF"),
        textMuted: ThemeColor(hex: "#D4ECE7"),
        accent: ThemeColor(hex: "#86F4C8"),
        accentHover: ThemeColor(hex: "#BBFBE1"),
        accentForeground: ThemeColor(hex: "#05090A"),
        playbackAccent: ThemeColor(hex: "#86F4C8"),
        highlightBackground: ThemeColor(hex: "#134A3C"),
        highlightForeground: ThemeColor(hex: "#FFFFFF"),
        readerBackground: ThemeColor(hex: "#05090A"),
        readerForeground: ThemeColor(hex: "#FFFFFF"),
        badgeOKBackground: ThemeColor(hex: "#104236"),
        badgeOKForeground: ThemeColor(hex: "#BBFBE1"),
        badgeWarningBackground: ThemeColor(hex: "#47300C"),
        badgeWarningForeground: ThemeColor(hex: "#FDE047"),
        accentSecondary: ThemeColor(hex: "#5EEAD4"),
        auroraPrimary: ThemeColor(hex: "#34D399"),
        auroraSecondary: ThemeColor(hex: "#5EEAD4"),
        auroraTertiary: ThemeColor(hex: "#6EE7B7"),
        foilAccent: ThemeColor(hex: "#D1FAE5"),
        glassHighlight: ThemeColor(hex: "#FFFFFF")
    )

    // MARK: - 2. Bioluminescent Abyss (.abyss)

    public static let bioluminescentAbyss = ReaderColorPalette(
        theme: .abyss,
        contrast: .standard,
        displayName: ReaderTheme.abyss.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#060A17"),
        surface: ThemeColor(hex: "#0D1428"),
        surfaceAlt: ThemeColor(hex: "#16203C"),
        border: ThemeColor(hex: "#2C3D6B"),
        text: ThemeColor(hex: "#F0F7FF"),
        textMuted: ThemeColor(hex: "#9CB3D9"),
        accent: ThemeColor(hex: "#00E5FF"),
        accentHover: ThemeColor(hex: "#67F0FF"),
        accentForeground: ThemeColor(hex: "#040B1A"),
        playbackAccent: ThemeColor(hex: "#00E5FF"),
        highlightBackground: ThemeColor(hex: "#112F54"),
        highlightForeground: ThemeColor(hex: "#F0F7FF"),
        readerBackground: ThemeColor(hex: "#060A17"),
        readerForeground: ThemeColor(hex: "#F0F7FF"),
        badgeOKBackground: ThemeColor(hex: "#0D3547"),
        badgeOKForeground: ThemeColor(hex: "#7CEEFF"),
        badgeWarningBackground: ThemeColor(hex: "#3A2416"),
        badgeWarningForeground: ThemeColor(hex: "#FDBA74"),
        accentSecondary: ThemeColor(hex: "#A855F7"),
        auroraPrimary: ThemeColor(hex: "#00E5FF"),
        auroraSecondary: ThemeColor(hex: "#A855F7"),
        auroraTertiary: ThemeColor(hex: "#2563EB"),
        foilAccent: ThemeColor(hex: "#7DD3FC"),
        glassHighlight: ThemeColor(hex: "#E0F2FE")
    )

    public static let bioluminescentAbyssHighContrast = ReaderColorPalette(
        theme: .abyss,
        contrast: .increased,
        displayName: ReaderTheme.abyss.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#02050D"),
        surface: ThemeColor(hex: "#080E1F"),
        surfaceAlt: ThemeColor(hex: "#111C38"),
        border: ThemeColor(hex: "#6782BF"),
        text: ThemeColor(hex: "#FFFFFF"),
        textMuted: ThemeColor(hex: "#D4E4FF"),
        accent: ThemeColor(hex: "#4DF0FF"),
        accentHover: ThemeColor(hex: "#99F7FF"),
        accentForeground: ThemeColor(hex: "#02050D"),
        playbackAccent: ThemeColor(hex: "#4DF0FF"),
        highlightBackground: ThemeColor(hex: "#0D3866"),
        highlightForeground: ThemeColor(hex: "#FFFFFF"),
        readerBackground: ThemeColor(hex: "#02050D"),
        readerForeground: ThemeColor(hex: "#FFFFFF"),
        badgeOKBackground: ThemeColor(hex: "#0B3E54"),
        badgeOKForeground: ThemeColor(hex: "#A5F8FF"),
        badgeWarningBackground: ThemeColor(hex: "#482B10"),
        badgeWarningForeground: ThemeColor(hex: "#FDE047"),
        accentSecondary: ThemeColor(hex: "#C084FC"),
        auroraPrimary: ThemeColor(hex: "#4DF0FF"),
        auroraSecondary: ThemeColor(hex: "#C084FC"),
        auroraTertiary: ThemeColor(hex: "#3B82F6"),
        foilAccent: ThemeColor(hex: "#BAE6FD"),
        glassHighlight: ThemeColor(hex: "#FFFFFF")
    )

    // MARK: - 3. Solaris Sunset (.solaris)

    public static let solarisSunset = ReaderColorPalette(
        theme: .solaris,
        contrast: .standard,
        displayName: ReaderTheme.solaris.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#190C14"),
        surface: ThemeColor(hex: "#26131F"),
        surfaceAlt: ThemeColor(hex: "#361C2C"),
        border: ThemeColor(hex: "#5C324A"),
        text: ThemeColor(hex: "#FFF6F0"),
        textMuted: ThemeColor(hex: "#D9B2C3"),
        accent: ThemeColor(hex: "#FF6B4A"),
        accentHover: ThemeColor(hex: "#FF9278"),
        accentForeground: ThemeColor(hex: "#190C14"),
        playbackAccent: ThemeColor(hex: "#FF6B4A"),
        highlightBackground: ThemeColor(hex: "#4A202A"),
        highlightForeground: ThemeColor(hex: "#FFF6F0"),
        readerBackground: ThemeColor(hex: "#190C14"),
        readerForeground: ThemeColor(hex: "#FFF6F0"),
        badgeOKBackground: ThemeColor(hex: "#1F3B2E"),
        badgeOKForeground: ThemeColor(hex: "#86EFAC"),
        badgeWarningBackground: ThemeColor(hex: "#47280E"),
        badgeWarningForeground: ThemeColor(hex: "#FCD34D"),
        accentSecondary: ThemeColor(hex: "#F472B6"),
        auroraPrimary: ThemeColor(hex: "#FF6B4A"),
        auroraSecondary: ThemeColor(hex: "#F472B6"),
        auroraTertiary: ThemeColor(hex: "#FBBF24"),
        foilAccent: ThemeColor(hex: "#FBBF24"),
        glassHighlight: ThemeColor(hex: "#FFEDD5")
    )

    public static let solarisSunsetHighContrast = ReaderColorPalette(
        theme: .solaris,
        contrast: .increased,
        displayName: ReaderTheme.solaris.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#0E050B"),
        surface: ThemeColor(hex: "#1A0B14"),
        surfaceAlt: ThemeColor(hex: "#2B1422"),
        border: ThemeColor(hex: "#9C6785"),
        text: ThemeColor(hex: "#FFFFFF"),
        textMuted: ThemeColor(hex: "#F5D6E4"),
        accent: ThemeColor(hex: "#FF886B"),
        accentHover: ThemeColor(hex: "#FFB09C"),
        accentForeground: ThemeColor(hex: "#0E050B"),
        playbackAccent: ThemeColor(hex: "#FF886B"),
        highlightBackground: ThemeColor(hex: "#541F2C"),
        highlightForeground: ThemeColor(hex: "#FFFFFF"),
        readerBackground: ThemeColor(hex: "#0E050B"),
        readerForeground: ThemeColor(hex: "#FFFFFF"),
        badgeOKBackground: ThemeColor(hex: "#164430"),
        badgeOKForeground: ThemeColor(hex: "#BBF7D0"),
        badgeWarningBackground: ThemeColor(hex: "#4D2C0A"),
        badgeWarningForeground: ThemeColor(hex: "#FDE047"),
        accentSecondary: ThemeColor(hex: "#F9A8D4"),
        auroraPrimary: ThemeColor(hex: "#FF886B"),
        auroraSecondary: ThemeColor(hex: "#F9A8D4"),
        auroraTertiary: ThemeColor(hex: "#FDE047"),
        foilAccent: ThemeColor(hex: "#FDE047"),
        glassHighlight: ThemeColor(hex: "#FFFFFF")
    )

    // MARK: - 4. Cyber-Sakura Dusk (.sakura)

    public static let cyberSakura = ReaderColorPalette(
        theme: .sakura,
        contrast: .standard,
        displayName: ReaderTheme.sakura.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#110E22"),
        surface: ThemeColor(hex: "#1B1633"),
        surfaceAlt: ThemeColor(hex: "#272047"),
        border: ThemeColor(hex: "#463A75"),
        text: ThemeColor(hex: "#FDF4FF"),
        textMuted: ThemeColor(hex: "#C4B5E0"),
        accent: ThemeColor(hex: "#FF4D8D"),
        accentHover: ThemeColor(hex: "#FF7EB0"),
        accentForeground: ThemeColor(hex: "#110E22"),
        playbackAccent: ThemeColor(hex: "#FF5E97"),
        highlightBackground: ThemeColor(hex: "#3E1D47"),
        highlightForeground: ThemeColor(hex: "#FDF4FF"),
        readerBackground: ThemeColor(hex: "#110E22"),
        readerForeground: ThemeColor(hex: "#FDF4FF"),
        badgeOKBackground: ThemeColor(hex: "#143A4A"),
        badgeOKForeground: ThemeColor(hex: "#7DD3FC"),
        badgeWarningBackground: ThemeColor(hex: "#422714"),
        badgeWarningForeground: ThemeColor(hex: "#FCD34D"),
        accentSecondary: ThemeColor(hex: "#38BDF8"),
        auroraPrimary: ThemeColor(hex: "#FF4D8D"),
        auroraSecondary: ThemeColor(hex: "#38BDF8"),
        auroraTertiary: ThemeColor(hex: "#C084FC"),
        foilAccent: ThemeColor(hex: "#F9A8D4"),
        glassHighlight: ThemeColor(hex: "#FAE8FF")
    )

    public static let cyberSakuraHighContrast = ReaderColorPalette(
        theme: .sakura,
        contrast: .increased,
        displayName: ReaderTheme.sakura.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#080612"),
        surface: ThemeColor(hex: "#110E22"),
        surfaceAlt: ThemeColor(hex: "#1E183B"),
        border: ThemeColor(hex: "#8374B8"),
        text: ThemeColor(hex: "#FFFFFF"),
        textMuted: ThemeColor(hex: "#E5DCFA"),
        accent: ThemeColor(hex: "#FF70A6"),
        accentHover: ThemeColor(hex: "#FF9EC3"),
        accentForeground: ThemeColor(hex: "#080612"),
        playbackAccent: ThemeColor(hex: "#FF80B0"),
        highlightBackground: ThemeColor(hex: "#4A1C54"),
        highlightForeground: ThemeColor(hex: "#FFFFFF"),
        readerBackground: ThemeColor(hex: "#080612"),
        readerForeground: ThemeColor(hex: "#FFFFFF"),
        badgeOKBackground: ThemeColor(hex: "#0F4156"),
        badgeOKForeground: ThemeColor(hex: "#BAE6FD"),
        badgeWarningBackground: ThemeColor(hex: "#4D2D0C"),
        badgeWarningForeground: ThemeColor(hex: "#FDE047"),
        accentSecondary: ThemeColor(hex: "#7DD3FC"),
        auroraPrimary: ThemeColor(hex: "#FF70A6"),
        auroraSecondary: ThemeColor(hex: "#7DD3FC"),
        auroraTertiary: ThemeColor(hex: "#D8B4FE"),
        foilAccent: ThemeColor(hex: "#FBCFE8"),
        glassHighlight: ThemeColor(hex: "#FFFFFF")
    )

    // MARK: - 5. Kyoto Moss & Gold (.matcha)

    public static let kyotoMatcha = ReaderColorPalette(
        theme: .matcha,
        contrast: .standard,
        displayName: ReaderTheme.matcha.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#0C1712"),
        surface: ThemeColor(hex: "#14241C"),
        surfaceAlt: ThemeColor(hex: "#1E3328"),
        border: ThemeColor(hex: "#375746"),
        text: ThemeColor(hex: "#F4FAF5"),
        textMuted: ThemeColor(hex: "#A9C4B4"),
        accent: ThemeColor(hex: "#52D68A"),
        accentHover: ThemeColor(hex: "#7EE5A8"),
        accentForeground: ThemeColor(hex: "#08140E"),
        playbackAccent: ThemeColor(hex: "#52D68A"),
        highlightBackground: ThemeColor(hex: "#1D422E"),
        highlightForeground: ThemeColor(hex: "#F4FAF5"),
        readerBackground: ThemeColor(hex: "#0C1712"),
        readerForeground: ThemeColor(hex: "#F4FAF5"),
        badgeOKBackground: ThemeColor(hex: "#193F2B"),
        badgeOKForeground: ThemeColor(hex: "#9BF0BE"),
        badgeWarningBackground: ThemeColor(hex: "#3D2D10"),
        badgeWarningForeground: ThemeColor(hex: "#F4C95D"),
        accentSecondary: ThemeColor(hex: "#F4C95D"),
        auroraPrimary: ThemeColor(hex: "#52D68A"),
        auroraSecondary: ThemeColor(hex: "#F4C95D"),
        auroraTertiary: ThemeColor(hex: "#2DD4BF"),
        foilAccent: ThemeColor(hex: "#F4C95D"),
        glassHighlight: ThemeColor(hex: "#ECFDF5")
    )

    public static let kyotoMatchaHighContrast = ReaderColorPalette(
        theme: .matcha,
        contrast: .increased,
        displayName: ReaderTheme.matcha.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#050B08"),
        surface: ThemeColor(hex: "#0D1913"),
        surfaceAlt: ThemeColor(hex: "#172B21"),
        border: ThemeColor(hex: "#6E9680"),
        text: ThemeColor(hex: "#FFFFFF"),
        textMuted: ThemeColor(hex: "#D6EDE0"),
        accent: ThemeColor(hex: "#6EE7A0"),
        accentHover: ThemeColor(hex: "#A7F3C5"),
        accentForeground: ThemeColor(hex: "#050B08"),
        playbackAccent: ThemeColor(hex: "#6EE7A0"),
        highlightBackground: ThemeColor(hex: "#184D31"),
        highlightForeground: ThemeColor(hex: "#FFFFFF"),
        readerBackground: ThemeColor(hex: "#050B08"),
        readerForeground: ThemeColor(hex: "#FFFFFF"),
        badgeOKBackground: ThemeColor(hex: "#14472B"),
        badgeOKForeground: ThemeColor(hex: "#BBF7D0"),
        badgeWarningBackground: ThemeColor(hex: "#4A340B"),
        badgeWarningForeground: ThemeColor(hex: "#FDE047"),
        accentSecondary: ThemeColor(hex: "#FDE047"),
        auroraPrimary: ThemeColor(hex: "#6EE7A0"),
        auroraSecondary: ThemeColor(hex: "#FDE047"),
        auroraTertiary: ThemeColor(hex: "#5EEAD4"),
        foilAccent: ThemeColor(hex: "#FDE047"),
        glassHighlight: ThemeColor(hex: "#FFFFFF")
    )

    // MARK: - 6. Nordic Glacier (.nordic)

    public static let nordicGlacier = ReaderColorPalette(
        theme: .nordic,
        contrast: .standard,
        displayName: ReaderTheme.nordic.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#ECF3F9"),
        surface: ThemeColor(hex: "#F8FBFF"),
        surfaceAlt: ThemeColor(hex: "#DCE9F5"),
        border: ThemeColor(hex: "#B8CDE0"),
        text: ThemeColor(hex: "#0F1D2D"),
        textMuted: ThemeColor(hex: "#415870"),
        accent: ThemeColor(hex: "#0274B3"),
        accentHover: ThemeColor(hex: "#035C8F"),
        accentForeground: ThemeColor(hex: "#FFFFFF"),
        playbackAccent: ThemeColor(hex: "#03588C"),
        highlightBackground: ThemeColor(hex: "#C4E4F7"),
        highlightForeground: ThemeColor(hex: "#0A2236"),
        readerBackground: ThemeColor(hex: "#F7FBFF"),
        readerForeground: ThemeColor(hex: "#0F1D2D"),
        badgeOKBackground: ThemeColor(hex: "#D1FAE5"),
        badgeOKForeground: ThemeColor(hex: "#065F46"),
        badgeWarningBackground: ThemeColor(hex: "#FEF3C7"),
        badgeWarningForeground: ThemeColor(hex: "#92400E"),
        accentSecondary: ThemeColor(hex: "#0D9488"),
        auroraPrimary: ThemeColor(hex: "#0284C7"),
        auroraSecondary: ThemeColor(hex: "#0D9488"),
        auroraTertiary: ThemeColor(hex: "#38BDF8"),
        foilAccent: ThemeColor(hex: "#78450A"),
        glassHighlight: ThemeColor(hex: "#FFFFFF")
    )

    public static let nordicGlacierHighContrast = ReaderColorPalette(
        theme: .nordic,
        contrast: .increased,
        displayName: ReaderTheme.nordic.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#F5F9FD"),
        surface: ThemeColor(hex: "#FFFFFF"),
        surfaceAlt: ThemeColor(hex: "#D0E2F2"),
        border: ThemeColor(hex: "#4D6882"),
        text: ThemeColor(hex: "#050D17"),
        textMuted: ThemeColor(hex: "#203245"),
        accent: ThemeColor(hex: "#035382"),
        accentHover: ThemeColor(hex: "#023E63"),
        accentForeground: ThemeColor(hex: "#FFFFFF"),
        playbackAccent: ThemeColor(hex: "#024269"),
        highlightBackground: ThemeColor(hex: "#B5DFF7"),
        highlightForeground: ThemeColor(hex: "#051624"),
        readerBackground: ThemeColor(hex: "#FFFFFF"),
        readerForeground: ThemeColor(hex: "#050D17"),
        badgeOKBackground: ThemeColor(hex: "#BBF7D0"),
        badgeOKForeground: ThemeColor(hex: "#064E3B"),
        badgeWarningBackground: ThemeColor(hex: "#FDE68A"),
        badgeWarningForeground: ThemeColor(hex: "#78350F"),
        accentSecondary: ThemeColor(hex: "#0F766E"),
        auroraPrimary: ThemeColor(hex: "#0369A1"),
        auroraSecondary: ThemeColor(hex: "#0F766E"),
        auroraTertiary: ThemeColor(hex: "#0284C7"),
        foilAccent: ThemeColor(hex: "#593206"),
        glassHighlight: ThemeColor(hex: "#FFFFFF")
    )

    // MARK: - 7. Illuminated Vellum (.sepia)

    public static let sepia = ReaderColorPalette(
        theme: .sepia,
        contrast: .standard,
        displayName: ReaderTheme.sepia.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#EFE2C8"),
        surface: ThemeColor(hex: "#F8F0DF"),
        surfaceAlt: ThemeColor(hex: "#E6D6B8"),
        border: ThemeColor(hex: "#C7B28E"),
        text: ThemeColor(hex: "#241A10"),
        textMuted: ThemeColor(hex: "#5C4732"),
        accent: ThemeColor(hex: "#9A4409"),
        accentHover: ThemeColor(hex: "#7C3506"),
        accentForeground: ThemeColor(hex: "#FFFFFF"),
        playbackAccent: ThemeColor(hex: "#7C3506"),
        highlightBackground: ThemeColor(hex: "#EDD29F"),
        highlightForeground: ThemeColor(hex: "#241608"),
        readerBackground: ThemeColor(hex: "#F4EAD5"),
        readerForeground: ThemeColor(hex: "#241A10"),
        badgeOKBackground: ThemeColor(hex: "#D9E8CE"),
        badgeOKForeground: ThemeColor(hex: "#1F4D23"),
        badgeWarningBackground: ThemeColor(hex: "#F3D9A4"),
        badgeWarningForeground: ThemeColor(hex: "#733B08"),
        accentSecondary: ThemeColor(hex: "#B91C1C"),
        auroraPrimary: ThemeColor(hex: "#D97706"),
        auroraSecondary: ThemeColor(hex: "#9A4409"),
        auroraTertiary: ThemeColor(hex: "#DC2626"),
        foilAccent: ThemeColor(hex: "#7C3A06"),
        glassHighlight: ThemeColor(hex: "#FFFBEB")
    )

    public static let sepiaHighContrast = ReaderColorPalette(
        theme: .sepia,
        contrast: .increased,
        displayName: ReaderTheme.sepia.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#F4EAD6"),
        surface: ThemeColor(hex: "#FCF6EA"),
        surfaceAlt: ThemeColor(hex: "#DFCCA9"),
        border: ThemeColor(hex: "#6E583B"),
        text: ThemeColor(hex: "#120B05"),
        textMuted: ThemeColor(hex: "#38291A"),
        accent: ThemeColor(hex: "#7A3305"),
        accentHover: ThemeColor(hex: "#5C2503"),
        accentForeground: ThemeColor(hex: "#FFFFFF"),
        playbackAccent: ThemeColor(hex: "#5C2503"),
        highlightBackground: ThemeColor(hex: "#E6C485"),
        highlightForeground: ThemeColor(hex: "#120B05"),
        readerBackground: ThemeColor(hex: "#FAF3E3"),
        readerForeground: ThemeColor(hex: "#120B05"),
        badgeOKBackground: ThemeColor(hex: "#C6DFB8"),
        badgeOKForeground: ThemeColor(hex: "#143817"),
        badgeWarningBackground: ThemeColor(hex: "#ECC983"),
        badgeWarningForeground: ThemeColor(hex: "#542904"),
        accentSecondary: ThemeColor(hex: "#991B1B"),
        auroraPrimary: ThemeColor(hex: "#B45309"),
        auroraSecondary: ThemeColor(hex: "#7A3305"),
        auroraTertiary: ThemeColor(hex: "#B91C1C"),
        foilAccent: ThemeColor(hex: "#5C2804"),
        glassHighlight: ThemeColor(hex: "#FFFFFF")
    )

    // MARK: - 8. Warm Editorial (.light)

    public static let light = ReaderColorPalette(
        theme: .light,
        contrast: .standard,
        displayName: ReaderTheme.light.displayName,
        colorScheme: .light,
        background: WarmEditorial.background,
        surface: WarmEditorial.surface,
        surfaceAlt: ThemeColor(hex: "#F3E9DE"),
        border: ThemeColor(hex: "#C4AC9C"),
        text: WarmEditorial.textPrimary,
        textMuted: ThemeColor(hex: "#58453D"),
        accent: ThemeColor(hex: "#785040"),
        accentHover: ThemeColor(hex: "#694234"),
        accentForeground: WarmEditorial.background,
        playbackAccent: ThemeColor(hex: "#70402E"),
        highlightBackground: ThemeColor(hex: "#F2DFD4"),
        highlightForeground: WarmEditorial.textPrimary,
        readerBackground: WarmEditorial.background,
        readerForeground: WarmEditorial.textPrimary,
        badgeOKBackground: ThemeColor(hex: "#DCFCE7"),
        badgeOKForeground: ThemeColor(hex: "#166534"),
        badgeWarningBackground: ThemeColor(hex: "#FEF3C7"),
        badgeWarningForeground: ThemeColor(hex: "#92400E"),
        accentSecondary: ThemeColor(hex: "#694234"),
        auroraPrimary: WarmEditorial.accent,
        auroraSecondary: ThemeColor(hex: "#D9AA85"),
        auroraTertiary: WarmEditorial.primary,
        foilAccent: ThemeColor(hex: "#734029"),
        glassHighlight: ThemeColor(hex: "#FFFCF7")
    )

    public static let lightHighContrast = ReaderColorPalette(
        theme: .light,
        contrast: .increased,
        displayName: ReaderTheme.light.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#FFFCF7"),
        surface: ThemeColor(hex: "#F1E4D7"),
        surfaceAlt: ThemeColor(hex: "#F9F0E6"),
        border: ThemeColor(hex: "#694234"),
        text: ThemeColor(hex: "#150F0C"),
        textMuted: ThemeColor(hex: "#39241F"),
        accent: ThemeColor(hex: "#5C3021"),
        accentHover: ThemeColor(hex: "#482113"),
        accentForeground: ThemeColor(hex: "#FFFCF7"),
        playbackAccent: ThemeColor(hex: "#4A2418"),
        highlightBackground: ThemeColor(hex: "#E8C0A7"),
        highlightForeground: ThemeColor(hex: "#150F0C"),
        readerBackground: ThemeColor(hex: "#FFFCF7"),
        readerForeground: ThemeColor(hex: "#150F0C"),
        badgeOKBackground: ThemeColor(hex: "#BBF7D0"),
        badgeOKForeground: ThemeColor(hex: "#0D4B24"),
        badgeWarningBackground: ThemeColor(hex: "#FDE68A"),
        badgeWarningForeground: ThemeColor(hex: "#6B2E06"),
        accentSecondary: ThemeColor(hex: "#613425"),
        auroraPrimary: ThemeColor(hex: "#A45436"),
        auroraSecondary: ThemeColor(hex: "#8A503B"),
        auroraTertiary: ThemeColor(hex: "#6D3D2A"),
        foilAccent: ThemeColor(hex: "#592D19"),
        glassHighlight: ThemeColor(hex: "#FFFCF7")
    )

    public static func palette(
        for theme: ReaderTheme,
        contrast: ReaderContrastMode = .standard
    ) -> ReaderColorPalette {
        switch (theme, contrast) {
        case (.dark, .standard):
            .obsidianDark
        case (.dark, .increased):
            .obsidianDarkHighContrast
        case (.abyss, .standard):
            .bioluminescentAbyss
        case (.abyss, .increased):
            .bioluminescentAbyssHighContrast
        case (.solaris, .standard):
            .solarisSunset
        case (.solaris, .increased):
            .solarisSunsetHighContrast
        case (.sakura, .standard):
            .cyberSakura
        case (.sakura, .increased):
            .cyberSakuraHighContrast
        case (.matcha, .standard):
            .kyotoMatcha
        case (.matcha, .increased):
            .kyotoMatchaHighContrast
        case (.nordic, .standard):
            .nordicGlacier
        case (.nordic, .increased):
            .nordicGlacierHighContrast
        case (.sepia, .standard):
            .sepia
        case (.sepia, .increased):
            .sepiaHighContrast
        case (.light, .standard):
            .light
        case (.light, .increased):
            .lightHighContrast
        }
    }
}

public extension ReaderTheme {
    /// Resolves the semantic ``ReaderColorPalette`` for this theme and contrast mode.
    func palette(contrast: ReaderContrastMode = .standard) -> ReaderColorPalette {
        ReaderColorPalette.palette(for: self, contrast: contrast)
    }
}
