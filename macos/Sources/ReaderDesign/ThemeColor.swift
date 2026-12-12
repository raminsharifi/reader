import AppKit
import Foundation
import SwiftUI

/// Deterministic sRGB color token supporting SwiftUI, AppKit, and WCAG contrast inspection.
public struct ThemeColor: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = min(max(red, 0.0), 1.0)
        self.green = min(max(green, 0.0), 1.0)
        self.blue = min(max(blue, 0.0), 1.0)
        self.alpha = min(max(alpha, 0.0), 1.0)
    }

    /// Initializes a color from a 6-digit (`#RRGGBB`) or 8-digit (`#RRGGBBAA`) hexadecimal string.
    public init(hex: String, alpha: Double? = nil) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        var value: UInt64 = 0
        let scanner = Scanner(string: stripped)
        guard scanner.scanHexInt64(&value) else {
            self.init(red: 0, green: 0, blue: 0, alpha: alpha ?? 1.0)
            return
        }

        switch stripped.count {
        case 6:
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            self.init(red: r, green: g, blue: b, alpha: alpha ?? 1.0)
        case 8:
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            self.init(red: r, green: g, blue: b, alpha: alpha ?? a)
        default:
            self.init(red: 0, green: 0, blue: 0, alpha: alpha ?? 1.0)
        }
    }

    /// Canonical uppercase `#RRGGBB` string representation (ignoring alpha when opaque).
    public var hexString: String {
        let r = Int((red * 255.0).rounded())
        let g = Int((green * 255.0).rounded())
        let b = Int((blue * 255.0).rounded())
        if alpha < 0.999 {
            let a = Int((alpha * 255.0).rounded())
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// SwiftUI sRGB `Color`.
    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    /// AppKit sRGB `NSColor`.
    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// Returns a copy with an adjusted alpha channel.
    public func withAlpha(_ newAlpha: Double) -> ThemeColor {
        ThemeColor(red: red, green: green, blue: blue, alpha: newAlpha)
    }

    /// Linearly blends this color toward `other` by `fraction` (`0...1`) in sRGB space.
    public func blended(toward other: ThemeColor, fraction: Double) -> ThemeColor {
        let t = min(max(fraction, 0.0), 1.0)
        return ThemeColor(
            red: red + (other.red - red) * t,
            green: green + (other.green - green) * t,
            blue: blue + (other.blue - blue) * t,
            alpha: alpha + (other.alpha - alpha) * t
        )
    }

    /// WCAG 2.1 relative luminance in `[0.0, 1.0]`.
    public var relativeLuminance: Double {
        func linearize(_ channel: Double) -> Double {
            if channel <= 0.04045 {
                return channel / 12.92
            }
            return pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    /// WCAG 2.1 contrast ratio against `other` in `[1.0, 21.0]`.
    public func contrastRatio(against other: ThemeColor) -> Double {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }
}
