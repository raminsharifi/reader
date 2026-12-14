import AppKit
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import SwiftUI
import Testing

extension ReaderControlsUITestSuites {
@Suite("ReadingAppearanceControlsView Theme & Typography Hosted Tests", .serialized)
@MainActor
struct ReadingAppearanceHostedTests {
    @Test("Theme selector switches across all 8 creative palettes with accessible selection traits")
    func themeSelectorCallbacksAndAccessibility() throws {
        var selectedThemes: [ReaderTheme] = []
        let actions = ReadingAppearanceActions(
            onSelectTheme: { selectedThemes.append($0) }
        )

        let fixture = HostedControlsFixture(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .dark, fontSize: 16),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            ),
            size: NSSize(width: 480, height: 70)
        )
        defer { fixture.close() }

        let darkButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.dark)))
        let lightButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.light)))
        let sepiaButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.sepia)))

        #expect(HostedControlsFixture.accessibilityLabel(of: darkButton) == "Obsidian Emerald")
        #expect(HostedControlsFixture.accessibilityValueString(of: darkButton) == "Selected")
        #expect(HostedControlsFixture.accessibilityLabel(of: lightButton) == "Atelier Porcelain")
        #expect(HostedControlsFixture.accessibilityValueString(of: lightButton) == "Not selected")
        #expect(HostedControlsFixture.accessibilityLabel(of: sepiaButton) == "Illuminated Vellum")
        #expect(HostedControlsFixture.accessibilityValueString(of: sepiaButton) == "Not selected")

        for theme in ReaderTheme.allCases where theme != .dark {
            let option = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(theme)))
            #expect(HostedControlsFixture.accessibilityLabel(of: option) == theme.displayName)
            #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.themeOption(theme)))
        }
        #expect(selectedThemes == ReaderTheme.allCases.filter { $0 != .dark })
    }

    @Test("Typography stepper steps in 2-point increments and enforces legacy 11–32 pt bounds")
    func typographyStepperRangeAndBoundaryDisablement() throws {
        var emittedSizes: [Int] = []
        let actions = ReadingAppearanceActions(
            onChangeFontSize: { emittedSizes.append($0) }
        )

        let fixture = HostedControlsFixture(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .dark, fontSize: 16),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            ),
            size: NSSize(width: 480, height: 70)
        )
        defer { fixture.close() }

        let valueLabel = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
        #expect(HostedControlsFixture.accessibilityValueString(of: valueLabel) == "16 points")

        // Step down and up from 16 -> 14 and 18
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.decreaseFontSizeButton))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(emittedSizes == [14, 18])

        // Boundary 12 -> 11 clamping
        fixture.update(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .dark, fontSize: 12),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            )
        )
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.decreaseFontSizeButton))
        #expect(emittedSizes.last == 11)

        // At minimum 11: decrease disabled, increase enabled (11 -> 13)
        fixture.update(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .dark, fontSize: 11),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            )
        )
        let minDecrease = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.decreaseFontSizeButton))
        let minIncrease = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: minDecrease))
        #expect(HostedControlsFixture.accessibilityEnabled(of: minIncrease))
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.decreaseFontSizeButton))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(emittedSizes.last == 13)

        // Boundary 31 -> 32 clamping
        fixture.update(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .dark, fontSize: 31),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            )
        )
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(emittedSizes.last == 32)

        // At maximum 32: increase disabled, decrease enabled (32 -> 30)
        fixture.update(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .dark, fontSize: 32),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            )
        )
        let maxDecrease = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.decreaseFontSizeButton))
        let maxIncrease = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(HostedControlsFixture.accessibilityEnabled(of: maxDecrease))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: maxIncrease))
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.decreaseFontSizeButton))
        #expect(emittedSizes.last == 30)

        // Out-of-range inputs are clamped cleanly by ReadingAppearanceViewState
        let clampedLow = ReadingAppearanceViewState(theme: .light, fontSize: 4)
        let clampedHigh = ReadingAppearanceViewState(theme: .sepia, fontSize: 80)
        #expect(clampedLow.fontSize == 11)
        #expect(!clampedLow.canDecreaseFontSize)
        #expect(clampedHigh.fontSize == 32)
        #expect(!clampedHigh.canIncreaseFontSize)
    }

    @Test("Typography readout supports VoiceOver increment and decrement adjustable actions")
    func typographyAccessibilityAdjustableActions() throws {
        var sizes: [Int] = []
        let fixture = HostedControlsFixture(
            rootView: TypographyStepperControl(
                fontSize: 18,
                isEnabled: true,
                onChangeFontSize: { sizes.append($0) }
            ),
            size: NSSize(width: 200, height: 50)
        )
        defer { fixture.close() }

        #expect(fixture.incrementAccessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
        #expect(fixture.decrementAccessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
        #expect(sizes == [20, 16])
    }

    @Test("Disabled and loading typography readout removes adjustable VoiceOver actions and refuses direct actions")
    func disabledAndLoadingTypographyReadoutAccessibility() throws {
        var emittedSizes: [Int] = []
        let actions = ReadingAppearanceActions(
            onChangeFontSize: { emittedSizes.append($0) }
        )

        // 1. Explicitly disabled typography (isTypographyEnabled == false)
        let fixture = HostedControlsFixture(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(
                    theme: .dark,
                    fontSize: 18,
                    isThemeEnabled: true,
                    isTypographyEnabled: false,
                    showsTypographyControls: true,
                    isLoading: false
                ),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            ),
            size: NSSize(width: 480, height: 70)
        )
        defer { fixture.close() }

        func assertTypographyDisabled(context: String) throws {
            let decrease = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.decreaseFontSizeButton))
            let readout = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
            let increase = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))

            #expect(!HostedControlsFixture.accessibilityEnabled(of: decrease), "Decrease should be disabled (\(context))")
            #expect(!HostedControlsFixture.accessibilityEnabled(of: readout), "Readout should report disabled semantics (\(context))")
            #expect(!HostedControlsFixture.accessibilityEnabled(of: increase), "Increase should be disabled (\(context))")
            #expect(!HostedControlsFixture.supportsAccessibilityIncrement(of: readout), "Readout should not advertise increment (\(context))")
            #expect(!HostedControlsFixture.supportsAccessibilityDecrement(of: readout), "Readout should not advertise decrement (\(context))")

            // Attempt direct accessibility actions without pre-filtering
            #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.decreaseFontSizeButton))
            #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
            #expect(!fixture.incrementAccessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
            #expect(!fixture.decrementAccessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
            #expect(emittedSizes.isEmpty, "No font size callbacks should fire when disabled (\(context))")
        }

        try assertTypographyDisabled(context: "isTypographyEnabled=false")

        // 2. Loading state (isLoading == true)
        fixture.update(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(
                    theme: .sepia,
                    fontSize: 18,
                    isThemeEnabled: true,
                    isTypographyEnabled: true,
                    showsTypographyControls: true,
                    isLoading: true
                ),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            )
        )
        try assertTypographyDisabled(context: "isLoading=true")

        // 3. Re-enable on the same hosted instance and confirm adjustable VoiceOver + buttons work again
        fixture.update(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(
                    theme: .sepia,
                    fontSize: 18,
                    isThemeEnabled: true,
                    isTypographyEnabled: true,
                    showsTypographyControls: true,
                    isLoading: false
                ),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            )
        )
        let enabledReadout = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
        #expect(HostedControlsFixture.supportsAccessibilityIncrement(of: enabledReadout))
        #expect(HostedControlsFixture.supportsAccessibilityDecrement(of: enabledReadout))
        #expect(fixture.incrementAccessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
        #expect(fixture.decrementAccessibilityElement(identifier: ControlsAccessibilityID.fontSizeValueLabel))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(emittedSizes == [20, 16, 20])
    }

    @Test("Adaptive appearance controls transition narrow -> wide -> narrow on the same hosted instance without sticking")
    func adaptiveNarrowWideNarrowTransitionOnSameInstance() throws {
        var selectedThemes: [ReaderTheme] = []
        var fontSizes: [Int] = []
        let actions = ReadingAppearanceActions(
            onSelectTheme: { selectedThemes.append($0) },
            onChangeFontSize: { fontSizes.append($0) }
        )

        let view = ReadingAppearanceControlsView(
            state: ReadingAppearanceViewState(theme: .sepia, fontSize: 18),
            actions: actions,
            layoutMode: .adaptive,
            themeSelectorStyle: .adaptive
        )

        // Start narrow (250pt): menu button + typography stepper stacked vertically within host bounds
        let fixture = HostedControlsFixture(
            rootView: view,
            size: NSSize(width: 250, height: 120),
            style: ReaderThemeStyle(theme: .sepia, fontSize: 18)
        )
        defer { fixture.close() }

        func assertNarrow(phase: String) throws {
            let bounds = fixture.hostBoundsInWindow
            let menu = try #require(
                fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeMenuButton),
                "Expected compact theme menu in narrow phase (\(phase))"
            )
            #expect(
                fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.dark)) == nil,
                "Segmented theme buttons should be collapsed in narrow phase (\(phase))"
            )
            let stepper = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.typographyStepper))
            let menuFrame = fixture.windowFrame(of: menu)
            let stepperFrame = fixture.windowFrame(of: stepper)

            #expect(menuFrame.minX >= bounds.minX - 1.5 && menuFrame.maxX <= bounds.maxX + 1.5)
            #expect(stepperFrame.minX >= bounds.minX - 1.5 && stepperFrame.maxX <= bounds.maxX + 1.5)
            // Stacked vertically: stepper sits below menu in AppKit window coordinates (lower Y)
            #expect(stepperFrame.maxY <= menuFrame.minY + 2.0, "Expected stacked vertical layout in narrow phase (\(phase))")
        }

        try assertNarrow(phase: "initial narrow 250pt")

        // Expand to compact (350pt): still compact menu, now inline beside stepper
        fixture.resize(to: NSSize(width: 350, height: 120))
        let compactBounds = fixture.hostBoundsInWindow
        let compactMenu = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeMenuButton))
        let compactStepper = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.typographyStepper))
        let compactMenuFrame = fixture.windowFrame(of: compactMenu)
        let compactStepperFrame = fixture.windowFrame(of: compactStepper)
        #expect(compactMenuFrame.minX >= compactBounds.minX - 1.5 && compactMenuFrame.maxX <= compactBounds.maxX + 1.5)
        #expect(compactStepperFrame.minX >= compactBounds.minX - 1.5 && compactStepperFrame.maxX <= compactBounds.maxX + 1.5)
        #expect(compactStepperFrame.minX >= compactMenuFrame.maxX - 1.0, "Expected inline horizontal layout at 350pt compact width")

        // Expand to wide/regular (480pt) on the SAME hosted instance: MUST expand back to segmented pills
        fixture.resize(to: NSSize(width: 480, height: 120))
        let wideBounds = fixture.hostBoundsInWindow
        #expect(
            fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeMenuButton) == nil,
            "Theme selector stuck in compact menu after expanding to 480pt"
        )
        let darkOption = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.dark)))
        let lightOption = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.light)))
        let sepiaOption = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.sepia)))
        let wideStepper = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.typographyStepper))

        for element in [darkOption, lightOption, sepiaOption, wideStepper] {
            let frame = fixture.windowFrame(of: element)
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.minX >= wideBounds.minX - 1.5 && frame.maxX <= wideBounds.maxX + 1.5)
        }
        #expect(fixture.windowFrame(of: wideStepper).minX >= fixture.windowFrame(of: sepiaOption).maxX - 1.0)

        // Controls remain interactive after expanding
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.themeOption(.light)))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(selectedThemes == [.light])
        #expect(fontSizes == [20])

        // Shrink back to narrow (250pt) on the SAME hosted instance
        fixture.resize(to: NSSize(width: 250, height: 120))
        try assertNarrow(phase: "re-collapsed narrow 250pt")
    }

    @Test("Loading, disabled, hidden typography, and narrow responsive menu layout behave cleanly")
    func disabledLoadingHiddenAndNarrowLayout() throws {
        var themeChanges = 0
        var sizeChanges = 0
        let actions = ReadingAppearanceActions(
            onSelectTheme: { _ in themeChanges += 1 },
            onChangeFontSize: { _ in sizeChanges += 1 }
        )

        // Loading disables everything
        let loadingFixture = HostedControlsFixture(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .sepia, fontSize: 16, isLoading: true),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            ),
            size: NSSize(width: 480, height: 70)
        )
        defer { loadingFixture.close() }
        #expect(!HostedControlsFixture.accessibilityEnabled(of: try #require(loadingFixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.dark)))))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: try #require(loadingFixture.accessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))))
        #expect(!loadingFixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.themeOption(.dark)))
        #expect(!loadingFixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(themeChanges == 0)
        #expect(sizeChanges == 0)

        // Welcome-screen mode: theme visible, typography hidden
        loadingFixture.update(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .light, fontSize: 16, showsTypographyControls: false),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            )
        )
        #expect(loadingFixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.light)) != nil)
        #expect(loadingFixture.accessibilityElement(identifier: ControlsAccessibilityID.typographyStepper) == nil)

        // Narrow adaptive mode collapses theme selector to compact menu and stacks without horizontal overflow
        let narrowWidth: CGFloat = 250
        let narrowFixture = HostedControlsFixture(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .sepia, fontSize: 20),
                actions: actions,
                layoutMode: .adaptive,
                themeSelectorStyle: .adaptive
            ),
            size: NSSize(width: narrowWidth, height: 120),
            style: ReaderThemeStyle(theme: .sepia, fontSize: 20)
        )
        defer { narrowFixture.close() }

        let menuButton = try #require(narrowFixture.accessibilityElement(identifier: ControlsAccessibilityID.themeMenuButton))
        let stepper = try #require(narrowFixture.accessibilityElement(identifier: ControlsAccessibilityID.typographyStepper))
        let narrowBounds = narrowFixture.hostBoundsInWindow
        let menuFrame = narrowFixture.windowFrame(of: menuButton)
        let stepperFrame = narrowFixture.windowFrame(of: stepper)
        #expect(HostedControlsFixture.accessibilityValueString(of: menuButton) == "Illuminated Vellum")
        #expect(menuFrame.minX >= narrowBounds.minX - 1.5 && menuFrame.maxX <= narrowBounds.maxX + 1.5)
        #expect(stepperFrame.minX >= narrowBounds.minX - 1.5 && stepperFrame.maxX <= narrowBounds.maxX + 1.5)
    }

    @Test("Binding initializers mutate bound theme and font size through hosted interactions")
    func bindingInitializersRoundTrip() throws {
        final class Box {
            var theme: ReaderTheme = .dark
            var fontSize: Int = 16
        }
        let box = Box()

        let fixture = HostedControlsFixture(
            rootView: ReadingAppearanceControlsView(
                theme: Binding(get: { box.theme }, set: { box.theme = $0 }),
                fontSize: Binding(get: { box.fontSize }, set: { box.fontSize = $0 }),
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            ),
            size: NSSize(width: 480, height: 70)
        )
        defer { fixture.close() }

        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.themeOption(.sepia)))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.increaseFontSizeButton))
        #expect(box.theme == .sepia)
        #expect(box.fontSize == 18)
    }

    @Test("Palette Studio trigger button and gallery preview cards expose full VoiceOver labels, hints, selection values, and press actions")
    func paletteStudioTriggerAndGalleryCardsVoiceOverAccessibility() throws {
        var chosenThemes: [ReaderTheme] = []
        let actions = ReadingAppearanceActions(
            onSelectTheme: { chosenThemes.append($0) }
        )

        // 1. Verify Palette Studio trigger button in regular segmented strip
        let stripFixture = HostedControlsFixture(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .nordic, fontSize: 16),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            ),
            size: NSSize(width: 480, height: 70),
            style: ReaderThemeStyle(theme: .nordic, fontSize: 16)
        )
        defer { stripFixture.close() }

        let studioButton = try #require(
            stripFixture.accessibilityElement(identifier: ControlsAccessibilityID.paletteStudioButton),
            "Palette Studio toolbar trigger button must be exposed to VoiceOver"
        )
        #expect(HostedControlsFixture.accessibilityLabel(of: studioButton) == "Palette Studio")
        #expect(HostedControlsFixture.accessibilityValueString(of: studioButton) == "Nordic Glacier")
        #expect(HostedControlsFixture.accessibilityHelp(of: studioButton) == "Opens the creative color palette gallery")
        #expect(HostedControlsFixture.accessibilityEnabled(of: studioButton))
        #expect(stripFixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.paletteStudioButton))

        // Disabled state reflects cleanly on Palette Studio trigger button
        stripFixture.update(
            rootView: ReadingAppearanceControlsView(
                state: ReadingAppearanceViewState(theme: .sepia, fontSize: 16, isThemeEnabled: false),
                actions: actions,
                layoutMode: .fixed(.regular),
                themeSelectorStyle: .segmented
            ),
            style: ReaderThemeStyle(theme: .sepia, fontSize: 16)
        )
        let disabledStudioButton = try #require(
            stripFixture.accessibilityElement(identifier: ControlsAccessibilityID.paletteStudioButton)
        )
        #expect(HostedControlsFixture.accessibilityValueString(of: disabledStudioButton) == "Illuminated Vellum")
        #expect(!HostedControlsFixture.accessibilityEnabled(of: disabledStudioButton))

        // 2. Host PaletteStudioGalleryPopoverView directly to inspect all 8 gallery cards deterministically
        var gallerySelections: [ReaderTheme] = []
        let galleryFixture = HostedControlsFixture(
            rootView: PaletteStudioGalleryPopoverView(
                selectedTheme: .sakura,
                contrast: .standard,
                onSelectTheme: { gallerySelections.append($0) }
            ),
            size: NSSize(width: 400, height: 540),
            style: ReaderThemeStyle(theme: .sakura, fontSize: 16)
        )
        defer { galleryFixture.close() }

        #expect(galleryFixture.accessibilityElement(identifier: ControlsAccessibilityID.paletteStudioPopover) != nil)

        for theme in ReaderTheme.allCases {
            let card = try #require(
                galleryFixture.accessibilityElement(identifier: ControlsAccessibilityID.paletteStudioCard(theme)),
                "Expected accessible Palette Studio gallery card for \(theme)"
            )
            let label = HostedControlsFixture.accessibilityLabel(of: card) ?? ""
            #expect(label.contains(theme.displayName))
            #expect(label.contains(theme.moodSubtitle))

            let expectedValue = (theme == .sakura) ? "Selected" : "Not selected"
            #expect(HostedControlsFixture.accessibilityValueString(of: card) == expectedValue)
            #expect(galleryFixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.paletteStudioCard(theme)))
        }
        #expect(gallerySelections == ReaderTheme.allCases)
    }

    @Test("Compact-to-regular width thresholds strictly exceed maximum 8-palette gem strip intrinsic width across all themes and accessibility options")
    func compactToRegularThresholdsCoverEightPaletteGemStripIntrinsicWidth() throws {
        let worstCaseAccessibility = ReaderAccessibilityPreferences(
            contrast: .increased,
            reduceMotion: true,
            differentiateWithoutColor: true,
            dynamicTypeSize: .large,
            legibilityWeight: .bold
        )

        for showsTypography in [false, true] {
            let threshold = ReadingAppearanceControlsView.compactWidthThreshold(
                showsTypographyControls: showsTypography
            )
            var maxIntrinsicWidth: CGFloat = 0

            for theme in ReaderTheme.allCases {
                let style = ReaderThemeStyle(
                    theme: theme,
                    fontSize: 16,
                    accessibility: worstCaseAccessibility
                )
                let content = ReadingAppearanceControlsView(
                    state: ReadingAppearanceViewState(
                        theme: theme,
                        fontSize: 24,
                        showsTypographyControls: showsTypography
                    ),
                    layoutMode: .fixed(.regular),
                    themeSelectorStyle: .segmented
                )
                .fixedSize(horizontal: true, vertical: false)
                .readerThemeStyle(style)

                let probe = NSHostingView(rootView: content)
                probe.layoutSubtreeIfNeeded()
                maxIntrinsicWidth = max(maxIntrinsicWidth, probe.fittingSize.width)
            }

            #expect(
                maxIntrinsicWidth > (showsTypography ? 400 : 260),
                "8-palette regular strip (\(maxIntrinsicWidth) pt) exceeds legacy 3-theme threshold"
            )
            #expect(
                maxIntrinsicWidth <= threshold,
                "compactWidthThreshold (\(threshold) pt) must cover max 8-palette regular width (\(maxIntrinsicWidth) pt) for showsTypography=\(showsTypography)"
            )

            // Below threshold (e.g. threshold - 12 pt), adaptive layout must collapse to compact menu without clipping
            let subThresholdWidth = threshold - 12
            let adaptiveFixture = HostedControlsFixture(
                rootView: ReadingAppearanceControlsView(
                    state: ReadingAppearanceViewState(
                        theme: .light,
                        fontSize: 18,
                        showsTypographyControls: showsTypography
                    ),
                    layoutMode: .adaptive,
                    themeSelectorStyle: .adaptive
                ),
                size: NSSize(width: subThresholdWidth, height: 90),
                style: ReaderThemeStyle(theme: .light, fontSize: 18, accessibility: worstCaseAccessibility)
            )
            defer { adaptiveFixture.close() }

            #expect(
                adaptiveFixture.accessibilityElement(identifier: ControlsAccessibilityID.themeMenuButton) != nil,
                "Expected compact menu below compactWidthThreshold (\(subThresholdWidth) pt < \(threshold) pt)"
            )
            #expect(
                adaptiveFixture.accessibilityElement(identifier: ControlsAccessibilityID.themeOption(.light)) == nil,
                "Segmented 8-palette strip must not force regular layout at \(subThresholdWidth) pt"
            )
        }
    }
}
}
