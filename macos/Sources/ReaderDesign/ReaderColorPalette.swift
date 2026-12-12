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

/// Complete semantic color palette matching `desktop/theme.cpp` and `desktop/reader.qss`,
/// with WCAG-validated increased-contrast adaptations.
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
        badgeWarningForeground: ThemeColor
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
    }

    // Derived reading-surface semantic roles matching `reader_view.cpp` and `reader.qss`
    public var selectionBackground: ThemeColor { accent }
    public var selectionForeground: ThemeColor { accentForeground }
    public var quoteBackground: ThemeColor { surfaceAlt }
    public var quoteMarker: ThemeColor { accent }
    public var listMarker: ThemeColor { accent }
    public var captionForeground: ThemeColor { textMuted }
    public var ocrTagBackground: ThemeColor { badgeOKBackground }
    public var ocrTagForeground: ThemeColor { badgeOKForeground }
    public var focusRing: ThemeColor { accent }

    // Canonical theme palettes (standard contrast matches `desktop/theme.cpp` verbatim)
    public static let obsidianDark = ReaderColorPalette(
        theme: .dark,
        contrast: .standard,
        displayName: ReaderTheme.dark.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#0E1617"),
        surface: ThemeColor(hex: "#172223"),
        surfaceAlt: ThemeColor(hex: "#223031"),
        border: ThemeColor(hex: "#354446"),
        text: ThemeColor(hex: "#F8FAFC"),
        textMuted: ThemeColor(hex: "#A8B9BB"),
        accent: ThemeColor(hex: "#85E5CA"),
        accentHover: ThemeColor(hex: "#A7F6DC"),
        accentForeground: ThemeColor(hex: "#0E1617"),
        playbackAccent: ThemeColor(hex: "#85E5CA"),
        highlightBackground: ThemeColor(hex: "#224840"),
        highlightForeground: ThemeColor(hex: "#F8FAFC"),
        readerBackground: ThemeColor(hex: "#0E1617"),
        readerForeground: ThemeColor(hex: "#F8FAFC"),
        badgeOKBackground: ThemeColor(hex: "#204039"),
        badgeOKForeground: ThemeColor(hex: "#A7F6DC"),
        badgeWarningBackground: ThemeColor(hex: "#3C2A12"),
        badgeWarningForeground: ThemeColor(hex: "#FCD34D")
    )

    public static let obsidianDarkHighContrast = ReaderColorPalette(
        theme: .dark,
        contrast: .increased,
        displayName: ReaderTheme.dark.displayName,
        colorScheme: .dark,
        background: ThemeColor(hex: "#070C0D"),
        surface: ThemeColor(hex: "#101A1B"),
        surfaceAlt: ThemeColor(hex: "#1B2A2C"),
        border: ThemeColor(hex: "#6D878A"),
        text: ThemeColor(hex: "#FFFFFF"),
        textMuted: ThemeColor(hex: "#D3E1E3"),
        accent: ThemeColor(hex: "#9CF3DA"),
        accentHover: ThemeColor(hex: "#C2FCEB"),
        accentForeground: ThemeColor(hex: "#070C0D"),
        playbackAccent: ThemeColor(hex: "#9CF3DA"),
        highlightBackground: ThemeColor(hex: "#1A5448"),
        highlightForeground: ThemeColor(hex: "#FFFFFF"),
        readerBackground: ThemeColor(hex: "#070C0D"),
        readerForeground: ThemeColor(hex: "#FFFFFF"),
        badgeOKBackground: ThemeColor(hex: "#16463C"),
        badgeOKForeground: ThemeColor(hex: "#C2FCEB"),
        badgeWarningBackground: ThemeColor(hex: "#4A320D"),
        badgeWarningForeground: ThemeColor(hex: "#FDE047")
    )

    public static let light = ReaderColorPalette(
        theme: .light,
        contrast: .standard,
        displayName: ReaderTheme.light.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#F5F6F1"),
        surface: ThemeColor(hex: "#FFFFFF"),
        surfaceAlt: ThemeColor(hex: "#E5EDE9"),
        border: ThemeColor(hex: "#D5DCE6"),
        text: ThemeColor(hex: "#18202C"),
        textMuted: ThemeColor(hex: "#5C687A"),
        accent: ThemeColor(hex: "#086853"),
        accentHover: ThemeColor(hex: "#054D40"),
        accentForeground: ThemeColor(hex: "#FFFFFF"),
        playbackAccent: ThemeColor(hex: "#086853"),
        highlightBackground: ThemeColor(hex: "#CBEFDE"),
        highlightForeground: ThemeColor(hex: "#103F35"),
        readerBackground: ThemeColor(hex: "#FFFFFF"),
        readerForeground: ThemeColor(hex: "#1E293B"),
        badgeOKBackground: ThemeColor(hex: "#DCFCE7"),
        badgeOKForeground: ThemeColor(hex: "#166534"),
        badgeWarningBackground: ThemeColor(hex: "#FEF3C7"),
        badgeWarningForeground: ThemeColor(hex: "#92400E")
    )

    public static let lightHighContrast = ReaderColorPalette(
        theme: .light,
        contrast: .increased,
        displayName: ReaderTheme.light.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#FFFFFF"),
        surface: ThemeColor(hex: "#FFFFFF"),
        surfaceAlt: ThemeColor(hex: "#DCE8E2"),
        border: ThemeColor(hex: "#5B6B7F"),
        text: ThemeColor(hex: "#0B1220"),
        textMuted: ThemeColor(hex: "#334155"),
        accent: ThemeColor(hex: "#045241"),
        accentHover: ThemeColor(hex: "#023A2E"),
        accentForeground: ThemeColor(hex: "#FFFFFF"),
        playbackAccent: ThemeColor(hex: "#045241"),
        highlightBackground: ThemeColor(hex: "#B4E7CF"),
        highlightForeground: ThemeColor(hex: "#072B23"),
        readerBackground: ThemeColor(hex: "#FFFFFF"),
        readerForeground: ThemeColor(hex: "#0B1220"),
        badgeOKBackground: ThemeColor(hex: "#C6F6D5"),
        badgeOKForeground: ThemeColor(hex: "#0D4B24"),
        badgeWarningBackground: ThemeColor(hex: "#FDE68A"),
        badgeWarningForeground: ThemeColor(hex: "#6B2E06")
    )

    public static let sepia = ReaderColorPalette(
        theme: .sepia,
        contrast: .standard,
        displayName: ReaderTheme.sepia.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#EDE3D1"),
        surface: ThemeColor(hex: "#F7EFE0"),
        surfaceAlt: ThemeColor(hex: "#E5D9C3"),
        border: ThemeColor(hex: "#CFC0A3"),
        text: ThemeColor(hex: "#382C20"),
        textMuted: ThemeColor(hex: "#705E4B"),
        accent: ThemeColor(hex: "#A35229"),
        accentHover: ThemeColor(hex: "#8A421E"),
        accentForeground: ThemeColor(hex: "#FFFFFF"),
        playbackAccent: ThemeColor(hex: "#A35229"),
        highlightBackground: ThemeColor(hex: "#F1D29B"),
        highlightForeground: ThemeColor(hex: "#261A0E"),
        readerBackground: ThemeColor(hex: "#FAF4E8"),
        readerForeground: ThemeColor(hex: "#34281C"),
        badgeOKBackground: ThemeColor(hex: "#DAE8D3"),
        badgeOKForeground: ThemeColor(hex: "#245027"),
        badgeWarningBackground: ThemeColor(hex: "#F3DCB0"),
        badgeWarningForeground: ThemeColor(hex: "#7A4813")
    )

    public static let sepiaHighContrast = ReaderColorPalette(
        theme: .sepia,
        contrast: .increased,
        displayName: ReaderTheme.sepia.displayName,
        colorScheme: .light,
        background: ThemeColor(hex: "#EFE6D6"),
        surface: ThemeColor(hex: "#FAF2E3"),
        surfaceAlt: ThemeColor(hex: "#E1D1B5"),
        border: ThemeColor(hex: "#7A674D"),
        text: ThemeColor(hex: "#1E150C"),
        textMuted: ThemeColor(hex: "#4A3B2B"),
        accent: ThemeColor(hex: "#7D3B18"),
        accentHover: ThemeColor(hex: "#5F2B10"),
        accentForeground: ThemeColor(hex: "#FFFFFF"),
        playbackAccent: ThemeColor(hex: "#7D3B18"),
        highlightBackground: ThemeColor(hex: "#E8C178"),
        highlightForeground: ThemeColor(hex: "#1A1006"),
        readerBackground: ThemeColor(hex: "#FDF8EE"),
        readerForeground: ThemeColor(hex: "#1E150C"),
        badgeOKBackground: ThemeColor(hex: "#CBE0C2"),
        badgeOKForeground: ThemeColor(hex: "#163B19"),
        badgeWarningBackground: ThemeColor(hex: "#EECA88"),
        badgeWarningForeground: ThemeColor(hex: "#562F07")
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
        case (.light, .standard):
            .light
        case (.light, .increased):
            .lightHighContrast
        case (.sepia, .standard):
            .sepia
        case (.sepia, .increased):
            .sepiaHighContrast
        }
    }
}

public extension ReaderTheme {
    /// Resolves the semantic ``ReaderColorPalette`` for this theme and contrast mode.
    func palette(contrast: ReaderContrastMode = .standard) -> ReaderColorPalette {
        ReaderColorPalette.palette(for: self, contrast: contrast)
    }
}
