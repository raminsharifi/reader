import AppKit
import Foundation
import ReaderCore
import ReaderDesign
import SwiftUI

/// Linear focus movement step shared across list-based navigation surfaces.
public enum NavigationFocusStep: Hashable, Sendable {
    case previous
    case next
    case first
    case last
}

/// Pure helper computing linear keyboard focus transitions across identifiable row sequences.
public enum LinearNavigationFocus: Sendable {
    public static func nextID<ID: Equatable>(
        from currentID: ID?,
        in orderedIDs: [ID],
        step: NavigationFocusStep
    ) -> ID? {
        guard !orderedIDs.isEmpty else { return nil }
        switch step {
        case .first:
            return orderedIDs.first
        case .last:
            return orderedIDs.last
        case .previous:
            guard let currentID, let idx = orderedIDs.firstIndex(of: currentID) else {
                return orderedIDs.last
            }
            return orderedIDs[max(0, idx - 1)]
        case .next:
            guard let currentID, let idx = orderedIDs.firstIndex(of: currentID) else {
                return orderedIDs.first
            }
            return orderedIDs[min(orderedIDs.count - 1, idx + 1)]
        }
    }
}

/// Keyboard navigation intent on a hierarchical TOC outline row.
public enum TOCKeyboardAction: Hashable, Sendable {
    case activate
    case expandOrDescend
    case collapseOrAscend
    case move(NavigationFocusStep)
}

/// Deterministic outcome produced by ``TOCOutlineBuilder/resolveKeyboardAction(_:focusedID:rows:expandedIDs:)``.
public enum TOCKeyboardOutcome: Hashable, Sendable {
    case none
    case focus(TOCNodeID)
    case expand(TOCNodeID)
    case collapse(TOCNodeID)
    case selectSection(Int)
}

/// Pure deterministic builder and keyboard state resolver for hierarchical table-of-contents trees.
public enum TOCOutlineBuilder: Sendable {
    /// Converts raw ``TOCEntry`` values into ``TOCNodeItem`` nodes with stable structural path IDs.
    public static func buildNodes(from entries: [TOCEntry]) -> [TOCNodeItem] {
        buildNodes(from: entries, prefix: [])
    }

    private static func buildNodes(from entries: [TOCEntry], prefix: [Int]) -> [TOCNodeItem] {
        entries.enumerated().map { offset, entry in
            let path = prefix + [offset]
            let nodeID = TOCNodeID(path: path)
            let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = trimmedTitle.isEmpty ? "Section \(entry.sectionIndex + 1)" : trimmedTitle
            let children = buildNodes(from: entry.children, prefix: path)
            return TOCNodeItem(
                id: nodeID,
                title: displayTitle,
                sectionIndex: entry.sectionIndex,
                depth: prefix.count,
                children: children
            )
        }
    }

    /// Expands top-level parent nodes by default (matching `MainWindow::populateDocument`'s `expandToDepth(0)`).
    public static func defaultExpandedIDs(for nodes: [TOCNodeItem]) -> Set<TOCNodeID> {
        var expanded: Set<TOCNodeID> = []
        for node in nodes where node.hasChildren {
            expanded.insert(node.id)
        }
        return expanded
    }

    /// Returns the first pre-order node matching `sectionIndex`, matching `MainWindow::showSection()`.
    public static func activeNodeID(in nodes: [TOCNodeItem], forSectionIndex sectionIndex: Int?) -> TOCNodeID? {
        guard let sectionIndex else { return nil }
        for node in nodes {
            if node.sectionIndex == sectionIndex {
                return node.id
            }
            if let childMatch = activeNodeID(in: node.children, forSectionIndex: sectionIndex) {
                return childMatch
            }
        }
        return nil
    }

    /// Returns all ancestor node IDs needed to reveal `targetID` in the outline.
    public static func ancestorIDs(of targetID: TOCNodeID) -> Set<TOCNodeID> {
        var result: Set<TOCNodeID> = []
        var cursor = targetID.parentID
        while let parent = cursor {
            result.insert(parent)
            cursor = parent.parentID
        }
        return result
    }

    /// Flattens visible nodes in pre-order according to `expandedIDs` and marks the single active node.
    public static func flattenedVisibleRows(
        from nodes: [TOCNodeItem],
        expandedIDs: Set<TOCNodeID>,
        activeNodeID: TOCNodeID?
    ) -> [FlattenedTOCRow] {
        var rows: [FlattenedTOCRow] = []
        appendVisibleRows(
            from: nodes,
            parentID: nil,
            expandedIDs: expandedIDs,
            activeNodeID: activeNodeID,
            into: &rows
        )
        return rows
    }

    private static func appendVisibleRows(
        from nodes: [TOCNodeItem],
        parentID: TOCNodeID?,
        expandedIDs: Set<TOCNodeID>,
        activeNodeID: TOCNodeID?,
        into rows: inout [FlattenedTOCRow]
    ) {
        for node in nodes {
            let isExpanded = node.hasChildren && expandedIDs.contains(node.id)
            rows.append(
                FlattenedTOCRow(
                    id: node.id,
                    parentID: parentID,
                    title: node.title,
                    sectionIndex: node.sectionIndex,
                    depth: node.depth,
                    hasChildren: node.hasChildren,
                    isExpanded: isExpanded,
                    isActive: node.id == activeNodeID
                )
            )
            if isExpanded {
                appendVisibleRows(
                    from: node.children,
                    parentID: node.id,
                    expandedIDs: expandedIDs,
                    activeNodeID: activeNodeID,
                    into: &rows
                )
            }
        }
    }

    /// Toggles disclosure state for a node ID.
    public static func togglingExpansion(
        of nodeID: TOCNodeID,
        in expandedIDs: Set<TOCNodeID>
    ) -> Set<TOCNodeID> {
        var updated = expandedIDs
        if updated.contains(nodeID) {
            updated.remove(nodeID)
        } else {
            updated.insert(nodeID)
        }
        return updated
    }

    /// Resolves standard macOS outline keyboard navigation on visible rows.
    public static func resolveKeyboardAction(
        _ action: TOCKeyboardAction,
        focusedID: TOCNodeID?,
        rows: [FlattenedTOCRow],
        expandedIDs: Set<TOCNodeID>
    ) -> TOCKeyboardOutcome {
        guard !rows.isEmpty else { return .none }
        switch action {
        case let .move(step):
            guard let next = LinearNavigationFocus.nextID(
                from: focusedID,
                in: rows.map(\.id),
                step: step
            ) else {
                return .none
            }
            return .focus(next)
        case .activate:
            guard let focusedID,
                  let row = rows.first(where: { $0.id == focusedID }) else {
                return .none
            }
            return .selectSection(row.sectionIndex)
        case .expandOrDescend:
            guard let focusedID,
                  let rowIndex = rows.firstIndex(where: { $0.id == focusedID }) else {
                return .none
            }
            let row = rows[rowIndex]
            guard row.hasChildren else { return .none }
            if !expandedIDs.contains(row.id) {
                return .expand(row.id)
            }
            let nextIndex = rowIndex + 1
            if rows.indices.contains(nextIndex), rows[nextIndex].parentID == row.id {
                return .focus(rows[nextIndex].id)
            }
            return .none
        case .collapseOrAscend:
            guard let focusedID,
                  let row = rows.first(where: { $0.id == focusedID }) else {
                return .none
            }
            if row.hasChildren && expandedIDs.contains(row.id) {
                return .collapse(row.id)
            }
            if let parentID = row.parentID {
                return .focus(parentID)
            }
            return .none
        }
    }

    /// VoiceOver label for a TOC row, including nesting level and active/expansion state.
    public static func accessibilityLabel(
        for row: FlattenedTOCRow,
        format: DocumentFormat
    ) -> String {
        let unit = format == .pdf ? "Page" : "Chapter"
        var parts: [String] = [row.title, "\(unit) \(row.sectionIndex + 1)"]
        if row.depth > 0 {
            parts.append("Level \(row.depth + 1)")
        }
        if row.hasChildren {
            parts.append(row.isExpanded ? "Expanded" : "Collapsed")
        }
        if row.isActive {
            parts.append("Current")
        }
        return parts.joined(separator: ", ")
    }
}

/// Pure presentation builder for bookmark items and location formatting.
public enum BookmarkListBuilder: Sendable {
    public static func locationSummary(
        for position: ReadingPosition,
        format: DocumentFormat
    ) -> String {
        let unit = format == .pdf ? "Page" : "Chapter"
        return "\(unit) \(position.sectionIndex + 1) · Sentence \(position.chunkIndex + 1)"
    }

    public static func buildItems(
        from entries: [BookmarkEntry],
        format: DocumentFormat,
        currentPosition: ReadingPosition?
    ) -> [BookmarkItemPresentation] {
        var countsByPosition: [ReadingPosition: Int] = [:]
        return entries.map { entry in
            let occurrence = countsByPosition[entry.position, default: 0]
            countsByPosition[entry.position] = occurrence + 1
            let id = BookmarkItemID(position: entry.position, occurrenceIndex: occurrence)
            return BookmarkItemPresentation(
                id: id,
                entry: entry,
                locationSummary: locationSummary(for: entry.position, format: format),
                isCurrentPosition: currentPosition == entry.position
            )
        }
    }

    public static func accessibilityLabel(for item: BookmarkItemPresentation) -> String {
        var parts: [String] = [item.label, item.locationSummary]
        if item.isCurrentPosition {
            parts.append("Current position")
        }
        return parts.joined(separator: ", ")
    }
}

/// Pure presentation builder and snippet highlighter for full-document search results.
public enum SearchPresentationBuilder: Sendable {
    /// Trims surrounding whitespace; returns `nil` when empty so callers clear instead of running empty queries.
    public static func normalizedSubmissionQuery(from rawQuery: String) -> String? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func buildHitItems(
        from hits: [SearchHit],
        format: DocumentFormat
    ) -> [SearchHitItem] {
        hits.enumerated().map { index, hit in
            SearchHitItem(
                id: SearchHitID(position: hit.position, resultIndex: index),
                hit: hit,
                resultIndex: index,
                locationSummary: BookmarkListBuilder.locationSummary(for: hit.position, format: format)
            )
        }
    }

    /// Produces an `AttributedString` highlighting all case- and diacritic-insensitive matches of `query`
    /// in `snippet`, using non-color cues when Increased Contrast or Differentiate Without Color is active.
    public static func highlightedSnippet(
        snippet: String,
        query: String,
        style: ReaderThemeStyle
    ) -> AttributedString {
        var attributed = AttributedString(snippet)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty, !snippet.isEmpty else {
            return attributed
        }

        let palette = style.palette
        var searchStart = snippet.startIndex
        while searchStart < snippet.endIndex,
              let range = snippet.range(
                  of: trimmedQuery,
                  options: [.caseInsensitive, .diacriticInsensitive],
                  range: searchStart..<snippet.endIndex
              ) {
            guard !range.isEmpty else {
                searchStart = snippet.index(after: searchStart)
                continue
            }
            if let attrStart = AttributedString.Index(range.lowerBound, within: attributed),
               let attrEnd = AttributedString.Index(range.upperBound, within: attributed),
               attrStart < attrEnd {
                attributed[attrStart..<attrEnd].backgroundColor = palette.highlightBackground.color
                attributed[attrStart..<attrEnd].foregroundColor = palette.highlightForeground.color
                attributed[attrStart..<attrEnd].font = style.typography.uiBodyFont.weight(.semibold)
                if style.accessibility.highlightUsesThickUnderline {
                    attributed[attrStart..<attrEnd].underlineStyle = .single
                    attributed[attrStart..<attrEnd].underlineColor = palette.playbackAccent.nsColor
                }
            }
            searchStart = range.upperBound
        }
        return attributed
    }

    public static func accessibilityLabel(
        for item: SearchHitItem,
        totalCount: Int
    ) -> String {
        let title = item.sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = ["Match \(item.resultIndex + 1) of \(max(totalCount, 1))"]
        if !title.isEmpty {
            parts.append(title)
        }
        parts.append(item.locationSummary)
        if !item.snippet.isEmpty {
            parts.append(item.snippet)
        }
        return parts.joined(separator: ", ")
    }
}

/// Pure presentation builder for ``SentenceQueuePanelView``.
public enum SentenceQueueBuilder: Sendable {
    public static let defaultPreviewCharacterLimit = 145
    public static let defaultPreviewTruncationLength = 142

    /// Collapses line breaks into spaces and truncates long sentences cleanly (matching `MainWindow::showSection`).
    public static func previewText(
        for rawText: String,
        maxCharacters: Int = defaultPreviewCharacterLimit
    ) -> String {
        let collapsed = rawText
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = max(4, maxCharacters)
        guard collapsed.count > limit else {
            return collapsed
        }
        let prefixLength = max(1, limit - 3)
        return String(collapsed.prefix(prefixLength)) + "…"
    }

    /// Formats active position and total count (matching `MainWindow::updateReadingPosition`: `"0 / 0"` or `"3 / 12"`).
    public static func countText(activeIndex: Int?, totalCount: Int) -> String {
        let safeTotal = max(0, totalCount)
        guard safeTotal > 0 else {
            return "0 / 0"
        }
        guard let activeIndex, activeIndex >= 0, activeIndex < safeTotal else {
            return "0 / \(safeTotal)"
        }
        return "\(activeIndex + 1) / \(safeTotal)"
    }

    public static func activeItemID(for presentation: SentenceQueuePresentation) -> SentenceQueueItemID? {
        guard let activeIndex = presentation.validActiveIndex else {
            return nil
        }
        switch presentation.mode {
        case let .section(sectionIndex, _, _, _, _, _):
            return .sectionChunk(
                documentID: presentation.documentID,
                sectionIndex: sectionIndex,
                chunkIndex: activeIndex
            )
        case let .selection(_, _, _, selectionRevision, _):
            return .selectionChunk(
                documentID: presentation.documentID,
                selectionRevision: selectionRevision,
                index: activeIndex
            )
        }
    }

    public static func buildItems(from presentation: SentenceQueuePresentation) -> [SentenceQueueItem] {
        let activeIndex = presentation.validActiveIndex
        switch presentation.mode {
        case let .section(sectionIndex, _, _, chunks, _, _):
            return chunks.enumerated().map { offset, chunk in
                let id = SentenceQueueItemID.sectionChunk(
                    documentID: presentation.documentID,
                    sectionIndex: sectionIndex,
                    chunkIndex: offset
                )
                return SentenceQueueItem(
                    id: id,
                    index: offset,
                    text: chunk.text,
                    previewText: previewText(for: chunk.text),
                    isOCR: chunk.isOCR,
                    isActive: activeIndex == offset,
                    isSelectionItem: false
                )
            }
        case let .selection(chunks, _, _, selectionRevision, _):
            return chunks.enumerated().map { offset, text in
                let id = SentenceQueueItemID.selectionChunk(
                    documentID: presentation.documentID,
                    selectionRevision: selectionRevision,
                    index: offset
                )
                return SentenceQueueItem(
                    id: id,
                    index: offset,
                    text: text,
                    previewText: previewText(for: text),
                    isOCR: false,
                    isActive: activeIndex == offset,
                    isSelectionItem: true
                )
            }
        }
    }

    /// Dispatches a sentence activation to the appropriate section or selection callback.
    @MainActor
    public static func activate(
        item: SentenceQueueItem,
        actions: SentenceQueueActions
    ) {
        if item.isSelectionItem {
            actions.onReadSelectionChunk(item.index)
        } else {
            actions.onReadSectionChunk(item.index)
        }
    }

    /// Symbol name representing the active queue item's playback state (non-color cue).
    public static func activeSymbolName(for playbackState: PlaybackState) -> String {
        switch playbackState {
        case .playing: "speaker.wave.2.fill"
        case .buffering: "ellipsis.circle.fill"
        case .paused: "pause.fill"
        case .idle: "arrowtriangle.right.fill"
        }
    }

    /// VoiceOver status suffix for an active queue item.
    public static func activeStateDescription(for playbackState: PlaybackState) -> String {
        switch playbackState {
        case .playing: "Currently playing"
        case .buffering: "Generating narration"
        case .paused: "Paused"
        case .idle: "Current sentence"
        }
    }

    public static func accessibilityLabel(
        for item: SentenceQueueItem,
        totalCount: Int,
        playbackState: PlaybackState
    ) -> String {
        let prefix = item.isSelectionItem ? "Selection sentence" : "Sentence"
        var parts: [String] = ["\(prefix) \(item.ordinalNumber) of \(max(totalCount, 1))"]
        if item.isActive {
            parts.append(activeStateDescription(for: playbackState))
        }
        if item.isOCR {
            parts.append("OCR recognized")
        }
        if !item.text.isEmpty {
            parts.append(item.text)
        }
        return parts.joined(separator: ", ")
    }
}

/// Safe cover image decoding helper that validates pixel dimensions and returns `nil` for invalid data.
public enum BookCoverDecoder: Sendable {
    public static func decodeImage(from data: Data?) -> NSImage? {
        guard let data, !data.isEmpty,
              let image = NSImage(data: data),
              image.size.width > 0,
              image.size.height > 0 else {
            return nil
        }
        return image
    }
}
