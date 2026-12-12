import SwiftUI

/// Native macOS menu bar commands preserving all documented Phonon Reader shortcuts and actions
/// from `README.md` and `desktop/main_window.cpp` (`buildMenus()`).
///
/// Attach inside the `@main` `App` scene:
/// ```swift
/// WindowGroup {
///     RootReaderView(...)
///         .readerWindowKeyboardShortcuts(controller: commandController)
/// }
/// .commands {
///     ReaderCommands(controller: commandController)
/// }
/// ```
public struct ReaderCommands: Commands {
    private let controller: ReaderCommandController

    public init(controller: ReaderCommandController) {
        self.controller = controller
    }

    public var body: some Commands {
        let state = controller.snapshot

        // MARK: - File Menu

        CommandGroup(replacing: .newItem) {
            Button("Open EPUB or PDF…") {
                controller.openDocument()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!state.canOpenDocument)

            Button(state.exportSectionWAVTitle) {
                controller.exportSectionWAV()
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!state.canExportSectionWAV)
        }

        // MARK: - Playback Menu

        CommandMenu("Playback") {
            Button(state.playPauseTitle) {
                controller.dispatchTogglePlayPause()
            }
            .disabled(!state.canPlayPause)

            Button("Read from Start") {
                controller.dispatchReadFromStart()
            }
            .disabled(!state.canReadFromStart)

            Button("Read Selection") {
                controller.dispatchReadSelection()
            }
            .disabled(!state.canReadSelection)

            Button("Stop") {
                controller.dispatchStopPlayback()
            }
            .disabled(!state.canStop)

            Divider()

            Button(state.speechSettingsTitle) {
                controller.openSpeechSettings()
            }
            .disabled(!state.canOpenSpeechSettings)

            Divider()

            Button("Previous Sentence") {
                controller.dispatchPreviousSentence()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!state.canPreviousSentence)

            Button("Next Sentence") {
                controller.dispatchNextSentence()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!state.canNextSentence)

            Button("Previous Chapter or Page") {
                controller.dispatchPreviousSection()
            }
            .keyboardShortcut(.leftArrow, modifiers: .option)
            .disabled(!state.canPreviousSection)

            Button("Next Chapter or Page") {
                controller.dispatchNextSection()
            }
            .keyboardShortcut(.rightArrow, modifiers: .option)
            .disabled(!state.canNextSection)
        }

        // MARK: - View Menu

        CommandGroup(before: .toolbar) {
            Button("Bookmark Passage") {
                controller.dispatchBookmarkCurrentPassage()
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(!state.canBookmarkPassage)

            Divider()

            Button("Run Offline OCR") {
                controller.dispatchRunOfflineOCR()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!state.canRunOCR)

            Toggle("Automatically OCR Scanned PDFs", isOn: controller.autoOCRScannedPDFBinding)
                .disabled(!state.canToggleAutoOCRScannedPDF)

            Divider()

            Button("Increase Text Size") {
                controller.dispatchIncreaseFontSize()
            }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(!state.canIncreaseFontSize)

            Button("Decrease Text Size") {
                controller.dispatchDecreaseFontSize()
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(!state.canDecreaseFontSize)
        }
    }
}
