import AppKit
import QuartzCore
import ReaderCore
import ReaderDesign

/// Public titles for context-menu actions matching `desktop/reader_view.cpp`.
public enum ReaderContextMenuTitle {
    public static let readFromHere = "Read from Here"
    public static let readSelectedText = "Read Selected Text"
    public static let bookmarkThisPassage = "Bookmark This Passage"
    public static let copy = "Copy"
    public static let selectAll = "Select All"
}

/// Narrow AppKit `NSTextView` bridge providing exact UTF-16 hit-testing, simultaneous
/// user text selection and active playback highlighting, click-vs-drag discrimination,
/// dead-zone auto-scroll without losing selection, context actions, and keyboard/VoiceOver access.
@MainActor
public final class ReaderPlatformTextView: NSTextView {
    public private(set) var preparedLayout: PreparedSectionLayout
    public private(set) var themeStyle: ReaderThemeStyle
    public private(set) var highlightedChunkIndex: Int?
    public private(set) var highlightedUTF16Range: NSRange?
    public private(set) var isFocused: Bool = false
    public private(set) var isPendingSection: Bool = false

    /// Diagnostic counters used to verify efficient, non-rebuilding highlight updates.
    public private(set) var textStorageReloadCount: Int = 0
    public private(set) var highlightUpdateCount: Int = 0

    public var actions: ReaderTextActions
    public var onFocusChange: (@MainActor (Bool) -> Void)?
    /// Hook returning the most recently dequeued AppKit event; defaults to `NSApp?.currentEvent`.
    public var currentEventProvider: @MainActor () -> NSEvent? = { NSApp?.currentEvent }

    private var gestureClassifier = PointerClickDragClassifier()
    private var isTrackingPointer = false
    private var sawDragSelectionDuringTracking = false
    private var lastReportedSelectionText = ""
    private var lastSelectionConsumer: (@MainActor @Sendable (String) -> Void)?
    private var selectionNotificationGeneration: UInt64 = 0
    private var isSuppressingSelectionNotification = false

    /// Builds a properly configured TextKit 1 `NSScrollView` + ``ReaderPlatformTextView`` pair.
    ///
    /// Explicitly assembling `NSTextStorage` → `NSLayoutManager` → `NSTextContainer` avoids
    /// runtime TextKit 2 fallback warnings on macOS 14+ and guarantees O(1) temporary attribute
    /// highlighting and synchronous glyph hit-testing.
    public static func makeScrollablePair(
        frame: NSRect = NSRect(x: 0, y: 0, width: 700, height: 480),
        style: ReaderThemeStyle = .default,
        actions: ReaderTextActions = .none
    ) -> (scrollView: NSScrollView, textView: ReaderPlatformTextView) {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let containerWidth = max(120, frame.width - style.metrics.readerHorizontalInset * 2)
        let textContainer = NSTextContainer(
            size: NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        layoutManager.addTextContainer(textContainer)

        let textView = ReaderPlatformTextView(
            frame: NSRect(origin: .zero, size: frame.size),
            textContainer: textContainer,
            style: style,
            actions: actions
        )

        let scrollView = NSScrollView(frame: frame)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = style.palette.readerBackground.nsColor
        scrollView.documentView = textView

        return (scrollView, textView)
    }

    public init(
        frame frameRect: NSRect,
        textContainer container: NSTextContainer?,
        style: ReaderThemeStyle = .default,
        actions: ReaderTextActions = .none
    ) {
        self.preparedLayout = PreparedSectionLayout(
            sectionIndex: 0,
            sectionTitle: "",
            plainText: "",
            paragraphs: [],
            runs: [],
            sentenceRanges: [],
            placeholderKind: .empty,
            hasOCRContent: false
        )
        self.themeStyle = style
        self.actions = actions
        super.init(frame: frameRect, textContainer: container)
        configureView(with: style)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("ReaderPlatformTextView does not support NSCoder initialization.")
    }

    private func configureView(with style: ReaderThemeStyle) {
        isEditable = false
        isSelectable = true
        isRichText = false
        importsGraphics = false
        allowsUndo = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        drawsBackground = true
        applyChromeStyling(style)
        setAccessibilityRole(.textArea)
        setAccessibilityHelp(
            "Click a sentence to read from there, drag to select text, press Return to read from the caret or selection, or open the context menu for more actions."
        )
    }

    private func applyChromeStyling(_ style: ReaderThemeStyle) {
        let palette = style.palette
        backgroundColor = palette.readerBackground.nsColor
        insertionPointColor = palette.accent.nsColor
        selectedTextAttributes = ReaderAttributedTextRenderer.selectionAttributes(for: style)
        textContainerInset = NSSize(
            width: style.metrics.readerHorizontalInset,
            height: style.metrics.readerVerticalInset
        )
        enclosingScrollView?.backgroundColor = palette.readerBackground.nsColor
    }

    private struct VisibleTextAnchor {
        let utf16Offset: Int
        let verticalOffsetFromViewportTop: CGFloat
        let lineHeight: CGFloat
    }

    private static let emptyPendingLayout = PreparedSectionLayout(
        sectionIndex: 0,
        sectionTitle: "",
        plainText: "",
        paragraphs: [],
        runs: [],
        sentenceRanges: [],
        placeholderKind: nil,
        hasOCRContent: false
    )

    // MARK: - Section & Style Application

    /// Clears stale section text, highlights, selection, gestures, and actions while a replacement
    /// section layout is being prepared asynchronously.
    public func clearForPendingSection(style: ReaderThemeStyle) {
        clearForPendingSection(style: style, deferSelectionNotification: false)
    }

    internal func clearForPendingSection(
        style: ReaderThemeStyle,
        deferSelectionNotification: Bool
    ) {
        let selectionConsumerToInvalidate = lastSelectionConsumer ?? actions.onSelectionChange
        let hadReportedSelection = !lastReportedSelectionText.isEmpty

        let oldGutterRect = highlightedUTF16Range.flatMap { gutterInvalidationRect(for: $0) }
        clearTemporaryHighlightAttributes()

        isPendingSection = true
        actions = .none
        highlightedChunkIndex = nil
        highlightedUTF16Range = nil
        preparedLayout = Self.emptyPendingLayout
        themeStyle = style
        applyChromeStyling(style)

        gestureClassifier.reset()
        isTrackingPointer = false
        sawDragSelectionDuringTracking = false

        isSuppressingSelectionNotification = true
        if let textStorage, textStorage.length > 0 {
            textStorage.beginEditing()
            textStorage.setAttributedString(NSAttributedString())
            textStorage.endEditing()
        }

        setSelectedRange(NSRange(location: 0, length: 0))
        isSelectable = false
        isSuppressingSelectionNotification = false

        if let scrollView = enclosingScrollView {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        if let oldGutterRect {
            setNeedsDisplay(oldGutterRect)
        }
        refreshAccessibilityMetadata()
        needsDisplay = true

        if hadReportedSelection {
            invalidateReportedSelection(
                using: selectionConsumerToInvalidate,
                deferred: deferSelectionNotification
            )
        }
    }

    /// Convenience helper for synchronous updates from a ``DocumentSection``.
    public func apply(
        section: DocumentSection,
        style: ReaderThemeStyle,
        resetScroll: Bool = true,
        identityChanged: Bool = false
    ) {
        let layout = ReaderTextLayoutBuilder.build(section: section)
        apply(layout: layout, style: style, resetScroll: resetScroll, identityChanged: identityChanged)
    }

    /// Applies a pre-built ``PreparedSectionLayout`` and ``ReaderThemeStyle``.
    ///
    /// - Reuses the text view and avoids reloading `NSTextStorage` when layout, identity, and style all match.
    /// - Preserves selection, active highlight, and anchored visible reading position when only
    ///   theme/typography/accessibility changed on the same document & section.
    /// - Resets stale selection, scroll, gesture state, and highlight independently of layout equality
    ///   whenever `identityChanged` is `true` or the layout/pending state changed.
    public func apply(
        layout: PreparedSectionLayout,
        style: ReaderThemeStyle,
        resetScroll: Bool = true,
        identityChanged: Bool = false
    ) {
        apply(
            layout: layout,
            style: style,
            resetScroll: resetScroll,
            identityChanged: identityChanged,
            updatedActions: nil,
            deferSelectionNotification: false
        )
    }

    internal func apply(
        layout: PreparedSectionLayout,
        style: ReaderThemeStyle,
        resetScroll: Bool,
        identityChanged: Bool,
        updatedActions: ReaderTextActions?,
        deferSelectionNotification: Bool
    ) {
        let selectionConsumerToInvalidate = lastSelectionConsumer ?? actions.onSelectionChange
        let hadReportedSelection = !lastReportedSelectionText.isEmpty
        if let updatedActions {
            actions = updatedActions
        }

        let wasPending = isPendingSection
        let layoutChanged = layout != preparedLayout
        let styleChanged = style != themeStyle
        let resetForIdentityChange = identityChanged || layoutChanged || wasPending
        guard resetForIdentityChange || styleChanged else {
            return
        }

        let previousSelection = selectedRanges
        let previousScrollOrigin = enclosingScrollView?.contentView.bounds.origin
        let previousHighlightedChunk = highlightedChunkIndex
        let visibleAnchor = resetForIdentityChange ? nil : captureVisibleTextAnchor()
        let oldGutterRect = highlightedUTF16Range.flatMap { gutterInvalidationRect(for: $0) }

        clearTemporaryHighlightAttributes()

        isPendingSection = false
        isSelectable = true
        preparedLayout = layout
        themeStyle = style
        applyChromeStyling(style)

        isSuppressingSelectionNotification = true
        if layoutChanged || styleChanged || wasPending {
            let attributed = ReaderAttributedTextRenderer.render(layout: layout, style: style)
            if let textStorage {
                textStorage.beginEditing()
                textStorage.setAttributedString(attributed)
                textStorage.endEditing()
                textStorageReloadCount += 1
            }
        }

        gestureClassifier.reset()
        isTrackingPointer = false
        sawDragSelectionDuringTracking = false

        if resetForIdentityChange {
            highlightedChunkIndex = nil
            highlightedUTF16Range = nil
            if let oldGutterRect {
                setNeedsDisplay(oldGutterRect)
            }
            setSelectedRange(NSRange(location: 0, length: 0))
            isSuppressingSelectionNotification = false
            if resetScroll, let scrollView = enclosingScrollView {
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            if hadReportedSelection {
                invalidateReportedSelection(
                    using: selectionConsumerToInvalidate,
                    deferred: deferSelectionNotification
                )
            }
        } else {
            // Style/typography-only update on the same section: keep selection, anchor reading
            // position across typography reflow, and re-style active highlight.
            let maxLength = textStorage?.length ?? 0
            let clampedRanges: [NSValue] = previousSelection.compactMap { value in
                let range = value.rangeValue
                let start = min(max(range.location, 0), maxLength)
                let end = min(max(NSMaxRange(range), start), maxLength)
                return NSValue(range: NSRange(location: start, length: end - start))
            }
            if !clampedRanges.isEmpty {
                setSelectedRanges(clampedRanges, affinity: selectionAffinity, stillSelecting: false)
            }
            isSuppressingSelectionNotification = false
            notifySelectionChangedIfNeeded(deferred: deferSelectionNotification)
            restoreVisibleTextAnchor(visibleAnchor, fallbackOrigin: previousScrollOrigin)
            if let previousHighlightedChunk {
                highlightedChunkIndex = nil
                highlightedUTF16Range = nil
                updateHighlight(chunkIndex: previousHighlightedChunk, scroll: false)
            }
        }

        refreshAccessibilityMetadata()
        needsDisplay = true
    }

    /// Top visible UTF-16 offset in the current viewport, or `nil` when no text is laid out.
    public var topVisibleUTF16Offset: Int? {
        guard !isPendingSection,
              let layoutManager,
              let textContainer,
              let scrollView = enclosingScrollView,
              let textStorage,
              textStorage.length > 0 else {
            return nil
        }
        let visibleRect = scrollView.documentVisibleRect
        guard visibleRect.height > 0 else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let visibleContainerRect = NSRect(
            x: max(0, visibleRect.origin.x - textContainerOrigin.x),
            y: max(0, visibleRect.origin.y - textContainerOrigin.y),
            width: max(1, visibleRect.width),
            height: max(1, visibleRect.height)
        )
        let visibleGlyphRange = layoutManager.glyphRange(
            forBoundingRect: visibleContainerRect,
            in: textContainer
        )
        guard visibleGlyphRange.length > 0,
              visibleGlyphRange.location < layoutManager.numberOfGlyphs else {
            return nil
        }
        let charIndex = layoutManager.characterIndexForGlyph(at: visibleGlyphRange.location)
        return min(max(charIndex, 0), textStorage.length - 1)
    }

    private func captureVisibleTextAnchor() -> VisibleTextAnchor? {
        guard let layoutManager,
              let textContainer,
              let scrollView = enclosingScrollView,
              let textStorage,
              textStorage.length > 0 else {
            return nil
        }
        let visibleRect = scrollView.documentVisibleRect
        guard visibleRect.height > 0, visibleRect.origin.y > 0 else {
            return nil
        }
        layoutManager.ensureLayout(for: textContainer)
        let visibleContainerRect = NSRect(
            x: max(0, visibleRect.origin.x - textContainerOrigin.x),
            y: max(0, visibleRect.origin.y - textContainerOrigin.y),
            width: max(1, visibleRect.width),
            height: max(1, visibleRect.height)
        )
        let visibleGlyphRange = layoutManager.glyphRange(
            forBoundingRect: visibleContainerRect,
            in: textContainer
        )
        guard visibleGlyphRange.length > 0,
              visibleGlyphRange.location < layoutManager.numberOfGlyphs else {
            return nil
        }
        let anchorGlyphIndex = visibleGlyphRange.location
        let anchorOffset = min(
            max(layoutManager.characterIndexForGlyph(at: anchorGlyphIndex), 0),
            textStorage.length - 1
        )
        let lineRect = layoutManager.lineFragmentRect(
            forGlyphAt: anchorGlyphIndex,
            effectiveRange: nil
        )
        let lineTopInView = lineRect.minY + textContainerOrigin.y
        return VisibleTextAnchor(
            utf16Offset: anchorOffset,
            verticalOffsetFromViewportTop: lineTopInView - visibleRect.minY,
            lineHeight: lineRect.height
        )
    }

    private func restoreVisibleTextAnchor(
        _ anchor: VisibleTextAnchor?,
        fallbackOrigin: NSPoint?
    ) {
        guard let scrollView = enclosingScrollView else { return }
        if let layoutManager, let textContainer {
            layoutManager.ensureLayout(for: textContainer)
            let usedHeight = layoutManager.usedRect(for: textContainer).height + textContainerOrigin.y * 2
            let targetHeight = max(scrollView.contentSize.height, usedHeight)
            if abs(frame.height - targetHeight) > 0.5 {
                setFrameSize(NSSize(width: frame.width, height: targetHeight))
            }
        }

        guard let anchor,
              let layoutManager,
              let textStorage,
              textStorage.length > 0 else {
            if let fallbackOrigin {
                let visibleHeight = scrollView.documentVisibleRect.height
                let maxScrollY = max(0, bounds.height - visibleHeight)
                let clampedOrigin = NSPoint(
                    x: fallbackOrigin.x,
                    y: min(max(fallbackOrigin.y, 0), maxScrollY)
                )
                scrollView.contentView.scroll(to: clampedOrigin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            return
        }

        let clampedOffset = min(max(anchor.utf16Offset, 0), textStorage.length - 1)
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: clampedOffset)
        guard glyphIndex < layoutManager.numberOfGlyphs else { return }

        let newLineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let newLineTopInView = newLineRect.minY + textContainerOrigin.y
        let adjustedVerticalOffset: CGFloat
        if anchor.verticalOffsetFromViewportTop < 0, anchor.lineHeight > 0 {
            let clippedFraction = max(-1.0, anchor.verticalOffsetFromViewportTop / anchor.lineHeight)
            adjustedVerticalOffset = clippedFraction * newLineRect.height
        } else {
            adjustedVerticalOffset = anchor.verticalOffsetFromViewportTop
        }
        let visibleRect = scrollView.documentVisibleRect
        let maxScrollY = max(0, bounds.height - visibleRect.height)
        let targetY = min(
            max(newLineTopInView - adjustedVerticalOffset, 0),
            maxScrollY
        )
        scrollView.contentView.scroll(to: NSPoint(x: visibleRect.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - Efficient Simultaneous Playback Highlighting

    /// Highlights `chunkIndex` using `NSLayoutManager` temporary attributes without modifying
    /// `NSTextStorage` or clearing the user's text selection.
    public func updateHighlight(chunkIndex: Int?, scroll: Bool = true) {
        guard !isPendingSection else {
            clearTemporaryHighlightAttributes()
            highlightedChunkIndex = nil
            highlightedUTF16Range = nil
            return
        }
        let targetRange: NSRange?
        if let chunkIndex,
           let sentenceRange = preparedLayout.range(forChunkIndex: chunkIndex),
           sentenceRange.utf16Range.length > 0,
           let textStorage,
           NSMaxRange(sentenceRange.utf16Range) <= textStorage.length {
            targetRange = sentenceRange.utf16Range
        } else {
            targetRange = nil
        }

        let rangeChanged = targetRange != highlightedUTF16Range || chunkIndex != highlightedChunkIndex
        if rangeChanged {
            let oldGutterRect = highlightedUTF16Range.flatMap { gutterInvalidationRect(for: $0) }
            clearTemporaryHighlightAttributes()

            highlightedChunkIndex = chunkIndex
            highlightedUTF16Range = targetRange

            if let targetRange, let layoutManager {
                layoutManager.setTemporaryAttributes(
                    ReaderAttributedTextRenderer.highlightAttributes(for: themeStyle),
                    forCharacterRange: targetRange
                )
            }
            highlightUpdateCount += 1

            if let oldGutterRect {
                setNeedsDisplay(oldGutterRect)
            }
            if let targetRange, let newGutterRect = gutterInvalidationRect(for: targetRange) {
                setNeedsDisplay(newGutterRect)
            }
            refreshAccessibilityMetadata()
        }

        if scroll, !isTrackingPointer, let targetRange {
            scrollHighlightIntoViewIfNeeded(range: targetRange)
        }
    }

    private func clearTemporaryHighlightAttributes() {
        guard let oldRange = highlightedUTF16Range,
              let layoutManager,
              let textStorage else {
            return
        }
        let validLength = textStorage.length
        guard oldRange.location >= 0, oldRange.location < validLength else {
            return
        }
        let clampedLength = min(oldRange.length, validLength - oldRange.location)
        guard clampedLength > 0 else { return }
        let clampedRange = NSRange(location: oldRange.location, length: clampedLength)
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: clampedRange)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: clampedRange)
        layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: clampedRange)
        layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: clampedRange)
    }

    /// Scrolls the highlighted range into the middle of the viewport only when it leaves the
    /// comfortable middle 60% vertical band, preserving any active text selection.
    public func scrollHighlightIntoViewIfNeeded(range: NSRange) {
        guard let layoutManager,
              let textContainer,
              let scrollView = enclosingScrollView,
              let textStorage,
              range.location >= 0,
              NSMaxRange(range) <= textStorage.length else {
            return
        }

        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return }

        var boundingRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        boundingRect.origin.x += textContainerOrigin.x
        boundingRect.origin.y += textContainerOrigin.y

        let visibleRect = scrollView.documentVisibleRect
        guard visibleRect.height > 0 else { return }

        let upperDeadZone = visibleRect.minY + visibleRect.height * 0.2
        let lowerDeadZone = visibleRect.minY + visibleRect.height * 0.8
        guard boundingRect.minY < upperDeadZone || boundingRect.maxY > lowerDeadZone else {
            return
        }

        let targetCenterY = (boundingRect.minY + boundingRect.maxY) * 0.5
        let maxScrollY = max(0, bounds.height - visibleRect.height)
        let clampedY = min(max(targetCenterY - visibleRect.height * 0.5, 0), maxScrollY)
        let targetOrigin = NSPoint(x: visibleRect.origin.x, y: clampedY)

        if themeStyle.accessibility.reduceMotion || window?.isVisible != true {
            scrollView.contentView.scroll(to: targetOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = themeStyle.accessibility.scrollAnimationDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                scrollView.contentView.animator().setBoundsOrigin(targetOrigin)
            } completionHandler: { [weak scrollView] in
                Task { @MainActor in
                    guard let scrollView else { return }
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            }
        }
    }

    // MARK: - Non-Color Gutter Cue Drawing

    public override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)

        guard let targetRange = highlightedUTF16Range,
              let indicatorRect = gutterIndicatorRect(for: targetRange),
              indicatorRect.intersects(rect) else {
            return
        }

        let radius = min(indicatorRect.width * 0.5, 2.0)
        let path = NSBezierPath(roundedRect: indicatorRect, xRadius: radius, yRadius: radius)
        themeStyle.palette.playbackAccent.nsColor.setFill()
        path.fill()
    }

    private func gutterIndicatorRect(for characterRange: NSRange) -> NSRect? {
        guard let layoutManager,
              let textContainer,
              let textStorage,
              characterRange.length > 0,
              characterRange.location >= 0,
              NSMaxRange(characterRange) <= textStorage.length else {
            return nil
        }

        let glyphRange = layoutManager.glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return nil }

        var glyphRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        glyphRect.origin.x += textContainerOrigin.x
        glyphRect.origin.y += textContainerOrigin.y

        let indicatorWidth = themeStyle.metrics.highlightGutterIndicatorWidth
        let x = max(6.0, textContainerOrigin.x - indicatorWidth - 10.0)
        let y = glyphRect.minY + 2.0
        let height = max(12.0, glyphRect.height - 4.0)
        return NSRect(x: x, y: y, width: indicatorWidth, height: height)
    }

    private func gutterInvalidationRect(for characterRange: NSRange) -> NSRect? {
        gutterIndicatorRect(for: characterRange)?.insetBy(dx: -4, dy: -4)
    }

    // MARK: - Selection & Geometry Hit-Testing

    /// Normalized selected text matching `ReaderView::selectionText()`.
    public var normalizedSelectionText: String {
        let range = selectedRange()
        guard range.length > 0, let textStorage else {
            return ""
        }
        let nsText = textStorage.string as NSString
        guard range.location >= 0, NSMaxRange(range) <= nsText.length else {
            return ""
        }
        return ReaderTextLayoutBuilder.normalizeSelectionText(nsText.substring(with: range))
    }

    /// Chunk index under the current keyboard caret/selection start, if any.
    public var activeCaretChunkIndex: Int? {
        guard !isPendingSection else { return nil }
        let caret = selectedRange().location
        return preparedLayout.chunkIndex(atUTF16Offset: caret, includeTrailingBoundary: true)
    }

    /// Exact glyph-level hit-test mapping a point in `self` view coordinates to a chunk index.
    public func chunkIndex(atViewPoint viewPoint: NSPoint) -> Int? {
        guard !isPendingSection,
              let layoutManager,
              let textContainer,
              !preparedLayout.sentenceRanges.isEmpty else {
            return nil
        }

        layoutManager.ensureLayout(for: textContainer)
        let origin = textContainerOrigin
        let containerPoint = NSPoint(x: viewPoint.x - origin.x, y: viewPoint.y - origin.y)
        guard containerPoint.x >= 0, containerPoint.y >= 0 else {
            return nil
        }

        let usedRect = layoutManager.usedRect(for: textContainer)
        guard usedRect.insetBy(dx: -4, dy: -4).contains(containerPoint) else {
            return nil
        }

        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else {
            return nil
        }

        let lineUsedRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        guard lineUsedRect.insetBy(dx: -2, dy: -2).contains(containerPoint) else {
            return nil
        }

        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return preparedLayout.chunkIndex(atUTF16Offset: charIndex, includeTrailingBoundary: false)
    }

    /// Computes the center point in `self` view coordinates for a UTF-16 character offset.
    public func viewPoint(forUTF16Offset utf16Offset: Int) -> NSPoint? {
        guard let layoutManager,
              let textContainer,
              let textStorage,
              textStorage.length > 0 else {
            return nil
        }
        let clampedOffset = min(max(utf16Offset, 0), textStorage.length - 1)
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: clampedOffset, length: 1),
            actualCharacterRange: nil
        )
        guard glyphRange.length > 0 else { return nil }
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        return NSPoint(
            x: rect.midX + textContainerOrigin.x,
            y: rect.midY + textContainerOrigin.y
        )
    }

    // MARK: - Pointer Click vs Drag Selection

    public override func setSelectedRanges(
        _ ranges: [NSValue],
        affinity: NSSelectionAffinity,
        stillSelecting stillSelectingFlag: Bool
    ) {
        if isTrackingPointer, ranges.contains(where: { $0.rangeValue.length > 0 }) {
            sawDragSelectionDuringTracking = true
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        if !stillSelectingFlag {
            notifySelectionChangedIfNeeded()
            refreshAccessibilityMetadata()
        }
    }

    public override func mouseDown(with event: NSEvent) {
        guard !isPendingSection else {
            gestureClassifier.reset()
            return
        }
        let downPoint = convert(event.locationInWindow, from: nil)
        let hasModifiers = !event.modifierFlags
            .intersection([.shift, .control, .option, .command])
            .isEmpty
        gestureClassifier.beginPress(
            at: downPoint,
            isPrimaryButton: event.type == .leftMouseDown,
            clickCount: event.clickCount,
            hasModifierKeys: hasModifiers
        )
        sawDragSelectionDuringTracking = false
        isTrackingPointer = true
        super.mouseDown(with: event)
        isTrackingPointer = false

        guard !isPendingSection else {
            gestureClassifier.reset()
            return
        }

        if let currentEvent = currentEventProvider(), currentEvent.type == .leftMouseUp {
            let upPoint = convert(currentEvent.locationInWindow, from: nil)
            let isClick = !sawDragSelectionDuringTracking
                && gestureClassifier.endPress(
                    at: upPoint,
                    isPrimaryButton: true,
                    hasTextSelection: selectedRange().length > 0
                )
            if isClick, let chunk = chunkIndex(atViewPoint: upPoint) {
                actions.onReadFromChunk(chunk)
            }
        }
        notifySelectionChangedIfNeeded()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard !isPendingSection else {
            gestureClassifier.reset()
            return
        }
        let dragPoint = convert(event.locationInWindow, from: nil)
        gestureClassifier.recordDrag(to: dragPoint)
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        guard !isPendingSection else {
            gestureClassifier.reset()
            return
        }
        let upPoint = convert(event.locationInWindow, from: nil)
        super.mouseUp(with: event)
        let isClick = !sawDragSelectionDuringTracking
            && gestureClassifier.endPress(
                at: upPoint,
                isPrimaryButton: event.type == .leftMouseUp,
                hasTextSelection: selectedRange().length > 0
            )
        if isClick, let chunk = chunkIndex(atViewPoint: upPoint) {
            actions.onReadFromChunk(chunk)
        }
        notifySelectionChangedIfNeeded()
    }

    private func invalidateReportedSelection(
        using consumer: (@MainActor @Sendable (String) -> Void)?,
        deferred: Bool
    ) {
        lastReportedSelectionText = ""
        lastSelectionConsumer = nil
        selectionNotificationGeneration &+= 1
        guard let consumer else {
            return
        }
        if deferred {
            let expectedGeneration = selectionNotificationGeneration
            Task { @MainActor [weak self] in
                guard let self,
                      self.selectionNotificationGeneration == expectedGeneration,
                      self.normalizedSelectionText.isEmpty else {
                    return
                }
                consumer("")
            }
        } else {
            consumer("")
        }
    }

    private func notifySelectionChangedIfNeeded(deferred: Bool = false) {
        guard !isPendingSection, !isSuppressingSelectionNotification else { return }
        let current = normalizedSelectionText
        if current.isEmpty {
            guard !lastReportedSelectionText.isEmpty else { return }
            let consumer = lastSelectionConsumer ?? actions.onSelectionChange
            invalidateReportedSelection(using: consumer, deferred: deferred)
            return
        }
        guard current != lastReportedSelectionText else { return }
        guard let consumer = actions.onSelectionChange else { return }
        lastReportedSelectionText = current
        lastSelectionConsumer = consumer
        selectionNotificationGeneration &+= 1
        if deferred {
            let expectedGeneration = selectionNotificationGeneration
            Task { @MainActor [weak self] in
                guard let self, self.selectionNotificationGeneration == expectedGeneration else {
                    return
                }
                consumer(current)
            }
        } else {
            consumer(current)
        }
    }

    // MARK: - Keyboard Access & Focus

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, !isFocused {
            isFocused = true
            onFocusChange?(true)
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, isFocused {
            isFocused = false
            onFocusChange?(false)
        }
        return resigned
    }

    public override func keyDown(with event: NSEvent) {
        guard !isPendingSection else {
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isReturnKey = event.keyCode == 36 || event.keyCode == 76

        if isReturnKey {
            if modifiers == .control {
                showContextMenuAtCaret()
                return
            }
            if modifiers == .option {
                if triggerBookmarkAction(chunkIndex: activeCaretChunkIndex ?? highlightedChunkIndex) {
                    return
                }
            }
            if modifiers.isEmpty || modifiers == .command {
                if triggerPrimaryKeyboardActivation() {
                    return
                }
            }
        }

        if modifiers == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "b" {
            if triggerBookmarkAction(chunkIndex: activeCaretChunkIndex ?? highlightedChunkIndex) {
                return
            }
        }

        super.keyDown(with: event)
    }

    /// Activates selected text narration when text is selected, otherwise reads from the
    /// caret or active highlighted chunk.
    @discardableResult
    public func triggerPrimaryKeyboardActivation() -> Bool {
        guard !isPendingSection else { return false }
        let selected = normalizedSelectionText
        if !selected.isEmpty {
            actions.onReadSelectedText(selected)
            return true
        }
        if let targetChunk = activeCaretChunkIndex ?? highlightedChunkIndex,
           preparedLayout.range(forChunkIndex: targetChunk) != nil {
            actions.onReadFromChunk(targetChunk)
            return true
        }
        return false
    }

    @discardableResult
    public func triggerBookmarkAction(chunkIndex: Int?) -> Bool {
        guard !isPendingSection,
              let chunkIndex,
              preparedLayout.range(forChunkIndex: chunkIndex) != nil else {
            return false
        }
        actions.onBookmarkChunk(chunkIndex)
        return true
    }

    /// Builds the keyboard-invoked context menu anchored at the current caret or active highlight.
    public func buildKeyboardContextMenu() -> NSMenu {
        let targetChunk = isPendingSection ? nil : (activeCaretChunkIndex ?? highlightedChunkIndex)
        return buildContextMenu(forChunkIndex: targetChunk)
    }

    private func showContextMenuAtCaret() {
        guard !isPendingSection else { return }
        let menu = buildKeyboardContextMenu()
        let anchor = viewPoint(forUTF16Offset: selectedRange().location)
            ?? NSPoint(x: textContainerOrigin.x, y: textContainerOrigin.y)
        menu.popUp(positioning: nil, at: anchor, in: self)
    }

    // MARK: - Context Menu & Standard Commands

    public func contextMenuState(forChunkIndex chunkIndex: Int?) -> ReaderContextMenuState {
        guard !isPendingSection else {
            return ReaderContextMenuState(
                targetChunkIndex: nil,
                selectedText: "",
                hasSelection: false,
                hasDocumentText: false
            )
        }
        let validChunk = chunkIndex.flatMap { preparedLayout.range(forChunkIndex: $0)?.chunkIndex }
        let selected = normalizedSelectionText
        return ReaderContextMenuState(
            targetChunkIndex: validChunk,
            selectedText: selected,
            hasSelection: selectedRange().length > 0,
            hasDocumentText: (textStorage?.length ?? 0) > 0
        )
    }

    public func buildContextMenu(forChunkIndex chunkIndex: Int?) -> NSMenu {
        let state = contextMenuState(forChunkIndex: chunkIndex)
        let menu = NSMenu(title: "Reader Actions")
        menu.autoenablesItems = false

        let readHereItem = NSMenuItem(
            title: ReaderContextMenuTitle.readFromHere,
            action: #selector(handleContextReadFromHere(_:)),
            keyEquivalent: ""
        )
        readHereItem.target = self
        readHereItem.representedObject = state.targetChunkIndex
        readHereItem.isEnabled = state.canReadFromHere
        menu.addItem(readHereItem)

        let readSelectionItem = NSMenuItem(
            title: ReaderContextMenuTitle.readSelectedText,
            action: #selector(handleContextReadSelectedText(_:)),
            keyEquivalent: ""
        )
        readSelectionItem.target = self
        readSelectionItem.isEnabled = state.canReadSelectedText
        menu.addItem(readSelectionItem)

        let bookmarkItem = NSMenuItem(
            title: ReaderContextMenuTitle.bookmarkThisPassage,
            action: #selector(handleContextBookmarkPassage(_:)),
            keyEquivalent: ""
        )
        bookmarkItem.target = self
        bookmarkItem.representedObject = state.targetChunkIndex
        bookmarkItem.isEnabled = state.canBookmarkPassage
        menu.addItem(bookmarkItem)

        menu.addItem(.separator())

        let copyItem = NSMenuItem(
            title: ReaderContextMenuTitle.copy,
            action: #selector(NSText.copy(_:)),
            keyEquivalent: ""
        )
        copyItem.target = self
        copyItem.isEnabled = state.canCopy
        menu.addItem(copyItem)

        let selectAllItem = NSMenuItem(
            title: ReaderContextMenuTitle.selectAll,
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: ""
        )
        selectAllItem.target = self
        selectAllItem.isEnabled = state.canSelectAll
        menu.addItem(selectAllItem)

        return menu
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        guard !isPendingSection else { return nil }
        switch event.type {
        case .keyDown, .keyUp:
            return buildKeyboardContextMenu()
        default:
            let point = convert(event.locationInWindow, from: nil)
            let chunk = chunkIndex(atViewPoint: point)
            return buildContextMenu(forChunkIndex: chunk)
        }
    }

    public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(NSText.copy(_:)):
            return !isPendingSection && selectedRange().length > 0
        case #selector(NSText.selectAll(_:)):
            return !isPendingSection && (textStorage?.length ?? 0) > 0
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    @objc private func handleContextReadFromHere(_ sender: NSMenuItem) {
        guard !isPendingSection,
              let chunkIndex = sender.representedObject as? Int,
              preparedLayout.range(forChunkIndex: chunkIndex) != nil else {
            return
        }
        actions.onReadFromChunk(chunkIndex)
    }

    @objc private func handleContextReadSelectedText(_ sender: NSMenuItem) {
        guard !isPendingSection else { return }
        let selected = normalizedSelectionText
        guard !selected.isEmpty else { return }
        actions.onReadSelectedText(selected)
    }

    @objc private func handleContextBookmarkPassage(_ sender: NSMenuItem) {
        guard !isPendingSection,
              let chunkIndex = sender.representedObject as? Int,
              preparedLayout.range(forChunkIndex: chunkIndex) != nil else {
            return
        }
        actions.onBookmarkChunk(chunkIndex)
    }

    // MARK: - VoiceOver Accessibility

    /// Resolves the live target chunk for VoiceOver custom actions at invocation time.
    private var currentAccessibilityTargetChunkIndex: Int? {
        guard !isPendingSection else { return nil }
        let candidate = activeCaretChunkIndex
            ?? highlightedChunkIndex
            ?? preparedLayout.sentenceRanges.first?.chunkIndex
        guard let candidate, preparedLayout.range(forChunkIndex: candidate) != nil else {
            return nil
        }
        return candidate
    }

    private func refreshAccessibilityMetadata() {
        if isPendingSection {
            setAccessibilityLabel("Reading text. Loading section.")
            setAccessibilityCustomActions([])
            return
        }

        let titlePart = preparedLayout.sectionTitle.isEmpty
            ? "Reading text"
            : "Reading text, \(preparedLayout.sectionTitle)"
        if let placeholder = preparedLayout.placeholderKind {
            switch placeholder {
            case .needsOCR:
                setAccessibilityLabel("\(titlePart). Scanned page requiring offline OCR.")
            case .empty:
                setAccessibilityLabel("\(titlePart). No readable text.")
            }
        } else if let highlightedChunkIndex,
                  let sentence = preparedLayout.range(forChunkIndex: highlightedChunkIndex) {
            let spokenSnippet = preparedLayout.text(for: sentence)
            let ocrNote = sentence.isOCR ? " OCR text." : ""
            setAccessibilityLabel("\(titlePart).\(ocrNote) Active sentence \(highlightedChunkIndex + 1): \(spokenSnippet)")
        } else {
            let ocrNote = preparedLayout.hasOCRContent ? " Contains OCR text." : ""
            setAccessibilityLabel("\(titlePart).\(ocrNote)")
        }

        var customActions: [NSAccessibilityCustomAction] = []
        if currentAccessibilityTargetChunkIndex != nil {
            customActions.append(
                NSAccessibilityCustomAction(name: ReaderContextMenuTitle.readFromHere) { [weak self] in
                    guard let self, let targetChunk = self.currentAccessibilityTargetChunkIndex else {
                        return false
                    }
                    self.actions.onReadFromChunk(targetChunk)
                    return true
                }
            )
            customActions.append(
                NSAccessibilityCustomAction(name: ReaderContextMenuTitle.bookmarkThisPassage) { [weak self] in
                    guard let self, let targetChunk = self.currentAccessibilityTargetChunkIndex else {
                        return false
                    }
                    self.actions.onBookmarkChunk(targetChunk)
                    return true
                }
            )
        }
        customActions.append(
            NSAccessibilityCustomAction(name: ReaderContextMenuTitle.readSelectedText) { [weak self] in
                guard let self, !self.isPendingSection else { return false }
                let selected = self.normalizedSelectionText
                guard !selected.isEmpty else { return false }
                self.actions.onReadSelectedText(selected)
                return true
            }
        )
        setAccessibilityCustomActions(customActions)
    }
}
