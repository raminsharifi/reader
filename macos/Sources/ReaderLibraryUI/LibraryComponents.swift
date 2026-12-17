import ReaderCore
import ReaderDesign
import SwiftUI

/// Slim themed progress bar matching `QProgressBar#SectionProgress` in `desktop/reader.qss`.
struct LibraryProgressTrackView: View {
    let fraction: Double
    let style: ReaderThemeStyle
    let height: CGFloat

    init(fraction: Double, style: ReaderThemeStyle, height: CGFloat = 4) {
        self.fraction = min(max(fraction, 0.0), 1.0)
        self.style = style
        self.height = height
    }

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(max(fraction, 0.0), 1.0)
            let fillWidth = max(clamped > 0 ? height : 0, proxy.size.width * clamped)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(style.palette.border.color)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                style.palette.progressAccent.color,
                                style.palette.auroraSecondary.color,
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: fillWidth)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Deterministic WCAG-validated color tokens for document format tags (`EPUB` / `PDF`).
public struct LibraryFormatTagColors: Hashable, Sendable {
    public let background: ThemeColor
    public let foreground: ThemeColor
    public let border: ThemeColor

    public init(background: ThemeColor, foreground: ThemeColor, border: ThemeColor) {
        self.background = background
        self.foreground = foreground
        self.border = border
    }

    /// Resolves pill format tag colors guaranteeing >= 4.5:1 text contrast across all themes.
    public static func resolvePill(
        in palette: ReaderColorPalette,
        isHighlighted: Bool
    ) -> LibraryFormatTagColors {
        if isHighlighted {
            return LibraryFormatTagColors(
                background: palette.highlightBackground,
                foreground: palette.highlightForeground,
                border: palette.accent
            )
        }
        let background = palette.surfaceAlt
        let foreground = palette.textMuted.contrastRatio(against: background) >= 4.5
            ? palette.textMuted
            : palette.text
        return LibraryFormatTagColors(
            background: background,
            foreground: foreground,
            border: palette.border
        )
    }

    /// Resolves inline sidebar format tag foreground guaranteeing >= 4.5:1 contrast on active,
    /// hovered, and resting row surfaces across all themes.
    public static func resolveInline(
        in palette: ReaderColorPalette,
        isActive: Bool,
        isHovered: Bool
    ) -> (foreground: ThemeColor, background: ThemeColor) {
        if isActive {
            return (palette.highlightForeground, palette.highlightBackground)
        }
        let background = isHovered ? palette.surfaceAlt : palette.surface
        if palette.accent.contrastRatio(against: background) >= 4.5 {
            return (palette.accent, background)
        }
        if palette.accentHover.contrastRatio(against: background) >= 4.5 {
            return (palette.accentHover, background)
        }
        return (palette.text, background)
    }
}

/// Compact format tag (`EPUB` / `PDF`) rendered with crisp borders and contrast across all themes.
struct LibraryFormatTagView: View {
    let formatName: String
    let style: ReaderThemeStyle
    let isHighlighted: Bool

    init(formatName: String, style: ReaderThemeStyle, isHighlighted: Bool = false) {
        self.formatName = formatName
        self.style = style
        self.isHighlighted = isHighlighted
    }

    var body: some View {
        let colors = LibraryFormatTagColors.resolvePill(
            in: style.palette,
            isHighlighted: isHighlighted
        )

        Text(formatName)
            .font(style.typography.uiBadgeFont)
            .foregroundStyle(colors.foreground.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(colors.background.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(colors.border.color, lineWidth: style.borderWidth)
            )
            .lineLimit(1)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// Inline recoverable error banner with non-color warning icon, optional retry, and optional dismiss.
public struct LibraryErrorBannerView: View {
    private let error: LibraryBannerError
    private let style: ReaderThemeStyle
    private let compact: Bool
    private let containerID: String
    private let retryButtonID: String
    private let dismissButtonID: String
    private let onRetry: (@MainActor @Sendable () -> Void)?
    private let onDismiss: (@MainActor @Sendable () -> Void)?

    @FocusState private var isDismissFocused: Bool

    public init(
        error: LibraryBannerError,
        style: ReaderThemeStyle,
        compact: Bool = false,
        containerID: String = LibraryAccessibilityID.welcomeErrorBanner,
        retryButtonID: String = LibraryAccessibilityID.welcomeErrorRetryButton,
        dismissButtonID: String = LibraryAccessibilityID.welcomeErrorDismissButton,
        onRetry: (@MainActor @Sendable () -> Void)? = nil,
        onDismiss: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.error = error
        self.style = style
        self.compact = compact
        self.containerID = containerID
        self.retryButtonID = retryButtonID
        self.dismissButtonID = dismissButtonID
        self.onRetry = onRetry
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let palette = style.palette
        let showRetry = error.canRetry && onRetry != nil
        let showDismiss = error.canDismiss && onDismiss != nil

        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(compact ? style.typography.uiBodyFont.weight(.semibold) : style.typography.uiTitleFont)
                    .foregroundStyle(palette.badgeWarningForeground.color)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(error.title)
                        .font(compact ? style.typography.uiBodyFont.weight(.semibold) : style.typography.uiTitleFont)
                        .foregroundStyle(palette.badgeWarningForeground.color)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(error.message)
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.text.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                if showDismiss, let onDismiss {
                    Button {
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(style.typography.uiBadgeFont)
                            .foregroundStyle(palette.badgeWarningForeground.color)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isDismissFocused ? palette.surface.color.opacity(0.6) : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        isDismissFocused ? palette.focusRing.color : Color.clear,
                                        lineWidth: style.metrics.emphasizedBorderWidth
                                    )
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($isDismissFocused)
                    .help("Dismiss error")
                    .accessibilityLabel("Dismiss error")
                    .accessibilityIdentifier(dismissButtonID)
                }
            }

            if showRetry, let onRetry {
                HStack(spacing: 8) {
                    Button("Retry") {
                        onRetry()
                    }
                    .buttonStyle(ReaderButtonStyle(variant: .secondary))
                    .accessibilityIdentifier(retryButtonID)
                }
            }
        }
        .padding(compact ? 10 : 14)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.badgeWarningBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Warning: \(error.title). \(error.message)")
        .accessibilityIdentifier(containerID)
    }
}

/// Interactive row for a recent document inside the welcome list or sidebar list.
///
/// Open/resume and remove actions are placed as sibling buttons so click targets, Tab focus,
/// and VoiceOver actions remain completely independent and deterministic.
struct LibraryDocumentRowView: View {
    enum LayoutStyle {
        case welcome
        case sidebar
    }

    let presentation: LibraryEntryPresentation
    let layoutStyle: LayoutStyle
    let style: ReaderThemeStyle
    let isCompactWidth: Bool
    let onOpen: @MainActor @Sendable (LibraryEntry) -> Void
    let onRemove: @MainActor @Sendable (LibraryEntry) -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var isHovered: Bool = false
    @State private var isOpenHovered = false
    @FocusState private var focusedControl: RowFocusControl?

    private enum RowFocusControl: Hashable {
        case open
        case remove
    }

    var body: some View {
        let palette = style.palette
        let isRowFocused = focusedControl != nil
        let motion = LibraryMotion(style: style, systemReduceMotion: systemReduceMotion)
        let coverSize: LibraryBookCoverSize = layoutStyle == .welcome ? .regular : .compact
        let rowID = layoutStyle == .welcome
            ? LibraryAccessibilityID.welcomeRecentRow(for: presentation.entry.filePath)
            : LibraryAccessibilityID.sidebarRow(for: presentation.entry.filePath)
        let openID = layoutStyle == .welcome
            ? LibraryAccessibilityID.welcomeRecentOpenButton(for: presentation.entry.filePath)
            : LibraryAccessibilityID.sidebarOpenButton(for: presentation.entry.filePath)
        let removeID = layoutStyle == .welcome
            ? LibraryAccessibilityID.welcomeRecentRemoveButton(for: presentation.entry.filePath)
            : LibraryAccessibilityID.sidebarRemoveButton(for: presentation.entry.filePath)

        HStack(alignment: .center, spacing: layoutStyle == .welcome ? 14 : 10) {
            Button {
                onOpen(presentation.entry)
            } label: {
                HStack(alignment: .center, spacing: layoutStyle == .welcome ? 14 : 10) {
                    LibraryBookCoverView(
                        presentation: presentation,
                        size: coverSize,
                        style: style
                    )
                    .modifier(LibraryCoverHighlight(
                        size: coverSize,
                        style: style,
                        highlighted: isOpenHovered && presentation.canOpen,
                        motion: motion
                    ))

                    rowTextColumn
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!presentation.canOpen)
            .focused($focusedControl, equals: .open)
            .onHover { isOpenHovered = $0 }
            .help(presentation.entry.filePath)
            .accessibilityLabel(presentation.accessibilityLabel)
            .accessibilityHint(presentation.accessibilityHint)
            .accessibilityIdentifier(openID)

            trailingAccessory(removeID: removeID)
        }
        .padding(.horizontal, layoutStyle == .welcome ? 14 : 10)
        .padding(.vertical, layoutStyle == .welcome ? 11 : 8)
        .background(
            rowBackground(palette: palette)
                .animation(motion.response, value: isHovered)
        )
        .overlay(
            RoundedRectangle(cornerRadius: layoutStyle == .welcome ? 10 : 8, style: .continuous)
                .strokeBorder(
                    rowBorderColor(palette: palette, isFocused: isRowFocused),
                    lineWidth: rowBorderWidth(isFocused: isRowFocused)
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button {
                onOpen(presentation.entry)
            } label: {
                Label(
                    presentation.isActive ? "Show Current Document" : "Resume Reading",
                    systemImage: "book.fill"
                )
            }
            .disabled(!presentation.canOpen)

            Divider()

            Button(role: .destructive) {
                onRemove(presentation.entry)
            } label: {
                Label("Remove from Recent Documents", systemImage: "trash")
            }
            .disabled(!presentation.canRemove)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(rowID)
    }

    @ViewBuilder
    private var rowTextColumn: some View {
        let palette = style.palette
        let titleColor = presentation.isActive ? palette.highlightForeground : palette.text
        let subtitleColor = presentation.isActive ? palette.highlightForeground.withAlpha(0.86) : palette.textMuted

        VStack(alignment: .leading, spacing: layoutStyle == .welcome ? 4 : 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(presentation.displayTitle)
                    .font(
                        layoutStyle == .welcome
                            ? style.typography.uiTitleFont
                            : style.typography.uiBodyFont.weight(presentation.isActive ? .semibold : .medium)
                    )
                    .foregroundStyle(presentation.isUnavailable ? palette.textMuted.color : titleColor.color)
                    .lineLimit(layoutStyle == .welcome ? 2 : 2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)

                if presentation.isActive && !isCompactWidth && layoutStyle == .welcome {
                    ReaderStatusBadge("Open", variant: .ok, symbolName: "book.fill")
                }
            }

            if layoutStyle == .welcome {
                HStack(alignment: .center, spacing: 8) {
                    LibraryFormatTagView(
                        formatName: presentation.formatDisplayName,
                        style: style,
                        isHighlighted: presentation.isActive
                    )

                    Text(presentation.rowMetadataLine)
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(subtitleColor.color)
                        .lineLimit(isCompactWidth ? 2 : 1)
                        .truncationMode(.tail)
                }

                if let fraction = presentation.progressFraction, !presentation.isUnavailable {
                    HStack(spacing: 7) {
                        RadialProgressRingGauge(
                            fraction: fraction,
                            diameter: 14,
                            lineWidth: 1.8,
                            showsCenterDiamond: false
                        )
                        .readerThemeStyle(style)

                        LibraryProgressTrackView(fraction: fraction, style: style, height: 3)
                            .frame(maxWidth: 170)
                    }
                    .padding(.top, 2)
                }
            } else {
                let inlineTagColors = LibraryFormatTagColors.resolveInline(
                    in: palette,
                    isActive: presentation.isActive,
                    isHovered: isHovered && presentation.canOpen
                )
                HStack(spacing: 5) {
                    Text(presentation.formatDisplayName)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(inlineTagColors.foreground.color)
                    Text("·")
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(subtitleColor.color)
                    Text(presentation.compactProgressLabel)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(subtitleColor.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            if presentation.isUnavailable {
                ReaderStatusBadge(
                    "File unavailable",
                    variant: .warning,
                    symbolName: "exclamationmark.triangle.fill"
                )
                .padding(.top, 2)
            } else if presentation.isActive && (layoutStyle == .sidebar || isCompactWidth) {
                HStack(spacing: 4) {
                    Image(systemName: "book.fill")
                        .font(style.typography.uiBadgeFont)
                        .accessibilityHidden(true)
                    Text("Current")
                        .font(style.typography.uiBadgeFont)
                }
                .foregroundStyle(palette.highlightForeground.color)
            }
        }
    }

    @ViewBuilder
    private func trailingAccessory(removeID: String) -> some View {
        let palette = style.palette

        HStack(spacing: 8) {
            if let lastOpened = presentation.lastOpenedDescription,
               layoutStyle == .welcome,
               !isCompactWidth,
               !presentation.isOpening,
               !presentation.isRemoving {
                Text(lastOpened)
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(1)
                    .fixedSize()
            }

            if presentation.isOpening || presentation.isRemoving {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 24, height: 24)
                    .accessibilityLabel(presentation.isOpening ? "Opening document" : "Removing document")
            } else {
                Button {
                    onRemove(presentation.entry)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            focusedControl == .remove || isHovered
                                ? palette.text.color
                                : palette.textMuted.color
                        )
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(
                                    focusedControl == .remove
                                        ? palette.highlightBackground.color
                                        : (isHovered ? palette.surfaceAlt.color : Color.clear)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(
                                    focusedControl == .remove ? palette.focusRing.color : Color.clear,
                                    lineWidth: style.metrics.emphasizedBorderWidth
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!presentation.canRemove)
                .focused($focusedControl, equals: .remove)
                .help("Remove from Recent Documents")
                .accessibilityLabel(presentation.removeAccessibilityLabel)
                .accessibilityHint("Removes this entry from your recent documents list without deleting the file.")
                .accessibilityIdentifier(removeID)
            }
        }
    }

    private func rowBackground(palette: ReaderColorPalette) -> some View {
        let radius: CGFloat = layoutStyle == .welcome ? 10 : 8
        let fill: Color
        if presentation.isActive {
            fill = palette.highlightBackground.color
        } else if isHovered && presentation.canOpen {
            fill = palette.surfaceAlt.color
        } else {
            fill = Color.clear
        }
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(fill)
    }

    private func rowBorderColor(palette: ReaderColorPalette, isFocused: Bool) -> Color {
        if isFocused {
            return palette.focusRing.color
        }
        if presentation.isActive && style.accessibility.prefersEmphasizedBorders {
            return palette.accent.color
        }
        return Color.clear
    }

    private func rowBorderWidth(isFocused: Bool) -> CGFloat {
        if isFocused {
            return style.metrics.emphasizedBorderWidth
        }
        if presentation.isActive && style.accessibility.prefersEmphasizedBorders {
            return style.borderWidth
        }
        return 0
    }
}
