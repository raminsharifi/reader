import Foundation
import Observation
import ReaderControlsUI
import ReaderCore
import ReaderState

/// Thread-safe task container allowing `@MainActor` controllers to track, prune, and cancel owned
/// tasks safely from `nonisolated deinit` under Swift 6 strict concurrency.
final class TransportTaskRegistry: @unchecked Sendable {
    private struct Entry {
        let token: UInt64
        let task: Task<Void, Never>
    }

    private let lock = NSLock()
    private var nextToken: UInt64 = 0
    private var entries: [String: Entry] = [:]

    func allocateToken() -> UInt64 {
        lock.lock()
        nextToken &+= 1
        let token = nextToken
        lock.unlock()
        return token
    }

    @discardableResult
    func set(_ task: Task<Void, Never>?, forKey key: String, token explicitToken: UInt64 = 0) -> UInt64 {
        let previous: Task<Void, Never>?
        let storedToken: UInt64
        lock.lock()
        previous = entries[key]?.task
        if let task {
            if explicitToken != 0 {
                storedToken = explicitToken
            } else {
                nextToken &+= 1
                storedToken = nextToken
            }
            entries[key] = Entry(token: storedToken, task: task)
        } else {
            storedToken = 0
            entries.removeValue(forKey: key)
        }
        lock.unlock()
        previous?.cancel()
        return storedToken
    }

    func clear(forKey key: String) {
        lock.lock()
        entries.removeValue(forKey: key)
        lock.unlock()
    }

    func clear(forKey key: String, ifMatching token: UInt64) {
        lock.lock()
        if entries[key]?.token == token {
            entries.removeValue(forKey: key)
        }
        lock.unlock()
    }

    func task(forKey key: String) -> Task<Void, Never>? {
        lock.lock()
        let task = entries[key]?.task
        lock.unlock()
        return task
    }

    func activeTaskCount() -> Int {
        lock.lock()
        let count = entries.count
        lock.unlock()
        return count
    }

    func cancelAll() {
        let active: [Task<Void, Never>]
        lock.lock()
        active = entries.values.map(\.task)
        entries.removeAll()
        lock.unlock()
        for task in active {
            task.cancel()
        }
    }
}

/// `@MainActor` `@Observable` controller binding ``PlaybackTransportBar`` to live ``AppModel`` state.
///
/// Responsibilities:
/// - Projects live `AppModel` state into immutable ``PlaybackTransportSnapshot`` values.
/// - Applies non-mutating live volume (`0%–100%`) and pitch-compensated speed (`0.50×–2.00×`)
///   previews during slider drags without mutating `AppModel.preferences` or flooding worker
///   persistence, committing preferences once on drag end, discrete preset selection, keyboard
///   adjustment, or mute toggle.
/// - Guards against stale end-of-drag commits if audio controls become unavailable mid-drag and
///   schedules tracked serialized live-audio reverts back to committed preferences.
/// - Tracks stateful mute/unmute volume restoration (observing external `AppModel` volume changes,
///   remembering last non-zero volume, falling back to `1.0` when initialized at `0`, and
///   handling rapid back-to-back mute toggles deterministically).
/// - Exposes voice selection, auto-advance toggle, and speech settings sheet presentation intents.
@MainActor
@Observable
public final class ReaderTransportController {
    private enum TaskKey {
        static let volume = "volume"
        static let speed = "speed"
        static let transport = "transport"
        static let autoAdvance = "autoAdvance"
    }

    // MARK: - Testing Diagnostics

    internal static var _allocationCountForTesting: Int = 0

    // MARK: - Public Properties

    public let appModel: AppModel

    /// Optional custom non-persisting live playback rate preview hook. When `nil`, live speed
    /// drags default to ``AppModel/previewPlaybackRate(_:)``.
    @ObservationIgnored public var liveRatePreview: (@Sendable (Double) async -> Void)?

    /// Callback invoked when the user activates the voice / `Model…` speech settings entry point.
    @ObservationIgnored public var onOpenSpeechSettings: @MainActor @Sendable () -> Void

    /// Live speed draft displayed while dragging the speed slider before commit.
    public private(set) var liveSpeedDraft: Double?

    /// Live volume draft displayed while dragging the volume slider or toggling mute before commit.
    public private(set) var liveVolumeDraft: Double?

    /// Last remembered non-zero volume used to restore volume when unmuting from `0`.
    public private(set) var rememberedPreMuteVolume: Double?

    // MARK: - Private Coordination

    @ObservationIgnored private let tasks = TransportTaskRegistry()

    @ObservationIgnored private var pendingVolumePreview: Double?
    @ObservationIgnored private var pendingVolumeCommit: Double?
    @ObservationIgnored private var pendingVolumeRevert: Double?
    @ObservationIgnored private var activeVolumeTarget: Double?
    @ObservationIgnored private var isVolumeLoopRunning: Bool = false
    @ObservationIgnored private var didSendLiveVolumePreview: Bool = false
    @ObservationIgnored private var lastObservedAppModelVolume: Double = ReaderPreferences.defaultVolume
    @ObservationIgnored private var isObservingExternalVolume: Bool = false

    @ObservationIgnored private var pendingSpeedPreview: Double?
    @ObservationIgnored private var pendingSpeedCommit: Double?
    @ObservationIgnored private var pendingSpeedRevert: Double?
    @ObservationIgnored private var isSpeedLoopRunning: Bool = false
    @ObservationIgnored private var lastSentLiveSpeedPreview: Double?

    // MARK: - Initialization & Teardown

    /// Creates a live transport controller bound to `appModel`.
    ///
    /// - Parameters:
    ///   - appModel: Root application state coordinator.
    ///   - liveRatePreview: Optional custom non-persisting live playback rate preview hook.
    ///     When `nil`, continuous speed slider drags default to ``AppModel/previewPlaybackRate(_:)``.
    ///   - onOpenSpeechSettings: Shell callback presenting the speech model/voice settings sheet.
    public init(
        appModel: AppModel,
        liveRatePreview: (@Sendable (Double) async -> Void)? = nil,
        onOpenSpeechSettings: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        Self._allocationCountForTesting &+= 1
        self.appModel = appModel
        self.liveRatePreview = liveRatePreview
        self.onOpenSpeechSettings = onOpenSpeechSettings

        let initialVolume = PlaybackControlFormatting.clampedVolume(appModel.preferences.volume)
        self.lastObservedAppModelVolume = initialVolume
        if initialVolume > PlaybackControlFormatting.muteEpsilon {
            self.rememberedPreMuteVolume = initialVolume
        }
        startObservingExternalVolume()
    }

    deinit {
        tasks.cancelAll()
    }

    // MARK: - Derived Presentation State

    /// Live immutable snapshot consumed directly by ``PlaybackTransportBar``.
    public var snapshot: PlaybackTransportSnapshot {
        ReaderTransportProjection.transportSnapshot(
            for: appModel,
            liveSpeedOverride: liveSpeedDraft,
            liveVolumeOverride: liveVolumeDraft
        )
    }

    /// Whether speed, volume, mute, and auto-advance controls are currently available.
    public var canAdjustAudioControls: Bool {
        ReaderTransportProjection.canAdjustAudioControls(for: appModel)
    }

    /// Whether narration volume is currently effectively muted (`<= muteEpsilon`).
    public var isMuted: Bool {
        let effectiveVolume = canAdjustAudioControls
            ? (liveVolumeDraft ?? appModel.preferences.volume)
            : appModel.preferences.volume
        return PlaybackControlFormatting.clampedVolume(effectiveVolume)
            <= PlaybackControlFormatting.muteEpsilon
    }

    /// The non-zero volume that will be restored if unmuting right now (falls back to `1.0`).
    public var resolvedUnmuteVolume: Double {
        if let rememberedPreMuteVolume, rememberedPreMuteVolume > PlaybackControlFormatting.muteEpsilon {
            return PlaybackControlFormatting.clampedVolume(rememberedPreMuteVolume)
        }
        return ReaderPreferences.defaultVolume
    }

    /// Preset voices exposed by the currently configured speech target.
    public var availableVoices: [String] {
        appModel.speechSettings.availableVoices
    }

    /// Active raw voice identifier for the current speech target.
    public var activeVoice: String {
        appModel.preferences.activeVoice
    }

    /// Formatted display name of ``activeVoice``.
    public var activeVoiceDisplayName: String {
        ReaderTransportProjection.displayVoiceName(for: appModel.preferences.activeVoice)
    }

    /// Whether the active speech target accepts arbitrary custom voice identifiers.
    public var supportsCustomVoice: Bool {
        appModel.speechSettings.supportsCustomVoice
    }

    /// Whether selecting a voice is currently enabled.
    public var canSelectVoice: Bool {
        appModel.isWorkerReady
            && !appModel.isShutDown
            && !appModel.speechSettings.isConfiguring
            && (supportsCustomVoice || availableVoices.count > 1)
    }

    internal var activeTaskCountForTesting: Int {
        tasks.activeTaskCount()
    }

    // MARK: - Actions Adapter for PlaybackTransportBar

    /// Builds ``PlaybackTransportActions`` wiring all transport bar controls to this controller.
    public func makeActions() -> PlaybackTransportActions {
        PlaybackTransportActions(
            onPlayPause: { [weak self] in
                guard let self else { return }
                self.dispatchTransport { await $0.playPause() }
            },
            onStop: { [weak self] in
                guard let self else { return }
                self.dispatchTransport { await $0.stopPlayback() }
            },
            onPreviousSentence: { [weak self] in
                guard let self else { return }
                self.dispatchTransport { await $0.previousSentence() }
            },
            onNextSentence: { [weak self] in
                guard let self else { return }
                self.dispatchTransport { await $0.nextSentence() }
            },
            onPreviousSection: { [weak self] in
                guard let self else { return }
                self.dispatchTransport { await $0.previousSection() }
            },
            onNextSection: { [weak self] in
                guard let self else { return }
                self.dispatchTransport { await $0.nextSection() }
            },
            onSpeedChange: { [weak self] speed in
                self?.previewSpeed(speed)
            },
            onSpeedCommit: { [weak self] speed in
                self?.commitSpeed(speed)
            },
            onVolumeChange: { [weak self] volume in
                self?.previewVolume(volume)
            },
            onVolumeCommit: { [weak self] volume in
                self?.commitVolume(volume)
            },
            onToggleMute: { [weak self] in
                self?.toggleMute()
            },
            onToggleAutoAdvance: { [weak self] enabled in
                guard let self else { return }
                self.dispatchTask(forKey: TaskKey.autoAdvance) { await $0.setAutoAdvanceSections(enabled) }
            },
            onToggleQueueVisibility: { [weak self] visible in
                self?.setQueuePanelVisible(visible)
            },
            onOpenVoiceSettings: { [weak self] in
                self?.openSpeechSettings()
            }
        )
    }

    // MARK: - Transport Intents

    public func playPause() async {
        guard ReaderTransportProjection.canPlayPause(for: appModel) else {
            return
        }
        await appModel.playPause()
    }

    public func stopPlayback() async {
        guard ReaderTransportProjection.canStop(for: appModel) else {
            return
        }
        await appModel.stopPlayback()
    }

    public func previousSentence() async {
        guard ReaderTransportProjection.canSkipPreviousSentence(for: appModel) else {
            return
        }
        await appModel.shiftSentence(by: -1)
    }

    public func nextSentence() async {
        guard ReaderTransportProjection.canSkipNextSentence(for: appModel) else {
            return
        }
        await appModel.shiftSentence(by: 1)
    }

    public func previousSection() async {
        guard ReaderTransportProjection.canSkipPreviousSection(for: appModel) else {
            return
        }
        await appModel.shiftSection(by: -1)
    }

    public func nextSection() async {
        guard ReaderTransportProjection.canSkipNextSection(for: appModel) else {
            return
        }
        await appModel.shiftSection(by: 1)
    }

    public func setAutoAdvanceSections(_ enabled: Bool) async {
        guard canAdjustAudioControls else {
            return
        }
        await appModel.setAutoAdvanceSections(enabled)
    }

    public func setQueuePanelVisible(_ visible: Bool) {
        guard ReaderTransportProjection.canToggleQueue(for: appModel) else {
            return
        }
        appModel.setQueuePanelVisible(visible)
    }

    public func selectVoice(_ voice: String) async {
        guard canSelectVoice else {
            return
        }
        await appModel.setVoice(voice)
    }

    public func openSpeechSettings() {
        guard appModel.canConfigureSpeech else {
            return
        }
        onOpenSpeechSettings()
    }

    // MARK: - Live Speed Drag & Commit

    /// Applies a continuous speed drag update without mutating preferences or flooding persistence.
    public func previewSpeed(_ rawSpeed: Double) {
        guard rawSpeed.isFinite else { return }
        guard canAdjustAudioControls else {
            discardInFlightSpeedDrag()
            return
        }
        let clamped = PlaybackControlFormatting.clampedSpeed(rawSpeed)
        liveSpeedDraft = clamped
        pendingSpeedRevert = nil
        pendingSpeedPreview = clamped
        startSpeedDrainLoopIfNeeded()
    }

    /// Commits a final speed value (end of drag, preset menu choice, or keyboard step).
    ///
    /// Ignores stale end-of-drag commits if audio controls became unavailable mid-drag, and
    /// reconciles both live preview targets and `AppModel` even on round-trips back to the initial speed.
    public func commitSpeed(_ rawSpeed: Double) {
        guard rawSpeed.isFinite else {
            discardInFlightSpeedDrag()
            return
        }
        guard canAdjustAudioControls else {
            discardInFlightSpeedDrag()
            return
        }
        let clamped = PlaybackControlFormatting.clampedSpeed(rawSpeed)
        liveSpeedDraft = clamped
        // Supersede any unstarted preview tick or revert so discrete presets/arrows only commit once.
        pendingSpeedPreview = nil
        pendingSpeedRevert = nil
        pendingSpeedCommit = clamped
        startSpeedDrainLoopIfNeeded()
    }

    /// Awaits completion of all queued live speed preview, commit, and revert tasks.
    public func waitForPendingSpeedUpdates() async {
        while let task = tasks.task(forKey: TaskKey.speed) {
            await task.value
            if !isSpeedLoopRunning
                && pendingSpeedPreview == nil
                && pendingSpeedCommit == nil
                && pendingSpeedRevert == nil {
                break
            }
        }
    }

    // MARK: - Live Volume Drag, Commit & Stateful Mute Restoration

    /// Applies a continuous volume drag update immediately to live playback without mutating
    /// `AppModel.preferences.volume` or enqueueing persistence.
    public func previewVolume(_ rawVolume: Double) {
        guard rawVolume.isFinite else { return }
        guard canAdjustAudioControls else {
            discardInFlightVolumeDrag()
            return
        }
        syncExternalVolumeIfNeeded()
        let clamped = PlaybackControlFormatting.clampedVolume(rawVolume)
        // Preserve the pre-drag non-zero volume so dragging smoothly down to 0% still restores
        // the user's prior listening level instead of a tiny intermediate drag tick.
        captureRememberedVolumeFromCurrentIfUnset()
        liveVolumeDraft = clamped
        pendingVolumeRevert = nil
        pendingVolumePreview = clamped
        startVolumeDrainLoopIfNeeded()
    }

    /// Commits a volume value to live playback and persists it once to worker preferences.
    ///
    /// Ignores stale end-of-drag commits if audio controls became unavailable mid-drag.
    public func commitVolume(_ rawVolume: Double) {
        guard rawVolume.isFinite else {
            discardInFlightVolumeDrag()
            return
        }
        guard canAdjustAudioControls else {
            discardInFlightVolumeDrag()
            return
        }
        syncExternalVolumeIfNeeded()
        let clamped = PlaybackControlFormatting.clampedVolume(rawVolume)
        if clamped > PlaybackControlFormatting.muteEpsilon {
            rememberedPreMuteVolume = clamped
        } else {
            captureRememberedVolumeFromCurrentIfUnset()
        }
        liveVolumeDraft = clamped
        // Supersede any unstarted preview tick or revert so release commits once.
        pendingVolumePreview = nil
        pendingVolumeRevert = nil
        pendingVolumeCommit = clamped
        startVolumeDrainLoopIfNeeded()
    }

    /// Toggles mute state with stateful pre-mute volume restoration:
    /// - When unmuted (`volume > 0`), remembers current volume and sets volume to `0` (persisted).
    /// - When muted (`volume == 0`), restores remembered non-zero volume, falling back to `1.0`.
    /// - Tracks pending target volume synchronously so rapid back-to-back toggles deterministically
    ///   invert (`mute -> unmute -> mute`) before the async queue drains.
    public func toggleMute() {
        guard canAdjustAudioControls else {
            return
        }
        syncExternalVolumeIfNeeded()
        let currentVolume = effectiveVolumeTargetForMuteToggle()
        if currentVolume > PlaybackControlFormatting.muteEpsilon {
            rememberedPreMuteVolume = currentVolume
            liveVolumeDraft = 0.0
            pendingVolumePreview = nil
            pendingVolumeRevert = nil
            pendingVolumeCommit = 0.0
            startVolumeDrainLoopIfNeeded()
        } else {
            let restored = resolvedUnmuteVolume
            rememberedPreMuteVolume = restored
            liveVolumeDraft = restored
            pendingVolumePreview = nil
            pendingVolumeRevert = nil
            pendingVolumeCommit = restored
            startVolumeDrainLoopIfNeeded()
        }
    }

    /// Awaits completion of all queued live volume preview, commit, revert, and mute tasks.
    public func waitForPendingVolumeUpdates() async {
        while let task = tasks.task(forKey: TaskKey.volume) {
            await task.value
            if !isVolumeLoopRunning
                && pendingVolumePreview == nil
                && pendingVolumeCommit == nil
                && pendingVolumeRevert == nil {
                break
            }
        }
    }

    /// Clears stale drafts and schedules tracked serialized live-audio reverts when controls
    /// become unavailable mid-drag.
    public func reconcileAvailability() {
        if !canAdjustAudioControls {
            discardInFlightSpeedDrag()
            discardInFlightVolumeDrag()
        }
    }

    /// Cancels all in-flight asynchronous tasks owned by this controller.
    public func cancelPendingTasks() {
        pendingVolumePreview = nil
        pendingVolumeCommit = nil
        pendingVolumeRevert = nil
        activeVolumeTarget = nil
        didSendLiveVolumePreview = false
        liveVolumeDraft = nil

        pendingSpeedPreview = nil
        pendingSpeedCommit = nil
        pendingSpeedRevert = nil
        lastSentLiveSpeedPreview = nil
        liveSpeedDraft = nil

        isVolumeLoopRunning = false
        isSpeedLoopRunning = false
        tasks.cancelAll()
    }

    // MARK: - External Volume Observation

    private func startObservingExternalVolume() {
        guard !isObservingExternalVolume else { return }
        isObservingExternalVolume = true
        registerVolumeObservation()
    }

    private func registerVolumeObservation() {
        guard isObservingExternalVolume else { return }
        let currentVolume = withObservationTracking {
            PlaybackControlFormatting.clampedVolume(appModel.preferences.volume)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleObservedExternalVolumeChange()
            }
        }
        applyObservedExternalVolume(currentVolume)
    }

    private func handleObservedExternalVolumeChange() {
        guard isObservingExternalVolume else { return }
        registerVolumeObservation()
    }

    private func syncExternalVolumeIfNeeded() {
        let currentVolume = PlaybackControlFormatting.clampedVolume(appModel.preferences.volume)
        applyObservedExternalVolume(currentVolume)
    }

    private func applyObservedExternalVolume(_ currentVolume: Double) {
        if abs(currentVolume - lastObservedAppModelVolume) > 0.0001 {
            lastObservedAppModelVolume = currentVolume
            if currentVolume > PlaybackControlFormatting.muteEpsilon {
                rememberedPreMuteVolume = currentVolume
            }
        }
    }

    private func captureRememberedVolumeFromCurrentIfUnset() {
        guard rememberedPreMuteVolume == nil else { return }
        let current = PlaybackControlFormatting.clampedVolume(appModel.preferences.volume)
        if current > PlaybackControlFormatting.muteEpsilon {
            rememberedPreMuteVolume = current
        }
    }

    private func effectiveVolumeTargetForMuteToggle() -> Double {
        if let pendingVolumeCommit {
            return PlaybackControlFormatting.clampedVolume(pendingVolumeCommit)
        }
        if let activeVolumeTarget {
            return PlaybackControlFormatting.clampedVolume(activeVolumeTarget)
        }
        if let liveVolumeDraft {
            return PlaybackControlFormatting.clampedVolume(liveVolumeDraft)
        }
        return PlaybackControlFormatting.clampedVolume(appModel.preferences.volume)
    }

    // MARK: - Private Serialized Runners

    private func startVolumeDrainLoopIfNeeded() {
        guard !isVolumeLoopRunning,
              pendingVolumeRevert != nil || pendingVolumeCommit != nil || pendingVolumePreview != nil else {
            return
        }
        isVolumeLoopRunning = true
        let token = tasks.allocateToken()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isVolumeLoopRunning = false
                self.activeVolumeTarget = nil
                self.tasks.clear(forKey: TaskKey.volume, ifMatching: token)
            }
            while self.pendingVolumeRevert != nil
                    || self.pendingVolumeCommit != nil
                    || self.pendingVolumePreview != nil {
                guard !Task.isCancelled else { break }
                if let revertValue = self.pendingVolumeRevert {
                    self.pendingVolumeRevert = nil
                    self.activeVolumeTarget = nil
                    guard !self.appModel.isShutDown else { break }
                    await self.appModel.previewPlaybackVolume(revertValue)
                } else if let commitValue = self.pendingVolumeCommit {
                    self.pendingVolumeCommit = nil
                    self.pendingVolumePreview = nil
                    guard self.canAdjustAudioControls else {
                        self.discardInFlightVolumeDrag()
                        continue
                    }
                    self.didSendLiveVolumePreview = false
                    self.activeVolumeTarget = commitValue
                    await self.appModel.setVolume(commitValue, persist: true)
                    self.lastObservedAppModelVolume = PlaybackControlFormatting.clampedVolume(
                        self.appModel.preferences.volume
                    )
                    if self.pendingVolumeCommit == nil
                        && self.pendingVolumePreview == nil
                        && self.pendingVolumeRevert == nil {
                        self.activeVolumeTarget = nil
                        self.liveVolumeDraft = nil
                    }
                } else if let previewValue = self.pendingVolumePreview {
                    self.pendingVolumePreview = nil
                    guard self.canAdjustAudioControls else {
                        self.discardInFlightVolumeDrag()
                        continue
                    }
                    self.didSendLiveVolumePreview = true
                    await self.appModel.previewPlaybackVolume(previewValue)
                }
            }
        }
        tasks.set(task, forKey: TaskKey.volume, token: token)
    }

    private func startSpeedDrainLoopIfNeeded() {
        guard !isSpeedLoopRunning,
              pendingSpeedRevert != nil || pendingSpeedCommit != nil || pendingSpeedPreview != nil else {
            return
        }
        isSpeedLoopRunning = true
        let token = tasks.allocateToken()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isSpeedLoopRunning = false
                self.tasks.clear(forKey: TaskKey.speed, ifMatching: token)
            }
            while self.pendingSpeedRevert != nil
                    || self.pendingSpeedCommit != nil
                    || self.pendingSpeedPreview != nil {
                guard !Task.isCancelled else { break }
                if let revertValue = self.pendingSpeedRevert {
                    self.pendingSpeedRevert = nil
                    guard !self.appModel.isShutDown, self.appModel.playback.supportsLiveRate else {
                        continue
                    }
                    if let customPreview = self.liveRatePreview {
                        await customPreview(revertValue)
                    } else {
                        await self.appModel.previewPlaybackRate(revertValue)
                    }
                } else if let commitValue = self.pendingSpeedCommit {
                    self.pendingSpeedCommit = nil
                    self.pendingSpeedPreview = nil
                    guard self.canAdjustAudioControls else {
                        self.discardInFlightSpeedDrag()
                        continue
                    }
                    let sentPreview = self.lastSentLiveSpeedPreview
                    self.lastSentLiveSpeedPreview = nil
                    if let sentPreview,
                       let customPreview = self.liveRatePreview,
                       self.appModel.playback.supportsLiveRate,
                       abs(sentPreview - commitValue) > 0.0001 {
                        await customPreview(commitValue)
                    }
                    await self.appModel.setSpeed(commitValue)
                    if self.pendingSpeedCommit == nil
                        && self.pendingSpeedPreview == nil
                        && self.pendingSpeedRevert == nil {
                        self.liveSpeedDraft = nil
                    }
                } else if let previewValue = self.pendingSpeedPreview {
                    self.pendingSpeedPreview = nil
                    guard self.canAdjustAudioControls else {
                        self.discardInFlightSpeedDrag()
                        continue
                    }
                    if self.appModel.playback.supportsLiveRate {
                        self.lastSentLiveSpeedPreview = previewValue
                        if let customPreview = self.liveRatePreview {
                            await customPreview(previewValue)
                        } else {
                            await self.appModel.previewPlaybackRate(previewValue)
                        }
                    }
                }
            }
        }
        tasks.set(task, forKey: TaskKey.speed, token: token)
    }

    private func discardInFlightSpeedDrag() {
        let shouldRevertLivePreview = lastSentLiveSpeedPreview != nil
        lastSentLiveSpeedPreview = nil
        liveSpeedDraft = nil
        pendingSpeedPreview = nil
        pendingSpeedCommit = nil
        if shouldRevertLivePreview,
           !appModel.isShutDown,
           appModel.playback.supportsLiveRate {
            pendingSpeedRevert = appModel.preferences.speed
            startSpeedDrainLoopIfNeeded()
        }
    }

    private func discardInFlightVolumeDrag() {
        let shouldRevertLivePreview = didSendLiveVolumePreview
        didSendLiveVolumePreview = false
        liveVolumeDraft = nil
        pendingVolumePreview = nil
        pendingVolumeCommit = nil
        activeVolumeTarget = nil
        if shouldRevertLivePreview, !appModel.isShutDown {
            pendingVolumeRevert = appModel.preferences.volume
            startVolumeDrainLoopIfNeeded()
        }
    }

    private func dispatchTransport(_ operation: @escaping @MainActor (ReaderTransportController) async -> Void) {
        dispatchTask(forKey: TaskKey.transport, operation)
    }

    private func dispatchTask(
        forKey key: String,
        _ operation: @escaping @MainActor (ReaderTransportController) async -> Void
    ) {
        let token = tasks.allocateToken()
        let task = Task<Void, Never> { @MainActor [weak self] in
            defer { self?.tasks.clear(forKey: key, ifMatching: token) }
            guard let self else { return }
            await operation(self)
        }
        tasks.set(task, forKey: key, token: token)
    }
}
