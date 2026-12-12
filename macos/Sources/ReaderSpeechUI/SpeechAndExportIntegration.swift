import Foundation
import ReaderCore
import ReaderState
import SwiftUI

// MARK: - Shell Command Capabilities

/// Read-only command capability and label helper for the app shell's global macOS menu bar
/// (`File -> Export Section WAV… ⌘E`, `Playback -> Speech Model and Backend…`).
///
/// Keeps command ownership in the app shell while exposing single-source-of-truth enablement
/// and truthful dynamic titles bound to ``AppModel`` and ``WAVExportFlowController``.
@MainActor
public struct SpeechShellCapabilities {
    public let appModel: AppModel
    public let exportController: WAVExportFlowController

    public init(
        appModel: AppModel,
        exportController: WAVExportFlowController
    ) {
        self.appModel = appModel
        self.exportController = exportController
    }

    /// Whether the shell's "Speech Model and Backend…" menu command should be enabled.
    public var canPresentSpeechSettings: Bool {
        appModel.isWorkerReady && !appModel.isShutDown
    }

    /// Title for the shell's Speech Model menu item.
    public var speechSettingsCommandTitle: String {
        appModel.speechSettings.isConfiguring
            ? "Speech Model Progress…"
            : "Speech Model and Backend…"
    }

    /// Whether the shell's Export WAV menu command should be enabled.
    ///
    /// Remains enabled when an export is running in the background so `⌘E` reopens progress
    /// instead of looking broken or starting a conflicting write.
    public var canTriggerExportCommand: Bool {
        if appModel.export.isProgressDismissed {
            return true
        }
        return appModel.canExportSection && !exportController.hasPendingDestinationInteraction
    }

    /// Contextual title for the shell's Export WAV menu item.
    public var exportCommandTitle: String {
        if appModel.export.isProgressDismissed {
            return "Show WAV Export Progress…"
        }
        switch appModel.document.activeDocument?.format {
        case .pdf:
            return "Export Page WAV…"
        case .epub:
            return "Export Chapter WAV…"
        case nil:
            return "Export Section WAV…"
        }
    }

    /// Invokes the shell's Export WAV menu command safely without conflicting writes.
    public func performExportCommand(defaultDirectory: URL? = nil) async {
        await exportController.beginExport(using: appModel, defaultDirectory: defaultDirectory)
    }
}

// MARK: - SwiftUI Presentation View Modifiers

private struct SpeechSettingsSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let appModel: AppModel
    let onApplied: (@MainActor @Sendable () -> Void)?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                SpeechSettingsSheet(
                    appModel: appModel,
                    onApplied: onApplied,
                    onDismiss: {
                        isPresented = false
                    }
                )
            }
    }
}

private struct WAVExportPresentationModifier: ViewModifier {
    let appModel: AppModel
    let controller: WAVExportFlowController

    private var isProgressPresentedBinding: Binding<Bool> {
        Binding(
            get: { appModel.export.isProgressPresented },
            set: { presented in
                if presented {
                    appModel.presentExportProgress()
                } else {
                    appModel.dismissExportProgress()
                }
            }
        )
    }

    private var isOverwriteAlertPresentedBinding: Binding<Bool> {
        Binding(
            get: { controller.pendingOverwriteURL != nil },
            set: { presented in
                if !presented {
                    controller.cancelPendingOverwrite()
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: isProgressPresentedBinding) {
                WAVExportProgressSheet(
                    appModel: appModel,
                    controller: controller,
                    onDismiss: {
                        appModel.dismissExportProgress()
                    }
                )
            }
            .alert(
                overwriteAlertTitle,
                isPresented: isOverwriteAlertPresentedBinding,
                presenting: controller.pendingOverwriteURL
            ) { _ in
                Button("Replace", role: .destructive) {
                    // Consume the confirmed destination and preflight snapshot synchronously before
                    // SwiftUI sets the alert binding to false and cancels any unconsumed state.
                    if let confirmation = controller.consumePendingOverwriteForConfirmation() {
                        Task {
                            await controller.submitConfirmedOverwrite(confirmation, using: appModel)
                        }
                    }
                }
                .accessibilityIdentifier(SpeechAccessibilityID.exportOverwriteReplaceButton)

                Button("Cancel", role: .cancel) {
                    controller.cancelPendingOverwrite()
                }
                .accessibilityIdentifier(SpeechAccessibilityID.exportOverwriteCancelButton)
            } message: { url in
                Text("A file named \"\(url.lastPathComponent)\" already exists at \(url.deletingLastPathComponent().path). Exporting will overwrite it.")
            }
            .onAppear {
                controller.startObserving(appModel)
            }
            .onDisappear {
                controller.stopObserving()
            }
            .onChange(of: appModel.export.isExporting) { _, _ in
                controller.observeExportState(from: appModel)
            }
            .onChange(of: appModel.export.destinationPath) { _, _ in
                controller.observeExportState(from: appModel)
            }
            .onChange(of: appModel.export.error) { _, _ in
                controller.observeExportState(from: appModel)
            }
            .onChange(of: appModel.export.lastExportedPath) { _, _ in
                controller.observeExportState(from: appModel)
            }
    }

    private var overwriteAlertTitle: String {
        if let filename = controller.pendingOverwriteURL?.lastPathComponent {
            return "Replace \"\(filename)\"?"
        }
        return "Replace Existing File?"
    }
}

public extension View {
    /// Attaches ``SpeechSettingsSheet`` using a shell-owned presentation binding.
    func speechSettingsSheet(
        isPresented: Binding<Bool>,
        appModel: AppModel,
        onApplied: (@MainActor @Sendable () -> Void)? = nil
    ) -> some View {
        modifier(
            SpeechSettingsSheetModifier(
                isPresented: isPresented,
                appModel: appModel,
                onApplied: onApplied
            )
        )
    }

    /// Attaches WAV export progress sheet presentation, overwrite confirmation alert, and
    /// idempotent export lifecycle observation for a shell-owned ``WAVExportFlowController``.
    func wavExportPresentation(
        appModel: AppModel,
        controller: WAVExportFlowController
    ) -> some View {
        modifier(
            WAVExportPresentationModifier(
                appModel: appModel,
                controller: controller
            )
        )
    }
}
