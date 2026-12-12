import AppKit
import ReaderCore
import SwiftUI

/// Adaptive, accessible typography system covering reading surfaces (Charter serif, 11–32 pt
/// in 2-point steps) and UI chrome, scaled cleanly with Dynamic Type and Bold Text preferences.
public struct ReaderTypography: Hashable, Sendable {
    public static let minimumFontSize = ReaderPreferences.fontSizeRange.lowerBound // 11
    public static let maximumFontSize = ReaderPreferences.fontSizeRange.upperBound // 32
    public static let defaultFontSize = ReaderPreferences.defaultFontSize          // 16
    public static let fontSizeStep = 2

    public static let readingFontFamilyName = "Charter"
    public static let headingScaleFactors: [CGFloat] = [1.62, 1.38, 1.22, 1.12, 1.05, 1.0]
    public static let bodyLineHeightMultiple: CGFloat = 1.45
    public static let headingLineHeightMultiple: CGFloat = 1.28
    public static let paragraphBottomSpacingFactor: CGFloat = 0.85
    public static let headingTopSpacingFactor: CGFloat = 0.5
    public static let quoteLeftIndentPoints: CGFloat = 18.0
    public static let listItemLeftIndentPoints: CGFloat = 17.0

    /// User-selected base reading size clamped to `11...32`.
    public let baseFontSize: Int
    public let dynamicTypeSize: DynamicTypeSize
    public let legibilityWeight: LegibilityWeight?

    public init(
        baseFontSize: Int = ReaderTypography.defaultFontSize,
        dynamicTypeSize: DynamicTypeSize = .large,
        legibilityWeight: LegibilityWeight? = nil
    ) {
        self.baseFontSize = Self.clampedFontSize(baseFontSize)
        self.dynamicTypeSize = dynamicTypeSize
        self.legibilityWeight = legibilityWeight
    }

    public static func clampedFontSize(_ value: Int) -> Int {
        min(max(value, minimumFontSize), maximumFontSize)
    }

    /// Steps a font size by `deltaSteps * 2` points, clamped to `11...32` (matching `MainWindow`).
    public static func steppedFontSize(from current: Int, deltaSteps: Int) -> Int {
        let clampedCurrent = clampedFontSize(current)
        let (delta, overflowDelta) = deltaSteps.multipliedReportingOverflow(by: fontSizeStep)
        if overflowDelta {
            return deltaSteps > 0 ? maximumFontSize : minimumFontSize
        }
        let (candidate, overflowSum) = clampedCurrent.addingReportingOverflow(delta)
        if overflowSum {
            return delta > 0 ? maximumFontSize : minimumFontSize
        }
        return clampedFontSize(candidate)
    }

    public static func increasedFontSize(from current: Int) -> Int {
        steppedFontSize(from: current, deltaSteps: 1)
    }

    public static func decreasedFontSize(from current: Int) -> Int {
        steppedFontSize(from: current, deltaSteps: -1)
    }

    public static func canIncreaseFontSize(from current: Int) -> Bool {
        clampedFontSize(current) < maximumFontSize
    }

    public static func canDecreaseFontSize(from current: Int) -> Bool {
        clampedFontSize(current) > minimumFontSize
    }

    /// Smooth Dynamic Type scale multiplier anchored at `1.0` for macOS default `.large`.
    public static func dynamicTypeMultiplier(for size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xSmall: 0.85
        case .small: 0.92
        case .medium: 0.96
        case .large: 1.0
        case .xLarge: 1.08
        case .xxLarge: 1.16
        case .xxxLarge: 1.25
        case .accessibility1: 1.38
        case .accessibility2: 1.52
        case .accessibility3: 1.68
        case .accessibility4: 1.84
        case .accessibility5: 2.0
        @unknown default: 1.0
        }
    }

    public var dynamicTypeScale: CGFloat {
        Self.dynamicTypeMultiplier(for: dynamicTypeSize)
    }

    public var isBoldTextEnabled: Bool {
        legibilityWeight == .bold
    }

    /// Effective reading body point size after Dynamic Type scaling.
    public var bodyPointSize: CGFloat {
        (CGFloat(baseFontSize) * dynamicTypeScale).rounded(.toNearestOrAwayFromZero)
    }

    /// Effective point size for heading levels `1...6` (clamped).
    public func headingPointSize(level: Int) -> CGFloat {
        let clampedLevel = min(max(level, 1), Self.headingScaleFactors.count)
        let factor = Self.headingScaleFactors[clampedLevel - 1]
        return (bodyPointSize * factor * 2.0).rounded() / 2.0
    }

    /// Subtle OCR semantic badge size proportional to body size.
    public var ocrTagPointSize: CGFloat {
        max(10.0, (bodyPointSize * 0.72).rounded(.toNearestOrAwayFromZero))
    }

    public var paragraphBottomSpacing: CGFloat {
        bodyPointSize * Self.paragraphBottomSpacingFactor
    }

    public var headingTopSpacing: CGFloat {
        bodyPointSize * Self.headingTopSpacingFactor
    }

    public var quoteLeftIndent: CGFloat {
        Self.quoteLeftIndentPoints * min(max(dynamicTypeScale, 1.0), 1.5)
    }

    public var listItemLeftIndent: CGFloat {
        Self.listItemLeftIndentPoints * min(max(dynamicTypeScale, 1.0), 1.5)
    }

    /// Resolves a Charter serif `NSFont` for the reading surface with automatic system serif fallback.
    public func readerNSFont(size: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
        let effectiveBold = bold || isBoldTextEnabled
        let candidateNames: [String] = switch (effectiveBold, italic) {
        case (true, true): ["Charter-BoldItalic", "Charter-BlackItalic"]
        case (true, false): ["Charter-Bold", "Charter-Black"]
        case (false, true): ["Charter-Italic"]
        case (false, false): ["Charter-Roman", "Charter"]
        }

        for name in candidateNames {
            if let font = NSFont(name: name, size: size) {
                return font
            }
        }

        var baseDescriptor = NSFont.systemFont(
            ofSize: size,
            weight: effectiveBold ? .bold : .regular
        ).fontDescriptor
        if let serifDescriptor = baseDescriptor.withDesign(.serif) {
            baseDescriptor = serifDescriptor
        }
        var traits: NSFontDescriptor.SymbolicTraits = []
        if effectiveBold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if !traits.isEmpty {
            baseDescriptor = baseDescriptor.withSymbolicTraits(traits)
        }
        return NSFont(descriptor: baseDescriptor, size: size)
            ?? NSFont.systemFont(ofSize: size, weight: effectiveBold ? .bold : .regular)
    }

    /// Resolves a UI sans-serif `NSFont` (used for inline OCR semantic tags).
    public func uiNSFont(size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
        let resolvedWeight: NSFont.Weight = isBoldTextEnabled && weight == .regular ? .semibold : weight
        return NSFont.systemFont(ofSize: size, weight: resolvedWeight)
    }

    /// Resolves a SwiftUI serif `Font` for reading previews and titles.
    public func readerSwiftUIFont(size: CGFloat, bold: Bool = false, italic: Bool = false) -> Font {
        let effectiveBold = bold || isBoldTextEnabled
        var font = Font.custom(Self.readingFontFamilyName, fixedSize: size)
        if effectiveBold {
            font = font.weight(.bold)
        }
        if italic {
            font = font.italic()
        }
        return font
    }

    // Scaled SwiftUI chrome typography tokens matching `desktop/reader.qss`
    public var uiBodyFont: Font {
        .system(size: (13.0 * dynamicTypeScale).rounded(), weight: isBoldTextEnabled ? .medium : .regular)
    }

    public var uiTitleFont: Font {
        .system(size: (15.0 * dynamicTypeScale).rounded(), weight: .bold)
    }

    public var uiSectionTitleFont: Font {
        .system(size: (16.0 * dynamicTypeScale).rounded(), weight: .bold)
    }

    public var uiMutedFont: Font {
        .system(size: (13.0 * dynamicTypeScale).rounded(), weight: isBoldTextEnabled ? .medium : .regular)
    }

    public var uiBadgeFont: Font {
        .system(size: (11.0 * dynamicTypeScale).rounded(), weight: .semibold)
    }

    public var brandFont: Font {
        .system(size: (19.0 * dynamicTypeScale).rounded(), weight: .bold)
    }

    public var eyebrowFont: Font {
        .system(size: (12.0 * dynamicTypeScale).rounded(), weight: .bold)
    }

    public var detailFont: Font {
        .system(size: (14.0 * dynamicTypeScale).rounded(), weight: isBoldTextEnabled ? .medium : .regular)
    }

    public var welcomeTitleFont: Font {
        readerSwiftUIFont(size: (38.0 * min(dynamicTypeScale, 1.35)).rounded())
    }

    public var featuredTitleFont: Font {
        readerSwiftUIFont(size: (29.0 * min(dynamicTypeScale, 1.35)).rounded())
    }
}
