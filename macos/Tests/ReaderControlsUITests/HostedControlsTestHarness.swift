import AppKit
import ApplicationServices
import Foundation
import ReaderCore
import ReaderDesign
import SwiftUI
import Testing

/// Single serialized root suite preventing cross-suite AppKit window/focus contention when
/// running all UI test targets together in one `swift test` invocation.
@Suite("ReaderControlsUI", .serialized)
enum ReaderControlsUITestSuites {}

/// Deterministic headless `NSWindow` subclass supporting synthetic queued `NSEvent`s for real AppKit
/// `NSSlider` drag-and-release tracking loops without spinning `NSApplication`'s modal event loop.
@MainActor
final class TestEventWindow: NSWindow {
    var queuedEvents: [NSEvent] = []

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func nextEvent(
        matching mask: NSEvent.EventTypeMask,
        until expiration: Date?,
        inMode mode: RunLoop.Mode,
        dequeue deqFlag: Bool
    ) -> NSEvent? {
        if let index = queuedEvents.firstIndex(where: { mask.contains(NSEvent.EventTypeMask(type: $0.type)) }) {
            return deqFlag ? queuedEvents.remove(at: index) : queuedEvents[index]
        }
        return nil
    }
}

/// Deterministic headless AppKit hosting fixture for testing SwiftUI controls inside a real `NSWindow`
/// and `NSHostingView` without launching a GUI app bundle.
@MainActor
final class HostedControlsFixture {
    private static var didInitializeApplication = false

    let window: TestEventWindow
    let hostingView: NSHostingView<AnyView>

    private static func ensureApplicationInitialized() {
        guard !didInitializeApplication else { return }
        didInitializeApplication = true
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        // Signal to SwiftUI NSHostingView that accessibility inspection is active (matching VoiceOver).
        let axApp = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    init<Content: View>(
        rootView: Content,
        size: NSSize = NSSize(width: 1040, height: 220),
        style: ReaderThemeStyle = ReaderThemeStyle(theme: .dark, fontSize: 16)
    ) {
        Self.ensureApplicationInitialized()
        let wrapped = AnyView(
            rootView
                .readerThemeStyle(style)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        )
        let hostingView = NSHostingView(rootView: wrapped)
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = TestEventWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.0
        window.contentView = hostingView

        self.window = window
        self.hostingView = hostingView
        window.orderBack(nil)
        layoutAndSettle(passes: 4)
    }

    func close() {
        for child in window.childWindows ?? [] {
            window.removeChildWindow(child)
            child.orderOut(nil)
            child.close()
        }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }

    func update<Content: View>(
        rootView: Content,
        style: ReaderThemeStyle = ReaderThemeStyle(theme: .dark, fontSize: 16)
    ) {
        hostingView.rootView = AnyView(
            rootView
                .readerThemeStyle(style)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        )
        layoutAndSettle(passes: 4)
    }

    func resize(to size: NSSize) {
        window.setContentSize(size)
        hostingView.frame = NSRect(origin: .zero, size: size)
        layoutAndSettle(passes: 4)
    }

    func layoutAndSettle(passes: Int = 3) {
        for _ in 0..<passes {
            hostingView.needsLayout = true
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.015))
        }
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()
    }

    var fittingSize: NSSize {
        hostingView.fittingSize
    }

    var hostBoundsInWindow: NSRect {
        hostingView.convert(hostingView.bounds, to: nil)
    }

    func windowFrame(of node: AnyObject) -> NSRect {
        window.convertFromScreen(Self.accessibilityFrame(of: node))
    }

    /// Attempts to move keyboard / accessibility focus onto an accessibility element.
    @discardableResult
    func focusAccessibilityElement(identifier: String) -> Bool {
        guard let element = accessibilityElement(identifier: identifier) else {
            return false
        }
        window.makeFirstResponder(hostingView)
        if let view = element as? NSView {
            window.makeFirstResponder(view)
        }
        element.setAccessibilityFocused?(true)
        layoutAndSettle(passes: 2)
        return Self.accessibilityFocused(of: element)
    }

    static func accessibilityFocused(of node: AnyObject) -> Bool {
        if let focused = node.isAccessibilityFocused?() {
            return focused
        }
        return false
    }
    /// Sends a synthetic keyDown event (such as Left/Right arrow keys) directly to the window's first responder.
    @discardableResult
    func sendKeyDown(
        keyCode: UInt16,
        characters: String,
        modifierFlags: NSEvent.ModifierFlags = []
    ) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) else {
            return false
        }
        window.sendEvent(event)
        layoutAndSettle(passes: 2)
        return true
    }

    /// Simulates a real mouse drag across a hosted slider element (identified by accessibility ID)
    /// from `startFraction` through `intermediateFractions` to `endFraction`.
    @discardableResult
    func dragAccessibilitySlider(
        identifier: String,
        from startFraction: CGFloat,
        through intermediateFractions: [CGFloat],
        to endFraction: CGFloat
    ) -> Bool {
        guard let element = accessibilityElement(identifier: identifier) else {
            return false
        }
        let screenFrame = Self.accessibilityFrame(of: element)
        guard screenFrame.width > 0, screenFrame.height > 0 else {
            return false
        }
        let windowFrame = window.convertFromScreen(screenFrame)

        func windowPoint(for fraction: CGFloat) -> NSPoint {
            let clamped = min(max(fraction, 0.05), 0.95)
            return NSPoint(
                x: windowFrame.minX + windowFrame.width * clamped,
                y: windowFrame.midY
            )
        }

        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let downEvent = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint(for: startFraction),
            modifierFlags: [],
            timestamp: timestamp,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) else {
            return false
        }

        var dragEvents: [NSEvent] = []
        for (offset, fraction) in (intermediateFractions + [endFraction]).enumerated() {
            if let dragEvent = NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: windowPoint(for: fraction),
                modifierFlags: [],
                timestamp: timestamp + Double(offset + 1) * 0.015,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: offset + 2,
                clickCount: 1,
                pressure: 1
            ) {
                dragEvents.append(dragEvent)
            }
        }
        guard let upEvent = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: windowPoint(for: endFraction),
            modifierFlags: [],
            timestamp: timestamp + Double(intermediateFractions.count + 2) * 0.015,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: intermediateFractions.count + 3,
            clickCount: 1,
            pressure: 0
        ) else {
            return false
        }

        // Support both AppKit modal nextEvent tracking (NSSlider) and SwiftUI GestureRecognizer tracking.
        window.queuedEvents = dragEvents + [upEvent]
        window.sendEvent(downEvent)
        layoutAndSettle(passes: 1)

        if !window.queuedEvents.isEmpty {
            let remaining = window.queuedEvents
            window.queuedEvents = []
            for event in remaining {
                window.sendEvent(event)
                layoutAndSettle(passes: 1)
            }
        } else {
            layoutAndSettle(passes: 2)
        }
        return true
    }

    // MARK: - AppKit View Inspection

    func findSubviews<T: NSView>(ofType type: T.Type) -> [T] {
        var result: [T] = []
        collectSubviews(in: hostingView, ofType: type, into: &result)
        return result
    }

    private func collectSubviews<T: NSView>(in view: NSView, ofType type: T.Type, into result: inout [T]) {
        if let typed = view as? T {
            result.append(typed)
        }
        for child in view.subviews {
            collectSubviews(in: child, ofType: type, into: &result)
        }
    }

    // MARK: - Accessibility Tree Inspection & Interaction

    func allAccessibilityElements() -> [AnyObject] {
        var visited = Set<ObjectIdentifier>()
        var elements: [AnyObject] = []
        collectAccessibilityElements(from: hostingView, visited: &visited, into: &elements)
        for childWindow in window.childWindows ?? [] {
            if let contentView = childWindow.contentView {
                collectAccessibilityElements(from: contentView, visited: &visited, into: &elements)
            }
        }
        return elements
    }

    func accessibilityElement(identifier: String) -> AnyObject? {
        allAccessibilityElements().first { element in
            Self.accessibilityIdentifier(of: element) == identifier
        }
    }

    func accessibilityElements(identifier: String) -> [AnyObject] {
        allAccessibilityElements().filter { element in
            Self.accessibilityIdentifier(of: element) == identifier
        }
    }

    @discardableResult
    func pressAccessibilityElement(identifier: String) -> Bool {
        guard let element = accessibilityElement(identifier: identifier) else {
            return false
        }
        let performed = Self.performPress(on: element)
        layoutAndSettle(passes: 2)
        return performed
    }

    @discardableResult
    func incrementAccessibilityElement(identifier: String) -> Bool {
        guard let element = accessibilityElement(identifier: identifier) else {
            return false
        }
        let performed = Self.performIncrement(on: element)
        layoutAndSettle(passes: 2)
        return performed
    }

    @discardableResult
    func decrementAccessibilityElement(identifier: String) -> Bool {
        guard let element = accessibilityElement(identifier: identifier) else {
            return false
        }
        let performed = Self.performDecrement(on: element)
        layoutAndSettle(passes: 2)
        return performed
    }

    private func collectAccessibilityElements(
        from root: AnyObject,
        visited: inout Set<ObjectIdentifier>,
        into result: inout [AnyObject]
    ) {
        let id = ObjectIdentifier(root)
        guard visited.insert(id).inserted else { return }
        result.append(root)

        if let children = root.accessibilityChildren?() ?? nil {
            for child in children {
                collectAccessibilityElements(from: child as AnyObject, visited: &visited, into: &result)
            }
        }
        if let view = root as? NSView {
            for subview in view.subviews {
                collectAccessibilityElements(from: subview, visited: &visited, into: &result)
            }
        }
    }

    // MARK: - NSAccessibility Property Readers

    static func accessibilityIdentifier(of node: AnyObject) -> String? {
        if let identifier = node.accessibilityIdentifier?(), !identifier.isEmpty {
            return identifier
        }
        return nil
    }

    static func accessibilityLabel(of node: AnyObject) -> String? {
        if let label = node.accessibilityLabel?() ?? nil, !label.isEmpty {
            return label
        }
        if let title = node.accessibilityTitle?() ?? nil, !title.isEmpty {
            return title
        }
        return nil
    }

    static func accessibilityHelp(of node: AnyObject) -> String? {
        if let help = node.accessibilityHelp?() ?? nil, !help.isEmpty {
            return help
        }
        return nil
    }

    static func accessibilitySelected(of node: AnyObject) -> Bool? {
        if let selected = node.isAccessibilitySelected?() {
            return selected
        }
        return nil
    }

    static func accessibilityValueString(of node: AnyObject) -> String? {
        if let valueDescription = node.accessibilityValueDescription?() ?? nil, !valueDescription.isEmpty {
            return valueDescription
        }
        if let obj = node as? NSObject,
           obj.responds(to: #selector(NSAccessibilityProtocol.accessibilityValue)),
           let value = obj.perform(#selector(NSAccessibilityProtocol.accessibilityValue))?.takeUnretainedValue() {
            return stringifyAccessibilityValue(value)
        }
        return nil
    }

    static func accessibilityNumericValue(of node: AnyObject) -> Double? {
        if let obj = node as? NSObject,
           obj.responds(to: #selector(NSAccessibilityProtocol.accessibilityValue)),
           let number = obj.perform(#selector(NSAccessibilityProtocol.accessibilityValue))?.takeUnretainedValue() as? NSNumber {
            return number.doubleValue
        }
        return nil
    }

    static func accessibilityEnabled(of node: AnyObject) -> Bool {
        if let enabled = node.isAccessibilityEnabled?() {
            return enabled
        }
        if let control = node as? NSControl {
            return control.isEnabled
        }
        return true
    }

    static func accessibilityFrame(of node: AnyObject) -> NSRect {
        if let frame = node.accessibilityFrame?() {
            return frame
        }
        if let view = node as? NSView {
            return view.frame
        }
        return .zero
    }

    static func supportsAccessibilityIncrement(of node: AnyObject) -> Bool {
        if let allowed = node.isAccessibilitySelectorAllowed?(#selector(NSAccessibilityProtocol.accessibilityPerformIncrement)) {
            return allowed
        }
        return false
    }

    static func supportsAccessibilityDecrement(of node: AnyObject) -> Bool {
        if let allowed = node.isAccessibilitySelectorAllowed?(#selector(NSAccessibilityProtocol.accessibilityPerformDecrement)) {
            return allowed
        }
        return false
    }

    static func performPress(on node: AnyObject) -> Bool {
        if let result = node.accessibilityPerformPress?() {
            return result
        }
        return false
    }

    static func performIncrement(on node: AnyObject) -> Bool {
        if let result = node.accessibilityPerformIncrement?() {
            return result
        }
        return false
    }

    static func performDecrement(on node: AnyObject) -> Bool {
        if let result = node.accessibilityPerformDecrement?() {
            return result
        }
        return false
    }

    private static func stringifyAccessibilityValue(_ value: Any) -> String? {
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return String(describing: value)
    }
}
