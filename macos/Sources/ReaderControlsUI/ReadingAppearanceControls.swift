import ReaderCore
import ReaderDesign
import SwiftUI

// MARK: - Theme Swatch

/// Miniature palette preview swatch illustrating a theme's reading surface and accent.
struct ReaderThemeSwatch: View {
    let theme: ReaderTheme
    let contrast: ReaderContrastMode
    let isSelected: Bool

    var body: some View {
        let swatchPalette = theme.palette(contrast: contrast)
        ZStack {
            Circle()
                .fill(swatchPalette.readerBackground.color)
                .frame(width: 14, height: 14)

            Circle()
                .fill(swatchPalette.accent.color)
                .frame(width: 6, height: 6)
        }
        .overlay(
            Circle()
                .strokeBorder(
                    isSelected ? swatchPalette.accent.color : swatchPalette.border.color,
                    lineWidth: isSelected ? 1.5 : 1.0
                )
        )
        .accessibilityHidden(true)
    }
}

/// Interactive button style for individual theme pills inside ``ThemeSelectorControl``.
private struct ThemeOptionButtonStyle: ButtonStyle {
    let isSelected: Bool

    @ResolvedControlsThemeStyle private var style
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = style.palette
        let innerRadius = max(style.metrics.controlCornerRadius - 2, 4)

        let backgroundColor: Color = if isSelected {
            palette.highlightBackground.color
        } else if isEnabled && (configuration.isPressed || isHovered) {
            palette.surface.color
        } else {
            .clear
        }

        let borderColor: Color = if isSelected {
            palette.accent.color
        } else if isEnabled && isHovered {
            palette.border.color
        } else {
            .clear
        }

        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .font(style.typography.uiBodyFont.weight(isSelected ? .semibold : .medium))
            .foregroundStyle(
                isSelected
                    ? palette.highlightForeground.color
                    : (isEnabled ? palette.text.color : palette.textMuted.color)
            )
            .background(
                RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: style.borderWidth)
            )
            .contentShape(RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(style.accessibility.transitionAnimation, value: isHovered)
            .animation(style.accessibility.transitionAnimation, value: configuration.isPressed)
    }
}

// MARK: - Theme Selector Control

/// Reusable native macOS theme selector covering Obsidian Dark, Light, and Sepia.
///
/// Adapts between inline segmented pills with palette swatches and a compact menu on narrow layouts.
public struct ThemeSelectorControl: View {
    public let selectedTheme: ReaderTheme
    public let isEnabled: Bool
    public let selectorStyle: ThemeSelectorStyle
    public let isCompact: Bool
    public let onSelectTheme: @MainActor @Sendable (ReaderTheme) -> Void

    @ResolvedControlsThemeStyle private var style

    public init(
        selectedTheme: ReaderTheme,
        isEnabled: Bool = true,
        selectorStyle: ThemeSelectorStyle = .adaptive,
        isCompact: Bool = false,
        onSelectTheme: @escaping @MainActor @Sendable (ReaderTheme) -> Void
    ) {
        self.selectedTheme = selectedTheme
        self.isEnabled = isEnabled
        self.selectorStyle = selectorStyle
        self.isCompact = isCompact
        self.onSelectTheme = onSelectTheme
    }

    public init(
        selection: Binding<ReaderTheme>,
        isEnabled: Bool = true,
        selectorStyle: ThemeSelectorStyle = .adaptive,
        isCompact: Bool = false
    ) {
        self.init(
            selectedTheme: selection.wrappedValue,
            isEnabled: isEnabled,
            selectorStyle: selectorStyle,
            isCompact: isCompact,
            onSelectTheme: { selection.wrappedValue = $0 }
        )
    }

    private var usesMenuPresentation: Bool {
        switch selectorStyle {
        case .segmented:
            false
        case .menu:
            true
        case .adaptive:
            isCompact || style.accessibility.dynamicTypeSize.isAccessibilitySize
        }
    }

    public var body: some View {
        Group {
            if usesMenuPresentation {
                menuSelector
            } else {
                segmentedSelector
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reading theme")
        .accessibilityIdentifier(ControlsAccessibilityID.themeSelector)
    }

    private var segmentedSelector: some View {
        let palette = style.palette
        let cornerRadius = style.metrics.controlCornerRadius

        return HStack(spacing: 4) {
            ForEach(ReaderTheme.allCases, id: \.self) { theme in
                let isSelected = theme == selectedTheme
                Button {
                    onSelectTheme(theme)
                } label: {
                    HStack(spacing: 5) {
                        ReaderThemeSwatch(
                            theme: theme,
                            contrast: style.accessibility.contrast,
                            isSelected: isSelected
                        )

                        Text(shortLabel(for: theme))
                            .lineLimit(1)

                        if isSelected && style.accessibility.differentiateWithoutColor {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(ThemeOptionButtonStyle(isSelected: isSelected))
                .disabled(!isEnabled)
                .help("Switch reading theme to \(theme.displayName)")
                .accessibilityLabel(theme.displayName)
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityIdentifier(ControlsAccessibilityID.themeOption(theme))
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(palette.surfaceAlt.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .opacity(isEnabled ? 1.0 : 0.65)
        .animation(style.accessibility.transitionAnimation, value: selectedTheme)
    }

    private var menuSelector: some View {
        let palette = style.palette
        let cornerRadius = style.metrics.controlCornerRadius

        return Menu {
            ForEach(ReaderTheme.allCases, id: \.self) { theme in
                Button {
                    onSelectTheme(theme)
                } label: {
                    HStack {
                        Text(theme.displayName)
                        if theme == selectedTheme {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .accessibilityIdentifier(ControlsAccessibilityID.themeOption(theme))
            }
        } label: {
            HStack(spacing: 6) {
                ReaderThemeSwatch(
                    theme: selectedTheme,
                    contrast: style.accessibility.contrast,
                    isSelected: true
                )

                Text(selectedTheme.displayName)
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(isEnabled ? palette.text.color : palette.textMuted.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.surfaceAlt.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!isEnabled)
        .help("Choose reading theme")
        .accessibilityLabel("Reading theme")
        .accessibilityValue(selectedTheme.displayName)
        .accessibilityIdentifier(ControlsAccessibilityID.themeMenuButton)
    }

    private func shortLabel(for theme: ReaderTheme) -> String {
        switch theme {
        case .dark: "Dark"
        case .light: "Light"
        case .sepia: "Sepia"
        }
    }
}

// MARK: - Typography Stepper Control (11–32 pt)

/// Reusable reading font-size stepper enforcing legacy 11–32 pt bounds in 2-point increments via ``ReaderTypography``.
public struct TypographyStepperControl: View {
    public let fontSize: Int
    public let isEnabled: Bool
    public let onChangeFontSize: @MainActor @Sendable (Int) -> Void

    @ResolvedControlsThemeStyle private var style

    public init(
        fontSize: Int,
        isEnabled: Bool = true,
        onChangeFontSize: @escaping @MainActor @Sendable (Int) -> Void
    ) {
        self.fontSize = ReaderTypography.clampedFontSize(fontSize)
        self.isEnabled = isEnabled
        self.onChangeFontSize = onChangeFontSize
    }

    public init(
        fontSize: Binding<Int>,
        isEnabled: Bool = true
    ) {
        self.init(
            fontSize: fontSize.wrappedValue,
            isEnabled: isEnabled,
            onChangeFontSize: { fontSize.wrappedValue = $0 }
        )
    }

    private var canDecrease: Bool {
        isEnabled && ReaderTypography.canDecreaseFontSize(from: fontSize)
    }

    private var canIncrease: Bool {
        isEnabled && ReaderTypography.canIncreaseFontSize(from: fontSize)
    }

    public var body: some View {
        HStack(spacing: 6) {
            Button {
                let nextSize = ReaderTypography.decreasedFontSize(from: fontSize)
                if nextSize != fontSize {
                    onChangeFontSize(nextSize)
                }
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .buttonStyle(CompactControlButtonStyle(isChecked: false, isSquare: true))
            .disabled(!canDecrease)
            .help("Decrease text size (minimum \(ReaderTypography.minimumFontSize) pt)")
            .accessibilityLabel("Decrease text size")
            .accessibilityValue("\(fontSize) points")
            .accessibilityIdentifier(ControlsAccessibilityID.decreaseFontSizeButton)

            fontSizeReadout

            Button {
                let nextSize = ReaderTypography.increasedFontSize(from: fontSize)
                if nextSize != fontSize {
                    onChangeFontSize(nextSize)
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .buttonStyle(CompactControlButtonStyle(isChecked: false, isSquare: true))
            .disabled(!canIncrease)
            .help("Increase text size (maximum \(ReaderTypography.maximumFontSize) pt)")
            .accessibilityLabel("Increase text size")
            .accessibilityValue("\(fontSize) points")
            .accessibilityIdentifier(ControlsAccessibilityID.increaseFontSizeButton)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Text size controls")
        .accessibilityIdentifier(ControlsAccessibilityID.typographyStepper)
    }

    private var fontSizeReadout: some View {
        let palette = style.palette

        return Text("\(fontSize) pt")
            .font(style.typography.uiMutedFont)
            .monospacedDigit()
            .foregroundStyle(isEnabled ? palette.text.color : palette.textMuted.color)
            .frame(minWidth: 42, alignment: .center)
            .disabled(!isEnabled)
            .accessibilityLabel("Reading text size")
            .accessibilityValue("\(fontSize) points")
            .accessibilityIdentifier(ControlsAccessibilityID.fontSizeValueLabel)
            .accessibilityAdjustableActionIfEnabled(isEnabled) { direction in
                switch direction {
                case .increment:
                    let nextSize = ReaderTypography.increasedFontSize(from: fontSize)
                    if nextSize != fontSize {
                        onChangeFontSize(nextSize)
                    }
                case .decrement:
                    let nextSize = ReaderTypography.decreasedFontSize(from: fontSize)
                    if nextSize != fontSize {
                        onChangeFontSize(nextSize)
                    }
                @unknown default:
                    break
                }
            }
    }
}

// MARK: - Combined Reading Appearance Controls View

/// Reusable responsive reading appearance control strip combining theme selection and 11–32 pt typography stepping.
///
/// Suitable for placement in a reader header bar, toolbar item, or appearance popover.
public struct ReadingAppearanceControlsView: View {
    public let state: ReadingAppearanceViewState
    public let actions: ReadingAppearanceActions
    public let layoutMode: ControlsLayoutMode
    public let themeSelectorStyle: ThemeSelectorStyle

    @ResolvedControlsThemeStyle private var style
    @State private var measuredWidth: CGFloat = 420

    public init(
        state: ReadingAppearanceViewState,
        actions: ReadingAppearanceActions = .none,
        layoutMode: ControlsLayoutMode = .adaptive,
        themeSelectorStyle: ThemeSelectorStyle = .adaptive
    ) {
        self.state = state
        self.actions = actions
        self.layoutMode = layoutMode
        self.themeSelectorStyle = themeSelectorStyle
    }

    public init(
        theme: Binding<ReaderTheme>,
        fontSize: Binding<Int>,
        isThemeEnabled: Bool = true,
        isTypographyEnabled: Bool = true,
        showsTypographyControls: Bool = true,
        isLoading: Bool = false,
        layoutMode: ControlsLayoutMode = .adaptive,
        themeSelectorStyle: ThemeSelectorStyle = .adaptive
    ) {
        self.init(
            state: ReadingAppearanceViewState(
                theme: theme.wrappedValue,
                fontSize: fontSize.wrappedValue,
                isThemeEnabled: isThemeEnabled,
                isTypographyEnabled: isTypographyEnabled,
                showsTypographyControls: showsTypographyControls,
                isLoading: isLoading
            ),
            actions: ReadingAppearanceActions(
                onSelectTheme: { theme.wrappedValue = $0 },
                onChangeFontSize: { fontSize.wrappedValue = $0 }
            ),
            layoutMode: layoutMode,
            themeSelectorStyle: themeSelectorStyle
        )
    }

    private var activeTier: ControlsLayoutTier {
        switch layoutMode {
        case .adaptive:
            if style.accessibility.dynamicTypeSize.isAccessibilitySize {
                return .narrow
            }
            let scale = max(style.typography.dynamicTypeScale, 1.0)
            let narrowThreshold: CGFloat = (state.showsTypographyControls ? 300 : 220) * scale
            let compactThreshold: CGFloat = (state.showsTypographyControls ? 400 : 260) * scale
            if measuredWidth < narrowThreshold {
                return .narrow
            }
            if measuredWidth < compactThreshold {
                return .compact
            }
            return .regular
        case let .fixed(tier):
            return tier
        }
    }

    public var body: some View {
        let tier = activeTier

        Group {
            if case .adaptive = layoutMode {
                adaptiveContent(for: tier)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .observeContainerWidth($measuredWidth)
            } else {
                appearanceContent(for: tier)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reading appearance")
        .accessibilityIdentifier(ControlsAccessibilityID.appearanceRoot)
    }

    @ViewBuilder
    private func adaptiveContent(for tier: ControlsLayoutTier) -> some View {
        switch tier {
        case .regular:
            ViewThatFits(in: .horizontal) {
                appearanceContent(for: .regular)
                appearanceContent(for: .compact)
                appearanceContent(for: .narrow)
            }
        case .compact:
            ViewThatFits(in: .horizontal) {
                appearanceContent(for: .compact)
                appearanceContent(for: .narrow)
            }
        case .narrow:
            appearanceContent(for: .narrow)
        }
    }

    @ViewBuilder
    private func appearanceContent(for tier: ControlsLayoutTier) -> some View {
        if tier == .narrow && state.showsTypographyControls {
            VStack(alignment: .leading, spacing: 8) {
                themeControl(isCompact: true)
                typographyControl
            }
        } else {
            HStack(spacing: tier == .compact ? 8 : 12) {
                themeControl(isCompact: tier != .regular)

                if state.showsTypographyControls {
                    Divider()
                        .frame(height: 18)
                        .overlay(style.palette.border.color)

                    typographyControl
                }
            }
        }
    }

    private func themeControl(isCompact: Bool) -> some View {
        ThemeSelectorControl(
            selectedTheme: state.theme,
            isEnabled: state.canSelectTheme,
            selectorStyle: themeSelectorStyle,
            isCompact: isCompact,
            onSelectTheme: actions.onSelectTheme
        )
    }

    private var typographyControl: some View {
        TypographyStepperControl(
            fontSize: state.fontSize,
            isEnabled: state.isTypographyEnabled && !state.isLoading,
            onChangeFontSize: actions.onChangeFontSize
        )
    }
}
