import AppKit
import ApplicationServices
import Foundation
import ReaderCore
import ReaderDesign
import ReaderNavigationUI
import SwiftUI
import Testing

@MainActor
enum HostedTestHelpers {
    private static var didInitializeApplication = false

    static func ensureApplicationInitialized() {
        guard !didInitializeApplication else { return }
        didInitializeApplication = true
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        // Signal to SwiftUI NSHostingView that accessibility clients are inspecting this process
        // (matching VoiceOver and macOS UI automation).
        let axApp = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    static func makeHostedWindow<Content: View>(
        rootView: Content,
        size: NSSize = NSSize(width: 340, height: 640)
    ) -> (window: NSWindow, hosting: NSHostingView<Content>) {
        ensureApplicationInitialized()
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        spinMainRunLoop(cycles: 4)
        return (window, hosting)
    }

    static func closeWindow(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        spinMainRunLoop(cycles: 1)
    }

    static func spinMainRunLoop(cycles: Int = 2, step: TimeInterval = 0.01) {
        for _ in 0..<max(1, cycles) {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(step))
        }
    }

    static func pumpMainRunLoop(
        timeout: TimeInterval = 2.0,
        until condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            spinMainRunLoop(cycles: 1, step: 0.01)
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        spinMainRunLoop(cycles: 1, step: 0.01)
        return condition()
    }

    /// Recursively gathers accessibility elements reachable from `root` (AppKit views and SwiftUI AccessibilityNodes).
    static func allAccessibilityElements(in root: AnyObject) -> [AnyObject] {
        var visited: Set<ObjectIdentifier> = []
        var result: [AnyObject] = []

        func walk(_ node: AnyObject) {
            let oid = ObjectIdentifier(node)
            guard visited.insert(oid).inserted else { return }
            result.append(node)

            if let children = node.accessibilityChildren?() ?? nil {
                for child in children {
                    walk(child as AnyObject)
                }
            }
            if let view = node as? NSView {
                for subview in view.subviews {
                    walk(subview)
                }
            }
        }

        walk(root)
        return result
    }

    static func accessibilityIdentifier(of node: AnyObject) -> String? {
        if let id = node.accessibilityIdentifier?(), !id.isEmpty {
            return id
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
        if let obj = node as? NSObject,
           obj.responds(to: #selector(NSAccessibilityStaticText.accessibilityValue)),
           let value = obj.perform(#selector(NSAccessibilityStaticText.accessibilityValue))?.takeUnretainedValue() as? String,
           !value.isEmpty {
            return value
        }
        return nil
    }

    static func isAccessibilityEnabled(_ node: AnyObject) -> Bool {
        if let enabled = node.isAccessibilityEnabled?() {
            return enabled
        }
        return true
    }

    static func isAccessibilitySelected(_ node: AnyObject) -> Bool {
        if let selected = node.isAccessibilitySelected?() {
            return selected
        }
        return false
    }

    static func accessibilityFrame(of node: AnyObject) -> NSRect {
        if let frame = node.accessibilityFrame?() {
            return frame
        }
        return .zero
    }

    static func screenFrame(of view: NSView) -> NSRect {
        guard let window = view.window else { return .zero }
        let windowRect = view.convert(view.bounds, to: nil)
        return window.convertToScreen(windowRect)
    }

    static func findTextFields(in view: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        if let textField = view as? NSTextField {
            found.append(textField)
        }
        for subview in view.subviews {
            found.append(contentsOf: findTextFields(in: subview))
        }
        return found
    }

    @discardableResult
    static func focusView(_ view: NSView, in window: NSWindow) -> Bool {
        window.makeKey()
        let accepted = window.makeFirstResponder(view)
        spinMainRunLoop(cycles: 2)
        return accepted
    }

    static func focusAccessibilityElement(_ node: AnyObject, in window: NSWindow) {
        window.makeKey()
        node.setAccessibilityFocused?(true)
        spinMainRunLoop(cycles: 2)
    }

    static func sendKeyPress(
        keyCode: UInt16,
        characters: String,
        modifierFlags: NSEvent.ModifierFlags = [],
        to window: NSWindow
    ) {
        window.makeKey()
        guard let keyDown = NSEvent.keyEvent(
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
            return
        }
        window.sendEvent(keyDown)
        if let keyUp = NSEvent.keyEvent(
            with: .keyUp,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) {
            window.sendEvent(keyUp)
        }
        spinMainRunLoop(cycles: 2)
    }

    static func focusHostingView(_ hosting: NSView, in window: NSWindow) {
        window.makeKey()
        window.makeFirstResponder(hosting)
        spinMainRunLoop(cycles: 2)
    }

    static func performPointerClick(on node: AnyObject, in window: NSWindow) {
        let screenRect = accessibilityFrame(of: node)
        guard screenRect.width > 0, screenRect.height > 0 else { return }
        let screenCenter = NSPoint(x: screenRect.midX, y: screenRect.midY)
        let windowPoint = window.convertPoint(fromScreen: screenCenter)
        let timestamp = ProcessInfo.processInfo.systemUptime
        if let mouseDown = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: timestamp,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        ) {
            window.sendEvent(mouseDown)
        }
        if let mouseUp = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: windowPoint,
            modifierFlags: [],
            timestamp: timestamp + 0.01,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0.0
        ) {
            window.sendEvent(mouseUp)
        }
        spinMainRunLoop(cycles: 2)
    }

    @discardableResult
    static func performAccessibilityPress(on node: AnyObject) -> Bool {
        if let pressed = node.accessibilityPerformPress?() {
            spinMainRunLoop(cycles: 2)
            return pressed
        }
        return false
    }

    static func accessibilityCustomActions(of node: AnyObject) -> [NSAccessibilityCustomAction] {
        if let actions = node.accessibilityCustomActions?() ?? nil {
            return actions
        }
        return []
    }

    static func findElement(
        in root: AnyObject,
        identifier: String
    ) -> AnyObject? {
        allAccessibilityElements(in: root).first {
            accessibilityIdentifier(of: $0) == identifier
        }
    }

    static func allIdentifiers(in root: AnyObject) -> [String] {
        allAccessibilityElements(in: root).compactMap(accessibilityIdentifier(of:))
    }

    static func findScrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let scrollView = view as? NSScrollView {
            found.append(scrollView)
        }
        for subview in view.subviews {
            found.append(contentsOf: findScrollViews(in: subview))
        }
        return found
    }

    /// Generates valid deterministic PNG image bytes using AppKit for cover thumbnail tests.
    static func makeTestPNGData(
        width: Int = 24,
        height: Int = 36,
        color: NSColor = .systemTeal
    ) throws -> Data {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
