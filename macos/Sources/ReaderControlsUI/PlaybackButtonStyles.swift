import ReaderDesign
import SwiftUI

/// Compact square transport icon button style matching `QPushButton[transport="true"]` in `reader.qss`.
struct TransportIconButtonStyle: ButtonStyle {
    let isCompact: Bool

    @ResolvedControlsThemeStyle private var style
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    init(isCompact: Bool = false) {
        self.isCompact = isCompact
    }

    func makeBody(configuration: Configuration) -> some View {
        let palette = style.palette
        let scale = min(max(style.typography.dynamicTypeScale, 1.0), isCompact ? 1.25 : 1.4)
        let baseDimension: CGFloat = isCompact ? 30 : 36
        let dimension = (baseDimension * scale).rounded()

        let background = resolvedBackground(palette: palette, isPressed: configuration.isPressed)
        let foreground = isEnabled ? palette.text : palette.textMuted
        let border = resolvedBorder(palette: palette)

        configuration.label
            .font(.system(size: ((isCompact ? 13.5 : 15.0) * scale).rounded(), weight: .semibold))
            .foregroundStyle(foreground.color)
            .scaleEffect(configuration.isPressed && !style.accessibility.reduceMotion ? 0.88 : 1)
            .frame(width: dimension, height: dimension)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(background.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(border.color, lineWidth: style.borderWidth)
            )
            .opacity(isEnabled ? 1.0 : 0.62)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(style.accessibility.transitionAnimation, value: configuration.isPressed)
            .animation(style.accessibility.transitionAnimation, value: isHovered)
    }

    private func resolvedBackground(palette: ReaderColorPalette, isPressed: Bool) -> ThemeColor {
        guard isEnabled else { return palette.background }
        if isPressed { return palette.highlightBackground }
        if isHovered { return palette.surface }
        return palette.surfaceAlt
    }

    private func resolvedBorder(palette: ReaderColorPalette) -> ThemeColor {
        guard isEnabled else { return palette.border }
        if isHovered { return palette.accent }
        return palette.border
    }
}

/// Prominent primary pill style matching `QPushButton#PlayPause` in `reader.qss`.
struct TransportPlayPauseButtonStyle: ButtonStyle {
    let isCompact: Bool

    @ResolvedControlsThemeStyle private var style
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    init(isCompact: Bool = false) {
        self.isCompact = isCompact
    }

    func makeBody(configuration: Configuration) -> some View {
        let palette = style.palette
        let scale = min(max(style.typography.dynamicTypeScale, 1.0), isCompact ? 1.25 : 1.4)
        let minWidth: CGFloat = (isCompact ? 74 : 92) * scale
        let minHeight: CGFloat = (isCompact ? 30 : 36) * scale

        let background: ThemeColor
        let foreground: ThemeColor
        let border: ThemeColor

        if !isEnabled {
            background = palette.surfaceAlt
            foreground = palette.textMuted
            border = palette.border
        } else if configuration.isPressed || isHovered {
            background = palette.accentHover
            foreground = palette.accentForeground
            border = palette.accentHover
        } else {
            background = palette.primary
            foreground = palette.accentForeground
            border = palette.accent
        }

        return configuration.label
            .font(style.typography.uiBodyFont.weight(.semibold))
            .foregroundStyle(foreground.color)
            .scaleEffect(configuration.isPressed && !style.accessibility.reduceMotion ? 0.94 : 1)
            .padding(.horizontal, isCompact ? 12 : 15)
            .padding(.vertical, isCompact ? 6 : 8)
            .frame(minWidth: minWidth, minHeight: minHeight)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        isEnabled
                            ? LinearGradient(
                                colors: [
                                    background.color,
                                    background.blended(toward: palette.auroraSecondary, fraction: 0.22).color,
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            : LinearGradient(
                                colors: [background.color, background.color],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                    )
                    .shadow(
                        color: isEnabled ? palette.accent.color.opacity(isHovered ? 0.42 : 0.24) : .clear,
                        radius: isHovered ? 8 : 5,
                        x: 0,
                        y: 1.5
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isEnabled && isHovered ? palette.foilAccent.color : border.color,
                        lineWidth: style.borderWidth
                    )
            )
            .opacity(isEnabled ? 1.0 : 0.72)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(style.accessibility.transitionAnimation, value: configuration.isPressed)
            .animation(style.accessibility.transitionAnimation, value: isHovered)
    }
}

/// Compact themed secondary/checkable pill button style for utility controls (queue, mute, voice, stepper).
struct CompactControlButtonStyle: ButtonStyle {
    let isChecked: Bool
    let isSquare: Bool
    let isWarning: Bool

    @ResolvedControlsThemeStyle private var style
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    init(isChecked: Bool = false, isSquare: Bool = false, isWarning: Bool = false) {
        self.isChecked = isChecked
        self.isSquare = isSquare
        self.isWarning = isWarning
    }

    func makeBody(configuration: Configuration) -> some View {
        let palette = style.palette
        let scale = min(max(style.typography.dynamicTypeScale, 1.0), 1.4)
        let colors = resolvedColors(palette: palette, isPressed: configuration.isPressed)
        let cornerRadius = style.metrics.controlCornerRadius

        configuration.label
            .font(style.typography.uiBodyFont.weight(isChecked || isWarning ? .semibold : .medium))
            .foregroundStyle(colors.foreground.color)
            .padding(.horizontal, isSquare ? 6 : 10)
            .padding(.vertical, 5)
            .frame(minWidth: isSquare ? (28 * scale).rounded() : nil, minHeight: (28 * scale).rounded())
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(colors.background.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(colors.border.color, lineWidth: style.borderWidth)
            )
            .opacity(isEnabled ? 1.0 : 0.65)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(style.accessibility.transitionAnimation, value: configuration.isPressed)
            .animation(style.accessibility.transitionAnimation, value: isHovered)
    }

    private func resolvedColors(
        palette: ReaderColorPalette,
        isPressed: Bool
    ) -> (background: ThemeColor, foreground: ThemeColor, border: ThemeColor) {
        guard isEnabled else {
            return (palette.background, palette.textMuted, palette.border)
        }
        if isChecked {
            let bg = isPressed ? palette.accentHover : palette.primary
            return (bg, palette.accentForeground, bg)
        }
        if isWarning {
            let bg = isPressed ? palette.accent : palette.badgeWarningBackground
            let fg = isPressed ? palette.accentForeground : palette.badgeWarningForeground
            let border = isPressed ? palette.accent : palette.badgeWarningForeground
            return (bg, fg, border)
        }
        let bg: ThemeColor
        if isPressed {
            bg = palette.highlightBackground
        } else if isHovered {
            bg = palette.surface
        } else {
            bg = palette.surfaceAlt
        }
        let border = isHovered ? palette.accent : palette.border
        return (bg, palette.text, border)
    }
}
