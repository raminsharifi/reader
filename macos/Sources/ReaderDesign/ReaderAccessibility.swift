import Foundation
import SwiftUI

/// Resolved system accessibility preferences driving contrast, motion, non-color cues, and type scaling.
public struct ReaderAccessibilityPreferences: Hashable, Sendable {
    public let contrast: ReaderContrastMode
    public let reduceMotion: Bool
    public let differentiateWithoutColor: Bool
    public let dynamicTypeSize: DynamicTypeSize
    public let legibilityWeight: LegibilityWeight?

    public static let standard = ReaderAccessibilityPreferences()

    public init(
        contrast: ReaderContrastMode = .standard,
        reduceMotion: Bool = false,
        differentiateWithoutColor: Bool = false,
        dynamicTypeSize: DynamicTypeSize = .large,
        legibilityWeight: LegibilityWeight? = nil
    ) {
        self.contrast = contrast
        self.reduceMotion = reduceMotion
        self.differentiateWithoutColor = differentiateWithoutColor
        self.dynamicTypeSize = dynamicTypeSize
        self.legibilityWeight = legibilityWeight
    }

    /// Whether active highlights should use a thicker underline cue in addition to background fill and gutter bar.
    public var highlightUsesThickUnderline: Bool {
        contrast == .increased || differentiateWithoutColor
    }

    /// Whether structural borders and badge outlines should be emphasized for legibility.
    public var prefersEmphasizedBorders: Bool {
        contrast == .increased || differentiateWithoutColor
    }

    /// Duration for smooth auto-scroll transitions (`0` when Reduce Motion is enabled).
    public var scrollAnimationDuration: TimeInterval {
        reduceMotion ? 0.0 : 0.18
    }

    /// SwiftUI animation for subtle state transitions (`nil` when Reduce Motion is enabled).
    public var transitionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }
}
