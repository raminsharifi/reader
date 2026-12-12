import ReaderControlsUI
import ReaderCore
import ReaderState
import SwiftUI

/// Live-bound macOS playback transport bar connecting ``PlaybackTransportBar`` to ``AppModel``
/// through ``ReaderTransportController`` with zero business logic in the SwiftUI view body.
public struct ReaderTransportBarView: View {
    private struct OwnedConfiguration {
        let appModel: AppModel
        let liveRatePreview: (@Sendable (Double) async -> Void)?
        let onOpenSpeechSettings: @MainActor @Sendable () -> Void
    }

    private let externalController: ReaderTransportController?
    private let ownedConfig: OwnedConfiguration?
    private let layoutMode: ControlsLayoutMode
    @State private var ownedController: ReaderTransportController?

    /// Creates a transport bar driven by a shell-owned ``ReaderTransportController``.
    public init(
        controller: ReaderTransportController,
        layoutMode: ControlsLayoutMode = .adaptive
    ) {
        self.externalController = controller
        self.ownedConfig = nil
        self.layoutMode = layoutMode
        self._ownedController = State(initialValue: nil)
    }

    /// Creates a transport bar that lazily owns and synchronizes its ``ReaderTransportController``
    /// across parent view updates without allocating throwaway controllers inside `View.init`.
    public init(
        appModel: AppModel,
        layoutMode: ControlsLayoutMode = .adaptive,
        liveRatePreview: (@Sendable (Double) async -> Void)? = nil,
        onOpenSpeechSettings: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.externalController = nil
        self.ownedConfig = OwnedConfiguration(
            appModel: appModel,
            liveRatePreview: liveRatePreview,
            onOpenSpeechSettings: onOpenSpeechSettings
        )
        self.layoutMode = layoutMode
        self._ownedController = State(initialValue: nil)
    }

    public var body: some View {
        if let externalController {
            PlaybackTransportBar(
                state: externalController.snapshot,
                actions: externalController.makeActions(),
                layoutMode: layoutMode
            )
            .onAppear {
                externalController.reconcileAvailability()
            }
            .onChange(of: externalController.canAdjustAudioControls) { _, _ in
                externalController.reconcileAvailability()
            }
        } else if let config = ownedConfig {
            let matchingOwned = synchronizedOwnedController(for: config)
            let snapshot = matchingOwned?.snapshot
                ?? ReaderTransportProjection.transportSnapshot(for: config.appModel)
            let actions = matchingOwned?.makeActions() ?? makeFallbackActions(for: config)
            let audioAvailable = matchingOwned?.canAdjustAudioControls
                ?? ReaderTransportProjection.canAdjustAudioControls(for: config.appModel)

            PlaybackTransportBar(
                state: snapshot,
                actions: actions,
                layoutMode: layoutMode
            )
            .onAppear {
                syncOwnedController(for: config)
            }
            .onChange(of: ObjectIdentifier(config.appModel)) { _, _ in
                syncOwnedController(for: config)
            }
            .onChange(of: audioAvailable) { _, _ in
                ownedController?.reconcileAvailability()
            }
        }
    }

    /// Keeps `@ObservationIgnored` closure inputs synchronized with the latest parent view render
    /// without mutating `@State` or observed properties during `body` evaluation.
    private func synchronizedOwnedController(
        for config: OwnedConfiguration
    ) -> ReaderTransportController? {
        guard let owned = ownedController, owned.appModel === config.appModel else {
            return nil
        }
        owned.liveRatePreview = config.liveRatePreview
        owned.onOpenSpeechSettings = config.onOpenSpeechSettings
        return owned
    }

    @discardableResult
    private func ensureOwnedController(for config: OwnedConfiguration) -> ReaderTransportController {
        if let owned = ownedController, owned.appModel === config.appModel {
            owned.liveRatePreview = config.liveRatePreview
            owned.onOpenSpeechSettings = config.onOpenSpeechSettings
            return owned
        }
        ownedController?.cancelPendingTasks()
        let created = ReaderTransportController(
            appModel: config.appModel,
            liveRatePreview: config.liveRatePreview,
            onOpenSpeechSettings: config.onOpenSpeechSettings
        )
        ownedController = created
        return created
    }

    private func syncOwnedController(for config: OwnedConfiguration) {
        _ = ensureOwnedController(for: config)
    }

    private func makeFallbackActions(for config: OwnedConfiguration) -> PlaybackTransportActions {
        PlaybackTransportActions(
            onPlayPause: {
                ensureOwnedController(for: config).makeActions().onPlayPause()
            },
            onStop: {
                ensureOwnedController(for: config).makeActions().onStop()
            },
            onPreviousSentence: {
                ensureOwnedController(for: config).makeActions().onPreviousSentence()
            },
            onNextSentence: {
                ensureOwnedController(for: config).makeActions().onNextSentence()
            },
            onPreviousSection: {
                ensureOwnedController(for: config).makeActions().onPreviousSection()
            },
            onNextSection: {
                ensureOwnedController(for: config).makeActions().onNextSection()
            },
            onSpeedChange: { speed in
                ensureOwnedController(for: config).previewSpeed(speed)
            },
            onSpeedCommit: { speed in
                ensureOwnedController(for: config).commitSpeed(speed)
            },
            onVolumeChange: { volume in
                ensureOwnedController(for: config).previewVolume(volume)
            },
            onVolumeCommit: { volume in
                ensureOwnedController(for: config).commitVolume(volume)
            },
            onToggleMute: {
                ensureOwnedController(for: config).toggleMute()
            },
            onToggleAutoAdvance: { enabled in
                ensureOwnedController(for: config).makeActions().onToggleAutoAdvance(enabled)
            },
            onToggleQueueVisibility: { visible in
                ensureOwnedController(for: config).setQueuePanelVisible(visible)
            },
            onOpenVoiceSettings: {
                ensureOwnedController(for: config).openSpeechSettings()
            }
        )
    }
}
