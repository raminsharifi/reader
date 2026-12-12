import ReaderCore
import ReaderDesign
import SwiftUI

/// Native SwiftUI hierarchical table-of-contents outline with disclosure controls, active section
/// tracking, auto-scroll, keyboard navigation, VoiceOver access, and previous/next section controls.
public struct DocumentTOCView: View {
    private let documentID: DocumentID?
    private let entries: [TOCEntry]
    private let activeSectionIndex: Int?
    private let format: DocumentFormat
    private let canNavigatePrevious: Bool
    private let canNavigateNext: Bool
    private let onSelectSection: @MainActor @Sendable (Int) -> Void
    private let onStepSection: @MainActor @Sendable (Int) -> Void

    @ResolvedNavigationThemeStyle private var style
    @State private var expandedIDs: Set<TOCNodeID>
    @State private var focusedNodeID: TOCNodeID?
    @State private var hoveredNodeID: TOCNodeID?
    @State private var pendingScrollRequest: PendingTOCScrollRequest?
    @State private var nextScrollToken: Int = 0
    @FocusState private var isOutlineFocused: Bool

    public init(
        documentID: DocumentID? = nil,
        entries: [TOCEntry],
        activeSectionIndex: Int? = nil,
        format: DocumentFormat = .epub,
        canNavigatePrevious: Bool = false,
        canNavigateNext: Bool = false,
        onSelectSection: @escaping @MainActor @Sendable (Int) -> Void = { _ in },
        onStepSection: @escaping @MainActor @Sendable (Int) -> Void = { _ in }
    ) {
        self.documentID = documentID
        self.entries = entries
        self.activeSectionIndex = activeSectionIndex
        self.format = format
        self.canNavigatePrevious = canNavigatePrevious
        self.canNavigateNext = canNavigateNext
        self.onSelectSection = onSelectSection
        self.onStepSection = onStepSection

        let nodes = TOCOutlineBuilder.buildNodes(from: entries)
        var initialExpanded = TOCOutlineBuilder.defaultExpandedIDs(for: nodes)
        let initialActive = TOCOutlineBuilder.activeNodeID(in: nodes, forSectionIndex: activeSectionIndex)
        if let initialActive {
            initialExpanded.formUnion(TOCOutlineBuilder.ancestorIDs(of: initialActive))
        }
        _expandedIDs = State(initialValue: initialExpanded)
        _pendingScrollRequest = State(
            initialValue: initialActive.map {
                PendingTOCScrollRequest(
                    documentID: documentID,
                    targetID: $0,
                    animated: false,
                    token: 0
                )
            }
        )
    }

    public var body: some View {
        let nodes = TOCOutlineBuilder.buildNodes(from: entries)
        let activeID = TOCOutlineBuilder.activeNodeID(in: nodes, forSectionIndex: activeSectionIndex)
        let rows = TOCOutlineBuilder.flattenedVisibleRows(
            from: nodes,
            expandedIDs: expandedIDs,
            activeNodeID: activeID
        )
        let stateSyncKey = TOCStateSyncKey(
            documentID: documentID,
            entries: entries,
            activeSectionIndex: activeSectionIndex
        )
        let scrollFulfillmentKey: TOCScrollFulfillmentKey? = if let pendingScrollRequest,
                                                                pendingScrollRequest.documentID == documentID,
                                                                rows.contains(where: { $0.id == pendingScrollRequest.targetID }) {
            TOCScrollFulfillmentKey(request: pendingScrollRequest)
        } else {
            nil
        }

        VStack(spacing: 10) {
            NavigationListContainer(isFocused: isOutlineFocused) {
                if rows.isEmpty {
                    NavigationEmptyStateView(
                        symbolName: "list.bullet.indent",
                        title: "No table of contents",
                        message: "Use Previous and Next below to move between \(format.sectionUnitPlural).",
                        accessibilityIdentifier: ReaderNavigationAccessibilityID.tocEmptyState
                    )
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(rows) { row in
                                    tocRowView(row: row)
                                        .id(row.id)
                                }
                            }
                            .padding(6)
                        }
                        .focusable(true)
                        .focused($isOutlineFocused)
                        .focusEffectDisabled(true)
                        .onKeyPress(.upArrow) {
                            handleKeyboard(.move(.previous), rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.downArrow) {
                            handleKeyboard(.move(.next), rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.home) {
                            handleKeyboard(.move(.first), rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.end) {
                            handleKeyboard(.move(.last), rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.rightArrow) {
                            handleKeyboard(.expandOrDescend, rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.leftArrow) {
                            handleKeyboard(.collapseOrAscend, rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.return) {
                            handleKeyboard(.activate, rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.space) {
                            handleKeyboard(.activate, rows: rows, proxy: proxy)
                        }
                        .task(id: scrollFulfillmentKey) {
                            guard let fulfillment = scrollFulfillmentKey else { return }
                            await Self.awaitNextMainRunLoopTurn()
                            guard !Task.isCancelled,
                                  pendingScrollRequest == fulfillment.request else {
                                return
                            }
                            scrollToNode(
                                fulfillment.request.targetID,
                                proxy: proxy,
                                animated: fulfillment.request.animated
                            )
                            pendingScrollRequest = nil
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            sectionStepFooter
        }
        .onChange(of: stateSyncKey) { oldKey, newKey in
            let freshNodes = TOCOutlineBuilder.buildNodes(from: entries)
            let freshActive = TOCOutlineBuilder.activeNodeID(
                in: freshNodes,
                forSectionIndex: activeSectionIndex
            )
            let documentChanged = oldKey.documentID != newKey.documentID || oldKey.entries != newKey.entries

            if documentChanged {
                var freshExpanded = TOCOutlineBuilder.defaultExpandedIDs(for: freshNodes)
                if let freshActive {
                    freshExpanded.formUnion(TOCOutlineBuilder.ancestorIDs(of: freshActive))
                }
                expandedIDs = freshExpanded
                focusedNodeID = freshActive
                hoveredNodeID = nil
                scheduleScroll(to: freshActive, animated: false)
            } else if oldKey.activeSectionIndex != newKey.activeSectionIndex {
                if let freshActive {
                    let ancestors = TOCOutlineBuilder.ancestorIDs(of: freshActive)
                    if !ancestors.isSubset(of: expandedIDs) {
                        expandedIDs.formUnion(ancestors)
                    }
                    scheduleScroll(to: freshActive, animated: !style.accessibility.reduceMotion)
                } else {
                    pendingScrollRequest = nil
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.tocContainer)
    }

    @ViewBuilder
    private func tocRowView(row: FlattenedTOCRow) -> some View {
        let palette = style.palette
        let isFocusedRow = isOutlineFocused && focusedNodeID == row.id
        let isHoveredRow = hoveredNodeID == row.id
        let indent = min(CGFloat(row.depth), 5.0) * 14.0
        let backgroundColor: ThemeColor = if row.isActive {
            palette.highlightBackground
        } else if isHoveredRow {
            palette.surfaceAlt
        } else {
            ThemeColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        let foregroundColor: ThemeColor = row.isActive ? palette.highlightForeground : palette.text
        let borderColor: ThemeColor? = if isFocusedRow {
            palette.focusRing
        } else if row.isActive && style.accessibility.prefersEmphasizedBorders {
            palette.playbackAccent
        } else {
            nil
        }

        HStack(spacing: 6) {
            if row.isActive {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(palette.playbackAccent.color)
                    .frame(width: style.metrics.highlightGutterIndicatorWidth, height: 18)
                    .accessibilityHidden(true)
            } else {
                Color.clear
                    .frame(width: style.metrics.highlightGutterIndicatorWidth, height: 18)
                    .accessibilityHidden(true)
            }

            if row.hasChildren {
                Button {
                    toggleExpansion(for: row.id)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(row.isActive ? palette.highlightForeground.color : palette.textMuted.color)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.isExpanded ? "Collapse \(row.title)" : "Expand \(row.title)")
                .accessibilityIdentifier(ReaderNavigationAccessibilityID.tocDisclosure(row.id))
            } else {
                Color.clear
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }

            Button {
                focusedNodeID = row.id
                onSelectSection(row.sectionIndex)
            } label: {
                Text(row.title)
                    .font(style.typography.uiBodyFont.weight(row.isActive ? .semibold : .regular))
                    .foregroundStyle(foregroundColor.color)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(row.title)
            .accessibilityLabel(TOCOutlineBuilder.accessibilityLabel(for: row, format: format))
            .accessibilityHint("Activates to jump to \(format.sectionUnitSingular) \(row.sectionIndex + 1).")
            .accessibilityAddTraits(row.isActive ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction(named: row.hasChildren ? (row.isExpanded ? "Collapse" : "Expand") : "Jump") {
                if row.hasChildren {
                    toggleExpansion(for: row.id)
                } else {
                    focusedNodeID = row.id
                    onSelectSection(row.sectionIndex)
                }
            }
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.tocRow(row.id))
        }
        .padding(.leading, 4 + indent)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(backgroundColor.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    borderColor?.color ?? .clear,
                    lineWidth: borderColor == nil ? 0 : style.borderWidth
                )
        )
        .onHover { hovering in
            if hovering {
                hoveredNodeID = row.id
            } else if hoveredNodeID == row.id {
                hoveredNodeID = nil
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var sectionStepFooter: some View {
        let unit = format.sectionUnitSingular
        return HStack(spacing: 8) {
            Button {
                onStepSection(-1)
            } label: {
                Label("Previous", systemImage: "chevron.left")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .disabled(!canNavigatePrevious)
            .accessibilityLabel("Previous \(unit)")
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.tocPreviousButton)

            Button {
                onStepSection(1)
            } label: {
                HStack(spacing: 4) {
                    Text("Next")
                    Image(systemName: "chevron.right")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .disabled(!canNavigateNext)
            .accessibilityLabel("Next \(unit)")
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.tocNextButton)
        }
    }

    private func toggleExpansion(for nodeID: TOCNodeID) {
        let updated = TOCOutlineBuilder.togglingExpansion(of: nodeID, in: expandedIDs)
        if let animation = style.accessibility.transitionAnimation {
            withAnimation(animation) {
                expandedIDs = updated
            }
        } else {
            expandedIDs = updated
        }
    }

    private func scheduleScroll(to targetID: TOCNodeID?, animated: Bool) {
        guard let targetID else {
            pendingScrollRequest = nil
            return
        }
        nextScrollToken &+= 1
        pendingScrollRequest = PendingTOCScrollRequest(
            documentID: documentID,
            targetID: targetID,
            animated: animated,
            token: nextScrollToken
        )
    }

    @MainActor
    private static func awaitNextMainRunLoopTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    private func scrollToNode(
        _ targetID: TOCNodeID,
        proxy: ScrollViewProxy,
        animated: Bool
    ) {
        if animated, let animation = style.accessibility.transitionAnimation {
            withAnimation(animation) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        } else {
            proxy.scrollTo(targetID, anchor: .center)
        }
    }

    private func handleKeyboard(
        _ action: TOCKeyboardAction,
        rows: [FlattenedTOCRow],
        proxy: ScrollViewProxy
    ) -> KeyPress.Result {
        let outcome = TOCOutlineBuilder.resolveKeyboardAction(
            action,
            focusedID: focusedNodeID,
            rows: rows,
            expandedIDs: expandedIDs
        )
        switch outcome {
        case .none:
            return .ignored
        case let .focus(nextID):
            focusedNodeID = nextID
            scrollToNode(nextID, proxy: proxy, animated: !style.accessibility.reduceMotion)
            return .handled
        case let .expand(nodeID):
            toggleExpansion(for: nodeID)
            return .handled
        case let .collapse(nodeID):
            toggleExpansion(for: nodeID)
            return .handled
        case let .selectSection(sectionIndex):
            onSelectSection(sectionIndex)
            return .handled
        }
    }
}

private struct TOCStateSyncKey: Equatable {
    let documentID: DocumentID?
    let entries: [TOCEntry]
    let activeSectionIndex: Int?
}

private struct PendingTOCScrollRequest: Equatable {
    let documentID: DocumentID?
    let targetID: TOCNodeID
    let animated: Bool
    let token: Int
}

private struct TOCScrollFulfillmentKey: Equatable {
    let request: PendingTOCScrollRequest
}
