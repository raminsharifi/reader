import Foundation

/// Stable accessibility identifiers for the unified macOS application shell (`ReaderShellUI`).
public enum ShellAccessibilityID {
    public static let windowRoot = "reader.shell.window.root"
    public static let detailColumn = "reader.shell.detail.column"
    public static let headerBar = "reader.shell.header.bar"
    public static let headerTitle = "reader.shell.header.title"
    public static let headerSubtitle = "reader.shell.header.subtitle"
    public static let sidebarToggleButton = "reader.shell.header.sidebarToggle"
    public static let queueToggleButton = "reader.shell.header.queueToggle"
    public static let openDocumentButton = "reader.shell.header.openDocument"
    public static let statusBannerStack = "reader.shell.banners.stack"
    public static let intakeErrorBanner = "reader.shell.banners.intakeError"
    public static let intakeErrorDismissButton = "reader.shell.banners.intakeError.dismiss"
    public static let workerErrorBanner = "reader.shell.banners.workerError"
    public static let workerRetryButton = "reader.shell.banners.workerError.retry"
    public static let queueInspector = "reader.shell.queue.inspector"
    public static let dropOverlay = "reader.shell.drop.overlay"
}
