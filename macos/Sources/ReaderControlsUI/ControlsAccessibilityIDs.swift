import Foundation
import ReaderCore

/// Stable, deterministic accessibility identifiers for playback transport and reading appearance controls.
public enum ControlsAccessibilityID {
    // MARK: - Playback Transport Bar

    public static let transportBarRoot = "reader.controls.transport"
    public static let progressBar = "reader.controls.transport.progress"
    public static let previousSectionButton = "reader.controls.transport.previousSection"
    public static let previousSentenceButton = "reader.controls.transport.previousSentence"
    public static let playPauseButton = "reader.controls.transport.playPause"
    public static let stopButton = "reader.controls.transport.stop"
    public static let nextSentenceButton = "reader.controls.transport.nextSentence"
    public static let nextSectionButton = "reader.controls.transport.nextSection"

    public static let statusLabel = "reader.controls.transport.status"
    public static let positionLabel = "reader.controls.transport.position"
    public static let selectionIndicator = "reader.controls.transport.selection"
    public static let bufferingIndicator = "reader.controls.transport.buffering"

    public static let speedControl = "reader.controls.transport.speed"
    public static let speedSlider = "reader.controls.transport.speed.slider"
    public static let speedValueLabel = "reader.controls.transport.speed.value"
    public static let speedDecreaseButton = "reader.controls.transport.speed.decrease"
    public static let speedIncreaseButton = "reader.controls.transport.speed.increase"

    public static let volumeControl = "reader.controls.transport.volume"
    public static let muteButton = "reader.controls.transport.volume.mute"
    public static let volumeSlider = "reader.controls.transport.volume.slider"
    public static let volumeValueLabel = "reader.controls.transport.volume.value"

    public static let autoAdvanceToggle = "reader.controls.transport.autoAdvance"
    public static let queueVisibilityToggle = "reader.controls.transport.queueToggle"
    public static let voiceSettingsButton = "reader.controls.transport.voiceSettings"

    // MARK: - Reading Appearance Controls

    public static let appearanceRoot = "reader.controls.appearance"
    public static let themeSelector = "reader.controls.appearance.theme"
    public static let themeMenuButton = "reader.controls.appearance.theme.menu"
    public static let paletteStudioButton = "reader.controls.appearance.theme.studio"
    public static let paletteStudioPopover = "reader.controls.appearance.theme.studio.popover"

    public static func themeOption(_ theme: ReaderTheme) -> String {
        "reader.controls.appearance.theme.\(theme.rawValue)"
    }

    public static func paletteStudioCard(_ theme: ReaderTheme) -> String {
        "reader.controls.appearance.theme.studio.\(theme.rawValue)"
    }

    public static let typographyStepper = "reader.controls.appearance.typography"
    public static let decreaseFontSizeButton = "reader.controls.appearance.typography.decrease"
    public static let fontSizeValueLabel = "reader.controls.appearance.typography.value"
    public static let increaseFontSizeButton = "reader.controls.appearance.typography.increase"
}
