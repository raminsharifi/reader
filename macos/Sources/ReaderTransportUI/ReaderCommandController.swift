import Foundation
import Observation
import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Shell-provided callbacks and optional capability/title overrides for ``ReaderCommandController``
/// and ``ReaderCommands``.
public struct ReaderCommandCallbacks: Sendable {
    /// Returns `true` while a shell cover (such as the startup launch intro) gates all reader commands.
    public let isReaderCovered: @MainActor @Sendable () -> Bool
    /// Invoked by `File -> Open EPUB or PDF…` (`⌘O`).
    public let onOpenDocument: @MainActor @Sendable () -> Void
    /// Invoked by `File -> Export Section WAV…` (`⌘E`).
    public let onExportSectionWAV: @MainActor @Sendable () -> Void
    /// Invoked by `Playback -> Speech Model and Backend…`.
    public let onOpenSpeechSettings: @MainActor @Sendable () -> Void
    /// Optional pull-based provider returning the currently selected text in the reading surface.
    /// When `nil`, ``ReaderCommandController/selectedText`` is used.
    public let selectedTextProvider: (@MainActor @Sendable () -> String)?
    /// Optional override for Export WAV command enablement (for example when a shell tracks
    /// a background export whose progress sheet can be re-presented).
    public let canExportSectionWAVOverride: (@MainActor @Sendable () -> Bool)?
    /// Optional override for Speech Model / Progress command enablement.
    public let canOpenSpeechSettingsOverride: (@MainActor @Sendable () -> Bool)?
    /// Optional dynamic title override for the Export WAV menu item.
    public let exportSectionWAVTitleOverride: (@MainActor @Sendable () -> String)?
    /// Optional dynamic title override for the Speech Model menu item.
    public let speechSettingsTitleOverride: (@MainActor @Sendable () -> String)?

    public static let none = ReaderCommandCallbacks()

    public init(
        isReaderCovered: @escaping @MainActor @Sendable () -> Bool = { false },
        onOpenDocument: @escaping @MainActor @Sendable () -> Void = {},
        onExportSectionWAV: @escaping @MainActor @Sendable () -> Void = {},
        onOpenSpeechSettings: @escaping @MainActor @Sendable () -> Void = {},
        selectedTextProvider: (@MainActor @Sendable () -> String)? = nil,
        canExportSectionWAVOverride: (@MainActor @Sendable () -> Bool)? = nil,
        canOpenSpeechSettingsOverride: (@MainActor @Sendable () -> Bool)? = nil,
        exportSectionWAVTitleOverride: (@MainActor @Sendable () -> String)? = nil,
        speechSettingsTitleOverride: (@MainActor @Sendable () -> String)? = nil
    ) {
        self.isReaderCovered = isReaderCovered
        self.onOpenDocument = onOpenDocument
        self.onExportSectionWAV = onExportSectionWAV
        self.onOpenSpeechSettings = onOpenSpeechSettings
        self.selectedTextProvider = selectedTextProvider
        self.canExportSectionWAVOverride = canExportSectionWAVOverride
        self.canOpenSpeechSettingsOverride = canOpenSpeechSettingsOverride
        self.exportSectionWAVTitleOverride = exportSectionWAVTitleOverride
        self.speechSettingsTitleOverride = speechSettingsTitleOverride
    }
}

/// Immutable capability, title, and toggle snapshot for native macOS menu commands and window
/// keyboard shortcuts.
public struct ReaderCommandSnapshot: Hashable, Sendable {
    // MARK: - File Menu

    public let canOpenDocument: Bool
    public let canExportSectionWAV: Bool
    public let exportSectionWAVTitle: String

    // MARK: - Playback Menu

    public let canPlayPause: Bool
    public let playPauseTitle: String
    public let canReadFromStart: Bool
    public let canReadSelection: Bool
    public let canStop: Bool
    public let canOpenSpeechSettings: Bool
    public let speechSettingsTitle: String
    public let canPreviousSentence: Bool
    public let canNextSentence: Bool
    public let canPreviousSection: Bool
    public let canNextSection: Bool

    // MARK: - View Menu

    public let canBookmarkPassage: Bool
    public let canRunOCR: Bool
    public let autoOCRScannedPDF: Bool
    public let canToggleAutoOCRScannedPDF: Bool
    public let fontSize: Int
    public let canIncreaseFontSize: Bool
    public let canDecreaseFontSize: Bool

    public init(
        canOpenDocument: Bool,
        canExportSectionWAV: Bool,
        exportSectionWAVTitle: String,
        canPlayPause: Bool,
        playPauseTitle: String,
        canReadFromStart: Bool,
        canReadSelection: Bool,
        canStop: Bool,
        canOpenSpeechSettings: Bool,
        speechSettingsTitle: String,
        canPreviousSentence: Bool,
        canNextSentence: Bool,
        canPreviousSection: Bool,
        canNextSection: Bool,
        canBookmarkPassage: Bool,
        canRunOCR: Bool,
        autoOCRScannedPDF: Bool,
        canToggleAutoOCRScannedPDF: Bool,
        fontSize: Int,
        canIncreaseFontSize: Bool,
        canDecreaseFontSize: Bool
    ) {
        self.canOpenDocument = canOpenDocument
        self.canExportSectionWAV = canExportSectionWAV
        self.exportSectionWAVTitle = exportSectionWAVTitle
        self.canPlayPause = canPlayPause
        self.playPauseTitle = playPauseTitle
        self.canReadFromStart = canReadFromStart
        self.canReadSelection = canReadSelection
        self.canStop = canStop
        self.canOpenSpeechSettings = canOpenSpeechSettings
        self.speechSettingsTitle = speechSettingsTitle
        self.canPreviousSentence = canPreviousSentence
        self.canNextSentence = canNextSentence
        self.canPreviousSection = canPreviousSection
        self.canNextSection = canNextSection
        self.canBookmarkPassage = canBookmarkPassage
        self.canRunOCR = canRunOCR
        self.autoOCRScannedPDF = autoOCRScannedPDF
        self.canToggleAutoOCRScannedPDF = canToggleAutoOCRScannedPDF
        self.fontSize = fontSize
        self.canIncreaseFontSize = canIncreaseFontSize
        self.canDecreaseFontSize = canDecreaseFontSize
    }
}

/// `@MainActor` `@Observable` command state and dispatch controller driving ``ReaderCommands``
/// and ``View/readerWindowKeyboardShortcuts(controller:)``.
@MainActor
@Observable
public final class ReaderCommandController {
    private enum TaskKey {
        static let playback = "command.playback"
        static let navigation = "command.navigation"
        static let bookmark = "command.bookmark"
        static let ocr = "command.ocr"
        static let autoOCR = "command.autoOCR"
        static let fontSize = "command.fontSize"
    }

    public let appModel: AppModel

    /// Observable shell callbacks and capability/title overrides. Mutating directly or via
    /// ``setCallbacks(_:)`` invalidates SwiftUI `Commands` observing ``snapshot``.
    public var callbacks: ReaderCommandCallbacks

    /// Current workspace text selection pushed by the reading surface when no pull-based
    /// ``ReaderCommandCallbacks/selectedTextProvider`` is supplied.
    public private(set) var selectedText: String = ""

    /// Observable revision bumped when selection changes or ``invalidateSelection()`` is called,
    /// guaranteeing SwiftUI `Commands` refresh even when using pull-based `selectedTextProvider`.
    public private(set) var selectionRevision: UInt64 = 0

    /// Observable revision bumped whenever ``setCallbacks(_:)`` updates command callbacks/overrides.
    public private(set) var callbacksRevision: UInt64 = 0

    @ObservationIgnored private let tasks = TransportTaskRegistry()

    public init(
        appModel: AppModel,
        callbacks: ReaderCommandCallbacks = .none
    ) {
        self.appModel = appModel
        self.callbacks = callbacks
    }

    deinit {
        tasks.cancelAll()
    }

    internal var activeTaskCountForTesting: Int {
        tasks.activeTaskCount()
    }

    /// Replaces command callbacks and bumps ``callbacksRevision`` so SwiftUI `Commands` refresh.
    public func setCallbacks(_ callbacks: ReaderCommandCallbacks) {
        self.callbacks = callbacks
        callbacksRevision &+= 1
    }

    /// Updates the cached reader selection string used by `Playback -> Read Selection` and
    /// notifies observers.
    public func updateSelectedText(_ text: String) {
        selectedText = text
        selectionRevision &+= 1
    }

    /// Notifies SwiftUI `Commands` observers that pull-based ``ReaderCommandCallbacks/selectedTextProvider``
    /// output has changed.
    public func invalidateSelection() {
        selectionRevision &+= 1
    }

    /// Resolves the active reader selection text from the pull provider (if configured) or ``selectedText``,
    /// always registering `@Observable` dependencies on this controller.
    public var effectiveSelectedText: String {
        _ = selectionRevision
        _ = callbacksRevision
        let fallbackSelection = selectedText
        let currentCallbacks = callbacks
        return currentCallbacks.selectedTextProvider?() ?? fallbackSelection
    }

    /// Pure immutable snapshot of all menu item enablement flags, titles, and checked states.
    public var snapshot: ReaderCommandSnapshot {
        _ = callbacksRevision
        let currentCallbacks = callbacks
        let trimmedSelection = effectiveSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fontSize = appModel.preferences.fontSize
        let uncovered = !currentCallbacks.isReaderCovered()
        let isInteractive = uncovered && appModel.isWorkerReady && !appModel.isShutDown
        let canExport = currentCallbacks.canExportSectionWAVOverride?() ?? appModel.canExportSection
        let exportTitle = currentCallbacks.exportSectionWAVTitleOverride?() ?? "Export Section WAV…"

        // Match `ReaderSpeechUI.SpeechShellCapabilities`: keep Speech Model command enabled
        // while configuring so the user can reopen the progress sheet during model installation.
        let defaultCanOpenSpeechSettings = isInteractive
        let canOpenSpeechSettings = currentCallbacks.canOpenSpeechSettingsOverride?()
            ?? defaultCanOpenSpeechSettings
        let defaultSpeechTitle = appModel.speechSettings.isConfiguring
            ? "Speech Model Progress…"
            : "Speech Model and Backend…"
        let speechTitle = currentCallbacks.speechSettingsTitleOverride?() ?? defaultSpeechTitle

        // Match `desktop/main_window.cpp:1271-1280`, `AppModel.addBookmark`, and
        // `ReaderSidebarShellIntegration`: allow bookmarking any valid current section even when
        // it has zero chunks (e.g., an un-OCR'd scanned PDF page or figure plate), while guarding
        // against concurrent bookmark mutations.
        let hasValidCurrentSection = appModel.document.activeDocument?.section(
            at: appModel.document.position.sectionIndex
        ) != nil
        let canBookmarkPassage = isInteractive
            && !appModel.document.isOpening
            && hasValidCurrentSection
            && !appModel.library.isMutatingBookmarks

        return ReaderCommandSnapshot(
            canOpenDocument: uncovered && appModel.canOpenDocument && !appModel.document.isOpening,
            canExportSectionWAV: uncovered && canExport,
            exportSectionWAVTitle: exportTitle,
            canPlayPause: uncovered && ReaderTransportProjection.canPlayPause(for: appModel),
            playPauseTitle: "Play or Pause",
            canReadFromStart: uncovered && appModel.canPlay && !appModel.document.currentChunks.isEmpty,
            canReadSelection: uncovered && appModel.canPlay
                && !appModel.playback.isChunkingSelection
                && !trimmedSelection.isEmpty,
            canStop: uncovered && ReaderTransportProjection.canStop(for: appModel),
            canOpenSpeechSettings: uncovered && canOpenSpeechSettings,
            speechSettingsTitle: speechTitle,
            canPreviousSentence: uncovered && ReaderTransportProjection.canSkipPreviousSentence(for: appModel),
            canNextSentence: uncovered && ReaderTransportProjection.canSkipNextSentence(for: appModel),
            canPreviousSection: uncovered && ReaderTransportProjection.canSkipPreviousSection(for: appModel),
            canNextSection: uncovered && ReaderTransportProjection.canSkipNextSection(for: appModel),
            canBookmarkPassage: canBookmarkPassage,
            canRunOCR: uncovered && appModel.canRunOCR,
            autoOCRScannedPDF: appModel.preferences.autoOCRScannedPDF,
            canToggleAutoOCRScannedPDF: isInteractive,
            fontSize: fontSize,
            canIncreaseFontSize: isInteractive && ReaderTypography.canIncreaseFontSize(from: fontSize),
            canDecreaseFontSize: isInteractive && ReaderTypography.canDecreaseFontSize(from: fontSize)
        )
    }

    /// Two-way binding for the `View -> Automatically OCR Scanned PDFs` checkable menu toggle.
    public var autoOCRScannedPDFBinding: Binding<Bool> {
        Binding(
            get: { self.appModel.preferences.autoOCRScannedPDF },
            set: { newValue in
                self.dispatchAutoOCRScannedPDF(newValue)
            }
        )
    }

    // MARK: - File Commands

    public func openDocument() {
        guard snapshot.canOpenDocument else { return }
        callbacks.onOpenDocument()
    }

    public func exportSectionWAV() {
        guard snapshot.canExportSectionWAV else { return }
        callbacks.onExportSectionWAV()
    }

    // MARK: - Playback Commands

    public func togglePlayPause() async {
        guard snapshot.canPlayPause else { return }
        await appModel.playPause()
    }

    public func readFromStart() async {
        guard snapshot.canReadFromStart else { return }
        await appModel.readFrom(chunkIndex: 0)
    }

    public func readSelection() async {
        let captured = effectiveSelectedText
        await readSelection(captured)
    }

    public func readSelection(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !callbacks.isReaderCovered(), appModel.canPlay,
              !appModel.playback.isChunkingSelection,
              !trimmed.isEmpty else {
            return
        }
        await appModel.readSelection(text)
    }

    public func stopPlayback() async {
        guard snapshot.canStop else { return }
        await appModel.stopPlayback()
    }

    public func openSpeechSettings() {
        guard snapshot.canOpenSpeechSettings else { return }
        callbacks.onOpenSpeechSettings()
    }

    public func previousSentence() async {
        guard snapshot.canPreviousSentence else { return }
        await appModel.shiftSentence(by: -1)
    }

    public func nextSentence() async {
        guard snapshot.canNextSentence else { return }
        await appModel.shiftSentence(by: 1)
    }

    public func previousSection() async {
        guard snapshot.canPreviousSection else { return }
        await appModel.shiftSection(by: -1)
    }

    public func nextSection() async {
        guard snapshot.canNextSection else { return }
        await appModel.shiftSection(by: 1)
    }

    // MARK: - View Commands

    public func bookmarkCurrentPassage() async {
        guard snapshot.canBookmarkPassage else { return }
        await appModel.addBookmark()
    }

    public func runOfflineOCR() async {
        guard snapshot.canRunOCR else { return }
        await appModel.runOCR()
    }

    /// Persists `auto_ocr_scanned_pdf` and, when enabled on a scanned PDF page with `needsOCR`,
    /// immediately triggers offline OCR matching `desktop/main_window.cpp:709-713`.
    public func setAutoOCRScannedPDF(_ enabled: Bool) async {
        guard snapshot.canToggleAutoOCRScannedPDF else { return }
        await appModel.setAutoOCRScannedPDF(enabled)
    }

    public func increaseFontSize() async {
        guard snapshot.canIncreaseFontSize else { return }
        let nextSize = ReaderTypography.increasedFontSize(from: appModel.preferences.fontSize)
        await appModel.setFontSize(nextSize)
    }

    public func decreaseFontSize() async {
        guard snapshot.canDecreaseFontSize else { return }
        let nextSize = ReaderTypography.decreasedFontSize(from: appModel.preferences.fontSize)
        await appModel.setFontSize(nextSize)
    }

    // MARK: - Synchronous Dispatch Helpers for SwiftUI Menu Actions

    public func dispatchTogglePlayPause() {
        dispatch(forKey: TaskKey.playback) { await $0.togglePlayPause() }
    }

    public func dispatchReadFromStart() {
        dispatch(forKey: TaskKey.playback) { await $0.readFromStart() }
    }

    public func dispatchReadSelection() {
        let captured = effectiveSelectedText
        dispatch(forKey: TaskKey.playback) { await $0.readSelection(captured) }
    }

    public func dispatchStopPlayback() {
        dispatch(forKey: TaskKey.playback) { await $0.stopPlayback() }
    }

    public func dispatchPreviousSentence() {
        dispatch(forKey: TaskKey.navigation) { await $0.previousSentence() }
    }

    public func dispatchNextSentence() {
        dispatch(forKey: TaskKey.navigation) { await $0.nextSentence() }
    }

    public func dispatchPreviousSection() {
        dispatch(forKey: TaskKey.navigation) { await $0.previousSection() }
    }

    public func dispatchNextSection() {
        dispatch(forKey: TaskKey.navigation) { await $0.nextSection() }
    }

    public func dispatchBookmarkCurrentPassage() {
        dispatch(forKey: TaskKey.bookmark) { await $0.bookmarkCurrentPassage() }
    }

    public func dispatchRunOfflineOCR() {
        dispatch(forKey: TaskKey.ocr) { await $0.runOfflineOCR() }
    }

    public func dispatchAutoOCRScannedPDF(_ enabled: Bool) {
        dispatch(forKey: TaskKey.autoOCR) { await $0.setAutoOCRScannedPDF(enabled) }
    }

    public func dispatchIncreaseFontSize() {
        dispatch(forKey: TaskKey.fontSize) { await $0.increaseFontSize() }
    }

    public func dispatchDecreaseFontSize() {
        dispatch(forKey: TaskKey.fontSize) { await $0.decreaseFontSize() }
    }

    private func dispatch(
        forKey key: String,
        _ operation: @escaping @MainActor (ReaderCommandController) async -> Void
    ) {
        guard !callbacks.isReaderCovered() else { return }
        let token = tasks.allocateToken()
        let task = Task<Void, Never> { @MainActor [weak self] in
            defer { self?.tasks.clear(forKey: key, ifMatching: token) }
            guard let self else { return }
            await operation(self)
        }
        tasks.set(task, forKey: key, token: token)
    }
}
