import Foundation
import ReaderControlsUI

/// Canonical accessibility identifiers for live-bound transport and appearance views,
/// preserving the underlying `ReaderControlsUI` root identifiers without clobbering them.
public enum ReaderTransportAccessibilityID {
    /// Root identifier of ``ReaderTransportBarView`` (matches ``ControlsAccessibilityID/transportBarRoot``).
    public static let transportBarRoot = ControlsAccessibilityID.transportBarRoot
    /// Root identifier of ``ReaderAppearanceHeaderView`` (matches ``ControlsAccessibilityID/appearanceRoot``).
    public static let appearanceHeaderRoot = ControlsAccessibilityID.appearanceRoot
}
