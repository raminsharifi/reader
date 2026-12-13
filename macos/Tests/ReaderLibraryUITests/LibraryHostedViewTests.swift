import AppKit
import ApplicationServices
import Foundation
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import SwiftUI
import Testing

@Suite("ReaderLibraryUI Hosted SwiftUI Views, Actions, Accessibility & Responsive Layout", .serialized)
@MainActor
struct LibraryHostedViewTests {
    private static var hasInitializedApp = false

    private static func ensureApplicationInitialized() {
        let app = NSApplication.shared
        if !hasInitializedApp {
            hasInitializedApp = true
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
        }
    }

    private static func primeAccessibilityTree() {
        let axApp = AXUIElementCreateApplication(getpid())
        var axWindows: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &axWindows)
    }

    private static func makeHostedWindow<Content: View>(
        rootView: Content,
        size: NSSize = NSSize(width: 1020, height: 740)
    ) -> (window: NSWindow, hosting: NSHostingView<Content>) {
        ensureApplicationInitialized()
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = hosting
        window.orderBack(nil)
        refreshHosted(hosting)
        return (window, hosting)
    }

    private static func pumpMainRunLoop(cycles: Int = 3) {
        for _ in 0..<cycles {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private static func refreshHosted(_ hosting: NSView) {
        hosting.window?.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        primeAccessibilityTree()
        pumpMainRunLoop()
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
    }

    /// Lightweight value wrapper around any AppKit or SwiftUI accessibility node.
    private struct HostedAccessibilityNode {
        let raw: AnyObject

        var identifier: String? {
            raw.accessibilityIdentifier?()
        }

        var role: NSAccessibility.Role? {
            raw.accessibilityRole?()
        }

        var label: String? {
            raw.accessibilityLabel?()
        }

        var title: String? {
            raw.accessibilityTitle?()
        }

        var isEnabled: Bool {
            raw.isAccessibilityEnabled?() ?? false
        }

        var isFocused: Bool {
            raw.isAccessibilityFocused?() ?? false
        }

        func setFocused(_ focused: Bool) {
            raw.setAccessibilityFocused?(focused)
        }

        var frame: NSRect {
            (raw as? any NSAccessibilityElementProtocol)?.accessibilityFrame() ?? .zero
        }

        @discardableResult
        func performPress() -> Bool {
            raw.accessibilityPerformPress?() ?? false
        }
    }

    /// Recursively collects all AppKit and SwiftUI accessibility nodes rooted at `root`.
    private static func allAccessibilityNodes(in root: AnyObject) -> [HostedAccessibilityNode] {
        var visited = Set<ObjectIdentifier>()
        var result: [HostedAccessibilityNode] = []

        func visit(_ object: AnyObject) {
            let oid = ObjectIdentifier(object)
            guard visited.insert(oid).inserted else { return }
            result.append(HostedAccessibilityNode(raw: object))

            if let children = object.accessibilityChildren?() {
                for case let child as AnyObject in children {
                    visit(child)
                }
            }
            if let view = object as? NSView {
                for subview in view.subviews {
                    visit(subview)
                }
            }
        }

        visit(root)
        return result
    }

    private static func findElement(
        withIdentifier identifier: String,
        in root: AnyObject
    ) -> HostedAccessibilityNode? {
        allAccessibilityNodes(in: root).first {
            $0.identifier == identifier
        }
    }

    private static func findButton(
        withIdentifier identifier: String,
        in root: AnyObject
    ) -> HostedAccessibilityNode? {
        allAccessibilityNodes(in: root).first {
            $0.identifier == identifier && $0.role == .button
        }
    }

    private static func pressButton(
        withIdentifier identifier: String,
        in hosting: NSView
    ) throws {
        let button = try #require(
            findButton(withIdentifier: identifier, in: hosting),
            "Expected accessible button with role == .button and identifier '\(identifier)'"
        )
        #expect(button.role == .button)
        #expect(button.isEnabled)
        #expect(button.performPress())
        pumpMainRunLoop(cycles: 2)
    }

    private static func screenFrame(of view: NSView, in window: NSWindow) -> NSRect {
        let rectInWindow = view.convert(view.bounds, to: nil)
        return window.convertToScreen(rectInWindow)
    }

    private static func isHorizontallyContained(
        _ rect: NSRect,
        within container: NSRect,
        tolerance: CGFloat = 1.5
    ) -> Bool {
        rect.width > 0
            && rect.minX >= container.minX - tolerance
            && rect.maxX <= container.maxX + tolerance
    }

    private static func isFullyContained(
        _ rect: NSRect,
        within container: NSRect,
        tolerance: CGFloat = 1.5
    ) -> Bool {
        rect.width > 0
            && rect.height > 0
            && rect.minX >= container.minX - tolerance
            && rect.maxX <= container.maxX + tolerance
            && rect.minY >= container.minY - tolerance
            && rect.maxY <= container.maxY + tolerance
    }

    private static func findScrollViews(in root: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scrollView = view as? NSScrollView {
                result.append(scrollView)
            }
            for subview in view.subviews {
                visit(subview)
            }
        }
        visit(root)
        return result
    }

    /// Scrolls the enclosing `NSScrollView` to bring the accessible button with `identifier`
    /// into the visible clip viewport, returning the updated node and clip-view screen rect.
    private static func scrollToRevealButton(
        withIdentifier identifier: String,
        in hosting: NSView,
        window: NSWindow
    ) -> (button: HostedAccessibilityNode, visibleFrame: NSRect)? {
        guard let initialButton = findButton(withIdentifier: identifier, in: hosting) else {
            return nil
        }
        guard let scrollView = findScrollViews(in: hosting).first,
              let documentView = scrollView.documentView else {
            return (initialButton, screenFrame(of: hosting, in: window))
        }

        let clipView = scrollView.contentView
        let buttonWindowRect = window.convertFromScreen(initialButton.frame)
        let buttonDocRect = documentView.convert(buttonWindowRect, from: nil)

        // Scroll so the target rect is centered within the visible clip bounds
        let visibleHeight = clipView.bounds.height
        let docHeight = documentView.frame.height
        let maxOriginY = max(0, docHeight - visibleHeight)
        let desiredOriginY = min(max(0, buttonDocRect.midY - visibleHeight * 0.5), maxOriginY)
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: desiredOriginY))
        scrollView.reflectScrolledClipView(clipView)
        refreshHosted(hosting)

        guard let updatedButton = findButton(withIdentifier: identifier, in: hosting) else {
            return nil
        }
        let visibleScreenFrame = screenFrame(of: clipView, in: window)
        return (updatedButton, visibleScreenFrame)
    }

    private static func sampleEntries() -> [LibraryEntry] {
        [
            LibraryEntry(
                filePath: "/Users/reader/Books/moby_dick.epub",
                title: "Moby-Dick",
                author: "Herman Melville",
                format: .epub,
                lastSectionIndex: 5,
                lastChunkIndex: 12,
                totalSections: 135,
                lastOpenedISO: "2026-12-12T11:30:00Z",
                bookmarks: [BookmarkEntry(sectionIndex: 5, chunkIndex: 12, label: "Chapter 6")]
            ),
            LibraryEntry(
                filePath: "/Users/reader/Papers/attention_is_all_you_need.pdf",
                title: "Attention Is All You Need",
                author: "Ashish Vaswani et al.",
                format: .pdf,
                lastSectionIndex: 2,
                lastChunkIndex: 4,
                totalSections: 15,
                lastOpenedISO: "2026-12-11T18:00:00Z"
            ),
            LibraryEntry(
                filePath: "/Users/reader/Books/meditations.epub",
                title: "Meditations",
                author: "Marcus Aurelius",
                format: .epub,
                lastSectionIndex: 0,
                lastChunkIndex: 0,
                totalSections: 12,
                lastOpenedISO: "2026-12-10T09:15:00Z"
            ),
        ]
    }

    @Test("Empty welcome view displays enabled open action, hides recent list, and triggers picker closure")
    func emptyWelcomeOpenAction() throws {
        var openPickerCount = 0
        var openedEntries: [LibraryEntry] = []

        let actions = LibraryActions(
            onOpenDocumentPicker: { openPickerCount += 1 },
            onOpenRecent: { openedEntries.append($0) }
        )

        let view = LibraryWelcomeView(state: .empty, actions: actions)
            .readerThemeStyle(ReaderThemeStyle(theme: .dark))

        let (window, hosting) = Self.makeHostedWindow(rootView: view)
        defer { window.close() }

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeTitle, in: hosting) != nil)
        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeHeroCard, in: hosting) != nil)
        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeRecentList, in: hosting) == nil)
        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeSecondaryOpenAction, in: hosting) == nil)

        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)

        #expect(openPickerCount == 1)
        #expect(openedEntries.isEmpty)
    }

    @Test("Populated welcome view resumes exact featured entry, opens exact recent entry, and removes exact entries")
    func populatedWelcomeExactActionsAndRemoval() throws {
        let entries = Self.sampleEntries()
        let featured = entries[0]
        let second = entries[1]
        let third = entries[2]
        let pngCover = try LibraryPresentationTests.makeSolidPNGData(width: 48, height: 64)

        var openPickerCount = 0
        var openedEntries: [LibraryEntry] = []
        var removedEntries: [LibraryEntry] = []

        let actions = LibraryActions(
            onOpenDocumentPicker: { openPickerCount += 1 },
            onOpenRecent: { openedEntries.append($0) },
            onRemoveRecent: { removedEntries.append($0) }
        )

        let state = LibraryViewState(
            entries: entries,
            availability: .ready,
            coverImagesByPath: [featured.filePath: pngCover]
        )

        let referenceDate = try #require(ISO8601TimestampParser.parse("2026-12-12T12:00:00Z"))
        let view = LibraryWelcomeView(state: state, actions: actions, referenceDate: referenceDate)
            .readerThemeStyle(ReaderThemeStyle(theme: .dark))

        let (window, hosting) = Self.makeHostedWindow(rootView: view)
        defer { window.close() }

        // Featured item is in hero, NOT duplicated in recent list
        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeRecentList, in: hosting) != nil)
        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: featured.filePath), in: hosting) == nil)
        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: second.filePath), in: hosting) != nil)
        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: third.filePath), in: hosting) != nil)

        // 1. Primary action resumes exact featured entry
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
        #expect(openedEntries == [featured])
        #expect(openPickerCount == 0)

        // 2. Secondary action opens document picker
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomeSecondaryOpenAction, in: hosting)
        #expect(openPickerCount == 1)

        // 3. Clicking specific recent row opens exact second entry
        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: second.filePath),
            in: hosting
        )
        #expect(openedEntries == [featured, second])

        // 4. Clicking remove on third row removes exact third entry without opening it
        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.welcomeRecentRemoveButton(for: third.filePath),
            in: hosting
        )
        #expect(removedEntries == [third])
        #expect(openedEntries == [featured, second])

        // 5. Clicking remove on featured card removes exact featured entry
        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.welcomeFeaturedRemoveAction,
            in: hosting
        )
        #expect(removedEntries == [third, featured])
    }

    @Test("The featured jacket opens only the current, available book after the intro clears",
          arguments: [CGFloat(500), CGFloat(1020)])
    func featuredCoverClick(width: CGFloat) throws {
        let entries = Self.sampleEntries()
        var opened: [LibraryEntry] = []
        let actions = LibraryActions(onOpenRecent: { opened.append($0) })
        func welcome(_ entry: LibraryEntry, covered: Bool = false, unavailable: Bool = false) -> some View {
            LibraryWelcomeView(
                state: LibraryViewState(
                    entries: [entry],
                    unavailableDocumentPaths: unavailable ? [entry.filePath] : []
                ),
                actions: actions
            ).disabled(covered)
        }
        let (window, host) = Self.makeHostedWindow(
            rootView: welcome(entries[0], covered: true), size: NSSize(width: width, height: 740)
        )
        defer { window.close() }

        func clickJacket() throws {
            Self.refreshHosted(host)
            let hero = try #require(Self.findElement(
                withIdentifier: LibraryAccessibilityID.welcomeHeroCard, in: host
            )).frame
            try #require(!hero.isEmpty)
            // The compact hero places the jacket at the top left. On wide layouts it sits on the right.
            let center: NSPoint
            if width < 640 {
                let size = LibraryBookCoverSize.regular.baseDimensions
                center = NSPoint(x: hero.minX + 20 + size.width / 2, y: hero.maxY - 20 - size.height / 2)
            } else {
                let size = LibraryBookCoverSize.featured.baseDimensions
                center = NSPoint(x: hero.maxX - 32 - 18 - size.width / 2, y: hero.midY)
            }
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: window.convertPoint(fromScreen: center), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ))
                window.sendEvent(event)
                Self.pumpMainRunLoop(cycles: 1)
            }
            Self.pumpMainRunLoop()
        }

        try clickJacket()
        #expect(opened.isEmpty)
        host.rootView = welcome(entries[0])
        try clickJacket()
        #expect(opened == [entries[0]])
        host.rootView = welcome(entries[1])
        try clickJacket()
        #expect(opened == [entries[0], entries[1]])
        host.rootView = welcome(entries[1], unavailable: true)
        try clickJacket()
        #expect(opened == [entries[0], entries[1]])
    }

    @Test("Single-entry welcome view hides recent list and transitions cleanly back to empty state after removal")
    func singleEntryRemovalTransitionsToEmptyState() throws {
        let onlyBook = Self.sampleEntries()[0]
        var openPickerCount = 0
        var openedEntries: [LibraryEntry] = []
        var removedEntries: [LibraryEntry] = []

        let actions = LibraryActions(
            onOpenDocumentPicker: { openPickerCount += 1 },
            onOpenRecent: { openedEntries.append($0) },
            onRemoveRecent: { removedEntries.append($0) }
        )

        let populatedView = LibraryWelcomeView(
            state: LibraryViewState(entries: [onlyBook]),
            actions: actions
        )
        .readerThemeStyle(ReaderThemeStyle(theme: .light))

        let (window, hosting) = Self.makeHostedWindow(rootView: populatedView)
        defer { window.close() }

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeRecentList, in: hosting) == nil)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomeFeaturedRemoveAction, in: hosting)
        #expect(removedEntries == [onlyBook])

        // Shell updates state to empty after removal
        hosting.rootView = LibraryWelcomeView(state: .empty, actions: actions)
            .readerThemeStyle(ReaderThemeStyle(theme: .light))
        Self.refreshHosted(hosting)

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeFeaturedRemoveAction, in: hosting) == nil)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
        #expect(openPickerCount == 1)
        #expect(openedEntries.isEmpty)
    }

    @Test("Welcome view handles loading, opening, unavailable, and recoverable error banner states deterministically")
    func welcomeLoadingUnavailableAndErrorStates() throws {
        var retryCount = 0
        var dismissCount = 0
        var removedEntries: [LibraryEntry] = []
        var openedEntries: [LibraryEntry] = []

        let actions = LibraryActions(
            onOpenRecent: { openedEntries.append($0) },
            onRemoveRecent: { removedEntries.append($0) },
            onRetry: { retryCount += 1 },
            onDismissError: { dismissCount += 1 }
        )

        // 1. Loading state disables primary action
        let loadingState = LibraryViewState(availability: .loading(message: "Starting worker…"))
        let (window, hosting) = Self.makeHostedWindow(
            rootView: LibraryWelcomeView(state: loadingState, actions: actions)
                .readerThemeStyle(ReaderThemeStyle(theme: .dark))
        )
        defer { window.close() }

        let loadingPrimary = try #require(
            Self.findButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
        )
        #expect(!loadingPrimary.isEnabled)

        // 2. Backend unavailable with retry action exposes enabled Retry button
        let unavailableState = LibraryViewState(
            availability: .unavailable(
                title: "Reader Engine Disconnected",
                message: "Restart the backend to open documents.",
                canRetry: true
            )
        )
        hosting.rootView = LibraryWelcomeView(state: unavailableState, actions: actions)
            .readerThemeStyle(ReaderThemeStyle(theme: .dark))
        Self.refreshHosted(hosting)

        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomeUnavailableRetryButton, in: hosting)
        #expect(retryCount == 1)

        // 3. Recoverable error banner + unavailable individual entry:
        //    - Error banner retry & dismiss work
        //    - Unavailable entry disables open while keeping remove enabled!
        let missingBook = Self.sampleEntries()[0]
        let availableBook = Self.sampleEntries()[1]
        let mixedState = LibraryViewState(
            entries: [missingBook, availableBook],
            availability: .ready,
            unavailableDocumentPaths: [missingBook.filePath],
            error: LibraryBannerError(
                error: .invalidDocumentPath(missingBook.filePath),
                title: "Could Not Open Document",
                canRetry: true,
                canDismiss: true
            )
        )
        hosting.rootView = LibraryWelcomeView(state: mixedState, actions: actions)
            .readerThemeStyle(ReaderThemeStyle(theme: .dark))
        Self.refreshHosted(hosting)

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeErrorBanner, in: hosting) != nil)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomeErrorRetryButton, in: hosting)
        #expect(retryCount == 2)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomeErrorDismissButton, in: hosting)
        #expect(dismissCount == 1)

        // Featured missing book cannot be resumed, but can be removed
        let featuredResume = try #require(
            Self.findButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
        )
        #expect(!featuredResume.isEnabled)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomeFeaturedRemoveAction, in: hosting)
        #expect(removedEntries == [missingBook])
        #expect(openedEntries.isEmpty)

        // Available second book can still be opened
        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: availableBook.filePath),
            in: hosting
        )
        #expect(openedEntries == [availableBook])
    }

    @Test("Reusable LibrarySidebarContentView renders empty, populated, active, loading, error, and unavailable states")
    func sidebarContentStatesAndActions() throws {
        let entries = Self.sampleEntries()
        var openPickerCount = 0
        var openedEntries: [LibraryEntry] = []
        var removedEntries: [LibraryEntry] = []
        var retryCount = 0
        var dismissCount = 0

        let actions = LibraryActions(
            onOpenDocumentPicker: { openPickerCount += 1 },
            onOpenRecent: { openedEntries.append($0) },
            onRemoveRecent: { removedEntries.append($0) },
            onRetry: { retryCount += 1 },
            onDismissError: { dismissCount += 1 }
        )

        // 1. Empty sidebar state
        let (window, hosting) = Self.makeHostedWindow(
            rootView: LibrarySidebarContentView(state: .empty, actions: actions)
                .readerThemeStyle(ReaderThemeStyle(theme: .sepia)),
            size: NSSize(width: 268, height: 600)
        )
        defer { window.close() }

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.sidebarEmptyState, in: hosting) != nil)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarEmptyOpenButton, in: hosting)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarOpenButton, in: hosting)
        #expect(openPickerCount == 2)

        // 2. Populated sidebar shows ALL entries (including featured) with active indicator and exact actions
        let populatedState = LibraryViewState(
            entries: entries,
            availability: .ready,
            activeDocumentPath: entries[0].filePath,
            error: LibraryBannerError(title: "Sync Notice", message: "Could not remove item.", canRetry: true, canDismiss: true)
        )
        hosting.rootView = LibrarySidebarContentView(state: populatedState, actions: actions)
            .readerThemeStyle(ReaderThemeStyle(theme: .sepia))
        Self.refreshHosted(hosting)

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.sidebarList, in: hosting) != nil)
        for entry in entries {
            #expect(
                Self.findButton(withIdentifier: LibraryAccessibilityID.sidebarOpenButton(for: entry.filePath), in: hosting) != nil
            )
            #expect(
                Self.findButton(withIdentifier: LibraryAccessibilityID.sidebarRemoveButton(for: entry.filePath), in: hosting) != nil
            )
        }

        // Verify active entry accessibility label communicates "Currently open"
        let activeButton = try #require(
            Self.findButton(withIdentifier: LibraryAccessibilityID.sidebarOpenButton(for: entries[0].filePath), in: hosting)
        )
        let activeLabel = activeButton.label ?? ""
        #expect(activeLabel.contains("Currently open"))

        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarOpenButton(for: entries[1].filePath), in: hosting)
        #expect(openedEntries == [entries[1]])

        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarRemoveButton(for: entries[2].filePath), in: hosting)
        #expect(removedEntries == [entries[2]])

        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarErrorRetryButton, in: hosting)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarErrorDismissButton, in: hosting)
        #expect(retryCount == 1)
        #expect(dismissCount == 1)

        // 3. Loading sidebar state disables header open button
        hosting.rootView = LibrarySidebarContentView(
            state: LibraryViewState(availability: .loading(message: "Initializing…")),
            actions: actions
        )
        .readerThemeStyle(ReaderThemeStyle(theme: .sepia))
        Self.refreshHosted(hosting)

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.sidebarLoadingState, in: hosting) != nil)
        let headerOpen = try #require(
            Self.findButton(withIdentifier: LibraryAccessibilityID.sidebarOpenButton, in: hosting)
        )
        #expect(!headerOpen.isEnabled)

        // 4. Unavailable sidebar state exposes Retry action
        hosting.rootView = LibrarySidebarContentView(
            state: LibraryViewState(
                availability: .unavailable(title: "Offline", message: "Backend unavailable.", canRetry: true)
            ),
            actions: actions
        )
        .readerThemeStyle(ReaderThemeStyle(theme: .sepia))
        Self.refreshHosted(hosting)

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.sidebarUnavailableState, in: hosting) != nil)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarUnavailableRetryButton, in: hosting)
        #expect(retryCount == 2)
    }

    @Test("All themes, Increased Contrast, Reduce Motion, Accessibility Dynamic Type, and responsive sizes lay out cleanly")
    func responsiveThemesAccessibilityAndLayoutBounds() throws {
        let entries = Self.sampleEntries()
        let corruptCover = Data([0x00, 0x01, 0x02, 0xFF])
        let validCover = try LibraryPresentationTests.makeSolidPNGData(width: 40, height: 56)

        let state = LibraryViewState(
            entries: entries,
            availability: .ready,
            activeDocumentPath: entries[0].filePath,
            coverImagesByPath: [
                entries[0].filePath: validCover,
                entries[1].filePath: corruptCover,
            ]
        )

        let accessibilityConfigs: [ReaderAccessibilityPreferences] = [
            .standard,
            ReaderAccessibilityPreferences(
                contrast: .increased,
                reduceMotion: true,
                differentiateWithoutColor: true,
                dynamicTypeSize: .accessibility3,
                legibilityWeight: .bold
            ),
        ]

        let viewportSizes: [NSSize] = [
            NSSize(width: 420, height: 640),
            NSSize(width: 980, height: 700),
            NSSize(width: 1360, height: 840),
        ]

        for theme in ReaderTheme.allCases {
            for accessibility in accessibilityConfigs {
                let style = ReaderThemeStyle(theme: theme, fontSize: 16, accessibility: accessibility)
                for size in viewportSizes {
                    let (window, hosting) = Self.makeHostedWindow(
                        rootView: LibraryWelcomeView(state: state, actions: .none)
                            .readerThemeStyle(style),
                        size: size
                    )
                    defer { window.close() }

                    #expect(hosting.bounds.width == size.width)
                    #expect(hosting.bounds.height == size.height)
                    #expect(hosting.fittingSize.width.isFinite)
                    #expect(hosting.fittingSize.height.isFinite)

                    let viewportFrame = Self.screenFrame(of: hosting, in: window)

                    let primary = try #require(
                        Self.findButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
                    )
                    let primaryFrame = primary.frame
                    #expect(primary.role == .button)
                    #expect(primaryFrame.width > 0)
                    #expect(primaryFrame.height > 0)
                    #expect(primaryFrame.width <= size.width)
                    #expect(Self.isHorizontallyContained(primaryFrame, within: viewportFrame))

                    let secondary = try #require(
                        Self.findButton(withIdentifier: LibraryAccessibilityID.welcomeSecondaryOpenAction, in: hosting)
                    )
                    let removeFeatured = try #require(
                        Self.findButton(withIdentifier: LibraryAccessibilityID.welcomeFeaturedRemoveAction, in: hosting)
                    )
                    #expect(secondary.role == .button)
                    #expect(removeFeatured.role == .button)
                    #expect(Self.isHorizontallyContained(secondary.frame, within: viewportFrame))
                    #expect(Self.isHorizontallyContained(removeFeatured.frame, within: viewportFrame))
                    #expect(!primaryFrame.intersects(secondary.frame))
                    #expect(!secondary.frame.intersects(removeFeatured.frame))

                    let rowOpen = try #require(
                        Self.findButton(
                            withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: entries[1].filePath),
                            in: hosting
                        )
                    )
                    let rowRemove = try #require(
                        Self.findButton(
                            withIdentifier: LibraryAccessibilityID.welcomeRecentRemoveButton(for: entries[1].filePath),
                            in: hosting
                        )
                    )
                    #expect(rowOpen.role == .button)
                    #expect(rowRemove.role == .button)
                    #expect(Self.isHorizontallyContained(rowOpen.frame, within: viewportFrame))
                    #expect(Self.isHorizontallyContained(rowRemove.frame, within: viewportFrame))
                    #expect(!rowOpen.frame.intersects(rowRemove.frame))

                    // Ensure even below-the-fold rows at compact/accessibility sizes can be scrolled into full viewport containment
                    let revealedRow = try #require(
                        Self.scrollToRevealButton(
                            withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: entries[1].filePath),
                            in: hosting,
                            window: window
                        )
                    )
                    #expect(Self.isFullyContained(revealedRow.button.frame, within: revealedRow.visibleFrame))
                }
            }
        }
    }

    @Test("In-flight opening and removing states gate actions accurately in welcome and sidebar views")
    func inFlightOpeningAndRemovingStates() throws {
        let entries = Self.sampleEntries()
        let first = entries[0]
        let second = entries[1]
        let third = entries[2]
        var openedEntries: [LibraryEntry] = []
        var removedEntries: [LibraryEntry] = []

        let actions = LibraryActions(
            onOpenRecent: { openedEntries.append($0) },
            onRemoveRecent: { removedEntries.append($0) }
        )

        // Opening second entry disables all open actions and surfaces opening status even at compact width
        let openingState = LibraryViewState(
            entries: entries,
            availability: .ready,
            openingDocumentPath: second.filePath
        )
        let (window, hosting) = Self.makeHostedWindow(
            rootView: LibraryWelcomeView(state: openingState, actions: actions, themeOverride: .dark),
            size: NSSize(width: 460, height: 700)
        )
        defer { window.close() }

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeOpeningStatus, in: hosting) != nil)
        let featuredButton = try #require(
            Self.findButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
        )
        let secondaryOpen = try #require(
            Self.findButton(withIdentifier: LibraryAccessibilityID.welcomeSecondaryOpenAction, in: hosting)
        )
        let thirdRowOpen = try #require(
            Self.findButton(
                withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: third.filePath),
                in: hosting
            )
        )
        #expect(!featuredButton.isEnabled)
        #expect(!secondaryOpen.isEnabled)
        #expect(!thirdRowOpen.isEnabled)

        // Removing second entry disables second entry while first and third stay interactive
        let removingState = LibraryViewState(
            entries: entries,
            availability: .ready,
            removingDocumentPaths: [second.filePath]
        )
        hosting.rootView = LibraryWelcomeView(state: removingState, actions: actions, themeOverride: .dark)
        Self.refreshHosted(hosting)

        let secondRowOpen = try #require(
            Self.findButton(
                withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: second.filePath),
                in: hosting
            )
        )
        #expect(!secondRowOpen.isEnabled)
        // Remove button for second entry is replaced by an inline progress indicator while removing
        #expect(
            Self.findButton(
                withIdentifier: LibraryAccessibilityID.welcomeRecentRemoveButton(for: second.filePath),
                in: hosting
            ) == nil
        )

        // First (featured) and third remain fully actionable
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.welcomeRecentRemoveButton(for: third.filePath),
            in: hosting
        )
        #expect(openedEntries == [first])
        #expect(removedEntries == [third])

        // Sidebar opening status and headerless configuration
        let (sidebarWindow, sidebarHosting) = Self.makeHostedWindow(
            rootView: LibrarySidebarContentView(
                state: openingState,
                actions: actions,
                showsHeader: false,
                showsOpenAction: false,
                themeOverride: .light
            ),
            size: NSSize(width: 268, height: 520)
        )
        defer { sidebarWindow.close() }

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.sidebarHeader, in: sidebarHosting) == nil)
        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.sidebarOpeningStatus, in: sidebarHosting) != nil)
    }

    @Test("Identical-title entries with distinct filePaths maintain separate identity and exact action payloads")
    func identicalTitlesDistinctFilePathIdentity() throws {
        let workNotes = LibraryEntry(
            filePath: "/Users/reader/Work/Notes.pdf",
            title: "Notes",
            author: "Team A",
            format: .pdf,
            lastSectionIndex: 1,
            totalSections: 8
        )
        let homeNotes = LibraryEntry(
            filePath: "/Users/reader/Home/Notes.pdf",
            title: "Notes",
            author: "Personal",
            format: .pdf,
            lastSectionIndex: 4,
            totalSections: 12
        )

        var opened: [LibraryEntry] = []
        var removed: [LibraryEntry] = []

        let actions = LibraryActions(
            onOpenRecent: { opened.append($0) },
            onRemoveRecent: { removed.append($0) }
        )

        let (window, hosting) = Self.makeHostedWindow(
            rootView: LibrarySidebarContentView(
                state: LibraryViewState(entries: [workNotes, homeNotes]),
                actions: actions,
                themeOverride: .dark
            ),
            size: NSSize(width: 280, height: 540)
        )
        defer { window.close() }

        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.sidebarOpenButton(for: homeNotes.filePath),
            in: hosting
        )
        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.sidebarRemoveButton(for: workNotes.filePath),
            in: hosting
        )

        #expect(opened == [homeNotes])
        #expect(removed == [workNotes])
    }

    @Test("Sidebar error banner and unavailable Retry controls remain scroll-reachable in narrow short accessibility viewports")
    func sidebarRecoveryControlsReachableByScrollingInTightViewport() throws {
        let longErrorMessage = Array(
            repeating: "The library synchronization worker timed out while reading recent document metadata from disk and verifying file permissions.",
            count: 5
        ).joined(separator: " ")

        let longUnavailableMessage = Array(
            repeating: "The reader backend service could not be started because the local engine socket failed to initialize after multiple attempts.",
            count: 5
        ).joined(separator: " ")

        let accessibilityStyle = ReaderThemeStyle(
            theme: .sepia,
            fontSize: 16,
            accessibility: ReaderAccessibilityPreferences(
                contrast: .increased,
                reduceMotion: true,
                differentiateWithoutColor: true,
                dynamicTypeSize: .accessibility3,
                legibilityWeight: .bold
            )
        )

        let tightSize = NSSize(width: 220, height: 200)

        // Case 1: Long expanding error banner above populated sidebar entries
        var bannerRetryCount = 0
        var bannerDismissCount = 0
        let bannerActions = LibraryActions(
            onRetry: { bannerRetryCount += 1 },
            onDismissError: { bannerDismissCount += 1 }
        )
        let errorState = LibraryViewState(
            entries: Self.sampleEntries(),
            availability: .ready,
            error: LibraryBannerError(
                title: "Recent Library Synchronization Error",
                message: longErrorMessage,
                canRetry: true,
                canDismiss: true
            )
        )

        let (errorWindow, errorHosting) = Self.makeHostedWindow(
            rootView: LibrarySidebarContentView(state: errorState, actions: bannerActions)
                .readerThemeStyle(accessibilityStyle),
            size: tightSize
        )
        defer { errorWindow.close() }

        let errorScrollView = try #require(Self.findScrollViews(in: errorHosting).first)
        let errorDocView = try #require(errorScrollView.documentView)
        #expect(
            errorDocView.frame.height > errorScrollView.contentView.bounds.height,
            "Expected long error banner in tight viewport to overflow vertically into scrollable document"
        )

        let initialErrorRetry = try #require(
            Self.findButton(withIdentifier: LibraryAccessibilityID.sidebarErrorRetryButton, in: errorHosting)
        )
        let errorVisibleFrame = Self.screenFrame(of: errorScrollView.contentView, in: errorWindow)
        #expect(
            !Self.isFullyContained(initialErrorRetry.frame, within: errorVisibleFrame),
            "Test setup should confirm Retry starts pushed offscreen before scrolling"
        )

        let revealedErrorRetry = try #require(
            Self.scrollToRevealButton(
                withIdentifier: LibraryAccessibilityID.sidebarErrorRetryButton,
                in: errorHosting,
                window: errorWindow
            )
        )
        #expect(revealedErrorRetry.button.role == .button)
        #expect(Self.isFullyContained(revealedErrorRetry.button.frame, within: revealedErrorRetry.visibleFrame))
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarErrorRetryButton, in: errorHosting)
        #expect(bannerRetryCount == 1)

        let revealedErrorDismiss = try #require(
            Self.scrollToRevealButton(
                withIdentifier: LibraryAccessibilityID.sidebarErrorDismissButton,
                in: errorHosting,
                window: errorWindow
            )
        )
        #expect(revealedErrorDismiss.button.role == .button)
        #expect(Self.isFullyContained(revealedErrorDismiss.button.frame, within: revealedErrorDismiss.visibleFrame))
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarErrorDismissButton, in: errorHosting)
        #expect(bannerDismissCount == 1)

        // Case 2: Long unavailable state message alone (no error banner) pushing Unavailable Retry offscreen
        var unavailableOnlyRetryCount = 0
        let unavailableOnlyActions = LibraryActions(onRetry: { unavailableOnlyRetryCount += 1 })
        let unavailableOnlyState = LibraryViewState(
            availability: .unavailable(
                title: "Reader Backend Engine Unavailable",
                message: longUnavailableMessage,
                canRetry: true
            )
        )

        let (unavailOnlyWindow, unavailOnlyHosting) = Self.makeHostedWindow(
            rootView: LibrarySidebarContentView(state: unavailableOnlyState, actions: unavailableOnlyActions)
                .readerThemeStyle(accessibilityStyle),
            size: tightSize
        )
        defer { unavailOnlyWindow.close() }

        let unavailOnlyScrollView = try #require(Self.findScrollViews(in: unavailOnlyHosting).first)
        let unavailOnlyDocView = try #require(unavailOnlyScrollView.documentView)
        #expect(unavailOnlyDocView.frame.height > unavailOnlyScrollView.contentView.bounds.height)

        let initialUnavailOnlyRetry = try #require(
            Self.findButton(
                withIdentifier: LibraryAccessibilityID.sidebarUnavailableRetryButton,
                in: unavailOnlyHosting
            )
        )
        let unavailOnlyVisibleFrame = Self.screenFrame(of: unavailOnlyScrollView.contentView, in: unavailOnlyWindow)
        #expect(!Self.isFullyContained(initialUnavailOnlyRetry.frame, within: unavailOnlyVisibleFrame))

        let revealedUnavailOnlyRetry = try #require(
            Self.scrollToRevealButton(
                withIdentifier: LibraryAccessibilityID.sidebarUnavailableRetryButton,
                in: unavailOnlyHosting,
                window: unavailOnlyWindow
            )
        )
        #expect(revealedUnavailOnlyRetry.button.role == .button)
        #expect(
            Self.isFullyContained(
                revealedUnavailOnlyRetry.button.frame,
                within: revealedUnavailOnlyRetry.visibleFrame
            )
        )
        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.sidebarUnavailableRetryButton,
            in: unavailOnlyHosting
        )
        #expect(unavailableOnlyRetryCount == 1)

        // Case 3: Combined long error banner + long unavailable message
        var unavailableRetryCount = 0
        let unavailableActions = LibraryActions(
            onRetry: { unavailableRetryCount += 1 },
            onDismissError: {}
        )
        let unavailableState = LibraryViewState(
            availability: .unavailable(
                title: "Reader Backend Engine Unavailable",
                message: longUnavailableMessage,
                canRetry: true
            ),
            error: LibraryBannerError(
                title: "Previous Connection Error",
                message: longErrorMessage,
                canRetry: true,
                canDismiss: true
            )
        )

        let (unavailWindow, unavailHosting) = Self.makeHostedWindow(
            rootView: LibrarySidebarContentView(state: unavailableState, actions: unavailableActions)
                .readerThemeStyle(accessibilityStyle),
            size: tightSize
        )
        defer { unavailWindow.close() }

        let unavailScrollView = try #require(Self.findScrollViews(in: unavailHosting).first)
        let unavailDocView = try #require(unavailScrollView.documentView)
        #expect(unavailDocView.frame.height > unavailScrollView.contentView.bounds.height)

        let initialUnavailRetry = try #require(
            Self.findButton(withIdentifier: LibraryAccessibilityID.sidebarUnavailableRetryButton, in: unavailHosting)
        )
        let unavailVisibleFrame = Self.screenFrame(of: unavailScrollView.contentView, in: unavailWindow)
        #expect(!Self.isFullyContained(initialUnavailRetry.frame, within: unavailVisibleFrame))

        // Scroll to banner Retry first, verify reachable & triggers retry
        let revealedBannerRetry = try #require(
            Self.scrollToRevealButton(
                withIdentifier: LibraryAccessibilityID.sidebarErrorRetryButton,
                in: unavailHosting,
                window: unavailWindow
            )
        )
        #expect(Self.isFullyContained(revealedBannerRetry.button.frame, within: revealedBannerRetry.visibleFrame))
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarErrorRetryButton, in: unavailHosting)
        #expect(unavailableRetryCount == 1)

        // Scroll further down to Unavailable Retry, verify reachable & triggers retry
        let revealedUnavailRetry = try #require(
            Self.scrollToRevealButton(
                withIdentifier: LibraryAccessibilityID.sidebarUnavailableRetryButton,
                in: unavailHosting,
                window: unavailWindow
            )
        )
        #expect(revealedUnavailRetry.button.role == .button)
        #expect(Self.isFullyContained(revealedUnavailRetry.button.frame, within: revealedUnavailRetry.visibleFrame))
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.sidebarUnavailableRetryButton, in: unavailHosting)
        #expect(unavailableRetryCount == 2)
    }

    @Test("Welcome view supports keyboard focus traversal across hero and recent controls across all themes")
    func welcomeKeyboardFocusTraversalAcrossThemes() throws {
        let entries = Self.sampleEntries()
        let featured = entries[0]
        let second = entries[1]
        let third = entries[2]

        let expectedIDs = [
            LibraryAccessibilityID.welcomePrimaryAction,
            LibraryAccessibilityID.welcomeSecondaryOpenAction,
            LibraryAccessibilityID.welcomeFeaturedRemoveAction,
            LibraryAccessibilityID.welcomeRecentOpenButton(for: second.filePath),
            LibraryAccessibilityID.welcomeRecentRemoveButton(for: second.filePath),
            LibraryAccessibilityID.welcomeRecentOpenButton(for: third.filePath),
            LibraryAccessibilityID.welcomeRecentRemoveButton(for: third.filePath),
        ]

        for theme in ReaderTheme.allCases {
            var opened: [LibraryEntry] = []
            let actions = LibraryActions(onOpenRecent: { opened.append($0) })
            let state = LibraryViewState(entries: entries, availability: .ready)

            let (window, hosting) = Self.makeHostedWindow(
                rootView: LibraryWelcomeView(state: state, actions: actions)
                    .readerThemeStyle(ReaderThemeStyle(theme: theme)),
                size: NSSize(width: 980, height: 700)
            )
            defer { window.close() }

            let viewportFrame = Self.screenFrame(of: hosting, in: window)

            // Collect accessibility frames of every expected interactive button
            var expectedFrames: [(id: String, frame: NSRect)] = []
            for identifier in expectedIDs {
                let control = try #require(
                    Self.findButton(withIdentifier: identifier, in: hosting),
                    "Expected button '\(identifier)' in theme \(theme)"
                )
                #expect(control.role == .button)
                #expect(control.isEnabled)
                #expect(Self.isFullyContained(control.frame, within: viewportFrame))
                expectedFrames.append((identifier, control.frame))
            }

            // Walk SwiftUI's AppKit key-view loop (hosting.nextKeyView -> SwiftUI.KeyViewProxy chain),
            // which is the exact Tab / Shift-Tab traversal graph independently of host Full Keyboard Access settings.
            var visitedKeyViews: [NSView] = []
            var visitedObjectIDs = Set<ObjectIdentifier>()
            var visitedIdentifiers: [String] = []
            var currentKeyView: NSView? = hosting.nextKeyView

            while let keyView = currentKeyView,
                  visitedObjectIDs.insert(ObjectIdentifier(keyView)).inserted,
                  visitedKeyViews.count < expectedIDs.count * 3 {
                visitedKeyViews.append(keyView)
                let acceptedFocus = window.makeFirstResponder(keyView)
                Self.pumpMainRunLoop(cycles: 2)
                #expect(acceptedFocus, "Expected key-view proxy to accept first responder in theme \(theme)")
                #expect(window.firstResponder === keyView)

                let axFrame = (keyView as any NSAccessibilityElementProtocol).accessibilityFrame()
                let viewScreenFrame = Self.screenFrame(of: keyView, in: window)
                let targetFrame = (axFrame.width > 0 && axFrame.height > 0) ? axFrame : viewScreenFrame

                if let matched = expectedFrames.first(where: { candidate in
                    abs(candidate.frame.minX - targetFrame.minX) <= 3
                        && abs(candidate.frame.minY - targetFrame.minY) <= 3
                        && abs(candidate.frame.width - targetFrame.width) <= 3
                        && abs(candidate.frame.height - targetFrame.height) <= 3
                }) {
                    if !visitedIdentifiers.contains(matched.id) {
                        visitedIdentifiers.append(matched.id)
                    }
                }
                currentKeyView = keyView.nextKeyView
            }

            #expect(
                Set(visitedIdentifiers) == Set(expectedIDs),
                "Expected keyboard key-view traversal in theme \(theme) to reach all hero and recent buttons; visited: \(visitedIdentifiers)"
            )
            // Verify exact visual Tab order: primary hero -> secondary open -> featured remove -> recent rows
            if let primaryIdx = visitedIdentifiers.firstIndex(of: LibraryAccessibilityID.welcomePrimaryAction),
               let secondaryIdx = visitedIdentifiers.firstIndex(of: LibraryAccessibilityID.welcomeSecondaryOpenAction),
               let removeFeaturedIdx = visitedIdentifiers.firstIndex(of: LibraryAccessibilityID.welcomeFeaturedRemoveAction),
               let secondOpenIdx = visitedIdentifiers.firstIndex(of: LibraryAccessibilityID.welcomeRecentOpenButton(for: second.filePath)),
               let thirdOpenIdx = visitedIdentifiers.firstIndex(of: LibraryAccessibilityID.welcomeRecentOpenButton(for: third.filePath)) {
                #expect(primaryIdx < secondaryIdx)
                #expect(secondaryIdx < removeFeaturedIdx)
                #expect(removeFeaturedIdx < secondOpenIdx)
                #expect(secondOpenIdx < thirdOpenIdx)
            }

            // Focus primary action via its key-view proxy, confirm no frame shift, and verify pressing opens featured
            if let primaryKeyView = visitedKeyViews.first {
                let focusedPrimary = window.makeFirstResponder(primaryKeyView)
                Self.refreshHosted(hosting)
                #expect(focusedPrimary)
                let focusedPrimaryButton = try #require(
                    Self.findButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
                )
                #expect(Self.isFullyContained(focusedPrimaryButton.frame, within: viewportFrame))
            }

            try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
            #expect(opened == [featured])
        }
    }

    @Test("Same-path metadata updates refresh labels, progress, active state, cover, and action payloads")
    func samePathMetadataUpdates() throws {
        let sharedPath = "/Users/reader/Books/moby_dick.epub"
        let entryV1 = LibraryEntry(
            filePath: sharedPath,
            title: "Moby-Dick",
            author: "Herman Melville",
            format: .epub,
            lastSectionIndex: 1,
            lastChunkIndex: 0,
            totalSections: 10,
            lastOpenedISO: "2026-12-11T10:00:00Z",
            bookmarks: []
        )
        let entryV2 = LibraryEntry(
            filePath: sharedPath,
            title: "Moby-Dick (Annotated)",
            author: "H. Melville",
            format: .epub,
            lastSectionIndex: 7,
            lastChunkIndex: 3,
            totalSections: 10,
            lastOpenedISO: "2026-12-12T11:55:00Z",
            bookmarks: [BookmarkEntry(sectionIndex: 7, chunkIndex: 3, label: "Chapter 8")]
        )
        let otherEntry = Self.sampleEntries()[1]
        let coverV1 = try LibraryPresentationTests.makeSolidPNGData(width: 24, height: 32)
        let coverV2 = try LibraryPresentationTests.makeSolidPNGData(width: 36, height: 48)

        var openedInWelcome: [LibraryEntry] = []
        var removedInWelcome: [LibraryEntry] = []
        let welcomeActions = LibraryActions(
            onOpenRecent: { openedInWelcome.append($0) },
            onRemoveRecent: { removedInWelcome.append($0) }
        )

        // Welcome view: sharedPath in recent list (second position)
        let (welcomeWindow, welcomeHosting) = Self.makeHostedWindow(
            rootView: LibraryWelcomeView(
                state: LibraryViewState(
                    entries: [otherEntry, entryV1],
                    availability: .ready,
                    coverImagesByPath: [sharedPath: coverV1]
                ),
                actions: welcomeActions
            )
            .readerThemeStyle(ReaderThemeStyle(theme: .light))
        )
        defer { welcomeWindow.close() }

        let initialWelcomeRow = try #require(
            Self.findButton(
                withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: sharedPath),
                in: welcomeHosting
            )
        )
        let initialLabel = initialWelcomeRow.label ?? ""
        #expect(initialLabel.contains("Moby-Dick"))
        #expect(initialLabel.contains("Chapter 2 of 10"))
        #expect(!initialLabel.contains("Annotated"))
        #expect(!initialLabel.contains("Currently open"))

        // Update state with same filePath but updated metadata, active flag, and cover bytes
        welcomeHosting.rootView = LibraryWelcomeView(
            state: LibraryViewState(
                entries: [otherEntry, entryV2],
                availability: .ready,
                activeDocumentPath: sharedPath,
                coverImagesByPath: [sharedPath: coverV2]
            ),
            actions: welcomeActions
        )
        .readerThemeStyle(ReaderThemeStyle(theme: .light))
        Self.refreshHosted(welcomeHosting)

        let updatedWelcomeRow = try #require(
            Self.findButton(
                withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: sharedPath),
                in: welcomeHosting
            )
        )
        let updatedLabel = updatedWelcomeRow.label ?? ""
        #expect(updatedLabel.contains("Moby-Dick (Annotated)"))
        #expect(updatedLabel.contains("by H. Melville"))
        #expect(updatedLabel.contains("Chapter 8 of 10"))
        #expect(updatedLabel.contains("1 bookmark"))
        #expect(updatedLabel.contains("Currently open"))

        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: sharedPath),
            in: welcomeHosting
        )
        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.welcomeRecentRemoveButton(for: sharedPath),
            in: welcomeHosting
        )
        #expect(openedInWelcome == [entryV2])
        #expect(removedInWelcome == [entryV2])

        // Sidebar view: same-path metadata update
        var openedInSidebar: [LibraryEntry] = []
        let sidebarActions = LibraryActions(onOpenRecent: { openedInSidebar.append($0) })
        let (sidebarWindow, sidebarHosting) = Self.makeHostedWindow(
            rootView: LibrarySidebarContentView(
                state: LibraryViewState(entries: [entryV1], availability: .ready),
                actions: sidebarActions
            )
            .readerThemeStyle(ReaderThemeStyle(theme: .sepia)),
            size: NSSize(width: 280, height: 500)
        )
        defer { sidebarWindow.close() }

        sidebarHosting.rootView = LibrarySidebarContentView(
            state: LibraryViewState(
                entries: [entryV2],
                availability: .ready,
                activeDocumentPath: sharedPath
            ),
            actions: sidebarActions
        )
        .readerThemeStyle(ReaderThemeStyle(theme: .sepia))
        Self.refreshHosted(sidebarHosting)

        let updatedSidebarRow = try #require(
            Self.findButton(
                withIdentifier: LibraryAccessibilityID.sidebarOpenButton(for: sharedPath),
                in: sidebarHosting
            )
        )
        let sidebarLabel = updatedSidebarRow.label ?? ""
        #expect(sidebarLabel.contains("Moby-Dick (Annotated)"))
        #expect(sidebarLabel.contains("Chapter 8 of 10"))
        #expect(sidebarLabel.contains("Currently open"))

        try Self.pressButton(
            withIdentifier: LibraryAccessibilityID.sidebarOpenButton(for: sharedPath),
            in: sidebarHosting
        )
        #expect(openedInSidebar == [entryV2])
    }

    @Test("Removing featured entry promotes the next recent entry into the hero without duplication")
    func featuredPromotionAfterRemoval() throws {
        let entries = Self.sampleEntries()
        let first = entries[0]
        let second = entries[1]
        let third = entries[2]

        var opened: [LibraryEntry] = []
        var removed: [LibraryEntry] = []
        let actions = LibraryActions(
            onOpenRecent: { opened.append($0) },
            onRemoveRecent: { removed.append($0) }
        )

        let (window, hosting) = Self.makeHostedWindow(
            rootView: LibraryWelcomeView(
                state: LibraryViewState(entries: [first, second, third], availability: .ready),
                actions: actions
            )
            .readerThemeStyle(ReaderThemeStyle(theme: .dark))
        )
        defer { window.close() }

        // Remove featured (first)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomeFeaturedRemoveAction, in: hosting)
        #expect(removed == [first])

        // Shell updates entries to [second, third]: second is promoted to featured hero
        hosting.rootView = LibraryWelcomeView(
            state: LibraryViewState(entries: [second, third], availability: .ready),
            actions: actions
        )
        .readerThemeStyle(ReaderThemeStyle(theme: .dark))
        Self.refreshHosted(hosting)

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeRecentList, in: hosting) != nil)
        #expect(Self.findButton(withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: first.filePath), in: hosting) == nil)
        #expect(Self.findButton(withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: second.filePath), in: hosting) == nil)
        #expect(Self.findButton(withIdentifier: LibraryAccessibilityID.welcomeRecentOpenButton(for: third.filePath), in: hosting) != nil)

        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
        #expect(opened == [second])

        // Remove promoted featured (second)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomeFeaturedRemoveAction, in: hosting)
        #expect(removed == [first, second])

        // Shell updates entries to [third]: third is promoted to featured hero and recent list disappears
        hosting.rootView = LibraryWelcomeView(
            state: LibraryViewState(entries: [third], availability: .ready),
            actions: actions
        )
        .readerThemeStyle(ReaderThemeStyle(theme: .dark))
        Self.refreshHosted(hosting)

        #expect(Self.findElement(withIdentifier: LibraryAccessibilityID.welcomeRecentList, in: hosting) == nil)
        try Self.pressButton(withIdentifier: LibraryAccessibilityID.welcomePrimaryAction, in: hosting)
        #expect(opened == [second, third])
    }
}
