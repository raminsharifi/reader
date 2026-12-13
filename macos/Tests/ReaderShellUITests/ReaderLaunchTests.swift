import AppKit
import ReaderAppSupport
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
@testable import ReaderShellUI
import ReaderState
import ReaderTransportUI
import SwiftUI
import Testing

extension ReaderShellUITestSuites {
    @Suite("Launch introduction", .serialized)
    @MainActor
    struct ReaderLaunchTests {
        @Test("Launch keyframes overlap, settle and stop at ten seconds")
        func choreography() {
            let early = LaunchFrame(seconds: 2)
            #expect(early.opening == 1)
            #expect(early.turn(0) > early.turn(1))
            #expect(early.turn(1) > 0)
            #expect(early.turn(2) == 0)
            let middle = LaunchFrame(seconds: 5)
            #expect(middle.turn(2) == 1)
            #expect(middle.lift(column: 0, line: 0) > 0.9)
            #expect(middle.lift(column: 1, line: 5) == 0)
            #expect(middle.letter(0) == 0)
            let mark = LaunchFrame(seconds: 8.2)
            #expect(mark.letter(5) == 1)
            #expect(mark.bookOpacity == 0)
            #expect(mark.settle == 1)
            #expect(mark.opacity == 1)
            #expect(!mark.revealingReader)
            #expect(LaunchFrame(seconds: 9.1).revealingReader)
            #expect(LaunchFrame(seconds: 9.1).opacity == 1)
            #expect(!LaunchFrame(seconds: 9.99).finished)
            #expect(LaunchFrame(seconds: 10).finished)
            #expect(LaunchFrame(seconds: 10).opacity == 0)
        }

        private func makeShell(
            fail: Bool = false,
            launch: ReaderLaunchContext = ReaderLaunchContext(),
            initial: InitResult = InitResult(weightsReady: true)
        ) -> ReaderShellModel {
            let backend = FlakyStartBackend(failFirstStart: fail, initial: initial)
            let services = ReaderServices(backend: backend, playback: SilentShellMockPlayback())
            return ReaderShellModel(
                session: ReaderAppSession(services: services, launchContext: launch),
                showsLaunchIntro: true
            )
        }

        @Test("A fast worker runs behind the intro and accessible Skip restores the reader")
        func quickStartAndSkip() async {
            let shell = makeShell()
            defer { shell.cancelPendingTasks() }
            #expect(!ReaderLaunchIntro.status(for: shell.appModel).contains("ready"))
            let host = ShellHostedWindow(rootView: Color.clear
                .accessibilityElement()
                .accessibilityIdentifier("underlying")
                .modifier(ReaderLaunchPresentation(shellModel: shell, reduceMotion: false))
                .task { await shell.startSessionIfNeeded() })
            defer { host.close() }
            let ready = await shellWaitUntil { shell.appModel.isWorkerReady && shell.launchIntroStart != nil }
            #expect(ready)
            host.layoutAndSettle()
            #expect(shell.shouldShowLaunchIntro(reduceMotion: false))
            #expect(ReaderLaunchIntro.status(for: shell.appModel) == "Library ready   ·   OCR unavailable   ·   Offline narration ready")
            #expect(host.accessibilityElement(identifier: ShellAccessibilityID.launchStatus) != nil)
            #expect(host.accessibilityElement(identifier: "underlying") == nil)
            #expect(host.pressAccessibilityElement(identifier: ShellAccessibilityID.skipLaunchIntro))
            #expect(!shell.isLaunchIntroActive)
            #expect(host.accessibilityElement(identifier: ShellAccessibilityID.skipLaunchIntro) == nil)
            #expect(host.accessibilityElement(identifier: "underlying") != nil)
            #expect(shell.appModel.isWorkerReady)
            _ = await shell.session.shutdown()
        }

        @Test("Escape dismisses the intro in the reader window before the worker is ready")
        func escape() async throws {
            let shell = makeShell()
            defer { shell.cancelPendingTasks() }
            let host = ShellHostedWindow(rootView: ReaderWindowView(shellModel: shell, autoStartSession: false))
            defer { host.close() }
            #expect(host.accessibilityElement(identifier: ShellAccessibilityID.skipLaunchIntro) != nil)
            let canReachHeader = host.accessibilityElement(identifier: ShellAccessibilityID.openDocumentButton) != nil
            #expect(!canReachHeader)
            #expect(host.accessibilityElement(identifier: ShellAccessibilityID.sidebarToggleButton) == nil)
            #expect(host.window.toolbar?.isVisible != true)
            #expect(host.window.titlebarSeparatorStyle == .none)
            #expect(!hasSidebarButton(in: host.window))
            let escape = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: host.window.windowNumber, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
            ))
            _ = host.window.performKeyEquivalent(with: escape)
            host.layoutAndSettle()
            #expect(!shell.isLaunchIntroActive)
            #expect(host.accessibilityElement(identifier: ShellAccessibilityID.openDocumentButton) != nil)
            #expect(host.window.toolbar?.isVisible == true)
            #expect(host.window.titlebarSeparatorStyle != .none)
            #expect(hasSidebarButton(in: host.window))
            await shell.startSessionIfNeeded()
            #expect(shell.appModel.isWorkerReady)
            _ = await shell.session.shutdown()
        }

        @Test("Full reader window blocks sidebar toggling while covered and restores chrome after Skip and natural dissolve")
        func windowChromeAndSidebarSuppression() async throws {
            let skipShell = makeShell()
            defer { skipShell.cancelPendingTasks() }
            let skipHost = ShellHostedWindow(rootView: ReaderWindowView(shellModel: skipShell, autoStartSession: false))
            defer { skipHost.close() }

            #expect(skipShell.isSidebarVisible)
            #expect(skipHost.window.toolbar?.isVisible != true)
            #expect(skipHost.window.titlebarSeparatorStyle == .none)
            #expect(!hasSidebarButton(in: skipHost.window))
            #expect(skipHost.accessibilityElement(identifier: ShellAccessibilityID.sidebarToggleButton) == nil)

            let headerSidebarClickPoint = NSPoint(x: 296, y: skipHost.hostingView.bounds.height - 22)
            skipHost.window.sendEvent(try ShellHostedWindow.makeMouseEvent(
                type: .leftMouseDown,
                windowPoint: headerSidebarClickPoint,
                windowNumber: skipHost.window.windowNumber
            ))
            skipHost.window.sendEvent(try ShellHostedWindow.makeMouseEvent(
                type: .leftMouseUp,
                windowPoint: headerSidebarClickPoint,
                windowNumber: skipHost.window.windowNumber
            ))
            skipHost.layoutAndSettle()
            #expect(skipShell.isLaunchIntroActive)
            #expect(skipShell.isSidebarVisible)

            #expect(skipHost.pressAccessibilityElement(identifier: ShellAccessibilityID.skipLaunchIntro))
            skipHost.layoutAndSettle()
            #expect(!skipShell.isLaunchIntroActive)
            #expect(skipHost.window.toolbar?.isVisible == true)
            #expect(skipHost.window.titlebarSeparatorStyle != .none)
            #expect(hasSidebarButton(in: skipHost.window))
            #expect(skipHost.pressAccessibilityElement(identifier: ShellAccessibilityID.sidebarToggleButton))
            #expect(!skipShell.isSidebarVisible)
            _ = await skipShell.session.shutdown()

            let dissolveShell = makeShell()
            defer { dissolveShell.cancelPendingTasks() }
            await dissolveShell.startSessionIfNeeded()
            dissolveShell.beginLaunchIntro(at: CACurrentMediaTime() - 9.1)
            let dissolveHost = ShellHostedWindow(rootView: ReaderWindowView(shellModel: dissolveShell, autoStartSession: false))
            defer { dissolveHost.close() }

            #expect(dissolveShell.shouldShowLaunchIntro(reduceMotion: false))
            #expect(dissolveHost.window.toolbar?.isVisible != true)
            #expect(dissolveHost.window.titlebarSeparatorStyle == .none)
            #expect(!hasSidebarButton(in: dissolveHost.window))

            let finished = await shellWaitUntil { !dissolveShell.isLaunchIntroActive }
            #expect(finished)
            dissolveHost.layoutAndSettle()
            #expect(dissolveHost.window.toolbar?.isVisible == true)
            #expect(dissolveHost.window.titlebarSeparatorStyle != .none)
            #expect(hasSidebarButton(in: dissolveHost.window))
            #expect(dissolveHost.accessibilityElement(identifier: ShellAccessibilityID.sidebarToggleButton) != nil)
            _ = await dissolveShell.session.shutdown()
        }

        // The titlebar lives outside the SwiftUI content view.
        private func hasSidebarButton(in window: NSWindow) -> Bool {
            var visited: Set<ObjectIdentifier> = []
            func visit(_ node: AnyObject) -> Bool {
                guard visited.insert(ObjectIdentifier(node)).inserted else { return false }
                if node.accessibilityRole?() == .button,
                   ShellHostedWindow.accessibilityLabel(of: node)?.localizedCaseInsensitiveContains("sidebar") == true {
                    return true
                }
                for child in node.accessibilityChildren?() ?? [] {
                    if visit(child as AnyObject) { return true }
                }
                return false
            }
            return visit(window)
        }

        @Test("All reader commands remain gated until the intro is dismissed")
        func coveredCommands() async throws {
            let shell = makeShell()
            defer { shell.cancelPendingTasks() }
            await shell.startSessionIfNeeded()
            let commands = shell.commandController
            let before = commands.snapshot
            #expect(!before.canOpenDocument)
            #expect(!before.canToggleAutoOCRScannedPDF)
            #expect(!before.canIncreaseFontSize)
            #expect(!before.canDecreaseFontSize)
            #expect(!before.canOpenSpeechSettings)
            commands.openDocument()
            #expect(!shell.isFileImporterPresented)
            #expect(shell.isLaunchIntroActive)
            let plus = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.shift, .command], timestamp: 0,
                windowNumber: 0, context: nil, characters: "+", charactersIgnoringModifiers: "=",
                isARepeat: false, keyCode: 24
            ))
            func shortcut() -> ReaderKeyCommandAction {
                ReaderWindowKeyEventHandler.evaluateKeyEvent(
                    keyCode: plus.keyCode, characters: plus.characters,
                    charactersIgnoringModifiers: plus.charactersIgnoringModifiers,
                    modifierFlags: plus.modifierFlags, isRepeat: false, isInTargetWindow: true,
                    hasAttachedSheet: false, firstResponder: nil, snapshot: commands.snapshot
                )
            }
            #expect(shortcut() == .passThrough)
            await commands.increaseFontSize()
            #expect(commands.snapshot.fontSize == before.fontSize)
            await commands.decreaseFontSize()
            commands.autoOCRScannedPDFBinding.wrappedValue = !before.autoOCRScannedPDF
            await commands.setAutoOCRScannedPDF(!before.autoOCRScannedPDF)
            commands.openSpeechSettings()
            #expect(!shell.isSpeechSettingsPresented)
            #expect(commands.snapshot == before)
            shell.dismissLaunchIntro()
            #expect(shortcut() == .increaseFontSize)
            #expect(commands.snapshot.canOpenDocument)
            #expect(commands.snapshot.canToggleAutoOCRScannedPDF)
            _ = await shell.session.shutdown()
        }

        private struct ColorProbe: View {
            @Environment(\.isEnabled) var enabled
            let observe: (Bool) -> Void
            var body: some View {
                Button("Probe") {}
                    .accessibilityIdentifier("probe")
                    .onChange(of: enabled, initial: true) { _, value in observe(value) }
            }
        }

        @Test("The reader reveals its enabled colors before the overlay releases interaction")
        func dissolve() async {
            let shell = makeShell()
            defer { shell.cancelPendingTasks() }
            await shell.startSessionIfNeeded()
            shell.beginLaunchIntro(at: CACurrentMediaTime() - 9.1)
            var enabledWhileCovered = false
            let host = ShellHostedWindow(rootView: ColorProbe { enabled in
                if enabled && shell.isLaunchIntroActive {
                    enabledWhileCovered = true
                    #expect(!shell.commandController.snapshot.canIncreaseFontSize)
                }
            }.modifier(ReaderLaunchPresentation(shellModel: shell, reduceMotion: false)))
            defer { host.close() }
            #expect(enabledWhileCovered)
            #expect(host.accessibilityElement(identifier: "probe") == nil)
            let finished = await shellWaitUntil { !shell.isLaunchIntroActive }
            #expect(finished)
            host.layoutAndSettle()
            #expect(host.accessibilityElement(identifier: "probe") != nil)
            #expect(shell.commandController.snapshot.canIncreaseFontSize)
            _ = await shell.session.shutdown()
        }

        @Test("Static launch art leaves as soon as startup completes with Reduce Motion")
        func reducedMotion() async {
            let shell = makeShell(initial: InitResult(ocrEngines: [.macOSVision]))
            defer { shell.cancelPendingTasks() }
            let host = ShellHostedWindow(rootView: Color.clear
                .modifier(ReaderLaunchPresentation(shellModel: shell, reduceMotion: true)))
            defer { host.close() }
            #expect(host.accessibilityElement(identifier: ShellAccessibilityID.skipLaunchIntro) != nil)
            await shell.startSessionIfNeeded()
            host.layoutAndSettle()
            #expect(ReaderLaunchIntro.status(for: shell.appModel) == "Library ready   ·   OCR available   ·   Narration model not cached")
            #expect(!shell.isLaunchIntroActive)
            #expect(host.accessibilityElement(identifier: ShellAccessibilityID.skipLaunchIntro) == nil)
            _ = await shell.session.shutdown()
        }

        @Test("A startup failure immediately exposes retry and recovery never replays the intro")
        func recovery() async {
            let shell = makeShell(fail: true)
            defer { shell.cancelPendingTasks() }
            let host = ShellHostedWindow(rootView: ReaderWindowView(shellModel: shell, autoStartSession: false))
            defer { host.close() }
            await shell.startSessionIfNeeded()
            host.layoutAndSettle()
            #expect(!shell.isLaunchIntroActive)
            #expect(host.accessibilityElement(identifier: LibraryAccessibilityID.welcomeUnavailableRetryButton) != nil)
            await shell.retryWorkerAsync()
            #expect(shell.appModel.isWorkerReady)
            #expect(!shell.shouldShowLaunchIntro(reduceMotion: false))
            _ = await shell.session.shutdown()
        }

        @Test("A slow startup outlives the artwork without restarting the clock")
        func delayedStartup() async {
            let shell = makeShell()
            defer { shell.cancelPendingTasks() }
            shell.beginLaunchIntro(at: CACurrentMediaTime() - LaunchFrame.duration)
            let host = ShellHostedWindow(rootView: Color.clear
                .modifier(ReaderLaunchPresentation(shellModel: shell, reduceMotion: false)))
            defer { host.close() }
            #expect(!shell.isLaunchIntroActive)
            #expect(!shell.appModel.isWorkerReady)
            await shell.startSessionIfNeeded()
            #expect(!shell.isLaunchIntroActive)
            #expect(shell.appModel.isWorkerReady)
            _ = await shell.session.shutdown()
        }

        @Test("CLI and Finder opens and drops bypass the intro while menu open stays gated until dismissal")
        func intake() async throws {
            let temp = try ShellTemporaryWorkspace()
            defer { temp.cleanup() }
            let url = temp.fileURL("direct.epub")
            try Data().write(to: url)

            let cli = makeShell(launch: ReaderLaunchContext(initialDocumentURL: url))
            let invalid = makeShell(launch: ReaderLaunchContext(initialDocumentError: .fileNotFound(path: "missing.epub")))
            #expect(!invalid.isLaunchIntroActive)
            #expect(!cli.shouldShowLaunchIntro(reduceMotion: false))
            #expect(cli.appModel.document.queuedOpenPath == url.path)
            let finder = makeShell()
            #expect(finder.session.handleExternalOpenURLs([url]).isAccepted)
            #expect(!finder.isLaunchIntroActive)
            #expect(!finder.shouldShowLaunchIntro(reduceMotion: false))

            let coldDelegate = ReaderApplicationDelegate()
            coldDelegate.activatesAsRegularApplicationOnLaunch = false
            coldDelegate.receiveExternalOpenURLs([url])
            let coldServices = ReaderServices(backend: FlakyStartBackend(failFirstStart: false, initial: InitResult(weightsReady: true)), playback: SilentShellMockPlayback())
            let coldSession = ReaderAppSession(services: coldServices)
            coldDelegate.attach(session: coldSession)
            let coldFinder = ReaderShellModel(session: coldSession, showsLaunchIntro: true)
            #expect(!coldFinder.isLaunchIntroActive)
            #expect(!coldFinder.shouldShowLaunchIntro(reduceMotion: false))
            let coldHost = ShellHostedWindow(rootView: ReaderWindowView(shellModel: coldFinder, autoStartSession: false))
            defer { coldHost.close() }
            #expect(coldHost.window.toolbar?.isVisible == true)
            #expect(coldHost.window.titlebarSeparatorStyle != .none)

            let drop = makeShell()
            #expect(drop.handleDroppedURLs([url]))
            #expect(!drop.isLaunchIntroActive)

            let command = makeShell()
            await command.startSessionIfNeeded()
            command.commandController.openDocument()
            #expect(!command.isFileImporterPresented)
            #expect(command.isLaunchIntroActive)
            command.dismissLaunchIntro()
            command.commandController.openDocument()
            #expect(command.isFileImporterPresented)
            command.isFileImporterPresented = false
            #expect(!command.isLaunchIntroActive)
            for shell in [cli, invalid, finder, coldFinder, drop, command] {
                shell.cancelPendingTasks()
                _ = await shell.session.shutdown()
            }
        }

        @Test("Render the opening, transformation and lettering in each theme")
        func renderFrames() throws {
            _ = NSApplication.shared
            for theme in ReaderTheme.allCases {
                for second in [2, 5, 8] {
                    let stage = LaunchStage(
                        frame: LaunchFrame(seconds: Double(second)),
                        status: "Library ready   ·   OCR available   ·   Offline narration ready",
                        skip: {}
                    ).frame(width: 1100, height: 680).readerThemeStyle(ReaderThemeStyle(theme: theme))
                    let renderer = ImageRenderer(content: stage)
                    let image = try #require(renderer.cgImage)
                    #expect(image.width == 1100)
                    #expect(image.height == 680)
                }
            }
        }
    }
}
