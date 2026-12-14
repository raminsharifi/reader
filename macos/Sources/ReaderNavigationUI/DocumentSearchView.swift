import ReaderCore
import ReaderDesign
import SwiftUI

/// Native SwiftUI full-document search interface with injected query binding, loading/empty/error states,
/// highlighted snippets, keyboard navigation, and precise section/chunk jump actions.
public struct DocumentSearchView: View {
    private let documentID: DocumentID?
    @Binding private var query: String
    private let state: SearchPresentationState
    private let format: DocumentFormat
    private let isEnabled: Bool
    private let onSubmit: @MainActor @Sendable (String) -> Void
    private let onClear: @MainActor @Sendable () -> Void
    private let onSelectHit: @MainActor @Sendable (SearchHit) -> Void

    @ResolvedNavigationThemeStyle private var style
    @State private var focusedHit: ScopedSearchHitFocus?
    @State private var hoveredHit: ScopedSearchHitFocus?
    @FocusState private var isFieldFocused: Bool
    @FocusState private var isResultsFocused: Bool

    public init(
        documentID: DocumentID? = nil,
        query: Binding<String>,
        state: SearchPresentationState,
        format: DocumentFormat = .epub,
        isEnabled: Bool = true,
        onSubmit: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        onClear: @escaping @MainActor @Sendable () -> Void = {},
        onSelectHit: @escaping @MainActor @Sendable (SearchHit) -> Void = { _ in }
    ) {
        self.documentID = documentID
        self._query = query
        self.state = state
        self.format = format
        self.isEnabled = isEnabled
        self.onSubmit = onSubmit
        self.onClear = onClear
        self.onSelectHit = onSelectHit
    }

    public var body: some View {
        let hitItems = SearchPresentationBuilder.buildHitItems(from: state.hits, format: format)

        VStack(spacing: 10) {
            searchInputBar

            if !state.statusSummary.isEmpty {
                statusRow
            }

            NavigationListContainer(isFocused: isEnabled && isResultsFocused) {
                resultsContent(hitItems: hitItems)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: documentID) { _, _ in
            focusedHit = nil
            hoveredHit = nil
            isFieldFocused = false
            isResultsFocused = false
        }
        .onChange(of: isEnabled) { _, newEnabled in
            if !newEnabled {
                focusedHit = nil
                hoveredHit = nil
                isFieldFocused = false
                isResultsFocused = false
            }
        }
        .onChange(of: state) { _, _ in
            focusedHit = nil
            hoveredHit = nil
        }
        .onDisappear {
            focusedHit = nil
            hoveredHit = nil
            isFieldFocused = false
            isResultsFocused = false
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchContainer)
    }

    private var searchInputBar: some View {
        let palette = style.palette
        let canSubmit = isEnabled
            && SearchPresentationBuilder.normalizedSubmissionQuery(from: query) != nil
            && !state.isLoading
        let canClear = !query.isEmpty || state != .idle

        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textMuted.color)
                    .accessibilityHidden(true)

                TextField("Search this document", text: $query)
                    .textFieldStyle(.plain)
                    .font(style.typography.uiBodyFont)
                    .foregroundStyle(palette.text.color)
                    .disabled(!isEnabled)
                    .focused($isFieldFocused)
                    .onSubmit {
                        submitCurrentQuery()
                    }
                    .onKeyPress(.escape) {
                        guard isEnabled, canClear else { return .ignored }
                        clearSearch()
                        return .handled
                    }
                    .accessibilityLabel("Search this document")
                    .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchField)

                if canClear {
                    Button {
                        clearSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textMuted.color)
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
                    .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchClearButton)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                    .fill(isFieldFocused ? palette.surface.color : palette.surfaceAlt.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                    .strokeBorder(
                        isFieldFocused ? palette.focusRing.color : palette.border.color,
                        lineWidth: isFieldFocused ? style.metrics.emphasizedBorderWidth : style.borderWidth
                    )
            )

            Button {
                submitCurrentQuery()
            } label: {
                Text(state.isLoading ? "Searching…" : "Search")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(ReaderButtonStyle(variant: .primary))
            .disabled(!canSubmit)
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchSubmitButton)
        }
    }

    private var statusRow: some View {
        let palette = style.palette
        return HStack(spacing: 6) {
            if state.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Text(state.statusSummary)
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.textMuted.color)
                .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchStatusLabel)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func resultsContent(hitItems: [SearchHitItem]) -> some View {
        let palette = style.palette
        switch state {
        case .idle:
            NavigationEmptyStateView(
                symbolName: "magnifyingglass",
                illustratedScene: .search,
                title: isEnabled ? "Search this document" : "No document open",
                message: isEnabled
                    ? "Enter a word or phrase to jump directly to matching passages across all \(format.sectionUnitPlural)."
                    : "Open an EPUB or PDF to search across its text.",
                accessibilityIdentifier: ReaderNavigationAccessibilityID.searchIdleState
            )

        case let .loading(activeQuery):
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Searching…")
                    .font(style.typography.uiTitleFont)
                    .foregroundStyle(palette.text.color)
                if !activeQuery.isEmpty {
                    Text("Looking for “\(activeQuery)” across the document.")
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.textMuted.color)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchLoadingState)

        case let .failed(failedQuery, message):
            VStack(spacing: 12) {
                ReaderStatusBadge("Search Failed", variant: .warning)
                Text(message)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.text.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if !failedQuery.isEmpty && isEnabled {
                    Button("Try Again") {
                        guard isEnabled, !state.isLoading else { return }
                        onSubmit(failedQuery)
                    }
                    .buttonStyle(ReaderButtonStyle(variant: .secondary))
                    .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchRetryButton)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchErrorState)

        case let .loaded(loadedQuery, _):
            if hitItems.isEmpty {
                NavigationEmptyStateView(
                    symbolName: "text.magnifyingglass",
                    illustratedScene: .search,
                    title: "No matches found",
                    message: loadedQuery.isEmpty
                        ? "No matching passages were found."
                        : "No passages matched “\(loadedQuery)”.",
                    accessibilityIdentifier: ReaderNavigationAccessibilityID.searchEmptyState
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(hitItems) { item in
                                searchHitRow(
                                    item: item,
                                    totalCount: hitItems.count,
                                    query: loadedQuery
                                )
                                .id(item.id)
                            }
                        }
                        .padding(6)
                    }
                    .disabled(!isEnabled)
                    .focusable(isEnabled)
                    .focused($isResultsFocused)
                    .focusEffectDisabled(true)
                    .onKeyPress(.upArrow) {
                        moveFocus(.previous, items: hitItems, proxy: proxy)
                    }
                    .onKeyPress(.downArrow) {
                        moveFocus(.next, items: hitItems, proxy: proxy)
                    }
                    .onKeyPress(.home) {
                        moveFocus(.first, items: hitItems, proxy: proxy)
                    }
                    .onKeyPress(.end) {
                        moveFocus(.last, items: hitItems, proxy: proxy)
                    }
                    .onKeyPress(.return) {
                        activateFocusedHit(in: hitItems)
                    }
                    .onKeyPress(.space) {
                        activateFocusedHit(in: hitItems)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func searchHitRow(
        item: SearchHitItem,
        totalCount: Int,
        query: String
    ) -> some View {
        let palette = style.palette
        let isFocusedRow = isEnabled && isResultsFocused && activeFocusedHitID == item.id
        let isHoveredRow = isEnabled && activeHoveredHitID == item.id
        let highlighted = SearchPresentationBuilder.highlightedSnippet(
            snippet: item.snippet,
            query: query,
            style: style
        )

        Button {
            guard isEnabled else { return }
            isResultsFocused = true
            focusedHit = ScopedSearchHitFocus(documentID: documentID, hitID: item.id)
            onSelectHit(item.hit)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    let fallbackTitle = "\(format == .pdf ? "Page" : "Chapter") \(item.sectionIndex + 1)"
                    let trimmedTitle = item.sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(trimmedTitle.isEmpty ? fallbackTitle : trimmedTitle)
                        .font(style.typography.uiBodyFont.weight(.semibold))
                        .foregroundStyle(palette.text.color)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(item.locationSummary)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.accent.color)
                        .lineLimit(1)
                }

                Text(highlighted)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHoveredRow ? palette.surfaceAlt.color : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isFocusedRow ? palette.focusRing.color : .clear,
                        lineWidth: isFocusedRow ? style.metrics.emphasizedBorderWidth : 0
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.6)
        .onHover { hovering in
            guard isEnabled else {
                hoveredHit = nil
                return
            }
            if hovering {
                hoveredHit = ScopedSearchHitFocus(documentID: documentID, hitID: item.id)
            } else if hoveredHit?.documentID == documentID && hoveredHit?.hitID == item.id {
                hoveredHit = nil
            }
        }
        .accessibilityLabel(SearchPresentationBuilder.accessibilityLabel(for: item, totalCount: totalCount))
        .accessibilityHint(
            isEnabled
                ? "Activates to jump to \(item.locationSummary)."
                : "Unavailable while document is loading."
        )
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.searchHitRow(item.id))
    }

    private var activeFocusedHitID: SearchHitID? {
        guard isEnabled,
              let focusedHit,
              focusedHit.documentID == documentID else {
            return nil
        }
        return focusedHit.hitID
    }

    private var activeHoveredHitID: SearchHitID? {
        guard isEnabled,
              let hoveredHit,
              hoveredHit.documentID == documentID else {
            return nil
        }
        return hoveredHit.hitID
    }

    private func submitCurrentQuery() {
        guard isEnabled, !state.isLoading else { return }
        if let normalized = SearchPresentationBuilder.normalizedSubmissionQuery(from: query) {
            onSubmit(normalized)
        } else if !query.isEmpty || state != .idle {
            focusedHit = nil
            onClear()
        }
    }

    private func clearSearch() {
        guard isEnabled else { return }
        query = ""
        focusedHit = nil
        hoveredHit = nil
        onClear()
    }

    private func moveFocus(
        _ step: NavigationFocusStep,
        items: [SearchHitItem],
        proxy: ScrollViewProxy
    ) -> KeyPress.Result {
        guard isEnabled,
              let nextID = LinearNavigationFocus.nextID(
                  from: activeFocusedHitID,
                  in: items.map(\.id),
                  step: step
              ) else {
            return .ignored
        }
        focusedHit = ScopedSearchHitFocus(documentID: documentID, hitID: nextID)
        if let animation = $style.scroll {
            withAnimation(animation) {
                proxy.scrollTo(nextID, anchor: .center)
            }
        } else {
            proxy.scrollTo(nextID, anchor: .center)
        }
        return .handled
    }

    private func activateFocusedHit(in items: [SearchHitItem]) -> KeyPress.Result {
        guard isEnabled,
              let focusedHitID = activeFocusedHitID,
              let item = items.first(where: { $0.id == focusedHitID }) else {
            return .ignored
        }
        onSelectHit(item.hit)
        return .handled
    }
}

private struct ScopedSearchHitFocus: Equatable {
    let documentID: DocumentID?
    let hitID: SearchHitID
}
