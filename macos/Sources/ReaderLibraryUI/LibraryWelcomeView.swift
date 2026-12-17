import ReaderCore
import ReaderDesign
import SwiftUI

/// Primary welcome and library landing view displaying empty, loading, unavailable, and populated
/// recent-document states with a featured resume hero card and recently opened list.
///
/// Consumes an immutable ``LibraryViewState`` and injected ``LibraryActions`` closures so the app
/// shell owns document picking, drag-and-drop, navigation, and persistence.
public struct LibraryWelcomeView: View {
    private let state: LibraryViewState
    private let actions: LibraryActions
    private let themeOverride: ReaderTheme?
    private let referenceDate: Date?

    @ResolvedLibraryThemeStyle private var resolvedStyle
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var didSweep = false
    @FocusState private var focusedControl: WelcomeFocusControl?

    private var motion: LibraryMotion {
        LibraryMotion(style: resolvedStyle, systemReduceMotion: systemReduceMotion)
    }

    private enum WelcomeFocusControl: Hashable {
        case primaryAction
        case secondaryOpen
        case removeFeatured
    }

    public init(
        state: LibraryViewState,
        actions: LibraryActions = .none,
        themeOverride: ReaderTheme? = nil,
        referenceDate: Date? = nil
    ) {
        self.state = state
        self.actions = actions
        self.themeOverride = themeOverride
        self.referenceDate = referenceDate
        self._resolvedStyle = ResolvedLibraryThemeStyle(themeOverride: themeOverride)
    }

    public var body: some View {
        let style = resolvedStyle
        let palette = style.palette
        let hero = LibraryPresentationBuilder.welcomeHero(
            for: state,
            hasRetryAction: actions.onRetry != nil,
            referenceDate: referenceDate
        )
        let remainingEntries = LibraryPresentationBuilder.remainingRecentPresentations(
            for: state,
            referenceDate: referenceDate
        )
        let usesAccessibilitySizing = style.accessibility.dynamicTypeSize.isAccessibilitySize

        GeometryReader { proxy in
            let viewportWidth = max(proxy.size.width, 320)
            let isCompactWidth = viewportWidth < 640 || usesAccessibilitySizing
            let horizontalPadding: CGFloat = viewportWidth < 520 ? 18 : (viewportWidth < 760 ? 28 : 40)
            let verticalPadding: CGFloat = isCompactWidth ? 20 : 28

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)

                    VStack(alignment: .leading, spacing: 18) {
                        headerRow(style: style, isCompactWidth: isCompactWidth)

                        if let error = state.error {
                            LibraryErrorBannerView(
                                error: error,
                                style: style,
                                compact: isCompactWidth,
                                containerID: LibraryAccessibilityID.welcomeErrorBanner,
                                retryButtonID: LibraryAccessibilityID.welcomeErrorRetryButton,
                                dismissButtonID: LibraryAccessibilityID.welcomeErrorDismissButton,
                                onRetry: actions.onRetry,
                                onDismiss: actions.onDismissError
                            )
                        }

                        heroCard(
                            hero: hero,
                            style: style,
                            isCompactWidth: isCompactWidth
                        )

                        if state.availability.isReady && !remainingEntries.isEmpty {
                            recentSection(
                                entries: remainingEntries,
                                style: style,
                                isCompactWidth: isCompactWidth
                            )
                        }
                    }
                    .frame(maxWidth: 960, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .frame(minHeight: proxy.size.height, alignment: .center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    palette.background.color
                    AmbientAuroraBackdropView(variant: .studio)
                        .readerThemeStyle(style)
                }
            }
        }
        .readerThemeStyle(style)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(LibraryAccessibilityID.welcomeRoot)
    }

    @ViewBuilder
    private func headerRow(style: ReaderThemeStyle, isCompactWidth: Bool) -> some View {
        let palette = style.palette

        if isCompactWidth {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    EditorialChapterCrestView(
                        progressFraction: state.featuredEntry.flatMap {
                            LibraryEntryPresentation.resolvedProgress(for: $0).fraction
                        } ?? 0.65
                    )
                    .readerThemeStyle(style)

                    Text("Library")
                        .font(style.typography.welcomeTitleFont)
                        .foregroundStyle(palette.text.color)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(LibraryAccessibilityID.welcomeTitle)
                }

                if let openingStatus = state.openingStatusDescription {
                    openingStatusPill(text: openingStatus, style: style)
                }
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                EditorialChapterCrestView(
                    progressFraction: state.featuredEntry.flatMap {
                        LibraryEntryPresentation.resolvedProgress(for: $0).fraction
                    } ?? 0.65
                )
                .readerThemeStyle(style)

                Text("Library")
                    .font(style.typography.welcomeTitleFont)
                    .foregroundStyle(palette.text.color)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(LibraryAccessibilityID.welcomeTitle)

                Text("·  \(style.theme.displayName)")
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(1)
                    .accessibilityHidden(true)

                Spacer(minLength: 0)

                if let openingStatus = state.openingStatusDescription {
                    openingStatusPill(text: openingStatus, style: style)
                }
            }
        }
    }

    @ViewBuilder
    private func openingStatusPill(text: String, style: ReaderThemeStyle) -> some View {
        let palette = style.palette

        HStack(spacing: 7) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(palette.textMuted.color)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.pillCornerRadius, style: .continuous)
                .fill(palette.surface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.pillCornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(LibraryAccessibilityID.welcomeOpeningStatus)
    }

    @ViewBuilder
    private func heroCard(
        hero: WelcomeHeroPresentation,
        style: ReaderThemeStyle,
        isCompactWidth: Bool
    ) -> some View {
        let palette = style.palette
        let heroCornerRadius: CGFloat = 22
        let shape = RoundedRectangle(cornerRadius: heroCornerRadius, style: .continuous)
        let gradient = LinearGradient(
            colors: [
                palette.surface.color,
                palette.highlightBackground.color.opacity(0.88),
                palette.auroraSecondary.color.opacity(palette.colorScheme == .dark ? 0.16 : 0.10),
            ],
            startPoint: .topLeading,
            endPoint: UnitPoint(x: 1.0, y: 0.45)
        )

        Group {
            if isCompactWidth {
                VStack(alignment: .leading, spacing: 18) {
                    if let featured = hero.featuredEntry {
                        HStack(alignment: .center, spacing: 14) {
                            FeaturedCover(featured: featured, size: .regular, style: style,
                                          motion: motion, onOpen: actions.onOpenRecent)
                            heroEyebrowAndBadges(hero: hero, style: style)
                        }
                    } else {
                        heroEyebrowAndBadges(hero: hero, style: style)
                    }

                    heroCopyAndActions(hero: hero, style: style, isCompactWidth: true, includeEyebrow: false)
                }
            } else {
                HStack(alignment: .center, spacing: 28) {
                    heroCopyAndActions(hero: hero, style: style, isCompactWidth: false, includeEyebrow: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    heroArtwork(hero: hero, style: style)
                }
            }
        }
        .padding(.horizontal, isCompactWidth ? 20 : 32)
        .padding(.vertical, isCompactWidth ? 20 : 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(gradient))
        .overlay(shape.strokeBorder(palette.border.color, lineWidth: style.borderWidth))
        .contextMenu {
            if let featured = hero.featuredEntry {
                Button {
                    actions.onOpenRecent(featured.entry)
                } label: {
                    Label("Resume Reading", systemImage: "book.fill")
                }
                .disabled(!featured.canOpen)

                Button {
                    actions.onOpenDocumentPicker()
                } label: {
                    Label("Open Another Document…", systemImage: "folder")
                }
                .disabled(!state.canOpenDocuments)

                Divider()

                Button(role: .destructive) {
                    actions.onRemoveRecent(featured.entry)
                } label: {
                    Label("Remove from Recent Documents", systemImage: "trash")
                }
                .disabled(!featured.canRemove)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(LibraryAccessibilityID.welcomeHeroCard)
    }

    @ViewBuilder
    private func heroEyebrowAndBadges(
        hero: WelcomeHeroPresentation,
        style: ReaderThemeStyle
    ) -> some View {
        let palette = style.palette

        HStack(alignment: .center, spacing: 8) {
            Text(hero.eyebrow)
                .font(style.typography.eyebrowFont)
                .tracking(0.7)
                .foregroundStyle(palette.accent.color)

            switch hero.mode {
            case .unavailable:
                ReaderStatusBadge(
                    "Unavailable",
                    variant: .warning,
                    symbolName: "exclamationmark.triangle.fill"
                )
            case let .featured(featured):
                if featured.isUnavailable {
                    ReaderStatusBadge(
                        "File unavailable",
                        variant: .warning,
                        symbolName: "exclamationmark.triangle.fill"
                    )
                } else if featured.isActive {
                    ReaderStatusBadge(
                        "Open",
                        variant: .ok,
                        symbolName: "book.fill"
                    )
                }
            case .loading, .empty:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func heroCopyAndActions(
        hero: WelcomeHeroPresentation,
        style: ReaderThemeStyle,
        isCompactWidth: Bool,
        includeEyebrow: Bool
    ) -> some View {
        let palette = style.palette

        VStack(alignment: .leading, spacing: 10) {
            if includeEyebrow {
                heroEyebrowAndBadges(hero: hero, style: style)
            }

            Text(hero.title)
                .font(style.typography.featuredTitleFont)
                .foregroundStyle(palette.text.color)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .animation(motion.response, value: hero.featuredEntry?.id)
                .help(hero.title)

            if let subtitle = hero.subtitle {
                Text(subtitle)
                    .font(style.typography.detailFont.weight(.medium))
                    .foregroundStyle(palette.text.color.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Text(hero.detail)
                .font(style.typography.detailFont)
                .foregroundStyle(palette.textMuted.color)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            if let featured = hero.featuredEntry,
               let fraction = featured.progressFraction,
               !featured.isUnavailable {
                HStack(spacing: 10) {
                    RadialProgressRingGauge(
                        fraction: fraction,
                        diameter: 18,
                        lineWidth: 2.2,
                        showsCenterDiamond: true
                    )
                    .readerThemeStyle(style)

                    LibraryProgressTrackView(fraction: fraction, style: style, height: 4)
                        .frame(maxWidth: 240)
                }
                .padding(.top, 2)
            }

            heroActionRow(hero: hero, style: style, isCompactWidth: isCompactWidth)
                .padding(.top, 6)
        }
    }

    @ViewBuilder
    private func heroActionRow(
        hero: WelcomeHeroPresentation,
        style: ReaderThemeStyle,
        isCompactWidth: Bool
    ) -> some View {
        let primaryID: String = {
            if case .unavailable(canRetry: true) = hero.mode {
                return LibraryAccessibilityID.welcomeUnavailableRetryButton
            }
            return LibraryAccessibilityID.welcomePrimaryAction
        }()

        let primaryAction: @MainActor () -> Void = {
            switch hero.mode {
            case .loading:
                break
            case let .unavailable(canRetry):
                if canRetry {
                    actions.onRetry?()
                }
            case .empty:
                actions.onOpenDocumentPicker()
            case let .featured(featured):
                actions.onOpenRecent(featured.entry)
            }
        }

        let primaryButton = Button(action: primaryAction) {
            HStack(spacing: 8) {
                if hero.showsProgressSpinner {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
                Text(hero.primaryButtonTitle)
            }
        }
        .buttonStyle(
            LibraryHeroPrimaryButtonStyle(
                style: style,
                isFocused: focusedControl == .primaryAction
            )
        )
        .disabled(!hero.isPrimaryButtonEnabled)
        .focused($focusedControl, equals: .primaryAction)
        .accessibilityIdentifier(primaryID)
        .accessibilityHint(heroPrimaryAccessibilityHint(for: hero))

        let secondaryControls = HStack(alignment: .center, spacing: 10) {
            if hero.showsSecondaryOpenButton {
                Button("Open another…") {
                    actions.onOpenDocumentPicker()
                }
                .buttonStyle(ReaderButtonStyle(variant: .secondary))
                .disabled(!hero.isSecondaryOpenButtonEnabled)
                .focused($focusedControl, equals: .secondaryOpen)
                .overlay(
                    RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                        .strokeBorder(
                            focusedControl == .secondaryOpen ? style.palette.focusRing.color : Color.clear,
                            lineWidth: style.metrics.emphasizedBorderWidth
                        )
                )
                .accessibilityIdentifier(LibraryAccessibilityID.welcomeSecondaryOpenAction)
            }

            if let featured = hero.featuredEntry {
                Button {
                    actions.onRemoveRecent(featured.entry)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(style.palette.textMuted.color)
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                                .fill(style.palette.surface.color.opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                                .strokeBorder(
                                    focusedControl == .removeFeatured
                                        ? style.palette.focusRing.color
                                        : style.palette.border.color,
                                    lineWidth: focusedControl == .removeFeatured
                                        ? style.metrics.emphasizedBorderWidth
                                        : style.borderWidth
                                )
                        )
                }
                .buttonStyle(.plain)
                .disabled(!featured.canRemove)
                .focused($focusedControl, equals: .removeFeatured)
                .help("Remove from Recent Documents")
                .accessibilityLabel(featured.removeAccessibilityLabel)
                .accessibilityHint("Removes this entry from your recent documents list without deleting the file.")
                .accessibilityIdentifier(LibraryAccessibilityID.welcomeFeaturedRemoveAction)
            }
        }

        if isCompactWidth && (hero.showsSecondaryOpenButton || hero.featuredEntry != nil) {
            VStack(alignment: .leading, spacing: 10) {
                primaryButton
                secondaryControls
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                primaryButton
                if hero.showsSecondaryOpenButton || hero.featuredEntry != nil {
                    secondaryControls
                }
            }
        }
    }

    private func heroArtwork(hero: WelcomeHeroPresentation, style: ReaderThemeStyle) -> some View {
        let featured = hero.featuredEntry
        let hasCover = featured != nil
        let opacity = hasCover ? 0.42 : (hero.mode == .empty ? 0.95 : 0.55)

        return ZStack(alignment: .trailing) {
            PhononSoundMarkView(
                style: style,
                opacityScale: 1,
                sweepProgress: didSweep ? 1 : 0
            )
            .animation(motion.sweep, value: didSweep)
            // Keep the stroke count constant as the mark opens into the space left by the cover.
            .frame(width: 220, height: 136)
            .scaleEffect(x: hasCover ? 196.0 / 220 : 1, y: hasCover ? 128.0 / 136 : 1, anchor: .trailing)
            .opacity(opacity)
            .animation(motion.response, value: opacity)
            // The launch overlay can keep this view mounted but disabled until it clears.
            .onChange(of: isEnabled, initial: true) { _, enabled in
                if enabled && !didSweep { didSweep = true }
            }

            FeaturedCover(featured: featured, size: .featured, style: style,
                          motion: motion, onOpen: actions.onOpenRecent)
                .padding(.trailing, 18)
        }
        .frame(width: hasCover ? 210 : 220, height: hasCover ? 150 : 136, alignment: .trailing)
    }

    private struct FeaturedCover: View {
        let featured: LibraryEntryPresentation?
        let size: LibraryBookCoverSize
        let style: ReaderThemeStyle
        let motion: LibraryMotion
        let onOpen: @MainActor @Sendable (LibraryEntry) -> Void
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            Button {
                guard isEnabled, let featured, featured.canOpen else { return }
                onOpen(featured.entry)
            } label: {
                artwork.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(featured?.canOpen != true)
            .onHover { isHovered = $0 }
            .accessibilityHidden(true)
        }

        private var artwork: some View {
            // Only the art changes identity on promotion. Metadata and decode updates keep the same jacket.
            ZStack {
                ForEach(featured.map { [$0] } ?? []) { entry in
                    LibraryBookCoverView(presentation: entry, size: size, style: style)
                        .modifier(LibraryCoverHighlight(
                            size: size,
                            style: style,
                            highlighted: isEnabled && isHovered && entry.canOpen,
                            motion: motion
                        ))
                        .transition(.asymmetric(
                            insertion: .offset(y: 10).combined(with: .opacity),
                            removal: .offset(x: -12).combined(with: .opacity)
                        ))
                }
            }
            .animation(motion.response, value: featured?.id)
        }
    }

    @ViewBuilder
    private func recentSection(
        entries: [LibraryEntryPresentation],
        style: ReaderThemeStyle,
        isCompactWidth: Bool
    ) -> some View {
        let palette = style.palette
        let listCornerRadius: CGFloat = 14
        let shape = RoundedRectangle(cornerRadius: listCornerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 10) {
            OrnamentalFiligreeDivider()
                .readerThemeStyle(style)
                .padding(.bottom, 2)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Recently opened")
                    .font(style.typography.uiTitleFont)
                    .foregroundStyle(palette.text.color)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 0)

                Text(LibraryPresentationBuilder.recentCountLabel(count: entries.count))
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
            }

            VStack(spacing: 2) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, presentation in
                    LibraryDocumentRowView(
                        presentation: presentation,
                        layoutStyle: .welcome,
                        style: style,
                        isCompactWidth: isCompactWidth,
                        onOpen: actions.onOpenRecent,
                        onRemove: actions.onRemoveRecent
                    )

                    if index < entries.count - 1 {
                        Divider()
                            .overlay(palette.border.color.opacity(0.45))
                            .padding(.horizontal, 12)
                    }
                }
            }
            .padding(6)
            .background(shape.fill(palette.surface.color))
            .overlay(shape.strokeBorder(palette.border.color, lineWidth: style.borderWidth))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(LibraryAccessibilityID.welcomeRecentList)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(LibraryAccessibilityID.welcomeRecentSection)
    }

    private func heroPrimaryAccessibilityHint(for hero: WelcomeHeroPresentation) -> String {
        switch hero.mode {
        case .loading:
            return "Wait for the library to finish loading."
        case let .unavailable(canRetry):
            return canRetry ? "Retries connecting to the reader library." : "Library is currently unavailable."
        case .empty:
            return "Choose an EPUB or PDF file to open."
        case let .featured(featured):
            return featured.accessibilityHint
        }
    }
}

/// Deterministic color and geometry specification for the welcome hero primary button,
/// ensuring a clearly separated, high-contrast keyboard focus halo across all themes.
public struct LibraryHeroPrimaryFocusStyle: Hashable, Sendable {
    public let fill: ThemeColor
    public let foreground: ThemeColor
    public let restingBorder: ThemeColor
    public let separatorRing: ThemeColor
    public let outerFocusRing: ThemeColor
    public let separatorWidth: CGFloat
    public let outerRingWidth: CGFloat
    public let outerExpansion: CGFloat

    public static func resolve(
        style: ReaderThemeStyle,
        isEnabled: Bool,
        isPressed: Bool
    ) -> LibraryHeroPrimaryFocusStyle {
        let palette = style.palette
        let fill: ThemeColor
        let foreground: ThemeColor
        let restingBorder: ThemeColor

        if !isEnabled {
            fill = palette.surfaceAlt
            foreground = palette.textMuted
            restingBorder = palette.border
        } else if isPressed {
            fill = palette.accentHover
            foreground = palette.accentForeground
            restingBorder = palette.accentHover
        } else {
            fill = palette.primary
            foreground = palette.accentForeground
            restingBorder = palette.primary
        }

        // Separated dual-ring focus halo so keyboard focus is unmistakably distinct from
        // both the solid accent pill fill and the surrounding hero card gradient across all themes:
        // - `separatorRing` (`accentForeground`) creates a high-contrast moat outside the pill (>= 5.5:1 vs accent fill)
        // - `outerFocusRing` (`text`) frames the moat with >= 13.5:1 vs separator and >= 8.7:1 vs hero surfaces
        let separatorWidth: CGFloat = 2
        let outerRingWidth: CGFloat = max(style.metrics.emphasizedBorderWidth, 2)
        return LibraryHeroPrimaryFocusStyle(
            fill: fill,
            foreground: foreground,
            restingBorder: restingBorder,
            separatorRing: palette.accentForeground,
            outerFocusRing: palette.text,
            separatorWidth: separatorWidth,
            outerRingWidth: outerRingWidth,
            outerExpansion: separatorWidth + outerRingWidth
        )
    }
}

/// Pill-shaped primary hero button style matching `QPushButton#WelcomeOpen` in `desktop/reader.qss`.
private struct LibraryHeroPrimaryButtonStyle: ButtonStyle {
    let style: ReaderThemeStyle
    let isFocused: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let spec = LibraryHeroPrimaryFocusStyle.resolve(
            style: style,
            isEnabled: isEnabled,
            isPressed: configuration.isPressed
        )
        let baseRadius: CGFloat = 18
        let showFocusRing = isFocused && isEnabled
        let animation = systemReduceMotion ? nil : style.accessibility.transitionAnimation

        return configuration.label
            .font(style.typography.detailFont.weight(.semibold))
            .foregroundStyle(spec.foreground.color)
            .padding(.horizontal, 21)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: baseRadius, style: .continuous)
                    .fill(spec.fill.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: baseRadius, style: .continuous)
                    .strokeBorder(spec.restingBorder.color, lineWidth: style.borderWidth)
            )
            .overlay {
                if showFocusRing {
                    RoundedRectangle(
                        cornerRadius: baseRadius + spec.separatorWidth,
                        style: .continuous
                    )
                    .strokeBorder(spec.separatorRing.color, lineWidth: spec.separatorWidth)
                    .padding(-spec.separatorWidth)

                    RoundedRectangle(
                        cornerRadius: baseRadius + spec.outerExpansion,
                        style: .continuous
                    )
                    .strokeBorder(spec.outerFocusRing.color, lineWidth: spec.outerRingWidth)
                    .padding(-spec.outerExpansion)
                }
            }
            .opacity(isEnabled ? 1.0 : 0.76)
            .animation(animation, value: configuration.isPressed)
            .animation(animation, value: showFocusRing)
    }
}
