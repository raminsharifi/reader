import AppKit
import Foundation
import SwiftUI

/// Resolution returned by ``ReaderWindowKeyEventHandler`` for a focused window `.keyDown` event.
public enum ReaderKeyCommandAction: Hashable, Sendable {
    /// Toggles narration Play/Pause (`Space` outside editable text input).
    case togglePlayPause
    /// Stops active, paused, or preparing narration (`Escape`).
    case stopPlayback
    /// Increases reading font size via shifted `Cmd++` (complementing menu `Cmd+=`).
    case increaseFontSize
    /// Consumes the key event without triggering a new action (e.g., auto-repeated `Space`).
    case consumeWithoutAction
    /// Leaves the event unhandled so AppKit, SwiftUI controls, menus, or text inputs process it.
    case passThrough
}

/// Pure `@MainActor` decision engine for focused reader window keyboard shortcuts (`Space`,
/// `Escape`, and shifted `Cmd++`) matching `desktop/main_window.cpp` (`eventFilter()` and
/// `buildMenus()`).
@MainActor
public enum ReaderWindowKeyEventHandler {
    /// macOS virtual key code for the Space bar (`kVK_Space`).
    public static let spaceKeyCode: UInt16 = 49
    /// macOS virtual key code for the Escape key (`kVK_Escape`).
    public static let escapeKeyCode: UInt16 = 53

    private static let significantModifiersMask: NSEvent.ModifierFlags = [
        .command,
        .option,
        .control,
        .shift,
    ]

    /// Determines whether `responder` represents an editable text field, search input, field editor,
    /// or editable text view where `Space` must type text instead of toggling narration.
    ///
    /// Returns `false` for read-only `NSTextView` reading surfaces (`isEditable == false && !isFieldEditor`),
    /// buttons, sliders, and non-editable labels so `Space` toggles Play/Pause naturally.
    public static func isEditableTextInputResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }

        if let textView = responder as? NSTextView {
            return textView.isEditable || textView.isFieldEditor
        }
        if let text = responder as? NSText {
            return text.isEditable
        }
        if let textField = responder as? NSTextField {
            return textField.isEditable
        }
        if let view = responder as? NSView {
            var cursor = view.superview
            while let current = cursor {
                if let textView = current as? NSTextView, textView.isEditable || textView.isFieldEditor {
                    return true
                }
                if let textField = current as? NSTextField, textField.isEditable {
                    return true
                }
                cursor = current.superview
            }
        }
        return false
    }

    /// Returns `true` when `responder` or an ancestor in its responder/view chain conforms to
    /// `NSTextInputClient` and currently has active IME marked text composition.
    public static func hasActiveMarkedText(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        var visited: Set<ObjectIdentifier> = []

        var cursor: NSResponder? = responder
        while let current = cursor, visited.insert(ObjectIdentifier(current)).inserted {
            if let client = current as? NSTextInputClient, client.hasMarkedText() {
                return true
            }
            cursor = current.nextResponder
        }

        if let view = responder as? NSView {
            var superview = view.superview
            while let current = superview {
                if let client = current as? NSTextInputClient, client.hasMarkedText() {
                    return true
                }
                superview = current.superview
            }
        }
        return false
    }

    /// Returns `true` when an enclosing `NSScrollView` in `responder`'s view or responder chain
    /// currently displays an inline Find Bar (`isFindBarVisible == true`), ensuring `Escape`
    /// dismisses the Find Bar before stopping narration.
    public static func hasVisibleFindBar(in responder: NSResponder?) -> Bool {
        guard let responder else { return false }

        if let view = responder as? NSView {
            if let enclosing = view.enclosingScrollView, enclosing.isFindBarVisible {
                return true
            }
            var currentView: NSView? = view
            while let current = currentView {
                if let scrollView = current as? NSScrollView, scrollView.isFindBarVisible {
                    return true
                }
                currentView = current.superview
            }
        }

        var visited: Set<ObjectIdentifier> = []
        var cursor: NSResponder? = responder
        while let current = cursor, visited.insert(ObjectIdentifier(current)).inserted {
            if let scrollView = current as? NSScrollView, scrollView.isFindBarVisible {
                return true
            }
            cursor = current.nextResponder
        }
        return false
    }

    /// Evaluates raw key-down attributes against the current ``ReaderCommandSnapshot`` and focus state.
    public static func evaluateKeyEvent(
        keyCode: UInt16,
        characters: String?,
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags,
        isRepeat: Bool,
        isInTargetWindow: Bool,
        hasAttachedSheet: Bool,
        isSheetWindow: Bool = false,
        hasModalWindow: Bool = false,
        hasVisibleChildWindow: Bool = false,
        firstResponder: NSResponder?,
        snapshot: ReaderCommandSnapshot
    ) -> ReaderKeyCommandAction {
        guard isInTargetWindow,
              !hasAttachedSheet,
              !isSheetWindow,
              !hasModalWindow,
              !hasVisibleChildWindow else {
            return .passThrough
        }

        let significantModifiers = modifierFlags.intersection(significantModifiersMask)

        // 1. Bare Space -> Play/Pause when available and focus is NOT inside an editable text input
        // or active IME marked-text composition.
        let isSpace = keyCode == spaceKeyCode || charactersIgnoringModifiers == " "
        if isSpace {
            guard significantModifiers.isEmpty,
                  snapshot.canPlayPause,
                  !isEditableTextInputResponder(firstResponder),
                  !hasActiveMarkedText(firstResponder) else {
                return .passThrough
            }
            return isRepeat ? .consumeWithoutAction : .togglePlayPause
        }

        // 2. Bare Escape -> Stop when playback is active/paused/preparing; pass through untouched
        // when idle, during active IME composition, or when an inline Find Bar is visible so
        // native text fields, IME candidates, and the Find Bar handle Escape first.
        let isEscape = keyCode == escapeKeyCode || charactersIgnoringModifiers == "\u{1B}"
        if isEscape {
            guard significantModifiers.isEmpty,
                  snapshot.canStop,
                  !hasActiveMarkedText(firstResponder),
                  !hasVisibleFindBar(in: firstResponder) else {
                return .passThrough
            }
            return isRepeat ? .consumeWithoutAction : .stopPlayback
        }

        // 3. Shifted Cmd++ (and direct Cmd++ on layouts with dedicated '+') -> Increase Text Size.
        // Plain Cmd+= is left to the View menu's `.keyboardShortcut("=", modifiers: .command)`
        // to avoid double-triggering.
        let isShiftedCmdPlus = significantModifiers == [.command, .shift]
            && (characters == "+" || charactersIgnoringModifiers == "+" || charactersIgnoringModifiers == "=")
        let isDirectCmdPlus = significantModifiers == [.command]
            && charactersIgnoringModifiers == "+"
        if isShiftedCmdPlus || isDirectCmdPlus {
            guard snapshot.canIncreaseFontSize else {
                return .passThrough
            }
            return isRepeat ? .consumeWithoutAction : .increaseFontSize
        }

        return .passThrough
    }

    /// Returns `true` when `childWindow` is a visible transient popover, panel, or sheet child
    /// window that should receive `Space`/`Escape` before the host reader window, while excluding
    /// macOS full-screen auxiliary toolbar/chrome windows (such as `NSToolbarFullScreenWindow`).
    public static func isBlockingChildWindow(_ childWindow: NSWindow) -> Bool {
        guard childWindow.isVisible else {
            return false
        }
        let className = NSStringFromClass(type(of: childWindow))
        if className.contains("FullScreen")
            || className.contains("NSToolbar")
            || className.hasPrefix("_NSWindowTransformAnimation")
        {
            return false
        }
        return true
    }

    /// Evaluates a live AppKit `.keyDown` event directed at `hostWindow`.
    public static func evaluate(
        _ event: NSEvent,
        in hostWindow: NSWindow,
        snapshot: ReaderCommandSnapshot
    ) -> ReaderKeyCommandAction {
        guard event.type == .keyDown else {
            return .passThrough
        }
        let isTargetWindow = event.window === hostWindow
        let hasSheet = hostWindow.attachedSheet != nil
        let isSheetWindow = hostWindow.isSheet
        let hasModalWindow = NSApp?.modalWindow != nil
        let hasVisibleChildWindow = (hostWindow.childWindows ?? []).contains {
            isBlockingChildWindow($0)
        }
        return evaluateKeyEvent(
            keyCode: event.keyCode,
            characters: event.characters,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifierFlags: event.modifierFlags,
            isRepeat: event.isARepeat,
            isInTargetWindow: isTargetWindow,
            hasAttachedSheet: hasSheet,
            isSheetWindow: isSheetWindow,
            hasModalWindow: hasModalWindow,
            hasVisibleChildWindow: hasVisibleChildWindow,
            firstResponder: hostWindow.firstResponder,
            snapshot: snapshot
        )
    }
}

/// Thread-safe diagnostics counter for local event monitor installation/teardown verification.
internal final class LocalEventMonitorDiagnostics: @unchecked Sendable {
    static let shared = LocalEventMonitorDiagnostics()

    private let lock = NSLock()
    private var totalInstallCount: Int = 0
    private var activeCount: Int = 0

    func recordInstall() {
        lock.lock()
        totalInstallCount += 1
        activeCount += 1
        lock.unlock()
    }

    func recordRemove() {
        lock.lock()
        activeCount = max(0, activeCount - 1)
        lock.unlock()
    }

    func resetForTesting() {
        lock.lock()
        totalInstallCount = 0
        lock.unlock()
    }

    var installCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalInstallCount
    }

    var activeMonitorCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeCount
    }
}

/// Thread-safe holder ensuring a registered `NSEvent` local monitor is always removed once,
/// even from `nonisolated deinit` under Swift 6 strict concurrency.
private final class LocalEventMonitorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var monitor: Any?

    var isInstalled: Bool {
        lock.lock()
        let installed = monitor != nil
        lock.unlock()
        return installed
    }

    func replace(with newMonitor: Any?) {
        let previous: Any?
        let installedNew = newMonitor != nil
        lock.lock()
        previous = monitor
        monitor = newMonitor
        lock.unlock()

        if let previous {
            NSEvent.removeMonitor(previous)
            LocalEventMonitorDiagnostics.shared.recordRemove()
        }
        if installedNew {
            LocalEventMonitorDiagnostics.shared.recordInstall()
        }
    }

    func remove() {
        replace(with: nil)
    }

    deinit {
        remove()
    }
}

/// Zero-size `NSView` anchor installing a window-scoped `.keyDown` local event monitor for
/// `Space`, `Escape`, and shifted `Cmd++` parity.
internal final class ReaderWindowKeyboardAnchorView: NSView {
    weak var controller: ReaderCommandController?
    private weak var monitoredWindow: NSWindow?
    private let monitorBox = LocalEventMonitorBox()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let currentWindow = window {
            if monitoredWindow === currentWindow && monitorBox.isInstalled {
                return
            }
            monitoredWindow = currentWindow
            installMonitor()
        } else {
            monitoredWindow = nil
            monitorBox.remove()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            monitoredWindow = nil
            monitorBox.remove()
        }
    }

    private func installMonitor() {
        let token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Thread.isMainThread else {
                return event
            }
            let shouldConsume = MainActor.assumeIsolated { [weak self] () -> Bool in
                guard let self,
                      let hostWindow = self.window,
                      let controller = self.controller else {
                    return false
                }
                let action = ReaderWindowKeyEventHandler.evaluate(
                    event,
                    in: hostWindow,
                    snapshot: controller.snapshot
                )
                switch action {
                case .togglePlayPause:
                    controller.dispatchTogglePlayPause()
                    return true
                case .stopPlayback:
                    controller.dispatchStopPlayback()
                    return true
                case .increaseFontSize:
                    controller.dispatchIncreaseFontSize()
                    return true
                case .consumeWithoutAction:
                    return true
                case .passThrough:
                    return false
                }
            }
            return shouldConsume ? nil : event
        }
        monitorBox.replace(with: token)
    }
}

private struct ReaderWindowKeyboardMonitorRepresentable: NSViewRepresentable {
    let controller: ReaderCommandController

    func makeNSView(context: Context) -> ReaderWindowKeyboardAnchorView {
        let view = ReaderWindowKeyboardAnchorView(frame: .zero)
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: ReaderWindowKeyboardAnchorView, context: Context) {
        nsView.controller = controller
    }
}

private struct ReaderWindowKeyboardShortcutsModifier: ViewModifier {
    let controller: ReaderCommandController

    func body(content: Content) -> some View {
        content
            .background(
                ReaderWindowKeyboardMonitorRepresentable(controller: controller)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
    }
}

public extension View {
    /// Installs focused reader window keyboard handling for `Space` (Play/Pause outside editable
    /// text inputs and IME composition, ignoring auto-repeat), `Escape` (Stop when
    /// active/paused/preparing without intercepting sheets, popovers, Find Bar, or IME), and
    /// shifted `Cmd++` (Increase Text Size).
    func readerWindowKeyboardShortcuts(
        controller: ReaderCommandController
    ) -> some View {
        modifier(ReaderWindowKeyboardShortcutsModifier(controller: controller))
    }
}
