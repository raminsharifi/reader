import AppKit
import ReaderAppSupport
import ReaderShellUI
import ReaderTransportUI
import SwiftUI

/// Native macOS 14+ SwiftUI application entry point for Phonon Document Reader.
@main
struct PhononReaderApp: App {
    static let readerWindowID = "reader"

    @NSApplicationDelegateAdaptor(ReaderApplicationDelegate.self)
    private var appDelegate

    @State private var shellModel: ReaderShellModel

    init() {
        var launchOptions = ReaderLaunchOptions.current()
        #if arch(arm64)
        if launchOptions.environment["PHONON_DEFAULT_SPEECH_MODEL"] == nil {
            launchOptions.additionalEnvironment["PHONON_DEFAULT_SPEECH_MODEL"] = "naklecha/caramel-2"
        }
        #endif
        let session = ReaderAppSession(
            launchOptions: launchOptions,
            activeExportTerminationHandler: ReaderActiveExportAlert.confirmTermination(for:)
        )
        let delegate = _appDelegate.wrappedValue
        delegate.terminatesAfterLastWindowClosed = true
        delegate.attach(session: session)
        let model = ReaderShellModel(
            session: session,
            showsLaunchIntro: true,
            promptsForCudaOnFirstLaunch: true
        )
        _shellModel = State(initialValue: model)
    }

    var body: some Scene {
        Window("Phonon Document Reader", id: Self.readerWindowID) {
            PhononReaderSceneContent(
                appDelegate: appDelegate,
                shellModel: shellModel
            )
        }
        .defaultSize(width: 1300, height: 820)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: Set(["*"]))
        .commands {
            ReaderCommands(controller: shellModel.commandController)
        }
    }
}

private struct PhononReaderSceneContent: View {
    let appDelegate: ReaderApplicationDelegate
    let shellModel: ReaderShellModel

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ReaderWindowView(
            shellModel: shellModel,
            autoStartSession: true,
            minimumContentSize: CGSize(width: 980, height: 600),
            windowCloseTerminationCoordinator: appDelegate.terminationCoordinator,
            terminatesOnWindowClose: appDelegate.terminatesAfterLastWindowClosed,
            onWindowCloseTerminationConfirmed: { _ in
                NSApp.terminate(nil)
            },
            onAttachWindow: { window in
                appDelegate.registerMainWindowPresenter { [weak window] in
                    openWindow(id: PhononReaderApp.readerWindowID)
                    if let window {
                        if window.isMiniaturized {
                            window.deminiaturize(nil)
                        }
                        window.makeKeyAndOrderFront(nil)
                    }
                    NSApp.activate()
                }
            }
        )
    }
}
