import AppKit
import Foundation
import Observation
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderState
@testable import ReaderTransportUI
import SwiftUI
import Testing

@MainActor
private final class HostedMarkedTextView: NSTextView {
    var simulatedMarkedText: Bool = false

    override func hasMarkedText() -> Bool {
        simulatedMarkedText
    }
}

@MainActor
@Observable
private final class ConvenienceHostState {
    var appModel: AppModel
    var showsTypographyControls: Bool = true
    var callbackTag: Int = 1
    var unrelatedTick: Int = 0

    init(appModel: AppModel) {
        self.appModel = appModel
    }
}

private struct ConvenienceHostContainerView: View {
    let state: ConvenienceHostState
    let onRecordSpeechSettingsTag: @MainActor @Sendable (Int) -> Void

    var body: some View {
        let tag = state.callbackTag
        VStack(spacing: 8) {
            Text("Tick \(state.unrelatedTick)")
            ReaderAppearanceHeaderView(
                appModel: state.appModel,
                showsTypographyControls: state.showsTypographyControls,
                availableWidth: 460
            )
            ReaderTransportBarView(
                appModel: state.appModel,
                onOpenSpeechSettings: {
                    onRecordSpeechSettingsTag(tag)
                }
            )
        }
        .frame(width: 980, height: 220)
        .readerThemeStyle(ReaderThemeStyle(theme: .dark))
    }
}

extension ReaderTransportUITestSuites {
@MainActor
@Suite(.serialized)
struct HostedTransportAndHeaderTests {
    private static func findAnchorView(in root: NSView) -> ReaderWindowKeyboardAnchorView? {
        if let anchor = root as? ReaderWindowKeyboardAnchorView {
            return anchor
        }
        for subview in root.subviews {
            if let found = findAnchorView(in: subview) {
                return found
            }
        }
        return nil
    }

    /// Dispatches a real `NSEvent` through `NSApp.sendEvent(_:)` exercising AppKit's installed
    /// `NSEvent.addLocalMonitorForEvents` monitor pipeline.
    private static func dispatchRealKeyEvent(_ event: NSEvent) {
        NSApp.sendEvent(event)
    }

    @Test("Hosted ReaderTransportBarView reflects live AppModel state and dispatches Play, Stop, Mute, and Speech Settings")
    func hostedTransportBarInteractions() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(volume: 0.70))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["First.", "Second."]),
            TransportTestFixtures.makeSection(index: 1, title: "Ch 2", texts: ["Third."]),
        ])

        var speechSettingsOpened = 0
        let controller = ReaderTransportController(
            appModel: fixture.appModel,
            onOpenSpeechSettings: {
                speechSettingsOpened += 1
            }
        )

        let root = ReaderTransportBarView(controller: controller)
            .readerThemeStyle(ReaderThemeStyle(theme: .dark))
        let (window, hosting) = OffscreenHostedWindow.makeWindow(
            rootView: root,
            size: NSSize(width: 980, height: 150)
        )
        defer { OffscreenHostedWindow.close(window) }

        #expect(window.alphaValue == 0.0)
        #expect(
            OffscreenHostedWindow.findElement(
                in: hosting,
                identifier: ControlsAccessibilityID.transportBarRoot
            ) != nil
        )

        let playButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.playPauseButton
        )
        let stopButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.stopButton
        )
        let muteButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.muteButton
        )
        let voiceButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.voiceSettingsButton
        )

        #expect(playButton != nil)
        #expect(stopButton != nil)
        #expect(muteButton != nil)
        #expect(voiceButton != nil)
        #expect(playButton.map(OffscreenHostedWindow.isAccessibilityEnabled) == true)
        #expect(stopButton.map(OffscreenHostedWindow.isAccessibilityEnabled) == false)

        // Press Play -> AppModel starts playing and Stop becomes enabled
        #expect(playButton.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        let startedPlaying = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.playback.state == .playing
        }
        #expect(startedPlaying)

        let refreshedStopButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.stopButton
        )
        #expect(refreshedStopButton.map(OffscreenHostedWindow.isAccessibilityEnabled) == true)

        // Press Mute -> volume drops to 0 and unmute restores 0.70
        #expect(muteButton.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        let muted = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.preferences.volume <= PlaybackControlFormatting.muteEpsilon
        }
        #expect(muted)

        let unmuteButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.muteButton
        )
        #expect(unmuteButton.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        let restored = await OffscreenHostedWindow.pumpMainRunLoop {
            abs(fixture.appModel.preferences.volume - 0.70) < 0.001
        }
        #expect(restored)

        // Press Voice / Model settings entry -> invokes callback
        #expect(voiceButton.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        #expect(speechSettingsOpened == 1)

        // Press Stop -> returns to idle
        let activeStopButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.stopButton
        )
        #expect(activeStopButton.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        let stopped = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.playback.state == .idle
        }
        #expect(stopped)

        await fixture.appModel.shutdown()
    }

    @Test("Hosted ReaderAppearanceHeaderView embeds safely in a shared horizontal header row without fighting sibling spacers")
    func hostedAppearanceHeaderInSharedRow() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(theme: .dark, fontSize: 16))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])

        let appearanceController = ReaderAppearanceController(appModel: fixture.appModel)

        let sharedHeader = HStack(spacing: 12) {
            Text("Chapter 1 — The Analytical Engine")
                .lineLimit(1)
                .accessibilityIdentifier("test.header.title")

            Spacer(minLength: 12)

            ReaderAppearanceHeaderView(
                controller: appearanceController,
                availableWidth: 460
            )
        }
        .padding(.horizontal, 16)
        .frame(width: 900, height: 52)
        .readerThemeStyle(ReaderThemeStyle(theme: .dark))

        let (window, hosting) = OffscreenHostedWindow.makeWindow(
            rootView: sharedHeader,
            size: NSSize(width: 900, height: 52)
        )
        defer { OffscreenHostedWindow.close(window) }

        #expect(window.alphaValue == 0.0)

        // Verify the appearance header hugs its intrinsic width and does NOT steal half the row from the title
        let titleElement = OffscreenHostedWindow.findElement(in: hosting, identifier: "test.header.title")
        let appearanceElement = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.appearanceRoot
        )
        #expect(titleElement != nil)
        #expect(appearanceElement != nil)
        if let titleFrame = titleElement?.accessibilityFrame?(),
           let appearanceFrame = appearanceElement?.accessibilityFrame?() {
            #expect(titleFrame.width > 120)
            #expect(appearanceFrame.width < 520)
            #expect(titleFrame.maxX <= appearanceFrame.minX + 1.0)
        }

        // Switch theme to Sepia via hosted button
        let sepiaButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.themeOption(.sepia)
        )
        #expect(sepiaButton != nil)
        #expect(sepiaButton.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        let themeChanged = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.preferences.theme == .sepia
        }
        #expect(themeChanged)

        // Increase font size via hosted typography stepper button (+2 pt -> 18 pt)
        let increaseButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.increaseFontSizeButton
        )
        #expect(increaseButton != nil)
        #expect(increaseButton.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        let sizeChanged = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.preferences.fontSize == 18
        }
        #expect(sizeChanged)

        await fixture.appModel.shutdown()
    }

    @Test("Convenience ReaderTransportBarView and ReaderAppearanceHeaderView initializers lazily allocate once and sync inputs across re-renders")
    func convenienceViewInitializersLazyAllocationAndLiveSync() async {
        let fixture1 = TransportTestFixture(initialPreferences: ReaderPreferences(theme: .dark, fontSize: 16))
        await fixture1.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["One."]),
        ])
        let fixture2 = TransportTestFixture(initialPreferences: ReaderPreferences(theme: .sepia, fontSize: 20))
        await fixture2.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 2", texts: ["Two."]),
        ])

        // 1. Constructing unmounted convenience views must allocate ZERO controllers!
        let transportStartCount = ReaderTransportController._allocationCountForTesting
        let appearanceStartCount = ReaderAppearanceController._allocationCountForTesting
        for _ in 0..<10 {
            _ = ReaderTransportBarView(appModel: fixture1.appModel)
            _ = ReaderAppearanceHeaderView(appModel: fixture1.appModel, showsTypographyControls: true)
        }
        #expect(ReaderTransportController._allocationCountForTesting == transportStartCount)
        #expect(ReaderAppearanceController._allocationCountForTesting == appearanceStartCount)

        // 2. Mount in offscreen window -> allocates exactly 1 transport + 1 appearance controller
        var recordedTags: [Int] = []
        let hostState = ConvenienceHostState(appModel: fixture1.appModel)
        let (window, hosting) = OffscreenHostedWindow.makeWindow(
            rootView: ConvenienceHostContainerView(
                state: hostState,
                onRecordSpeechSettingsTag: { tag in
                    recordedTags.append(tag)
                }
            ),
            size: NSSize(width: 980, height: 220)
        )
        defer { OffscreenHostedWindow.close(window) }

        #expect(ReaderTransportController._allocationCountForTesting == transportStartCount + 1)
        #expect(ReaderAppearanceController._allocationCountForTesting == appearanceStartCount + 1)
        #expect(
            OffscreenHostedWindow.findElement(
                in: hosting,
                identifier: ControlsAccessibilityID.increaseFontSizeButton
            ) != nil
        )

        // 3. Multiple parent re-renders updating showsTypographyControls & callbacks allocate ZERO new controllers!
        hostState.showsTypographyControls = false
        hostState.callbackTag = 2
        hostState.unrelatedTick = 1
        OffscreenHostedWindow.spinMainRunLoop(cycles: 4)
        hostState.callbackTag = 3
        hostState.unrelatedTick = 2
        OffscreenHostedWindow.spinMainRunLoop(cycles: 4)

        #expect(ReaderTransportController._allocationCountForTesting == transportStartCount + 1)
        #expect(ReaderAppearanceController._allocationCountForTesting == appearanceStartCount + 1)
        // Typography stepper is now hidden
        #expect(
            OffscreenHostedWindow.findElement(
                in: hosting,
                identifier: ControlsAccessibilityID.increaseFontSizeButton
            ) == nil
        )

        // Pressing Voice/Model settings button invokes LATEST callback tag (3, not stale 1)!
        let voiceButton = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.voiceSettingsButton
        )
        #expect(voiceButton.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        #expect(recordedTags == [3])

        // Re-enabling showsTypographyControls restores stepper without new allocations
        hostState.showsTypographyControls = true
        OffscreenHostedWindow.spinMainRunLoop(cycles: 4)
        #expect(ReaderAppearanceController._allocationCountForTesting == appearanceStartCount + 1)
        #expect(
            OffscreenHostedWindow.findElement(
                in: hosting,
                identifier: ControlsAccessibilityID.increaseFontSizeButton
            ) != nil
        )

        // 4. Swapping appModel identity creates fresh controllers bound to fixture2
        hostState.appModel = fixture2.appModel
        OffscreenHostedWindow.spinMainRunLoop(cycles: 4)
        #expect(ReaderTransportController._allocationCountForTesting == transportStartCount + 2)
        #expect(ReaderAppearanceController._allocationCountForTesting == appearanceStartCount + 2)

        let increaseOnModel2 = OffscreenHostedWindow.findElement(
            in: hosting,
            identifier: ControlsAccessibilityID.increaseFontSizeButton
        )
        #expect(increaseOnModel2.map(OffscreenHostedWindow.performAccessibilityPress) == true)
        let model2Updated = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture2.appModel.preferences.fontSize == 22
        }
        #expect(model2Updated)
        #expect(fixture1.appModel.preferences.fontSize == 16)

        await fixture1.appModel.shutdown()
        await fixture2.appModel.shutdown()
    }

    @Test("Hosted window keyboard local monitor dispatches real NSEvents, prevents duplicate installs, cleans up on close, and respects modal/popover/FindBar/IME pass-through")
    func hostedWindowKeyboardRealMonitorAndPassThrough() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(fontSize: 16))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Alpha sentence."]),
        ])

        let commandController = ReaderCommandController(appModel: fixture.appModel)
        let _ = ReaderCommands(controller: commandController)

        LocalEventMonitorDiagnostics.shared.resetForTesting()

        let hostView = VStack {
            Text("Reader Surface")
        }
        .frame(width: 480, height: 240)
        .readerWindowKeyboardShortcuts(controller: commandController)

        let (window, hosting) = OffscreenHostedWindow.makeWindow(
            rootView: hostView,
            size: NSSize(width: 480, height: 240)
        )
        var didClosePrimary = false
        defer {
            if !didClosePrimary {
                OffscreenHostedWindow.close(window)
            }
        }

        // Verify monitor installed exactly once and does NOT duplicate on repeated viewDidMoveToWindow()
        #expect(LocalEventMonitorDiagnostics.shared.installCount == 1)
        #expect(LocalEventMonitorDiagnostics.shared.activeMonitorCount == 1)
        let anchorView = Self.findAnchorView(in: hosting)
        #expect(anchorView != nil)
        anchorView?.viewDidMoveToWindow()
        anchorView?.viewDidMoveToWindow()
        #expect(LocalEventMonitorDiagnostics.shared.installCount == 1)
        #expect(LocalEventMonitorDiagnostics.shared.activeMonitorCount == 1)

        // Attach real AppKit responders inside the offscreen window
        let editableField = NSTextField(frame: NSRect(x: 10, y: 10, width: 140, height: 24))
        editableField.isEditable = true

        let scrollView = NSScrollView(frame: NSRect(x: 10, y: 44, width: 240, height: 80))
        let readOnlyReaderTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
        readOnlyReaderTextView.isEditable = false
        readOnlyReaderTextView.usesFindBar = true
        scrollView.documentView = readOnlyReaderTextView
        scrollView.findBarPosition = .aboveContent

        let imeTextView = HostedMarkedTextView(frame: NSRect(x: 10, y: 134, width: 140, height: 40))
        imeTextView.isEditable = false

        hosting.addSubview(editableField)
        hosting.addSubview(scrollView)
        hosting.addSubview(imeTextView)

        // 1. Editable NSTextField -> real Space passes through (does not start playback)
        #expect(window.makeFirstResponder(editableField))
        if let spaceEvent = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: " ",
            keyCode: ReaderWindowKeyEventHandler.spaceKeyCode
        ) {
            Self.dispatchRealKeyEvent(spaceEvent)
        }
        OffscreenHostedWindow.spinMainRunLoop(cycles: 3)
        #expect(fixture.appModel.playback.state == .idle)

        // 2. Read-only NSTextView -> real Space via local monitor starts playback!
        #expect(window.makeFirstResponder(readOnlyReaderTextView))
        if let spaceEvent = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: " ",
            keyCode: ReaderWindowKeyEventHandler.spaceKeyCode
        ) {
            Self.dispatchRealKeyEvent(spaceEvent)
        }
        let started = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.playback.state == .playing
        }
        #expect(started)

        // 3. Auto-repeat Space is consumed without pausing
        if let repeatSpace = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: " ",
            isRepeat: true,
            keyCode: ReaderWindowKeyEventHandler.spaceKeyCode
        ) {
            Self.dispatchRealKeyEvent(repeatSpace)
        }
        OffscreenHostedWindow.spinMainRunLoop(cycles: 3)
        #expect(fixture.appModel.playback.state == .playing)

        // 4. Secondary window Escape is rejected -> primary playback stays .playing
        let secondaryWindow = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 220, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        secondaryWindow.isReleasedWhenClosed = false
        secondaryWindow.alphaValue = 0.0
        secondaryWindow.orderBack(nil)
        defer { OffscreenHostedWindow.close(secondaryWindow) }

        if let secondaryEscape = OffscreenHostedWindow.makeKeyDownEvent(
            window: secondaryWindow,
            characters: "\u{1B}",
            keyCode: ReaderWindowKeyEventHandler.escapeKeyCode
        ) {
            Self.dispatchRealKeyEvent(secondaryEscape)
        }
        OffscreenHostedWindow.spinMainRunLoop(cycles: 3)
        #expect(fixture.appModel.playback.state == .playing)

        // 5. Attached sheet window -> Escape inside sheet (and host window) is NOT intercepted while playing!
        let sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheetWindow.isReleasedWhenClosed = false
        sheetWindow.alphaValue = 0.0
        window.beginSheet(sheetWindow, completionHandler: nil)
        OffscreenHostedWindow.spinMainRunLoop(cycles: 4)
        #expect(window.attachedSheet === sheetWindow)

        if let sheetEscape = OffscreenHostedWindow.makeKeyDownEvent(
            window: sheetWindow,
            characters: "\u{1B}",
            keyCode: ReaderWindowKeyEventHandler.escapeKeyCode
        ) {
            Self.dispatchRealKeyEvent(sheetEscape)
        }
        if let hostEscapeWhileSheet = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: "\u{1B}",
            keyCode: ReaderWindowKeyEventHandler.escapeKeyCode
        ) {
            Self.dispatchRealKeyEvent(hostEscapeWhileSheet)
        }
        OffscreenHostedWindow.spinMainRunLoop(cycles: 3)
        #expect(fixture.appModel.playback.state == .playing)

        window.endSheet(sheetWindow)
        sheetWindow.orderOut(nil)
        OffscreenHostedWindow.spinMainRunLoop(cycles: 4)
        #expect(window.attachedSheet == nil)

        // 6. Visible child popover/panel window -> Escape passes through untouched
        let childPanel = NSPanel(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 180, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        childPanel.isReleasedWhenClosed = false
        childPanel.alphaValue = 0.0
        window.addChildWindow(childPanel, ordered: .above)
        childPanel.orderFront(nil)
        OffscreenHostedWindow.spinMainRunLoop(cycles: 2)
        #expect(childPanel.isVisible)

        if let escapeWithChild = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: "\u{1B}",
            keyCode: ReaderWindowKeyEventHandler.escapeKeyCode
        ) {
            Self.dispatchRealKeyEvent(escapeWithChild)
        }
        OffscreenHostedWindow.spinMainRunLoop(cycles: 3)
        #expect(fixture.appModel.playback.state == .playing)

        window.removeChildWindow(childPanel)
        childPanel.orderOut(nil)
        OffscreenHostedWindow.spinMainRunLoop(cycles: 2)

        // 7. Inline Find Bar visible in enclosing NSScrollView -> Escape passes through to close Find Bar first!
        #expect(window.makeFirstResponder(readOnlyReaderTextView))
        scrollView.isFindBarVisible = true
        if let escapeWithFindBar = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: "\u{1B}",
            keyCode: ReaderWindowKeyEventHandler.escapeKeyCode
        ) {
            Self.dispatchRealKeyEvent(escapeWithFindBar)
        }
        OffscreenHostedWindow.spinMainRunLoop(cycles: 3)
        #expect(fixture.appModel.playback.state == .playing)
        scrollView.isFindBarVisible = false

        // 8. NSTextInputClient with active IME marked text -> Escape and Space pass through!
        imeTextView.simulatedMarkedText = true
        #expect(window.makeFirstResponder(imeTextView))
        if let escapeWithIME = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: "\u{1B}",
            keyCode: ReaderWindowKeyEventHandler.escapeKeyCode
        ) {
            Self.dispatchRealKeyEvent(escapeWithIME)
        }
        OffscreenHostedWindow.spinMainRunLoop(cycles: 3)
        #expect(fixture.appModel.playback.state == .playing)
        imeTextView.simulatedMarkedText = false

        // 9. With no modal/sheet/popover/FindBar/IME active, real Escape stops playback!
        #expect(window.makeFirstResponder(readOnlyReaderTextView))
        if let realEscape = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: "\u{1B}",
            keyCode: ReaderWindowKeyEventHandler.escapeKeyCode
        ) {
            Self.dispatchRealKeyEvent(realEscape)
        }
        let stopped = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.playback.state == .idle
        }
        #expect(stopped)

        // 10. Real shifted Cmd++ increases font size (16 -> 18)
        if let cmdPlus = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: "+",
            charactersIgnoringModifiers: "=",
            modifierFlags: [.command, .shift],
            keyCode: 24
        ) {
            Self.dispatchRealKeyEvent(cmdPlus)
        }
        let fontIncreased = await OffscreenHostedWindow.pumpMainRunLoop {
            fixture.appModel.preferences.fontSize == 18
        }
        #expect(fontIncreased)

        // 11. Closing window cleanly removes the local monitor (activeMonitorCount -> 0)
        didClosePrimary = true
        OffscreenHostedWindow.close(window)
        #expect(LocalEventMonitorDiagnostics.shared.activeMonitorCount == 0)

        if let postCloseSpace = OffscreenHostedWindow.makeKeyDownEvent(
            window: window,
            characters: " ",
            keyCode: ReaderWindowKeyEventHandler.spaceKeyCode
        ) {
            Self.dispatchRealKeyEvent(postCloseSpace)
        }
        OffscreenHostedWindow.spinMainRunLoop(cycles: 3)
        #expect(fixture.appModel.playback.state == .idle)

        await fixture.appModel.shutdown()
    }
}
}
