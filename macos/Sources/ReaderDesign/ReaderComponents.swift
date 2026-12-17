import SwiftUI

/// Semantic status badge variants matching `reader.qss` (`ok`, `warn`, `neutral`) with non-color SF Symbol cues.
public enum ReaderBadgeVariant: String, Hashable, Sendable, CaseIterable {
    case ok
    case warning
    case neutral

    public var defaultSymbolName: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .neutral: "info.circle"
        }
    }

    public var accessibilityPrefix: String {
        switch self {
        case .ok: "Ready"
        case .warning: "Attention needed"
        case .neutral: "Status"
        }
    }
}

/// Accessible status pill pairing theme colors with an icon and explicit outline so status
/// is never communicated by color alone.
public struct ReaderStatusBadge: View {
    private let text: String
    private let variant: ReaderBadgeVariant
    private let symbolName: String?

    @ResolvedReaderThemeStyle private var style

    public init(
        _ text: String,
        variant: ReaderBadgeVariant = .neutral,
        symbolName: String? = nil
    ) {
        self.text = text
        self.variant = variant
        self.symbolName = symbolName
    }

    public var body: some View {
        let palette = style.palette
        let background: ThemeColor
        let foreground: ThemeColor
        let border: ThemeColor?

        switch variant {
        case .ok:
            background = palette.badgeOKBackground
            foreground = palette.badgeOKForeground
            border = style.accessibility.prefersEmphasizedBorders ? foreground : nil
        case .warning:
            background = palette.badgeWarningBackground
            foreground = palette.badgeWarningForeground
            border = foreground
        case .neutral:
            background = palette.surfaceAlt
            foreground = palette.textMuted
            border = palette.border
        }

        return HStack(spacing: 5) {
            Image(systemName: symbolName ?? variant.defaultSymbolName)
                .font(style.typography.uiBadgeFont)
                .accessibilityHidden(true)
            Text(text)
                .font(style.typography.uiBadgeFont)
                .lineLimit(1)
        }
        .foregroundStyle(foreground.color)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.pillCornerRadius, style: .continuous)
                .fill(background.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.pillCornerRadius, style: .continuous)
                .strokeBorder(
                    border?.color ?? .clear,
                    lineWidth: border == nil ? 0 : style.borderWidth
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(variant.accessibilityPrefix): \(text)")
    }
}

/// Button emphasis variants matching `reader.qss`.
public enum ReaderButtonVariant: Hashable, Sendable {
    case secondary
    case primary
    case needsOCR
}

/// Semantic SwiftUI button style synchronized with ``ReaderThemeStyle`` and Reduce Motion.
public struct ReaderButtonStyle: ButtonStyle {
    public let variant: ReaderButtonVariant
    public let isChecked: Bool

    @ResolvedReaderThemeStyle private var style
    @Environment(\.isEnabled) private var isEnabled

    public init(variant: ReaderButtonVariant = .secondary, isChecked: Bool = false) {
        self.variant = variant
        self.isChecked = isChecked
    }

    public func makeBody(configuration: Configuration) -> some View {
        let palette = style.palette
        let colors = resolvedColors(palette: palette, isPressed: configuration.isPressed)

        configuration.label
            .font(style.typography.uiBodyFont.weight(isProminent ? .semibold : .medium))
            .foregroundStyle(colors.foreground.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                    .fill(colors.background.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                    .strokeBorder(colors.border.color, lineWidth: style.borderWidth)
            )
            .opacity(isEnabled ? 1.0 : 0.72)
            .animation(style.accessibility.transitionAnimation, value: configuration.isPressed)
    }

    private var isProminent: Bool {
        variant == .primary || variant == .needsOCR || isChecked
    }

    private func resolvedColors(
        palette: ReaderColorPalette,
        isPressed: Bool
    ) -> (background: ThemeColor, foreground: ThemeColor, border: ThemeColor) {
        guard isEnabled else {
            return (palette.background, palette.textMuted, palette.border)
        }
        if isChecked {
            return (palette.accent, palette.accentForeground, palette.accent)
        }
        switch variant {
        case .primary:
            let bg = isPressed ? palette.accentHover : palette.primary
            return (bg, palette.accentForeground, bg)
        case .needsOCR:
            if isPressed {
                return (palette.accent, palette.accentForeground, palette.accent)
            }
            return (palette.badgeWarningBackground, palette.badgeWarningForeground, palette.badgeWarningForeground)
        case .secondary:
            let bg = isPressed ? palette.highlightBackground : palette.surfaceAlt
            return (bg, palette.text, palette.border)
        }
    }
}

private struct ReaderSurfaceCardModifier: ViewModifier {
    let cornerRadius: CGFloat?

    @ResolvedReaderThemeStyle private var style

    func body(content: Content) -> some View {
        let radius = cornerRadius ?? style.metrics.cardCornerRadius
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(style.palette.surface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(style.palette.border.color, lineWidth: style.borderWidth)
            )
    }
}

public extension View {
    /// Applies themed card background and border matching `MetadataCard` / `SidebarCard` in `reader.qss`.
    func readerSurfaceCard(cornerRadius: CGFloat? = nil) -> some View {
        modifier(ReaderSurfaceCardModifier(cornerRadius: cornerRadius))
    }
}
