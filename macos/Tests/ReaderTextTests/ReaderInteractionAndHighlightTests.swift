import AppKit
import ReaderCore
import ReaderDesign
import ReaderText
import SwiftUI
import Testing

@Suite("ReaderText Interaction, Click vs Drag, Highlighting, Auto-Scroll & Context Actions", .serialized)
@MainActor
struct ReaderInteractionAndHighlightTests {
    /// Deterministic headless `NSWindow` subclass that feeds queued `NSEvent`s directly into
    /// `NSTextView`'s real AppKit mouse-tracking loop without spinning `NSApplication`'s global runloop.
    private final class TestEventWindow: NSWindow {
        var queuedEvents: [NSEvent] = []
        var lastDequeuedEvent: NSEvent?

        override func nextEvent(
            matching mask: NSEvent.EventTypeMask,
            until expiration: Date?,
            inMode mode: RunLoop.Mode,
            dequeue deqFlag: Bool
        ) -> NSEvent? {
            if let index = queuedEvents.firstIndex(where: { mask.contains(NSEvent.EventTypeMask(type: $0.type)) }) {
                let event = deqFlag ? queuedEvents.remove(at: index) : queuedEvents[index]
                lastDequeuedEvent = event
                return event
            }
            return nil
        }
    }

    private static func ensureApplicationInitialized() {
        _ = NSApplication.shared
    }

    private static func makeSixtySentenceSection() -> DocumentSection {
        var chunks: [SpeechChunk] = []
        var paragraphs: [ParagraphBlock] = []
        for idx in 0..<30 {
            let start = chunks.count
            chunks.append(SpeechChunk(index: start, text: "First sentence."))
            chunks.append(SpeechChunk(index: start + 1, text: "Second sentence."))
            paragraphs.append(
                ParagraphBlock(index: idx, kind: .paragraph, chunkIndices: [start, start + 1])
            )
        }
        return DocumentSection(index: 0, title: "Long Chapter", paragraphs: paragraphs, chunks: chunks)
    }

    private static func makeHostedTextView(
        size: NSSize = NSSize(width: 700, height: 400),
        style: ReaderThemeStyle = ReaderThemeStyle(theme: .dark, fontSize: 16),
        actions: ReaderTextActions = .none
    ) -> (window: TestEventWindow, scrollView: NSScrollView, textView: ReaderPlatformTextView) {
        ensureApplicationInitialized()
        let pair = ReaderPlatformTextView.makeScrollablePair(
            frame: NSRect(origin: .zero, size: size),
            style: style,
            actions: actions
        )
        let window = TestEventWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = pair.scrollView
        pair.textView.currentEventProvider = { [weak window] in window?.lastDequeuedEvent }
        pair.scrollView.frame = NSRect(origin: .zero, size: size)
        pair.scrollView.layoutSubtreeIfNeeded()
        return (window, pair.scrollView, pair.textView)
    }

    private static func makeMouseEvent(
        type: NSEvent.EventType,
        windowPoint: NSPoint,
        windowNumber: Int,
        clickCount: Int = 1,
        modifierFlags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: modifierFlags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: clickCount,
                pressure: type == .leftMouseUp ? 0 : 1
            )
        )
    }

    @Test("Clicking scrolled sentence 60 activates chunk index 59 while drag selects without activating")
    func clickReadsSentence60AndDragSelects() throws {
        var activatedChunks: [Int] = []
        let actions = ReaderTextActions(
            onReadFromChunk: { activatedChunks.append($0) }
        )
        let (window, scrollView, textView) = Self.makeHostedTextView(actions: actions)
        let section = Self.makeSixtySentenceSection()
        textView.apply(section: section, style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        scrollView.layoutSubtreeIfNeeded()

        // Scroll to the end of the 60-sentence section (mirroring `reader_tests.cpp`)
        let maxScrollY = max(0, textView.bounds.height - scrollView.documentVisibleRect.height)
        #expect(maxScrollY > 0)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        #expect(scrollView.documentVisibleRect.origin.y > 0)

        // Locate visual point inside sentence 60 (index 59: the 30th "Second sentence.")
        let range59 = try #require(textView.preparedLayout.range(forChunkIndex: 59))
        let secondViewPoint = try #require(textView.viewPoint(forUTF16Offset: range59.utf16Start + 4))
        #expect(textView.chunkIndex(atViewPoint: secondViewPoint) == 59)

        let secondWindowPoint = textView.convert(secondViewPoint, to: nil)
        #expect(scrollView.hitTest(secondWindowPoint) === textView)

        let clickDown = try Self.makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: secondWindowPoint,
            windowNumber: window.windowNumber
        )
        let clickUp = try Self.makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: secondWindowPoint,
            windowNumber: window.windowNumber
        )

        // Queue mouseUp so NSTextView's real AppKit tracking loop processes the click synchronously
        window.queuedEvents.append(clickUp)
        textView.mouseDown(with: clickDown)

        #expect(activatedChunks == [59])
        activatedChunks.removeAll()

        // Drag from sentence 59 ("First sentence.") across to sentence 60 ("Second sentence.")
        let range58 = try #require(textView.preparedLayout.range(forChunkIndex: 58))
        let firstViewPoint = try #require(textView.viewPoint(forUTF16Offset: range58.utf16Start + 2))
        let firstWindowPoint = textView.convert(firstViewPoint, to: nil)

        let dragDown = try Self.makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: firstWindowPoint,
            windowNumber: window.windowNumber
        )
        let dragMove = try Self.makeMouseEvent(
            type: .leftMouseDragged,
            windowPoint: secondWindowPoint,
            windowNumber: window.windowNumber
        )
        let dragUp = try Self.makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: secondWindowPoint,
            windowNumber: window.windowNumber
        )

        window.queuedEvents.append(dragMove)
        window.queuedEvents.append(dragUp)
        textView.mouseDown(with: dragDown)

        #expect(!textView.normalizedSelectionText.isEmpty)
        #expect(textView.normalizedSelectionText.contains("sentence"))
        #expect(activatedChunks.isEmpty)

        // Clicking in empty left margin does not falsely activate a sentence
        let marginViewPoint = NSPoint(x: 4, y: secondViewPoint.y)
        #expect(textView.chunkIndex(atViewPoint: marginViewPoint) == nil)
        let marginWindowPoint = textView.convert(marginViewPoint, to: nil)
        let marginDown = try Self.makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: marginWindowPoint,
            windowNumber: window.windowNumber
        )
        let marginUp = try Self.makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: marginWindowPoint,
            windowNumber: window.windowNumber
        )
        window.queuedEvents.append(marginUp)
        textView.mouseDown(with: marginDown)
        #expect(activatedChunks.isEmpty)

        // Double-clicking a word selects it without activating Read from Here
        let doubleDown = try Self.makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: secondWindowPoint,
            windowNumber: window.windowNumber,
            clickCount: 2
        )
        let doubleUp = try Self.makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: secondWindowPoint,
            windowNumber: window.windowNumber,
            clickCount: 2
        )
        window.queuedEvents.append(doubleUp)
        textView.mouseDown(with: doubleDown)
        #expect(!textView.normalizedSelectionText.isEmpty)
        #expect(activatedChunks.isEmpty)
    }

    @Test("Clicking a Unicode sentence with emoji and combining marks activates the exact chunk")
    func clickUnicodeSentenceWithEmojiAndCombiningMarks() throws {
        var activatedChunks: [Int] = []
        let actions = ReaderTextActions(onReadFromChunk: { activatedChunks.append($0) })
        let (window, scrollView, textView) = Self.makeHostedTextView(actions: actions)
        let section = DocumentSection(
            index: 0,
            title: "Unicode Click",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .quote, chunkIndices: [0, 1]),
            ],
            chunks: [
                SpeechChunk(index: 0, text: "Cafe\u{0301} 👩‍👩‍👧‍👦 music."),
                SpeechChunk(index: 1, text: "🎧 Second emoji sentence."),
            ]
        )
        textView.apply(section: section, style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        scrollView.layoutSubtreeIfNeeded()

        let range1 = try #require(textView.preparedLayout.range(forChunkIndex: 1))
        let targetViewPoint = try #require(textView.viewPoint(forUTF16Offset: range1.utf16Start + 4))
        let targetWindowPoint = textView.convert(targetViewPoint, to: nil)

        let down = try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: targetWindowPoint, windowNumber: window.windowNumber)
        let up = try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: targetWindowPoint, windowNumber: window.windowNumber)
        window.queuedEvents.append(up)
        textView.mouseDown(with: down)

        #expect(activatedChunks == [1])
    }

    @Test("Pointer click/drag classifier rejects drags, modifier clicks, double clicks, and selections")
    func pointerClickDragClassifierEdgeCases() {
        var classifier = PointerClickDragClassifier(dragThreshold: 4.0)

        // Clean single click within threshold and no selection
        classifier.beginPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, clickCount: 1, hasModifierKeys: false)
        classifier.recordDrag(to: CGPoint(x: 101, y: 101))
        let singleClick = classifier.endPress(at: CGPoint(x: 101, y: 101), isPrimaryButton: true, hasTextSelection: false)
        #expect(singleClick)

        // Drag away and return to start still suppressed
        classifier.beginPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, clickCount: 1, hasModifierKeys: false)
        classifier.recordDrag(to: CGPoint(x: 130, y: 100))
        let dragAndReturn = classifier.endPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, hasTextSelection: false)
        #expect(!dragAndReturn)

        // Modifier click (Shift-click) suppressed
        classifier.beginPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, clickCount: 1, hasModifierKeys: true)
        let modifierClick = classifier.endPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, hasTextSelection: false)
        #expect(!modifierClick)

        // Double click suppressed
        classifier.beginPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, clickCount: 2, hasModifierKeys: false)
        let doubleClick = classifier.endPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, hasTextSelection: false)
        #expect(!doubleClick)

        // Non-empty text selection suppressed
        classifier.beginPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, clickCount: 1, hasModifierKeys: false)
        let selectionClick = classifier.endPress(at: CGPoint(x: 100, y: 100), isPrimaryButton: true, hasTextSelection: true)
        #expect(!selectionClick)
    }

    @Test("Simultaneous highlight updates efficiently via temporary attributes and auto-scrolls without losing selection")
    func simultaneousHighlightAndAutoScrollPreservesSelection() throws {
        let darkStyle = ReaderThemeStyle(theme: .dark, fontSize: 16)
        let (_, scrollView, textView) = Self.makeHostedTextView(style: darkStyle)
        let section = Self.makeSixtySentenceSection()
        textView.apply(section: section, style: darkStyle)
        #expect(textView.textStorageReloadCount == 1)

        // User selects chunk 0 text
        let range0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(range0.utf16Range)
        #expect(textView.normalizedSelectionText == "First sentence.")

        // Highlight chunk 1: verify temporary attributes & zero text storage reload
        textView.updateHighlight(chunkIndex: 1, scroll: false)
        #expect(textView.textStorageReloadCount == 1)
        #expect(textView.highlightedChunkIndex == 1)

        let range1 = try #require(textView.preparedLayout.range(forChunkIndex: 1))
        let layoutManager = try #require(textView.layoutManager)
        var effectiveRange = NSRange()
        let attrs1 = layoutManager.temporaryAttributes(
            atCharacterIndex: range1.utf16Start,
            effectiveRange: &effectiveRange
        )
        #expect(effectiveRange == range1.utf16Range)
        #expect((attrs1[.backgroundColor] as? NSColor) == darkStyle.palette.highlightBackground.nsColor)
        #expect((attrs1[.foregroundColor] as? NSColor) == darkStyle.palette.highlightForeground.nsColor)
        #expect((attrs1[.underlineColor] as? NSColor) == darkStyle.palette.playbackAccent.nsColor)
        #expect((attrs1[.underlineStyle] as? Int) == NSUnderlineStyle.single.rawValue)

        // User selection on chunk 0 remained untouched!
        #expect(textView.selectedRange() == range0.utf16Range)
        #expect(textView.normalizedSelectionText == "First sentence.")

        // Advance highlight down to chunk 55 with auto-scroll enabled
        textView.updateHighlight(chunkIndex: 55, scroll: true)
        #expect(textView.textStorageReloadCount == 1)
        #expect(scrollView.documentVisibleRect.origin.y > 0)

        // Old highlight on chunk 1 was cleanly cleared
        let clearedAttrs = layoutManager.temporaryAttributes(atCharacterIndex: range1.utf16Start, effectiveRange: nil)
        #expect(clearedAttrs[.backgroundColor] == nil)
        #expect(clearedAttrs[.underlineStyle] == nil)

        // New highlight on chunk 55 is active
        let range55 = try #require(textView.preparedLayout.range(forChunkIndex: 55))
        let attrs55 = layoutManager.temporaryAttributes(atCharacterIndex: range55.utf16Start, effectiveRange: nil)
        #expect((attrs55[.underlineColor] as? NSColor) == ThemeColor(hex: "#85E5CA").nsColor)

        // User selection STILL intact after auto-scroll!
        #expect(textView.selectedRange() == range0.utf16Range)
        #expect(textView.normalizedSelectionText == "First sentence.")

        // Switching to High Contrast Sepia preserves selection and upgrades underline to .thick
        let highContrastSepia = ReaderThemeStyle(
            theme: .sepia,
            fontSize: 18,
            accessibility: ReaderAccessibilityPreferences(contrast: .increased, reduceMotion: true)
        )
        textView.apply(layout: textView.preparedLayout, style: highContrastSepia, resetScroll: false)
        #expect(textView.selectedRange() == range0.utf16Range)
        let sepiaAttrs = layoutManager.temporaryAttributes(atCharacterIndex: range55.utf16Start, effectiveRange: nil)
        #expect((sepiaAttrs[.underlineStyle] as? Int) == NSUnderlineStyle.thick.rawValue)
        #expect((sepiaAttrs[.underlineColor] as? NSColor) == highContrastSepia.palette.playbackAccent.nsColor)
    }

    @Test("Context menu, selection normalization, keyboard access, and VoiceOver actions work end-to-end")
    func contextMenuKeyboardAndAccessibilityActions() throws {
        var readChunks: [Int] = []
        var readSelections: [String] = []
        var bookmarkedChunks: [Int] = []
        var selectionChanges: [String] = []

        let actions = ReaderTextActions(
            onReadFromChunk: { readChunks.append($0) },
            onReadSelectedText: { readSelections.append($0) },
            onBookmarkChunk: { bookmarkedChunks.append($0) },
            onSelectionChange: { selectionChanges.append($0) }
        )

        let (_, _, textView) = Self.makeHostedTextView(actions: actions)
        let section = DocumentSection(
            index: 0,
            title: "Actions Section",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0, 1]),
            ],
            chunks: [
                SpeechChunk(index: 0, text: "First sentence."),
                SpeechChunk(index: 1, text: "Second sentence."),
            ]
        )
        textView.apply(section: section, style: ReaderThemeStyle(theme: .dark, fontSize: 16))

        // Selection normalization matching ReaderView::selectionText()
        #expect(
            ReaderTextLayoutBuilder.normalizeSelectionText("  Hello\u{2029}World\u{2028}Line  ") == "Hello\nWorld\nLine"
        )

        // Context menu with chunk target and NO selection
        let menuNoSel = textView.buildContextMenu(forChunkIndex: 1)
        let nonSeparatorTitles = menuNoSel.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(nonSeparatorTitles == [
            ReaderContextMenuTitle.readFromHere,
            ReaderContextMenuTitle.readSelectedText,
            ReaderContextMenuTitle.bookmarkThisPassage,
            ReaderContextMenuTitle.copy,
            ReaderContextMenuTitle.selectAll,
        ])
        #expect(menuNoSel.item(withTitle: ReaderContextMenuTitle.readFromHere)?.isEnabled == true)
        #expect(menuNoSel.item(withTitle: ReaderContextMenuTitle.readSelectedText)?.isEnabled == false)
        #expect(menuNoSel.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.isEnabled == true)
        #expect(menuNoSel.item(withTitle: ReaderContextMenuTitle.copy)?.isEnabled == false)
        #expect(menuNoSel.item(withTitle: ReaderContextMenuTitle.selectAll)?.isEnabled == true)

        // Invoke Read from Here and Bookmark This Passage
        let readHereItem = try #require(menuNoSel.item(withTitle: ReaderContextMenuTitle.readFromHere))
        let bookmarkItem = try #require(menuNoSel.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage))
        _ = (readHereItem.target as AnyObject?)?.perform(readHereItem.action, with: readHereItem)
        _ = (bookmarkItem.target as AnyObject?)?.perform(bookmarkItem.action, with: bookmarkItem)
        #expect(readChunks == [1])
        #expect(bookmarkedChunks == [1])

        // Select text and verify Read Selected Text, Copy, and Select All
        let range1 = try #require(textView.preparedLayout.range(forChunkIndex: 1))
        textView.setSelectedRange(range1.utf16Range)
        #expect(selectionChanges.last == "Second sentence.")

        let menuWithSel = textView.buildContextMenu(forChunkIndex: 1)
        #expect(menuWithSel.item(withTitle: ReaderContextMenuTitle.readSelectedText)?.isEnabled == true)
        #expect(menuWithSel.item(withTitle: ReaderContextMenuTitle.copy)?.isEnabled == true)

        let readSelItem = try #require(menuWithSel.item(withTitle: ReaderContextMenuTitle.readSelectedText))
        _ = (readSelItem.target as AnyObject?)?.perform(readSelItem.action, with: readSelItem)
        #expect(readSelections == ["Second sentence."])

        // Select All selects entire document text
        let selectAllItem = try #require(menuWithSel.item(withTitle: ReaderContextMenuTitle.selectAll))
        _ = (selectAllItem.target as AnyObject?)?.perform(selectAllItem.action, with: selectAllItem)
        #expect(textView.selectedRange().length == textView.preparedLayout.utf16Length)

        // Keyboard activation: selection present -> Read Selected Text; caret only -> Read from Here
        textView.setSelectedRange(range1.utf16Range)
        #expect(textView.triggerPrimaryKeyboardActivation())
        #expect(readSelections == ["Second sentence.", "Second sentence."])

        let range0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(NSRange(location: range0.utf16Start + 2, length: 0))
        #expect(textView.triggerPrimaryKeyboardActivation())
        #expect(readChunks == [1, 0])

        // Real NSEvent keyDown shortcuts: Return reads caret chunk, Cmd+Shift+B bookmarks it
        let returnEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            )
        )
        textView.keyDown(with: returnEvent)
        #expect(readChunks == [1, 0, 0])

        let bookmarkShortcut = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command, .shift],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: "B",
                charactersIgnoringModifiers: "b",
                isARepeat: false,
                keyCode: 11
            )
        )
        textView.keyDown(with: bookmarkShortcut)
        #expect(bookmarkedChunks == [1, 0])

        // Placeholder section disables chunk-specific context actions
        let placeholderSection = DocumentSection(index: 1, title: "Scan", paragraphs: [], chunks: [], needsOCR: true)
        textView.apply(section: placeholderSection, style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        let placeholderMenu = textView.buildContextMenu(forChunkIndex: nil)
        #expect(placeholderMenu.item(withTitle: ReaderContextMenuTitle.readFromHere)?.isEnabled == false)
        #expect(placeholderMenu.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.isEnabled == false)
        #expect(placeholderMenu.item(withTitle: ReaderContextMenuTitle.selectAll)?.isEnabled == true)

        // VoiceOver metadata reflects section & OCR placeholder state
        let label = try #require(textView.accessibilityLabel())
        #expect(label.contains("Scan"))
        #expect(label.contains("OCR"))
    }

    private static func findPlatformTextView(in view: NSView) -> ReaderPlatformTextView? {
        if let textView = view as? ReaderPlatformTextView {
            return textView
        }
        if let scrollView = view as? NSScrollView,
           let docView = scrollView.documentView,
           let found = findPlatformTextView(in: docView) {
            return found
        }
        for subview in view.subviews {
            if let found = findPlatformTextView(in: subview) {
                return found
            }
        }
        return nil
    }

    private static func makeHostedSwiftUIWindow<Content: View>(
        rootView: Content,
        size: NSSize = NSSize(width: 700, height: 420)
    ) -> (window: TestEventWindow, hosting: NSHostingView<Content>) {
        ensureApplicationInitialized()
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = TestEventWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    private static func spinMainRunLoopBriefly() {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }

    private static func pumpMainRunLoop(
        timeout: TimeInterval = 2.5,
        until condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            spinMainRunLoopBriefly()
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        spinMainRunLoopBriefly()
        return condition()
    }

    @Test("Equal-content identity changes reset selection, scroll, gesture, and highlight while typography reflow anchors visible UTF-16 offset")
    func equalContentIdentityChangeResetsAndTypographyReflowAnchors() throws {
        var activatedChunks: [Int] = []
        let actions = ReaderTextActions(onReadFromChunk: { activatedChunks.append($0) })
        let darkStyle = ReaderThemeStyle(theme: .dark, fontSize: 16)
        let (window, scrollView, textView) = Self.makeHostedTextView(style: darkStyle, actions: actions)
        let section = Self.makeSixtySentenceSection()
        let layout = ReaderTextLayoutBuilder.build(section: section)

        textView.apply(layout: layout, style: darkStyle, resetScroll: true, identityChanged: true)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        scrollView.layoutSubtreeIfNeeded()

        // Scroll halfway down and record the visible UTF-16 anchor before typography reflow
        let maxScrollY = max(0, textView.bounds.height - scrollView.documentVisibleRect.height)
        #expect(maxScrollY > 100)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY * 0.5))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        let anchorBeforeReflow = try #require(textView.topVisibleUTF16Offset)
        #expect(anchorBeforeReflow > 0)
        let scrollYBeforeReflow = scrollView.documentVisibleRect.origin.y

        // Select chunk 0 and highlight chunk 20
        let range0 = try #require(layout.range(forChunkIndex: 0))
        textView.setSelectedRange(range0.utf16Range)
        textView.updateHighlight(chunkIndex: 20, scroll: false)

        // Typography reflow (16pt -> 26pt) on the SAME document/section preserves selection, highlight,
        // and anchors the visible UTF-16 offset rather than drifting to an earlier paragraph
        let largerSepia = ReaderThemeStyle(theme: .sepia, fontSize: 26)
        textView.apply(layout: layout, style: largerSepia, resetScroll: false, identityChanged: false)
        #expect(textView.selectedRange() == range0.utf16Range)
        #expect(textView.highlightedChunkIndex == 20)
        let anchorAfterReflow = try #require(textView.topVisibleUTF16Offset)
        #expect(abs(anchorAfterReflow - anchorBeforeReflow) <= 40)
        #expect(scrollView.documentVisibleRect.origin.y > scrollYBeforeReflow)

        // Begin a pointer click (mouseDown without mouseUp yet) so gestureClassifier holds an active press
        let range20 = try #require(layout.range(forChunkIndex: 20))
        let clickPoint = try #require(textView.viewPoint(forUTF16Offset: range20.utf16Start + 2))
        let clickWindowPoint = textView.convert(clickPoint, to: nil)
        let pendingDown = try Self.makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: clickWindowPoint,
            windowNumber: window.windowNumber
        )
        textView.mouseDown(with: pendingDown)

        // Equal-content identity change (same layout AND same style!) MUST still reset selection,
        // scroll, gesture state, and highlight
        textView.apply(layout: layout, style: largerSepia, resetScroll: true, identityChanged: true)
        #expect(textView.selectedRange().length == 0)
        #expect(scrollView.documentVisibleRect.origin.y == 0)
        #expect(textView.highlightedChunkIndex == nil)
        #expect(textView.highlightedUTF16Range == nil)
        let layoutManager = try #require(textView.layoutManager)
        let clearedAttrs = layoutManager.temporaryAttributes(atCharacterIndex: range20.utf16Start, effectiveRange: nil)
        #expect(clearedAttrs[.backgroundColor] == nil)

        // Releasing the mouse after the identity reset must NOT fire a stale click
        let staleUp = try Self.makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: clickWindowPoint,
            windowNumber: window.windowNumber
        )
        textView.mouseUp(with: staleUp)
        #expect(activatedChunks.isEmpty)

        // Equal-content identity change WITH simultaneous style change must ALSO reset (not preserve)
        textView.setSelectedRange(range0.utf16Range)
        textView.updateHighlight(chunkIndex: 1, scroll: false)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 120))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        textView.apply(layout: layout, style: darkStyle, resetScroll: true, identityChanged: true)
        #expect(textView.selectedRange().length == 0)
        #expect(scrollView.documentVisibleRect.origin.y == 0)
        #expect(textView.highlightedChunkIndex == nil)
        #expect(textView.highlightedUTF16Range == nil)
    }

    @Test("VoiceOver custom actions resolve live caret target across sentences without playback changes and reject unavailable targets")
    func voiceOverActionsResolveLiveCaretAndRejectUnavailable() throws {
        var readChunks: [Int] = []
        var bookmarkedChunks: [Int] = []
        var readSelections: [String] = []
        let actions = ReaderTextActions(
            onReadFromChunk: { readChunks.append($0) },
            onReadSelectedText: { readSelections.append($0) },
            onBookmarkChunk: { bookmarkedChunks.append($0) }
        )

        let (_, _, textView) = Self.makeHostedTextView(actions: actions)
        let section = DocumentSection(
            index: 0,
            title: "VoiceOver Chapter",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0, 1, 2]),
            ],
            chunks: [
                SpeechChunk(index: 0, text: "Sentence zero."),
                SpeechChunk(index: 1, text: "Sentence one."),
                SpeechChunk(index: 2, text: "Sentence two."),
            ]
        )
        textView.apply(section: section, style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        // Pin playback highlight at chunk 0 and never change it while moving caret
        textView.updateHighlight(chunkIndex: 0, scroll: false)

        // Capture VoiceOver custom actions BEFORE moving the caret
        let initialActions = try #require(textView.accessibilityCustomActions())
        let capturedReadAction = try #require(initialActions.first { $0.name == ReaderContextMenuTitle.readFromHere })
        let capturedBookmarkAction = try #require(initialActions.first { $0.name == ReaderContextMenuTitle.bookmarkThisPassage })
        let capturedSelectionAction = try #require(initialActions.first { $0.name == ReaderContextMenuTitle.readSelectedText })

        // With empty selection, Read Selected Text rejects unavailable target
        #expect(capturedSelectionAction.handler?() == false)
        #expect(readSelections.isEmpty)

        // Move caret to sentence 2 WITHOUT changing playback highlight (still chunk 0)
        let range2 = try #require(textView.preparedLayout.range(forChunkIndex: 2))
        textView.setSelectedRange(NSRange(location: range2.utf16Start + 2, length: 0))
        #expect(textView.highlightedChunkIndex == 0)

        // Both previously captured and freshly fetched actions resolve live target chunk 2
        #expect(capturedReadAction.handler?() == true)
        #expect(capturedBookmarkAction.handler?() == true)
        #expect(readChunks == [2])
        #expect(bookmarkedChunks == [2])

        // Move caret to sentence 1 WITHOUT changing playback highlight
        let range1 = try #require(textView.preparedLayout.range(forChunkIndex: 1))
        textView.setSelectedRange(NSRange(location: range1.utf16Start + 1, length: 0))
        let refreshedActions = try #require(textView.accessibilityCustomActions())
        let refreshedReadAction = try #require(refreshedActions.first { $0.name == ReaderContextMenuTitle.readFromHere })
        #expect(refreshedReadAction.handler?() == true)
        #expect(readChunks == [2, 1])

        // Select sentence 1 text -> Read Selected Text succeeds with live selection
        textView.setSelectedRange(range1.utf16Range)
        #expect(capturedSelectionAction.handler?() == true)
        #expect(readSelections == ["Sentence one."])

        // Switch to OCR placeholder section (0 spoken chunks): captured chunk actions MUST reject
        let placeholder = DocumentSection(index: 1, title: "Scan", paragraphs: [], chunks: [], needsOCR: true)
        textView.apply(section: placeholder, style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        #expect(capturedReadAction.handler?() == false)
        #expect(capturedBookmarkAction.handler?() == false)
        #expect(readChunks == [2, 1])
        #expect(bookmarkedChunks == [2])
        let placeholderActions = textView.accessibilityCustomActions() ?? []
        #expect(!placeholderActions.contains { $0.name == ReaderContextMenuTitle.readFromHere })
        #expect(!placeholderActions.contains { $0.name == ReaderContextMenuTitle.bookmarkThisPassage })

        // Pending cleared state rejects all captured actions and advertises none
        textView.apply(section: section, style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        textView.setSelectedRange(range1.utf16Range)
        textView.clearForPendingSection(style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        #expect(capturedReadAction.handler?() == false)
        #expect(capturedBookmarkAction.handler?() == false)
        #expect(capturedSelectionAction.handler?() == false)
        #expect((textView.accessibilityCustomActions() ?? []).isEmpty)
    }

    @Test("Pointer context menu outside sentences has no caret fallback while keyboard invocation keeps caret target")
    func pointerContextMenuNoCaretFallbackVsKeyboardInvocation() throws {
        let (window, scrollView, textView) = Self.makeHostedTextView()
        let section = DocumentSection(
            index: 0,
            title: "Context Menu Semantics",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .quote, chunkIndices: [0, 1]),
                ParagraphBlock(index: 1, kind: .caption, chunkIndices: [], unchunkedText: "Non-spoken figure caption."),
            ],
            chunks: [
                SpeechChunk(index: 0, text: "First spoken sentence."),
                SpeechChunk(index: 1, text: "Second spoken sentence."),
            ]
        )
        textView.apply(section: section, style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        scrollView.layoutSubtreeIfNeeded()

        // Place caret inside sentence 0 AND highlight sentence 0
        let range0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(NSRange(location: range0.utf16Start + 3, length: 0))
        textView.updateHighlight(chunkIndex: 0, scroll: false)
        #expect(textView.activeCaretChunkIndex == 0)

        // 1. Right-click in empty left margin -> Read from Here & Bookmark MUST be disabled (NO caret fallback!)
        let range0Point = try #require(textView.viewPoint(forUTF16Offset: range0.utf16Start + 3))
        let marginWindowPoint = textView.convert(NSPoint(x: 4, y: range0Point.y), to: nil)
        let marginRightClick = try Self.makeMouseEvent(
            type: .rightMouseDown,
            windowPoint: marginWindowPoint,
            windowNumber: window.windowNumber
        )
        let marginMenu = try #require(textView.menu(for: marginRightClick))
        #expect(marginMenu.item(withTitle: ReaderContextMenuTitle.readFromHere)?.isEnabled == false)
        #expect(marginMenu.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.isEnabled == false)
        #expect(marginMenu.item(withTitle: ReaderContextMenuTitle.readSelectedText)?.isEnabled == false)
        #expect(marginMenu.item(withTitle: ReaderContextMenuTitle.copy)?.isEnabled == false)
        #expect(marginMenu.item(withTitle: ReaderContextMenuTitle.selectAll)?.isEnabled == true)

        // 1b. Right-click in empty margin WITH active selection keeps Read Selected Text & Copy enabled,
        //     while Read from Here & Bookmark remain disabled (matching desktop/reader_view.cpp:194-204)
        textView.setSelectedRange(range0.utf16Range)
        let marginMenuWithSel = try #require(textView.menu(for: marginRightClick))
        #expect(marginMenuWithSel.item(withTitle: ReaderContextMenuTitle.readFromHere)?.isEnabled == false)
        #expect(marginMenuWithSel.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.isEnabled == false)
        #expect(marginMenuWithSel.item(withTitle: ReaderContextMenuTitle.readSelectedText)?.isEnabled == true)
        #expect(marginMenuWithSel.item(withTitle: ReaderContextMenuTitle.copy)?.isEnabled == true)
        #expect(marginMenuWithSel.item(withTitle: ReaderContextMenuTitle.selectAll)?.isEnabled == true)
        textView.setSelectedRange(NSRange(location: range0.utf16Start + 3, length: 0))

        // 2. Right-click on unchunked caption -> Read from Here & Bookmark MUST also be disabled
        let captionPara = textView.preparedLayout.paragraphs[1]
        let captionPoint = try #require(textView.viewPoint(forUTF16Offset: captionPara.utf16Range.location + 2))
        let captionRightClick = try Self.makeMouseEvent(
            type: .rightMouseDown,
            windowPoint: textView.convert(captionPoint, to: nil),
            windowNumber: window.windowNumber
        )
        let captionMenu = try #require(textView.menu(for: captionRightClick))
        #expect(captionMenu.item(withTitle: ReaderContextMenuTitle.readFromHere)?.isEnabled == false)
        #expect(captionMenu.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.isEnabled == false)

        // 3. Right-click directly on sentence 1 -> targets sentence 1 (not caret sentence 0)
        let range1 = try #require(textView.preparedLayout.range(forChunkIndex: 1))
        let sentence1Point = try #require(textView.viewPoint(forUTF16Offset: range1.utf16Start + 4))
        let sentence1RightClick = try Self.makeMouseEvent(
            type: .rightMouseDown,
            windowPoint: textView.convert(sentence1Point, to: nil),
            windowNumber: window.windowNumber
        )
        let sentence1Menu = try #require(textView.menu(for: sentence1RightClick))
        #expect(sentence1Menu.item(withTitle: ReaderContextMenuTitle.readFromHere)?.isEnabled == true)
        #expect((sentence1Menu.item(withTitle: ReaderContextMenuTitle.readFromHere)?.representedObject as? Int) == 1)
        #expect(sentence1Menu.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.isEnabled == true)
        #expect((sentence1Menu.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.representedObject as? Int) == 1)

        // 4. Keyboard context menu keeps caret target (sentence 0)
        let keyboardMenu = textView.buildKeyboardContextMenu()
        #expect(keyboardMenu.item(withTitle: ReaderContextMenuTitle.readFromHere)?.isEnabled == true)
        #expect((keyboardMenu.item(withTitle: ReaderContextMenuTitle.readFromHere)?.representedObject as? Int) == 0)
        #expect(keyboardMenu.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.isEnabled == true)
        #expect((keyboardMenu.item(withTitle: ReaderContextMenuTitle.bookmarkThisPassage)?.representedObject as? Int) == 0)

        let keyMenuEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            )
        )
        let keyEventMenu = try #require(textView.menu(for: keyMenuEvent))
        #expect((keyEventMenu.item(withTitle: ReaderContextMenuTitle.readFromHere)?.representedObject as? Int) == 0)
    }

    @Test("SwiftUI ReaderTextView clears stale text and blocks new callbacks during navigation and OCR replacement")
    func swiftUIHostedNavigationAndOCRReplacement() async throws {
        var sectionAChunks: [Int] = []
        var sectionBChunks: [Int] = []
        var ocrChunks: [Int] = []

        let sectionA = DocumentSection(
            index: 0,
            title: "Chapter A",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Alpha chapter text.")]
        )
        let sectionB = DocumentSection(
            index: 1,
            title: "Chapter B",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0, 1])],
            chunks: [
                SpeechChunk(index: 0, text: "Beta first sentence."),
                SpeechChunk(index: 1, text: "Beta second sentence."),
            ]
        )
        let scannedSection = DocumentSection(
            index: 2,
            title: "Scanned Page",
            paragraphs: [],
            chunks: [],
            needsOCR: true
        )
        let ocrReplacedSection = DocumentSection(
            index: 2,
            title: "Scanned Page",
            paragraphs: [ParagraphBlock(index: 0, kind: .ocr, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Recognized offline OCR line.", isOCR: true)],
            needsOCR: false,
            ocrApplied: true
        )

        let actionsA = ReaderTextActions(onReadFromChunk: { sectionAChunks.append($0) })
        let actionsB = ReaderTextActions(onReadFromChunk: { sectionBChunks.append($0) })
        let actionsOCR = ReaderTextActions(onReadFromChunk: { ocrChunks.append($0) })

        let (window, hosting) = Self.makeHostedSwiftUIWindow(
            rootView: ReaderTextView(
                documentID: DocumentID(rawValue: 1),
                section: sectionA,
                highlightedChunkIndex: 0,
                precomputedLayout: ReaderTextLayoutBuilder.build(section: sectionA, documentID: DocumentID(rawValue: 1)),
                actions: actionsA
            )
            .readerTheme(.dark, fontSize: 16)
        )

        let textView = try #require(Self.findPlatformTextView(in: hosting))
        textView.currentEventProvider = { [weak window] in window?.lastDequeuedEvent }
        #expect(textView.string == "Alpha chapter text.")
        #expect(!textView.isPendingSection)

        // Verify clicking Chapter A fires actionsA
        let rangeA0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        let pointA0 = try #require(textView.viewPoint(forUTF16Offset: rangeA0.utf16Start + 2))
        let winPointA0 = textView.convert(pointA0, to: nil)
        window.queuedEvents.append(try Self.makeMouseEvent(type: .leftMouseUp, windowPoint: winPointA0, windowNumber: window.windowNumber))
        textView.mouseDown(with: try Self.makeMouseEvent(type: .leftMouseDown, windowPoint: winPointA0, windowNumber: window.windowNumber))
        #expect(sectionAChunks == [0])

        // Navigate to Chapter B WITHOUT precomputed layout and with NEW callbacks (actionsB)
        hosting.rootView = ReaderTextView(
            documentID: DocumentID(rawValue: 1),
            section: sectionB,
            highlightedChunkIndex: 1,
            precomputedLayout: nil,
            actions: actionsB
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        // Immediately before async preparation completes: stale Chapter A text is cleared and actionsB are disabled
        #expect(textView.isPendingSection)
        #expect(textView.string.isEmpty)
        #expect(!textView.isSelectable)
        #expect(!textView.triggerPrimaryKeyboardActivation())
        #expect((textView.accessibilityCustomActions() ?? []).isEmpty)
        #expect(sectionBChunks.isEmpty)

        // Wait for async preparation of Chapter B to complete
        let readyB = await Self.pumpMainRunLoop { !textView.isPendingSection && textView.string.contains("Beta second sentence.") }
        #expect(readyB)
        #expect(textView.highlightedChunkIndex == 1)

        // Now actionsB fire accurately for Chapter B's chunks
        let rangeB1 = try #require(textView.preparedLayout.range(forChunkIndex: 1))
        textView.setSelectedRange(NSRange(location: rangeB1.utf16Start + 2, length: 0))
        #expect(textView.triggerPrimaryKeyboardActivation())
        #expect(sectionBChunks == [1])

        // Transition to scanned placeholder then replace with OCR result
        hosting.rootView = ReaderTextView(
            documentID: DocumentID(rawValue: 1),
            section: scannedSection,
            highlightedChunkIndex: nil,
            precomputedLayout: ReaderTextLayoutBuilder.build(section: scannedSection, documentID: DocumentID(rawValue: 1)),
            actions: .none
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.string == ReaderTextLayoutBuilder.ocrPlaceholderMessage)
        #expect(!textView.isPendingSection)

        hosting.rootView = ReaderTextView(
            documentID: DocumentID(rawValue: 1),
            section: ocrReplacedSection,
            highlightedChunkIndex: 0,
            precomputedLayout: nil,
            actions: actionsOCR
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.isPendingSection)
        #expect(textView.string.isEmpty)
        #expect(!textView.triggerPrimaryKeyboardActivation())
        #expect(ocrChunks.isEmpty)

        let readyOCR = await Self.pumpMainRunLoop { !textView.isPendingSection && textView.string.contains("Recognized offline OCR line.") }
        #expect(readyOCR)
        #expect(textView.string.hasPrefix(ReaderTextLayoutBuilder.ocrTagMarker))
        #expect(textView.highlightedChunkIndex == 0)
        #expect(textView.triggerPrimaryKeyboardActivation())
        #expect(ocrChunks == [0])
    }

    @Test("SwiftUI ReaderTextView rejects mismatched precomputed layouts and restarts async preparation when precomputed input is removed")
    func swiftUIHostedPrecomputedValidationAndRemovalRestart() async throws {
        var activatedChunks: [Int] = []
        let doc1 = DocumentID(rawValue: 1)
        let doc2 = DocumentID(rawValue: 2)
        let sectionA = DocumentSection(
            index: 0,
            title: "Section A",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Section A body.")]
        )
        let sectionB = DocumentSection(
            index: 1,
            title: "Section B",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Section B body.")]
        )

        let layoutForDoc1A = ReaderTextLayoutBuilder.build(section: sectionA, documentID: doc1)
        let actions = ReaderTextActions(onReadFromChunk: { activatedChunks.append($0) })

        // 1. Mismatched section precomputed layout is rejected and replaced by true async build
        let (window, hosting) = Self.makeHostedSwiftUIWindow(
            rootView: ReaderTextView(
                documentID: doc1,
                section: sectionB,
                precomputedLayout: layoutForDoc1A,
                actions: actions
            )
            .readerTheme(.dark, fontSize: 16)
        )
        defer { _ = window }
        let textView = try #require(Self.findPlatformTextView(in: hosting))
        #expect(textView.isPendingSection)
        #expect(!textView.string.contains("Section A body."))

        let builtSectionB = await Self.pumpMainRunLoop { !textView.isPendingSection && textView.string == "Section B body." }
        #expect(builtSectionB)

        // 2. Mismatched documentID precomputed layout (even with identical section!) is rejected and rebuilt
        hosting.rootView = ReaderTextView(
            documentID: doc2,
            section: sectionA,
            precomputedLayout: layoutForDoc1A,
            actions: actions
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.isPendingSection)
        #expect(textView.string.isEmpty)

        let rebuiltDoc2 = await Self.pumpMainRunLoop { !textView.isPendingSection && textView.string == "Section A body." }
        #expect(rebuiltDoc2)
        #expect(textView.preparedLayout.sourceDocumentID == doc2)

        // 3. Valid precomputed input provided initially, then removed (precomputedLayout -> nil) on the
        //    same renderKey restarts async preparation instead of leaving the view blank
        let freshSection = DocumentSection(
            index: 5,
            title: "Precomputed Removal",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Restart after removal.")]
        )
        let validPrecomputed = ReaderTextLayoutBuilder.build(section: freshSection, documentID: doc2)
        let (windowRemoval, hostingRemoval) = Self.makeHostedSwiftUIWindow(
            rootView: ReaderTextView(
                documentID: doc2,
                section: freshSection,
                precomputedLayout: validPrecomputed,
                actions: actions
            )
            .readerTheme(.dark, fontSize: 16)
        )
        defer { _ = windowRemoval }
        let removalTextView = try #require(Self.findPlatformTextView(in: hostingRemoval))
        #expect(removalTextView.string == "Restart after removal.")
        #expect(!removalTextView.isPendingSection)

        // Remove precomputed input on the SAME (documentID, section)
        hostingRemoval.rootView = ReaderTextView(
            documentID: doc2,
            section: freshSection,
            precomputedLayout: nil,
            actions: actions
        )
        .readerTheme(.dark, fontSize: 16)
        hostingRemoval.layoutSubtreeIfNeeded()

        let restartedReady = await Self.pumpMainRunLoop {
            !removalTextView.isPendingSection && removalTextView.string == "Restart after removal."
        }
        #expect(restartedReady)
        #expect(removalTextView.triggerPrimaryKeyboardActivation())
        #expect(activatedChunks == [0])
    }

    @Test("SwiftUI ReaderTextView resets equal-content document changes, preserves selection and reuses layout on theme updates, and handles rapid navigation cancellation")
    func swiftUIHostedEqualContentResetThemeReuseAndCancellation() async throws {
        let longSection = Self.makeSixtySentenceSection()
        let unboundLayout = ReaderTextLayoutBuilder.build(section: longSection)
        let doc1 = DocumentID(rawValue: 10)
        let doc2 = DocumentID(rawValue: 11)

        let (window, hosting) = Self.makeHostedSwiftUIWindow(
            rootView: ReaderTextView(
                documentID: doc1,
                section: longSection,
                highlightedChunkIndex: 10,
                autoScrollToHighlight: false,
                precomputedLayout: unboundLayout,
                actions: .none
            )
            .readerTheme(.dark, fontSize: 16)
        )
        defer { _ = window }
        let textView = try #require(Self.findPlatformTextView(in: hosting))
        let scrollView = try #require(textView.enclosingScrollView)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        scrollView.layoutSubtreeIfNeeded()

        // Select chunk 0 and scroll halfway down
        let range0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(range0.utf16Range)
        let maxScrollY = max(0, textView.bounds.height - scrollView.documentVisibleRect.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY * 0.5))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let anchorBeforeTheme = try #require(textView.topVisibleUTF16Offset)
        let layoutBeforeTheme = textView.preparedLayout

        // 1. Theme & font size update on SAME document/section preserves selection, reuses layout, anchors reflow
        hosting.rootView = ReaderTextView(
            documentID: doc1,
            section: longSection,
            highlightedChunkIndex: 10,
            autoScrollToHighlight: false,
            precomputedLayout: unboundLayout,
            actions: .none
        )
        .readerTheme(.sepia, fontSize: 22)
        hosting.layoutSubtreeIfNeeded()

        #expect(textView.themeStyle.theme == .sepia)
        #expect(textView.themeStyle.typography.baseFontSize == 22)
        #expect(textView.preparedLayout == layoutBeforeTheme)
        #expect(textView.selectedRange() == range0.utf16Range)
        #expect(textView.highlightedChunkIndex == 10)
        let anchorAfterTheme = try #require(textView.topVisibleUTF16Offset)
        #expect(abs(anchorAfterTheme - anchorBeforeTheme) <= 40)

        // 2. Equal-content identity change (doc1 -> doc2, identical section & layout, same theme)
        //    MUST reset selection, scroll, and highlight
        hosting.rootView = ReaderTextView(
            documentID: doc2,
            section: longSection,
            highlightedChunkIndex: nil,
            autoScrollToHighlight: false,
            precomputedLayout: unboundLayout,
            actions: .none
        )
        .readerTheme(.sepia, fontSize: 22)
        hosting.layoutSubtreeIfNeeded()

        #expect(textView.selectedRange().length == 0)
        #expect(scrollView.documentVisibleRect.origin.y == 0)
        #expect(textView.highlightedChunkIndex == nil)
        #expect(textView.highlightedUTF16Range == nil)

        // 3. Rapid navigation cancellation settles cleanly on the latest section with its own callbacks
        var staleTriggered = 0
        var finalTriggered: [Int] = []
        let sec1 = DocumentSection(
            index: 1,
            title: "First Rapid",
            paragraphs: (0..<120).map { ParagraphBlock(index: $0, kind: .paragraph, chunkIndices: [$0]) },
            chunks: (0..<120).map { SpeechChunk(index: $0, text: "First rapid sentence \($0).") }
        )
        let sec2 = DocumentSection(
            index: 2,
            title: "Second Rapid",
            paragraphs: (0..<120).map { ParagraphBlock(index: $0, kind: .paragraph, chunkIndices: [$0]) },
            chunks: (0..<120).map { SpeechChunk(index: $0, text: "Second rapid sentence \($0).") }
        )
        let sec3 = DocumentSection(
            index: 3,
            title: "Final Rapid",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Final destination sentence.")]
        )

        hosting.rootView = ReaderTextView(
            documentID: doc2,
            section: sec1,
            actions: ReaderTextActions(onReadFromChunk: { _ in staleTriggered += 1 })
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        hosting.rootView = ReaderTextView(
            documentID: doc2,
            section: sec2,
            actions: ReaderTextActions(onReadFromChunk: { _ in staleTriggered += 1 })
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        hosting.rootView = ReaderTextView(
            documentID: doc2,
            section: sec3,
            actions: ReaderTextActions(onReadFromChunk: { finalTriggered.append($0) })
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        let settledFinal = await Self.pumpMainRunLoop {
            !textView.isPendingSection && textView.string == "Final destination sentence."
        }
        #expect(settledFinal)

        // 4. Styling update on an async-built (non-precomputed) section reuses prepared layout
        //    synchronously without going pending or losing selection
        let finalRange0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        let asyncPreparedLayout = textView.preparedLayout
        textView.setSelectedRange(finalRange0.utf16Range)
        hosting.rootView = ReaderTextView(
            documentID: doc2,
            section: sec3,
            actions: ReaderTextActions(onReadFromChunk: { finalTriggered.append($0) })
        )
        .readerTheme(.light, fontSize: 20)
        hosting.layoutSubtreeIfNeeded()
        #expect(!textView.isPendingSection)
        #expect(textView.preparedLayout == asyncPreparedLayout)
        #expect(textView.themeStyle.theme == .light)
        #expect(textView.themeStyle.typography.baseFontSize == 20)
        #expect(textView.selectedRange() == finalRange0.utf16Range)

        textView.setSelectedRange(NSRange(location: finalRange0.utf16Start + 1, length: 0))
        #expect(textView.triggerPrimaryKeyboardActivation())
        #expect(staleTriggered == 0)
        #expect(finalTriggered == [0])
    }

    @Test("SwiftUI ReaderTextView standalone default adapts live to Dynamic Type and Bold Text while preserving deliberately injected styles and VoiceOver caret updates")
    func swiftUIHostedAccessibilityAndStandaloneStyleAdaptation() async throws {
        var readChunks: [Int] = []
        let section = DocumentSection(
            index: 0,
            title: "Accessibility Surface",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0, 1])],
            chunks: [
                SpeechChunk(index: 0, text: "First accessible sentence."),
                SpeechChunk(index: 1, text: "Second accessible sentence."),
            ]
        )
        let precomputed = ReaderTextLayoutBuilder.build(section: section)
        let actions = ReaderTextActions(onReadFromChunk: { readChunks.append($0) })

        // 1. Standalone ReaderTextView (NO .readerTheme / NO .readerThemeStyle) adapts live to Dynamic Type & Bold Text
        let (standaloneWindow, standaloneHosting) = Self.makeHostedSwiftUIWindow(
            rootView: AnyView(
                ReaderTextView(
                    section: section,
                    precomputedLayout: precomputed,
                    actions: actions
                )
                .dynamicTypeSize(.accessibility2)
                .environment(\.legibilityWeight, .bold)
            )
        )
        defer { _ = standaloneWindow }
        let standaloneTextView = try #require(Self.findPlatformTextView(in: standaloneHosting))
        #expect(standaloneTextView.themeStyle.accessibility.dynamicTypeSize == .accessibility2)
        #expect(standaloneTextView.themeStyle.typography.isBoldTextEnabled)
        #expect(standaloneTextView.themeStyle.typography.bodyPointSize > CGFloat(ReaderTypography.defaultFontSize))
        let renderedFont = try #require(standaloneTextView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(NSFontManager.shared.traits(of: renderedFont).contains(.boldFontMask))
        #expect(renderedFont.pointSize == standaloneTextView.themeStyle.typography.bodyPointSize)

        // Live Dynamic Type / Bold Text update flows into standalone ReaderTextView
        standaloneHosting.rootView = AnyView(
            ReaderTextView(
                section: section,
                precomputedLayout: precomputed,
                actions: actions
            )
            .dynamicTypeSize(.small)
            .environment(\.legibilityWeight, .regular)
        )
        standaloneHosting.layoutSubtreeIfNeeded()
        #expect(standaloneTextView.themeStyle.accessibility.dynamicTypeSize == .small)
        #expect(!standaloneTextView.themeStyle.typography.isBoldTextEnabled)
        #expect(standaloneTextView.themeStyle.typography.bodyPointSize < CGFloat(ReaderTypography.defaultFontSize))

        // VoiceOver action in hosted ReaderTextView follows caret across sentences without playback changes
        let range1 = try #require(standaloneTextView.preparedLayout.range(forChunkIndex: 1))
        standaloneTextView.setSelectedRange(NSRange(location: range1.utf16Start + 2, length: 0))
        let voActions = try #require(standaloneTextView.accessibilityCustomActions())
        let voRead = try #require(voActions.first { $0.name == ReaderContextMenuTitle.readFromHere })
        #expect(voRead.handler?() == true)
        #expect(readChunks == [1])

        // 2. Deliberately injected .readerThemeStyle(.default) is preserved despite live environment accessibility
        let (injectedWindow, injectedHosting) = Self.makeHostedSwiftUIWindow(
            rootView: ReaderTextView(
                section: section,
                precomputedLayout: precomputed,
                actions: .none
            )
            .readerThemeStyle(.default)
            .dynamicTypeSize(.accessibility3)
            .environment(\.legibilityWeight, .bold)
        )
        defer { _ = injectedWindow }
        let injectedTextView = try #require(Self.findPlatformTextView(in: injectedHosting))
        #expect(injectedTextView.themeStyle == .default)
        #expect(injectedTextView.themeStyle.accessibility.dynamicTypeSize == .large)
        #expect(!injectedTextView.themeStyle.typography.isBoldTextEnabled)
    }

    @Test("SwiftUI ReaderTextView rejects stale manual unchunked captions and placeholders (even with spoofed sourceSection) and renders fresh layout")
    func swiftUIHostedRejectsStaleManualCaptionsAndPlaceholders() async throws {
        let docID = DocumentID(rawValue: 77)
        let captionSectionV1 = DocumentSection(
            index: 0,
            title: "Illustrated Page",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0]),
                ParagraphBlock(index: 1, kind: .caption, chunkIndices: [], unchunkedText: "Figure 1: Stale caption."),
            ],
            chunks: [SpeechChunk(index: 0, text: "Leading paragraph sentence.")]
        )
        let captionSectionV2 = DocumentSection(
            index: 0,
            title: "Illustrated Page",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0]),
                ParagraphBlock(index: 1, kind: .caption, chunkIndices: [], unchunkedText: "Figure 1: Updated caption."),
            ],
            chunks: [SpeechChunk(index: 0, text: "Leading paragraph sentence.")]
        )
        let builtV1 = ReaderTextLayoutBuilder.build(section: captionSectionV1, documentID: docID)

        // 1. Stale manual caption layout (no sourceSection) is rejected and rebuilt with the updated caption
        let staleManualCaption = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: nil,
            sectionIndex: builtV1.sectionIndex,
            sectionTitle: builtV1.sectionTitle,
            plainText: builtV1.plainText,
            paragraphs: builtV1.paragraphs,
            runs: builtV1.runs,
            sentenceRanges: builtV1.sentenceRanges,
            placeholderKind: builtV1.placeholderKind,
            hasOCRContent: builtV1.hasOCRContent
        )
        let (window, hosting) = Self.makeHostedSwiftUIWindow(
            rootView: ReaderTextView(
                documentID: docID,
                section: captionSectionV2,
                precomputedLayout: staleManualCaption,
                actions: .none
            )
            .readerTheme(.dark, fontSize: 16)
        )
        defer { _ = window }
        let textView = try #require(Self.findPlatformTextView(in: hosting))
        #expect(textView.isPendingSection)
        #expect(!textView.string.contains("Stale caption"))

        let builtUpdatedCaption = await Self.pumpMainRunLoop {
            !textView.isPendingSection && textView.string.contains("Figure 1: Updated caption.")
        }
        #expect(builtUpdatedCaption)
        #expect(!textView.string.contains("Stale caption"))

        // 2. Spoofed manual layout passing sourceSection: captionSectionV2 with V1 stale caption text is ALSO rejected
        let captionSectionV3 = DocumentSection(
            index: 0,
            title: "Illustrated Page",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0]),
                ParagraphBlock(index: 1, kind: .caption, chunkIndices: [], unchunkedText: "Figure 1: Final caption."),
            ],
            chunks: [SpeechChunk(index: 0, text: "Leading paragraph sentence.")]
        )
        let spoofedManualCaption = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: captionSectionV3,
            sectionIndex: builtV1.sectionIndex,
            sectionTitle: builtV1.sectionTitle,
            plainText: builtV1.plainText,
            paragraphs: builtV1.paragraphs,
            runs: builtV1.runs,
            sentenceRanges: builtV1.sentenceRanges,
            placeholderKind: builtV1.placeholderKind,
            hasOCRContent: builtV1.hasOCRContent
        )
        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: captionSectionV3,
            precomputedLayout: spoofedManualCaption,
            actions: .none
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.isPendingSection)
        #expect(!textView.string.contains("Stale caption"))

        let builtFinalCaption = await Self.pumpMainRunLoop {
            !textView.isPendingSection && textView.string.contains("Figure 1: Final caption.")
        }
        #expect(builtFinalCaption)

        // 3. Stale manual placeholder (wrong text, spoofed sourceSection) is rejected and canonical OCR placeholder rendered
        let needsOCRSection = DocumentSection(index: 1, title: "Scan", paragraphs: [], chunks: [], needsOCR: true)
        let staleManualPlaceholder = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: needsOCRSection,
            sectionIndex: 1,
            sectionTitle: "Scan",
            plainText: "Wrong stale placeholder",
            paragraphs: [
                PreparedParagraph(
                    index: 0,
                    kind: .paragraph,
                    headingLevel: nil,
                    utf16Range: NSRange(location: 0, length: "Wrong stale placeholder".utf16.count),
                    chunkIndices: [],
                    isOCR: false
                ),
            ],
            runs: [
                StyledTextRun(
                    utf16Range: NSRange(location: 0, length: "Wrong stale placeholder".utf16.count),
                    kind: .placeholder(.needsOCR),
                    paragraphIndex: 0
                ),
            ],
            sentenceRanges: [],
            placeholderKind: .needsOCR,
            hasOCRContent: false
        )
        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: needsOCRSection,
            precomputedLayout: staleManualPlaceholder,
            actions: .none
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.isPendingSection)
        #expect(!textView.string.contains("Wrong stale placeholder"))

        let renderedOCRPlaceholder = await Self.pumpMainRunLoop {
            !textView.isPendingSection && textView.string == ReaderTextLayoutBuilder.ocrPlaceholderMessage
        }
        #expect(renderedOCRPlaceholder)

        // 4. Switching placeholder kind (.needsOCR -> .empty) while passing stale .needsOCR manual layout rejects stale input
        let emptySection = DocumentSection(index: 1, title: "Scan", paragraphs: [], chunks: [], needsOCR: false)
        let builtOCRPlaceholder = ReaderTextLayoutBuilder.build(section: needsOCRSection, documentID: docID)
        let staleKindManualPlaceholder = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: emptySection,
            sectionIndex: builtOCRPlaceholder.sectionIndex,
            sectionTitle: builtOCRPlaceholder.sectionTitle,
            plainText: builtOCRPlaceholder.plainText,
            paragraphs: builtOCRPlaceholder.paragraphs,
            runs: builtOCRPlaceholder.runs,
            sentenceRanges: builtOCRPlaceholder.sentenceRanges,
            placeholderKind: builtOCRPlaceholder.placeholderKind,
            hasOCRContent: builtOCRPlaceholder.hasOCRContent
        )
        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: emptySection,
            precomputedLayout: staleKindManualPlaceholder,
            actions: .none
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.isPendingSection)

        let renderedEmptyPlaceholder = await Self.pumpMainRunLoop {
            !textView.isPendingSection && textView.string == ReaderTextLayoutBuilder.emptySectionMessage
        }
        #expect(renderedEmptyPlaceholder)
    }

    /// SwiftUI `@State`-backed host verifying pending and synchronous navigation clear external
    /// selection without update-time state mutation warnings or delayed clobbering.
    private struct StatefulSelectionNavigationHost: View {
        let documentID: DocumentID
        let section: DocumentSection
        let precomputedLayout: PreparedSectionLayout?
        let onRead: @MainActor @Sendable (Int) -> Void
        let onBookmark: @MainActor @Sendable (Int) -> Void
        let onSelectionRecorded: @MainActor @Sendable (String) -> Void

        @State private var currentSelection: String = ""

        var body: some View {
            VStack(spacing: 0) {
                Text(currentSelection)
                ReaderTextView(
                    documentID: documentID,
                    section: section,
                    precomputedLayout: precomputedLayout,
                    actions: ReaderTextActions(
                        onReadFromChunk: onRead,
                        onBookmarkChunk: onBookmark,
                        onSelectionChange: { newSelection in
                            currentSelection = newSelection
                            onSelectionRecorded(newSelection)
                        }
                    )
                )
                .readerTheme(.dark, fontSize: 16)
            }
        }
    }

    @Test("Hosted pending and synchronous navigation publish exactly one deferred empty-selection notification without update-time mutation or delayed clearing of newer selections")
    func hostedNavigationSelectionInvalidationSemantics() async throws {
        let docID = DocumentID(rawValue: 99)
        let sectionA = DocumentSection(
            index: 0,
            title: "Section A",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Alpha selection text.")]
        )
        let sectionB = DocumentSection(
            index: 1,
            title: "Section B",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Beta selection text.")]
        )
        let sectionC = DocumentSection(
            index: 2,
            title: "Section C",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Gamma selection text.")]
        )
        let scannedSection = DocumentSection(index: 3, title: "Scan", paragraphs: [], chunks: [], needsOCR: true)

        // 1. Per-section consumers: pending navigation notifies A's consumer exactly once (deferred),
        //    keeps B's playback/bookmark/selection callbacks untouched during preparation, and does not duplicate on finish
        var sectionASelections: [String] = []
        var sectionBSelections: [String] = []
        var sectionAChunks: [Int] = []
        var sectionBChunks: [Int] = []
        var sectionABookmarks: [Int] = []
        var sectionBBookmarks: [Int] = []

        let actionsA = ReaderTextActions(
            onReadFromChunk: { sectionAChunks.append($0) },
            onBookmarkChunk: { sectionABookmarks.append($0) },
            onSelectionChange: { sectionASelections.append($0) }
        )
        let actionsB = ReaderTextActions(
            onReadFromChunk: { sectionBChunks.append($0) },
            onBookmarkChunk: { sectionBBookmarks.append($0) },
            onSelectionChange: { sectionBSelections.append($0) }
        )

        let (window, hosting) = Self.makeHostedSwiftUIWindow(
            rootView: ReaderTextView(
                documentID: docID,
                section: sectionA,
                precomputedLayout: ReaderTextLayoutBuilder.build(section: sectionA, documentID: docID),
                actions: actionsA
            )
            .readerTheme(.dark, fontSize: 16)
        )
        defer { _ = window }
        let textView = try #require(Self.findPlatformTextView(in: hosting))

        let rangeA0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(rangeA0.utf16Range)
        #expect(sectionASelections == ["Alpha selection text."])

        // Navigate A -> B (pending)
        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionB,
            precomputedLayout: nil,
            actions: actionsB
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        // Immediately after updateNSView: pending state clears text & disables playback/bookmark actions,
        // and selection notification is deferred (no synchronous SwiftUI update-time mutation)
        #expect(textView.isPendingSection)
        #expect(textView.string.isEmpty)
        #expect(!textView.triggerPrimaryKeyboardActivation())
        #expect(!textView.triggerBookmarkAction(chunkIndex: 0))
        #expect(sectionAChunks.isEmpty)
        #expect(sectionBChunks.isEmpty)
        #expect(sectionABookmarks.isEmpty)
        #expect(sectionBBookmarks.isEmpty)
        #expect(sectionASelections == ["Alpha selection text."])
        #expect(sectionBSelections.isEmpty)

        // Pump main runloop until Section B finishes preparing
        let readyB = await Self.pumpMainRunLoop {
            !textView.isPendingSection && textView.string == "Beta selection text."
        }
        #expect(readyB)
        // Exactly ONE empty-selection notification delivered to A's consumer, none to B
        #expect(sectionASelections == ["Alpha selection text.", ""])
        #expect(sectionBSelections.isEmpty)

        // Navigating B -> C (pending) when B has NO selection emits ZERO empty-selection notifications
        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionC,
            precomputedLayout: nil,
            actions: actionsB
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        let readyC = await Self.pumpMainRunLoop {
            !textView.isPendingSection && textView.string == "Gamma selection text."
        }
        #expect(readyC)
        #expect(sectionASelections == ["Alpha selection text.", ""])
        #expect(sectionBSelections.isEmpty)

        // 2. Selecting in C then navigating to scannedSection with `actions: .none` STILL clears C's consumer once
        let rangeC0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(rangeC0.utf16Range)
        #expect(sectionBSelections == ["Gamma selection text."])

        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: scannedSection,
            precomputedLayout: nil,
            actions: .none
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(sectionBSelections == ["Gamma selection text."])

        let readyScan = await Self.pumpMainRunLoop {
            !textView.isPendingSection && textView.string == ReaderTextLayoutBuilder.ocrPlaceholderMessage
        }
        #expect(readyScan)
        #expect(sectionBSelections == ["Gamma selection text.", ""])

        // 3. Real SwiftUI @State host: pending navigation updates @State cleanly (no update-time mutation),
        //    and rapid synchronous navigation followed immediately by a newer selection does NOT get clobbered
        var stateSelectionLog: [String] = []
        var stateReads: [Int] = []
        var stateBookmarks: [Int] = []

        let (stateWindow, stateHosting) = Self.makeHostedSwiftUIWindow(
            rootView: StatefulSelectionNavigationHost(
                documentID: docID,
                section: sectionA,
                precomputedLayout: ReaderTextLayoutBuilder.build(section: sectionA, documentID: docID),
                onRead: { stateReads.append($0) },
                onBookmark: { stateBookmarks.append($0) },
                onSelectionRecorded: { stateSelectionLog.append($0) }
            )
        )
        defer { _ = stateWindow }
        let stateTextView = try #require(Self.findPlatformTextView(in: stateHosting))

        // Select in A, navigate pending A -> B -> C rapidly: exactly one "" published
        let stateRangeA0 = try #require(stateTextView.preparedLayout.range(forChunkIndex: 0))
        stateTextView.setSelectedRange(stateRangeA0.utf16Range)
        #expect(stateSelectionLog == ["Alpha selection text."])

        stateHosting.rootView = StatefulSelectionNavigationHost(
            documentID: docID,
            section: sectionB,
            precomputedLayout: nil,
            onRead: { stateReads.append($0) },
            onBookmark: { stateBookmarks.append($0) },
            onSelectionRecorded: { stateSelectionLog.append($0) }
        )
        stateHosting.layoutSubtreeIfNeeded()
        #expect(stateTextView.isPendingSection)
        #expect(!stateTextView.triggerPrimaryKeyboardActivation())
        #expect(!stateTextView.triggerBookmarkAction(chunkIndex: 0))
        #expect(stateReads.isEmpty)
        #expect(stateBookmarks.isEmpty)
        #expect(stateSelectionLog == ["Alpha selection text."])

        // Rapidly switch to pending C before B completes
        stateHosting.rootView = StatefulSelectionNavigationHost(
            documentID: docID,
            section: sectionC,
            precomputedLayout: nil,
            onRead: { stateReads.append($0) },
            onBookmark: { stateBookmarks.append($0) },
            onSelectionRecorded: { stateSelectionLog.append($0) }
        )
        stateHosting.layoutSubtreeIfNeeded()

        let settledStateC = await Self.pumpMainRunLoop {
            !stateTextView.isPendingSection
                && stateTextView.string == "Gamma selection text."
                && stateSelectionLog == ["Alpha selection text.", ""]
        }
        #expect(settledStateC)
        #expect(stateSelectionLog == ["Alpha selection text.", ""])

        // Now select in C, navigate synchronously to precomputed B, and IMMEDIATELY select B before runloop drains:
        // the deferred empty-selection notification from leaving C MUST NOT clobber B's newer selection!
        let stateRangeC0 = try #require(stateTextView.preparedLayout.range(forChunkIndex: 0))
        stateTextView.setSelectedRange(stateRangeC0.utf16Range)
        #expect(stateSelectionLog == ["Alpha selection text.", "", "Gamma selection text."])

        stateHosting.rootView = StatefulSelectionNavigationHost(
            documentID: docID,
            section: sectionB,
            precomputedLayout: ReaderTextLayoutBuilder.build(section: sectionB, documentID: docID),
            onRead: { stateReads.append($0) },
            onBookmark: { stateBookmarks.append($0) },
            onSelectionRecorded: { stateSelectionLog.append($0) }
        )
        stateHosting.layoutSubtreeIfNeeded()
        #expect(!stateTextView.isPendingSection)
        #expect(stateTextView.string == "Beta selection text.")
        // Before runloop drains, immediately establish a newer selection in B
        let stateRangeB0 = try #require(stateTextView.preparedLayout.range(forChunkIndex: 0))
        stateTextView.setSelectedRange(stateRangeB0.utf16Range)
        #expect(stateSelectionLog == ["Alpha selection text.", "", "Gamma selection text.", "Beta selection text."])

        // Drain the main runloop thoroughly and verify no delayed "" clobbered the newer selection
        for _ in 0..<5 {
            Self.spinMainRunLoopBriefly()
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(stateSelectionLog == ["Alpha selection text.", "", "Gamma selection text.", "Beta selection text."])
        #expect(stateTextView.normalizedSelectionText == "Beta selection text.")

        // 4. Direct AppKit clearForPendingSection notifies synchronously once and keeps actions disabled
        var directSelections: [String] = []
        var directReads: [Int] = []
        var directBookmarks: [Int] = []
        let (_, _, directTextView) = Self.makeHostedTextView(
            actions: ReaderTextActions(
                onReadFromChunk: { directReads.append($0) },
                onBookmarkChunk: { directBookmarks.append($0) },
                onSelectionChange: { directSelections.append($0) }
            )
        )
        directTextView.apply(section: sectionA, style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        let directRange0 = try #require(directTextView.preparedLayout.range(forChunkIndex: 0))
        directTextView.setSelectedRange(directRange0.utf16Range)
        #expect(directSelections == ["Alpha selection text."])

        directTextView.clearForPendingSection(style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        #expect(directSelections == ["Alpha selection text.", ""])
        #expect(!directTextView.triggerPrimaryKeyboardActivation())
        #expect(!directTextView.triggerBookmarkAction(chunkIndex: 0))
        #expect(directReads.isEmpty)
        #expect(directBookmarks.isEmpty)

        // Calling clearForPendingSection a second time does not emit a duplicate ""
        directTextView.clearForPendingSection(style: ReaderThemeStyle(theme: .dark, fontSize: 16))
        #expect(directSelections == ["Alpha selection text.", ""])
    }

    @Test("Hosted same-section action replacement invalidates recorded selection recipient without clearing replacement callback")
    func hostedSameSectionActionReplacementInvalidatesRecordedRecipientFirst() async throws {
        let docID = DocumentID(rawValue: 100)
        let sectionA = DocumentSection(
            index: 0,
            title: "Section A",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Alpha selection text.")]
        )
        let sectionB = DocumentSection(
            index: 1,
            title: "Section B",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Beta selection text.")]
        )
        let sectionC = DocumentSection(
            index: 2,
            title: "Section C",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Gamma selection text.")]
        )

        let layoutA = ReaderTextLayoutBuilder.build(section: sectionA, documentID: docID)
        let layoutB = ReaderTextLayoutBuilder.build(section: sectionB, documentID: docID)
        let layoutC = ReaderTextLayoutBuilder.build(section: sectionC, documentID: docID)

        var recipientASelections: [String] = []
        var recipientBSelections: [String] = []
        var recipientCSelections: [String] = []
        var recipientDSelections: [String] = []
        var recipientESelections: [String] = []

        let actionsA = ReaderTextActions(onSelectionChange: { recipientASelections.append($0) })
        let actionsB = ReaderTextActions(onSelectionChange: { recipientBSelections.append($0) })
        let actionsC = ReaderTextActions(onSelectionChange: { recipientCSelections.append($0) })
        let actionsD = ReaderTextActions(onSelectionChange: { recipientDSelections.append($0) })
        let actionsE = ReaderTextActions(onSelectionChange: { recipientESelections.append($0) })

        let (window, hosting) = Self.makeHostedSwiftUIWindow(
            rootView: ReaderTextView(
                documentID: docID,
                section: sectionA,
                precomputedLayout: layoutA,
                actions: actionsA
            )
            .readerTheme(.dark, fontSize: 16)
        )
        defer { _ = window }
        let textView = try #require(Self.findPlatformTextView(in: hosting))

        // 1. Select with callback A, replace callback with B on the SAME section, then navigate pending:
        //    A must receive a single deferred "" and B must NOT be cleared.
        let rangeA0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(rangeA0.utf16Range)
        #expect(recipientASelections == ["Alpha selection text."])
        #expect(recipientBSelections.isEmpty)

        let reloadCountBeforeActionSwap = textView.textStorageReloadCount
        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionA,
            precomputedLayout: layoutA,
            actions: actionsB
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        #expect(textView.textStorageReloadCount == reloadCountBeforeActionSwap)
        #expect(textView.normalizedSelectionText == "Alpha selection text.")
        #expect(recipientASelections == ["Alpha selection text."])
        #expect(recipientBSelections.isEmpty)

        // Navigate to pending section B (precomputedLayout: nil)
        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionB,
            precomputedLayout: nil,
            actions: actionsB
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        // Deferred SwiftUI delivery: no synchronous invalidation during updateNSView
        #expect(textView.isPendingSection)
        #expect(recipientASelections == ["Alpha selection text."])
        #expect(recipientBSelections.isEmpty)

        let readyB = await Self.pumpMainRunLoop {
            !textView.isPendingSection
                && textView.string == "Beta selection text."
                && recipientASelections == ["Alpha selection text.", ""]
        }
        #expect(readyB)
        for _ in 0..<3 {
            Self.spinMainRunLoopBriefly()
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(recipientASelections == ["Alpha selection text.", ""])
        #expect(recipientBSelections.isEmpty)

        // 2. Select with callback B, replace with C on same section, then navigate synchronously to precomputed C:
        //    B must receive a single deferred "" and C must NOT be cleared.
        let rangeB0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(rangeB0.utf16Range)
        #expect(recipientBSelections == ["Beta selection text."])

        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionB,
            precomputedLayout: layoutB,
            actions: actionsC
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(recipientBSelections == ["Beta selection text."])
        #expect(recipientCSelections.isEmpty)

        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionC,
            precomputedLayout: layoutC,
            actions: actionsC
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        #expect(!textView.isPendingSection)
        #expect(textView.string == "Gamma selection text.")
        #expect(recipientBSelections == ["Beta selection text."])
        #expect(recipientCSelections.isEmpty)

        let clearedB = await Self.pumpMainRunLoop {
            recipientBSelections == ["Beta selection text.", ""]
        }
        #expect(clearedB)
        for _ in 0..<3 {
            Self.spinMainRunLoopBriefly()
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(recipientBSelections == ["Beta selection text.", ""])
        #expect(recipientCSelections.isEmpty)

        // 3. Select with C, replace with D on same section, navigate synchronously to precomputed A,
        //    and IMMEDIATELY establish a newer selection in A before runloop drains:
        //    deferred invalidation must not clobber D's newer selection.
        let rangeC0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(rangeC0.utf16Range)
        #expect(recipientCSelections == ["Gamma selection text."])

        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionC,
            precomputedLayout: layoutC,
            actions: actionsD
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionA,
            precomputedLayout: layoutA,
            actions: actionsD
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.string == "Alpha selection text.")

        let nextRangeA0 = try #require(textView.preparedLayout.range(forChunkIndex: 0))
        textView.setSelectedRange(nextRangeA0.utf16Range)
        #expect(recipientDSelections == ["Alpha selection text."])

        for _ in 0..<5 {
            Self.spinMainRunLoopBriefly()
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(recipientDSelections == ["Alpha selection text."])
        #expect(textView.normalizedSelectionText == "Alpha selection text.")
        #expect(recipientCSelections == ["Gamma selection text."])

        // 4. Replace callback D with E on the SAME section, then clear selection directly:
        //    D must receive "" once and E must NOT be cleared.
        hosting.rootView = ReaderTextView(
            documentID: docID,
            section: sectionA,
            precomputedLayout: layoutA,
            actions: actionsE
        )
        .readerTheme(.dark, fontSize: 16)
        hosting.layoutSubtreeIfNeeded()

        textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(recipientDSelections == ["Alpha selection text.", ""])
        #expect(recipientESelections.isEmpty)

        // Clearing an already-empty selection emits no duplicate notification
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(recipientDSelections == ["Alpha selection text.", ""])
        #expect(recipientESelections.isEmpty)
    }

    @Test("Typography reflow shrinking near the end of a long wrapped paragraph shrinks height, avoids overscroll, and preserves anchor visibility")
    func typographyReflowShrinkNearEndOfLongWrappedParagraph() throws {
        let largeStyle = ReaderThemeStyle(theme: .dark, fontSize: 28)
        let smallStyle = ReaderThemeStyle(theme: .dark, fontSize: 12)
        let (_, scrollView, textView) = Self.makeHostedTextView(
            size: NSSize(width: 440, height: 340),
            style: largeStyle
        )

        // One long single paragraph with 120 wrapped sentences
        let chunks = (0..<120).map {
            SpeechChunk(index: $0, text: "Sentence number \($0) wraps across multiple narrow viewport lines.")
        }
        let longWrappedSection = DocumentSection(
            index: 0,
            title: "Long Wrapped Paragraph",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: Array(0..<120))],
            chunks: chunks
        )
        let layout = ReaderTextLayoutBuilder.build(section: longWrappedSection)
        textView.apply(layout: layout, style: largeStyle, resetScroll: true, identityChanged: true)
        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)
        layoutManager.ensureLayout(for: textContainer)
        scrollView.layoutSubtreeIfNeeded()

        // Ensure textView frame matches full wrapped height at 28pt
        let largeUsedHeight = layoutManager.usedRect(for: textContainer).height + textView.textContainerOrigin.y * 2
        textView.setFrameSize(NSSize(width: textView.frame.width, height: max(scrollView.contentSize.height, largeUsedHeight)))

        // 1. Scroll ~80% down into the long wrapped paragraph (partially clipping the top line)
        let largeMaxScrollY = max(0, textView.bounds.height - scrollView.documentVisibleRect.height)
        #expect(largeMaxScrollY > 600)
        let initialY = largeMaxScrollY * 0.8 + 19.0
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(initialY, largeMaxScrollY)))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        let anchorMidNearEnd = try #require(textView.topVisibleUTF16Offset)
        #expect(anchorMidNearEnd > layout.utf16Length / 2)
        let heightBeforeShrink = textView.bounds.height
        let scrollYBeforeShrink = scrollView.documentVisibleRect.origin.y

        // Shrink 28pt -> 12pt
        textView.apply(layout: layout, style: smallStyle, resetScroll: false, identityChanged: false)
        let smallMaxScrollY = max(0, textView.bounds.height - scrollView.documentVisibleRect.height)
        #expect(textView.bounds.height < heightBeforeShrink)
        #expect(scrollView.documentVisibleRect.origin.y <= smallMaxScrollY + 0.5)
        #expect(scrollView.documentVisibleRect.origin.y >= 0)
        #expect(scrollView.documentVisibleRect.origin.y < scrollYBeforeShrink)

        // Verify the anchored offset stays visible inside the viewport after shrinking
        layoutManager.ensureLayout(for: textContainer)
        let visibleRectAfterMidShrink = scrollView.documentVisibleRect
        let visibleContainerAfterMid = NSRect(
            x: max(0, visibleRectAfterMidShrink.origin.x - textView.textContainerOrigin.x),
            y: max(0, visibleRectAfterMidShrink.origin.y - textView.textContainerOrigin.y),
            width: max(1, visibleRectAfterMidShrink.width),
            height: max(1, visibleRectAfterMidShrink.height)
        )
        let visibleGlyphsAfterMid = layoutManager.glyphRange(forBoundingRect: visibleContainerAfterMid, in: textContainer)
        let visibleCharsAfterMid = layoutManager.characterRange(forGlyphRange: visibleGlyphsAfterMid, actualGlyphRange: nil)
        #expect(NSLocationInRange(anchorMidNearEnd, visibleCharsAfterMid))

        // 2. Grow back to 28pt, scroll all the way to the very end (bottom), then shrink 28pt -> 12pt
        textView.apply(layout: layout, style: largeStyle, resetScroll: false, identityChanged: false)
        let bottomMaxScrollY = max(0, textView.bounds.height - scrollView.documentVisibleRect.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: bottomMaxScrollY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let anchorAtBottom = try #require(textView.topVisibleUTF16Offset)
        #expect(anchorAtBottom > layout.utf16Length * 3 / 4)

        textView.apply(layout: layout, style: smallStyle, resetScroll: false, identityChanged: false)
        let finalMaxScrollY = max(0, textView.bounds.height - scrollView.documentVisibleRect.height)
        let finalVisibleRect = scrollView.documentVisibleRect
        #expect(finalVisibleRect.origin.y >= 0)
        #expect(finalVisibleRect.origin.y <= finalMaxScrollY + 0.5)
        // Clamped cleanly at or near bottom with no blank overscroll and anchor still visible
        let finalVisibleContainer = NSRect(
            x: max(0, finalVisibleRect.origin.x - textView.textContainerOrigin.x),
            y: max(0, finalVisibleRect.origin.y - textView.textContainerOrigin.y),
            width: max(1, finalVisibleRect.width),
            height: max(1, finalVisibleRect.height)
        )
        let finalVisibleGlyphs = layoutManager.glyphRange(forBoundingRect: finalVisibleContainer, in: textContainer)
        let finalVisibleChars = layoutManager.characterRange(forGlyphRange: finalVisibleGlyphs, actualGlyphRange: nil)
        #expect(NSLocationInRange(anchorAtBottom, finalVisibleChars))
    }
}
