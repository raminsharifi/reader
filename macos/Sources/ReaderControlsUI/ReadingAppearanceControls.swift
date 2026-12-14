import ReaderCore
import ReaderDesign
import SwiftUI

// MARK: - Multi-Tone Iridescent Gem Swatch

/// Jewel-like multi-tone iridescent palette swatch combining the theme's reading surface,
/// diagonal primary-to-aurora gradient core, secondary aurora crescent arc, specular jewel dot,
/// and animated selection halo.
struct ReaderThemeSwatch: View {
    let theme: ReaderTheme
    let contrast: ReaderContrastMode
    let isSelected: Bool
    var diameter: CGFloat = 14

    var body: some View {
        let swatchPalette = theme.palette(contrast: contrast)
        let gemCoreSize = max(6, diameter * 0.68)

        ZStack {
            if isSelected {
                Circle()
                    .stroke(
                        AngularGradient(
                            colors: [
                                swatchPalette.accent.color,
                                swatchPalette.auroraSecondary.color,
                                swatchPalette.foilAccent.color,
                                swatchPalette.accent.color,
                            ],
                            center: .center
                        ),
                        lineWidth: 1.5
                    )
                    .frame(width: diameter + 3.5, height: diameter + 3.5)
            }

            // Outer reading surface bezel
            Circle()
                .fill(swatchPalette.readerBackground.color)
                .frame(width: diameter, height: diameter)

            // Concentric diagonal multi-tone gem core
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            swatchPalette.accent.color,
                            swatchPalette.auroraSecondary.color,
                            swatchPalette.auroraPrimary.color,
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: gemCoreSize, height: gemCoreSize)

            // Secondary aurora crescent arc
            Circle()
                .trim(from: 0.10, to: 0.48)
                .stroke(
                    swatchPalette.foilAccent.color.opacity(0.92),
                    style: StrokeStyle(lineWidth: max(1.0, diameter * 0.09), lineCap: .round)
                )
                .frame(width: gemCoreSize - 1, height: gemCoreSize - 1)
                .rotationEffect(.degrees(-35))

            // Specular jewel highlight dot
            Circle()
                .fill(swatchPalette.glassHighlight.color.opacity(0.92))
                .frame(width: max(2.0, diameter * 0.16), height: max(2.0, diameter * 0.16))
                .offset(x: -gemCoreSize * 0.19, y: -gemCoreSize * 0.19)
        }
        .frame(width: diameter, height: diameter)
        .overlay(
            Circle()
                .strokeBorder(
                    isSelected ? swatchPalette.accent.color : swatchPalette.border.color,
                    lineWidth: isSelected ? 1.4 : 0.9
                )
        )
        .accessibilityHidden(true)
    }
}

/// Interactive button style for individual theme gem pills inside ``ThemeSelectorControl``.
private struct ThemeOptionButtonStyle: ButtonStyle {
    let isSelected: Bool

    @ResolvedControlsThemeStyle private var style
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = style.palette
        let innerRadius = max(style.metrics.controlCornerRadius - 2, 5)
        let reduceMotion = style.accessibility.reduceMotion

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
            palette.foilAccent.color.opacity(0.75)
        } else {
            .clear
        }

        let hoverScale: CGFloat = if reduceMotion || !isEnabled {
            1.0
        } else if configuration.isPressed {
            0.94
        } else if isHovered && !isSelected {
            1.10
        } else {
            1.0
        }

        configuration.label
            .padding(.horizontal, isSelected ? 7 : 3.5)
            .padding(.vertical, 4.5)
            .font(style.typography.uiBadgeFont.weight(isSelected ? .bold : .medium))
            .foregroundStyle(
                isSelected
                    ? palette.highlightForeground.color
                    : (isEnabled ? palette.text.color : palette.textMuted.color)
            )
            .scaleEffect(hoverScale)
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

// MARK: - Palette Studio Popover Preview Card Gallery

/// Rich illustrated 8-palette studio popover gallery showing miniature vector page/aurora previews,
/// full art-directed palette titles, mood taglines, and daylight/nocturne indicators.
public struct PaletteStudioGalleryPopoverView: View {
    public let selectedTheme: ReaderTheme
    public let contrast: ReaderContrastMode
    public let onSelectTheme: @MainActor @Sendable (ReaderTheme) -> Void

    @ResolvedControlsThemeStyle private var style

    public init(
        selectedTheme: ReaderTheme,
        contrast: ReaderContrastMode = .standard,
        onSelectTheme: @escaping @MainActor @Sendable (ReaderTheme) -> Void
    ) {
        self.selectedTheme = selectedTheme
        self.contrast = contrast
        self.onSelectTheme = onSelectTheme
    }

    private let columns = [
        GridItem(.flexible(minimum: 158, maximum: 196), spacing: 10),
        GridItem(.flexible(minimum: 158, maximum: 196), spacing: 10),
    ]

    public var body: some View {
        let palette = style.palette

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Palette Studio")
                        .font(style.typography.uiTitleFont)
                        .foregroundStyle(palette.text.color)
                    Text("8 art-directed WCAG AAA reading atmospheres")
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.textMuted.color)
                }

                Spacer(minLength: 8)

                ReaderStatusBadge(
                    selectedTheme.displayName,
                    variant: .ok,
                    symbolName: "sparkles"
                )
            }

            OrnamentalFiligreeDivider()

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(ReaderTheme.allCases, id: \.self) { theme in
                    PalettePreviewCardButton(
                        theme: theme,
                        contrast: contrast,
                        isSelected: theme == selectedTheme,
                        style: style,
                        onSelect: { onSelectTheme(theme) }
                    )
                }
            }
        }
        .padding(14)
        .frame(width: 376)
        .background(palette.background.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Palette Studio gallery")
        .accessibilityIdentifier(ControlsAccessibilityID.paletteStudioPopover)
    }
}

private struct PalettePreviewCardButton: View {
    let theme: ReaderTheme
    let contrast: ReaderContrastMode
    let isSelected: Bool
    let style: ReaderThemeStyle
    let onSelect: @MainActor () -> Void

    @State private var isHovered = false

    var body: some View {
        let cardPalette = theme.palette(contrast: contrast)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 7) {
                // Miniature vector canvas previewing aurora curtain, ruled prose & highlight ribbon
                Canvas(opaque: true, colorMode: .linear, rendersAsynchronously: false) { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(cardPalette.readerBackground.color))

                    // Aurora corner wash
                    var aurora = Path()
                    aurora.move(to: .zero)
                    aurora.addLine(to: CGPoint(x: size.width, y: 0))
                    aurora.addQuadCurve(
                        to: CGPoint(x: 0, y: size.height * 0.75),
                        control: CGPoint(x: size.width * 0.55, y: size.height * 0.55)
                    )
                    aurora.closeSubpath()
                    context.fill(
                        aurora,
                        with: .linearGradient(
                            Gradient(colors: [
                                cardPalette.auroraPrimary.color.opacity(0.32),
                                cardPalette.auroraSecondary.color.opacity(0.18),
                                .clear,
                            ]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: size.width, y: size.height)
                        )
                    )

                    // Active sentence highlight pill & prose lines
                    let hiRect = CGRect(x: 8, y: 8, width: size.width * 0.62, height: 8)
                    context.fill(Path(roundedRect: hiRect, cornerRadius: 2.5), with: .color(cardPalette.highlightBackground.color))

                    var accentBar = Path()
                    accentBar.move(to: CGPoint(x: 8, y: 16))
                    accentBar.addLine(to: CGPoint(x: 8 + hiRect.width, y: 16))
                    context.stroke(accentBar, with: .color(cardPalette.playbackAccent.color), lineWidth: 1.3)

                    for row in 0..<2 {
                        let y = 21 + CGFloat(row) * 5.5
                        let lineRect = CGRect(x: 8, y: y, width: size.width * (row == 0 ? 0.78 : 0.50), height: 2.2)
                        context.fill(
                            Path(roundedRect: lineRect, cornerRadius: 1),
                            with: .color(cardPalette.readerForeground.color.opacity(row == 0 ? 0.72 : 0.45))
                        )
                    }

                    // Foil star emblem at top-right
                    let starCenter = CGPoint(x: size.width - 13, y: 12)
                    var star = Path()
                    for idx in 0..<8 {
                        let angle = Double(idx) * .pi / 4.0 - .pi / 2.0
                        let r: CGFloat = idx.isMultiple(of: 2) ? 4.5 : 1.7
                        let pt = CGPoint(x: starCenter.x + CGFloat(cos(angle)) * r, y: starCenter.y + CGFloat(sin(angle)) * r)
                        if idx == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
                    }
                    star.closeSubpath()
                    context.fill(star, with: .color(cardPalette.foilAccent.color))
                }
                .frame(height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(cardPalette.border.color, lineWidth: 0.8)
                )
                .accessibilityHidden(true)

                HStack(spacing: 6) {
                    ReaderThemeSwatch(
                        theme: theme,
                        contrast: contrast,
                        isSelected: isSelected,
                        diameter: 13
                    )

                    Text(theme.displayName)
                        .font(style.typography.uiBadgeFont.weight(.bold))
                        .foregroundStyle(style.palette.text.color)
                        .lineLimit(1)

                    Spacer(minLength: 0)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(style.palette.accent.color)
                            .accessibilityHidden(true)
                    }
                }

                Text(theme.moodSubtitle)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(style.palette.textMuted.color)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .padding(8)
            .background(
                shape.fill(
                    isSelected
                        ? style.palette.highlightBackground.color.opacity(0.62)
                        : (isHovered ? style.palette.surfaceAlt.color : style.palette.surface.color)
                )
            )
            .overlay(
                shape.strokeBorder(
                    isSelected ? style.palette.accent.color : style.palette.border.color,
                    lineWidth: isSelected ? 1.5 : 1.0
                )
            )
            .scaleEffect(!style.accessibility.reduceMotion && isHovered ? 1.015 : 1.0)
            .animation(style.accessibility.transitionAnimation, value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Switch reading theme to \(theme.displayName) — \(theme.moodSubtitle)")
        .accessibilityLabel("\(theme.displayName), \(theme.moodSubtitle)")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier(ControlsAccessibilityID.paletteStudioCard(theme))
    }
}

// MARK: - Theme Selector Control

/// Reusable native macOS Palette Studio theme selector covering all 8 art-directed themes.
///
/// Adapts between an inline interactive Palette Gem Strip (with direct clickable gem pills for all
/// 8 themes plus an illustrated Palette Studio popover gallery) and a compact menu on narrow layouts.
public struct ThemeSelectorControl: View {
    public let selectedTheme: ReaderTheme
    public let isEnabled: Bool
    public let selectorStyle: ThemeSelectorStyle
    public let isCompact: Bool
    public let onSelectTheme: @MainActor @Sendable (ReaderTheme) -> Void

    @ResolvedControlsThemeStyle private var style
    @State private var isStudioPopoverPresented = false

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

        return HStack(spacing: 2.5) {
            Button {
                isStudioPopoverPresented.toggle()
            } label: {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isEnabled ? palette.foilAccent.color : palette.textMuted.color)
                    .frame(width: 20, height: 22)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .help("Open Palette Studio gallery (\(selectedTheme.displayName))")
            .accessibilityLabel("Palette Studio")
            .accessibilityValue(selectedTheme.displayName)
            .accessibilityHint("Opens the creative color palette gallery")
            .accessibilityIdentifier(ControlsAccessibilityID.paletteStudioButton)
            .popover(isPresented: $isStudioPopoverPresented, arrowEdge: .bottom) {
                PaletteStudioGalleryPopoverView(
                    selectedTheme: selectedTheme,
                    contrast: style.accessibility.contrast,
                    onSelectTheme: { chosen in
                        onSelectTheme(chosen)
                    }
                )
                .readerThemeStyle(style)
            }

            ForEach(ReaderTheme.allCases, id: \.self) { theme in
                let isSelected = theme == selectedTheme
                Button {
                    onSelectTheme(theme)
                } label: {
                    HStack(spacing: 4) {
                        ReaderThemeSwatch(
                            theme: theme,
                            contrast: style.accessibility.contrast,
                            isSelected: isSelected
                        )

                        if isSelected {
                            Text(theme.shortDisplayName)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        if isSelected && style.accessibility.differentiateWithoutColor {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(ThemeOptionButtonStyle(isSelected: isSelected))
                .disabled(!isEnabled)
                .help("Switch reading theme to \(theme.displayName) — \(theme.moodSubtitle)")
                .accessibilityLabel(theme.displayName)
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityIdentifier(ControlsAccessibilityID.themeOption(theme))
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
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
                        Text("\(theme.displayName) — \(theme.moodSubtitle)")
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
        .help("Choose reading theme (\(selectedTheme.displayName))")
        .accessibilityLabel("Reading theme")
        .accessibilityValue(selectedTheme.displayName)
        .accessibilityIdentifier(ControlsAccessibilityID.themeMenuButton)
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

    /// Narrow-to-compact width threshold when typography controls are visible (`300 pt`).
    nonisolated public static let narrowWidthThresholdWithTypography: CGFloat = 300
    /// Narrow-to-compact width threshold when typography controls are hidden (`220 pt`).
    nonisolated public static let narrowWidthThresholdWithoutTypography: CGFloat = 220
    /// Compact-to-regular width threshold for the 8-palette gem strip + Palette Studio button + typography (`448 pt`).
    nonisolated public static let compactWidthThresholdWithTypography: CGFloat = 448
    /// Compact-to-regular width threshold for the 8-palette gem strip + Palette Studio button alone (`312 pt`).
    nonisolated public static let compactWidthThresholdWithoutTypography: CGFloat = 312

    nonisolated public static func narrowWidthThreshold(showsTypographyControls: Bool) -> CGFloat {
        showsTypographyControls ? narrowWidthThresholdWithTypography : narrowWidthThresholdWithoutTypography
    }

    nonisolated public static func compactWidthThreshold(showsTypographyControls: Bool) -> CGFloat {
        showsTypographyControls ? compactWidthThresholdWithTypography : compactWidthThresholdWithoutTypography
    }

    @ResolvedControlsThemeStyle private var style
    @State private var measuredWidth: CGFloat = 480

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
            let narrowThreshold = Self.narrowWidthThreshold(showsTypographyControls: state.showsTypographyControls) * scale
            let compactThreshold = Self.compactWidthThreshold(showsTypographyControls: state.showsTypographyControls) * scale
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
