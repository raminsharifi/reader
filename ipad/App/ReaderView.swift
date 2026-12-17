import ReaderCore
import SwiftUI

struct ReaderView: View {
    let model: ReaderModel
    let showLibrary: () -> Void
    let showAppearance: () -> Void
    let showVoice: () -> Void

    enum Panel: String, CaseIterable, Identifiable {
        case contents = "Contents", find = "Find", annotations = "Annotations", queue = "Sentence Queue"
        var id: Self { self }
        var icon: String {
            switch self {
            case .contents: return "list.bullet.indent"
            case .find: return "magnifyingglass"
            case .annotations: return "bookmark"
            case .queue: return "text.line.first.and.arrowtriangle.forward"
            }
        }
    }

    private enum Sheet: String, Identifiable {
        case navigation, note, ink, intelligence
        var id: Self { self }
    }

    @State private var panel = Panel.contents
    @State private var showNavigator = false
    @State private var sheet: Sheet?
    @State private var note: Annotation?
    @State private var goTo = ""
    @State private var showingLocation = false
    @State private var selectedText: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubSentence: Double?
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                if showNavigator && proxy.size.width >= 820 {
                    navigator.frame(width: 260)
                    Divider()
                }
                VStack(spacing: 0) {
                    if proxy.size.height >= 390 { header } else { sectionControls.padding(4) }
                    Divider()
                    reader(width: proxy.size.width - (showNavigator && proxy.size.width >= 820 ? 260 : 0))
                    Divider()
                    transport(short: proxy.size.height < 490)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Library", systemImage: "chevron.backward", action: showLibrary)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Find in Book", systemImage: "magnifyingglass") { show(.find, width: proxy.size.width) }
                        .keyboardShortcut("f", modifiers: .command)
                    Button("Navigate", systemImage: "list.bullet.indent") {
                        if proxy.size.width >= 820 {
                            showNavigator.toggle()
                        } else {
                            show(.contents, width: proxy.size.width)
                        }
                    }
                    Menu {
                        Button("Appearance", systemImage: "textformat.size", action: showAppearance)
                        Button("Voice", systemImage: "waveform", action: showVoice)
                        Button("Go to Section", systemImage: "arrow.right.to.line") {
                            goTo = String(model.position.section + 1)
                            showingLocation = true
                        }
                        Button("Sentence Queue", systemImage: Panel.queue.icon) { show(.queue, width: proxy.size.width) }
                        Button("Annotations", systemImage: Panel.annotations.icon) { show(.annotations, width: proxy.size.width) }
                        if model.item?.format == .pdf {
                            Button("Recognize Page Text", systemImage: "text.viewfinder") { model.recognizeCurrentPage() }
                                .disabled(model.recognizing)
                            Button("Mark Up Page", systemImage: "pencil.tip") { sheet = .ink }
                        }
                        Button("Reading Assistant", systemImage: "sparkles") { selectedText = nil; sheet = .intelligence }
                            .disabled(model.section?.sentences.isEmpty != false)
                        Button("Export Section Audio", systemImage: "square.and.arrow.up") { model.exportChapter() }
                            .disabled(model.exportProgress != nil || model.section?.sentences.isEmpty != false)
                        Button("Toggle Highlight", systemImage: "highlighter") { model.toggleAnnotation(.highlight) }
                            .disabled(model.book?.sentence(at: model.position) == nil)
                        Button("Share Annotations", systemImage: "square.and.arrow.up") { shareAnnotations() }
                            .disabled(model.item?.annotations.isEmpty != false)
                    } label: { Label("Reader Actions", systemImage: "ellipsis.circle") }
                }
            }
        }
        .navigationTitle(model.book?.title ?? "Reader")
        .navigationBarTitleDisplayMode(.inline)
        .background(palette.background)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .navigation:
                NavigationStack {
                    navigator
                        .navigationTitle("Navigate")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { self.sheet = nil } }
                        }
                }
            case .note:
                if let note { NoteEditor(annotation: note, save: model.saveAnnotation) }
            case .ink:
                if let item = model.item {
                    InkEditor(model: model, source: model.disk.source(item), page: model.position.section)
                }
            case .intelligence:
                IntelligenceView(text: selectedText ?? model.section?.sentences.joined(separator: " ") ?? "")
            }
        }
        .alert("Go to Section", isPresented: $showingLocation) {
            TextField("Section number", text: $goTo).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Go") {
                if let value = Int(goTo), let book = model.book, (1...book.sections.count).contains(value) {
                    model.move(to: Position(section: value - 1))
                } else {
                    model.error = "Enter a section number between 1 and \(model.book?.sections.count ?? 1)."
                }
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack { heading; Spacer(); sectionControls }
            VStack(alignment: .leading, spacing: 10) { heading; sectionControls }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
        .background(palette.surface.opacity(0.55))
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.section?.title ?? "")
                .font(.system(.title2, design: .serif, weight: .semibold))
                .lineLimit(2)
                .accessibilityIdentifier("reader.section")
            if let count = model.book?.sections.count {
                Text("Section \(model.position.section + 1) of \(count)")
                    .font(.caption)
                    .foregroundStyle(palette.muted)
            }
        }
    }

    private var sectionControls: some View {
        HStack(spacing: 8) {
            if model.item?.format != .text {
                Picker("Reading view", selection: Binding(get: { model.preferences.layout }, set: {
                    model.updatePreference(\.layout, $0)
                })) {
                    ForEach(ReaderLayout.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(minWidth: 138, idealWidth: 175, maxWidth: 220)
            }
            Button("Previous Section", systemImage: "chevron.left") { model.turn(false) }
                .disabled(model.position.section == 0)
                .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
            Button("Next Section", systemImage: "chevron.right") { model.turn(true) }
                .disabled((model.book?.sections.count ?? 1) <= model.position.section + 1)
                .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
        }
        .labelStyle(.iconOnly)
        .buttonStyle(ReaderAction())
    }

    @ViewBuilder private func reader(width: CGFloat) -> some View {
        let layout = model.item?.format == .text ? ReaderLayout.text : model.preferences.layout
        switch layout {
        case .text: reflow
        case .page: sourcePage
        case .split:
            let direction = width >= 630 ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            direction {
                sourcePage.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                reflow.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var reflow: some View {
        ReflowView(model: model, annotate: { action, position in
            switch action {
            case .note:
                note = Annotation(kind: .note, position: position, quote: model.book?.sentence(at: position) ?? "")
                sheet = .note
            case .assistant:
                selectedText = model.book?.sentence(at: position)
                sheet = .intelligence
            }
        })
    }

    @ViewBuilder private var sourcePage: some View {
        if let item = model.item {
            switch item.format {
            case .pdf:
                PDFPagePane(url: model.disk.source(item), index: model.position.section,
                            annotations: item.annotations.filter { $0.kind == .ink },
                            section: item.recognizedPages[model.position.section] == nil ? model.section : nil,
                            sentence: model.position.sentence) { index in
                    if index != model.position.section { model.move(to: Position(section: index)) }
                }
                .overlay {
                    if model.recognizingPage == model.position.section {
                        PageScanOverlay(reduceMotion: reduceMotion)
                    }
                }
                .overlay(alignment: .bottom) {
                    if item.recognizedPages[model.position.section] != nil {
                        Label("Recognized text", systemImage: "text.viewfinder")
                            .font(.caption).padding(8).background(.regularMaterial, in: Capsule()).padding(8)
                    }
                }
            case .epub:
                if let source = model.section?.source {
                    EPUBPagePane(root: model.disk.epubRoot(item), source: source, fragment: model.fragment) { target, fragment in
                        guard let book = model.book, let index = book.sections.firstIndex(where: { $0.source == target }) else { return }
                        let sentence = fragment.flatMap { book.sections[index].anchors[$0] } ?? 0
                        model.move(to: Position(section: index, sentence: sentence), fragment: fragment)
                    }.id(item.id)
                }
            case .text: reflow
            }
        }
    }

    private var navigator: some View {
        ReaderNavigator(model: model, selection: $panel) { entry in
            model.move(to: entry.position, fragment: entry.fragment)
            if sheet == .navigation { sheet = nil }
        } edit: { annotation in
            if annotation.kind == .ink {
                model.move(to: annotation.position, autoplay: false)
                sheet = .ink
            } else {
                note = annotation
                sheet = .note
            }
        }
    }

    private func show(_ panel: Panel, width: CGFloat) {
        self.panel = panel
        if width >= 820 { showNavigator = true } else { sheet = .navigation }
    }

    private func transport(short: Bool) -> some View {
        VStack(spacing: 7) {
            if let progress = model.exportProgress {
                HStack {
                    ProgressView("Exporting WAV", value: progress).tint(palette.highlight)
                    Button("Cancel") { model.cancelExport() }
                }
            }
            if !short && !model.preferences.compactPlayer {
                HStack {
                    Label(playbackStatus, systemImage: "waveform").lineLimit(1)
                    Spacer()
                    Text(model.item?.progress ?? 0, format: .percent.precision(.fractionLength(0)))
                        .accessibilityLabel("Reading progress")
                }
                .font(.caption)
                .foregroundStyle(palette.muted)
                if let count = model.section?.sentences.count, count > 1 {
                    HStack {
                        Slider(value: Binding(
                            get: { scrubSentence ?? Double(model.position.sentence) },
                            set: { scrubSentence = $0 }
                        ), in: 0...Double(count - 1), step: 1, onEditingChanged: { active in
                            if !active, let sentence = scrubSentence {
                                model.move(to: Position(section: model.position.section, sentence: Int(sentence)))
                                scrubSentence = nil
                            }
                        }) {
                            Text("Sentence position")
                        }
                        .tint(palette.highlight)
                        Text("\(Int(scrubSentence ?? Double(model.position.sentence)) + 1) / \(count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.muted)
                            .accessibilityHidden(true)
                    }
                }
                ProgressView(value: model.item?.progress ?? 0).tint(palette.highlight).accessibilityHidden(true)
            }
            ViewThatFits(in: .horizontal) {
                HStack { playbackButtons; Spacer(); annotationButtons }
                HStack { playbackButtons; Spacer(); annotationButtons }.labelStyle(.iconOnly)
                VStack(spacing: 6) { HStack { playbackButtons }; HStack { annotationButtons } }.labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(palette.surface)
    }

    private var playbackStatus: String {
        if model.narration.usingFallback { return "Homelab fallback" }
        if model.narration.phase == .loading { return "Preparing narration" }
        if model.narration.phase == .paused { return "Paused" }
        return model.preferences.profile.rawValue
    }

    @ViewBuilder private var playbackButtons: some View {
        Button("Previous Sentence", systemImage: "backward.end.fill") { model.step(false) }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(model.book?.adjacent(to: model.position, forward: false) == nil)
            .buttonStyle(ReaderAction())
        let active = model.narration.phase == .playing || model.narration.phase == .loading
        Button(active ? "Pause" : "Play", systemImage: active ? "pause.fill" : "play.fill") { model.togglePlayback() }
            .keyboardShortcut(.space, modifiers: [])
            .buttonStyle(ReaderAction(primary: true))
            .accessibilityIdentifier("reader.play")
        Button("Next Sentence", systemImage: "forward.end.fill") { model.step(true) }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(model.book?.adjacent(to: model.position, forward: true) == nil)
            .buttonStyle(ReaderAction())
            .accessibilityIdentifier("reader.next")
        Menu {
            ControlGroup {
                Button("Slower", systemImage: "minus") {
                    model.updatePreference(\.speed, max(0.5, ((model.preferences.speed * 20).rounded() - 1) / 20))
                }.disabled(model.preferences.speed <= 0.5)
                Button("Faster", systemImage: "plus") {
                    model.updatePreference(\.speed, min(2, ((model.preferences.speed * 20).rounded() + 1) / 20))
                }.disabled(model.preferences.speed >= 2)
            }
            ForEach([0.5, 0.75, 1, 1.15, 1.25, 1.5, 1.75, 2], id: \.self) { speed in
                Button {
                    model.updatePreference(\.speed, speed)
                } label: {
                    if speed == model.preferences.speed {
                        Label(speed.formatted() + "×", systemImage: "checkmark")
                    } else {
                        Text(speed.formatted() + "×")
                    }
                }
            }
        } label: { Text(model.preferences.speed.formatted() + "×").monospacedDigit() }
    }

    @ViewBuilder private var annotationButtons: some View {
        let bookmark = model.item?.annotations.contains { $0.kind == .bookmark && $0.position == model.position } == true
        Button(bookmark ? "Remove Bookmark" : "Bookmark", systemImage: bookmark ? "bookmark.fill" : "bookmark") {
            model.toggleAnnotation(.bookmark)
        }
        .keyboardShortcut("d", modifiers: .command)
        .accessibilityIdentifier("reader.bookmark")
        Button("Add Note", systemImage: "square.and.pencil") {
            note = Annotation(kind: .note, position: model.position, quote: model.book?.sentence(at: model.position) ?? "")
            sheet = .note
        }
        Button(model.preferences.compactPlayer ? "Expand Player" : "Compact Player",
               systemImage: model.preferences.compactPlayer ? "chevron.up" : "chevron.down") {
            model.updatePreference(\.compactPlayer, !model.preferences.compactPlayer)
        }
        .accessibilityIdentifier("reader.togglePlayer")
    }

    private func shareAnnotations() {
        guard let item = model.item else { return }
        let body = item.annotations.map { entry in
            ["\(entry.kind.rawValue.capitalized) · Section \(entry.position.section + 1)", entry.quote, entry.note]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }.joined(separator: "\n\n")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Phonon Annotations.txt")
        do {
            try (item.title + "\n\n" + body).write(to: file, atomically: true, encoding: .utf8)
            model.sharedFile = .init(url: file)
        } catch { model.error = error.localizedDescription }
    }
}

private struct PageScanOverlay: View {
    let reduceMotion: Bool
    @State private var scanning = false
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            if !reduceMotion {
                GeometryReader { proxy in
                    Rectangle().fill(palette.highlight.gradient)
                        .frame(height: 2)
                        .shadow(color: palette.highlight, radius: 7)
                        .offset(y: scanning ? max(0, proxy.size.height - 2) : 0)
                        .onAppear {
                            withAnimation(.easeInOut(duration: 1.9).repeatForever(autoreverses: true)) {
                                scanning = true
                            }
                        }
                }
            }
            ProgressView("Recognizing page text").padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
        .allowsHitTesting(false)
    }
}

private struct ReflowView: View {
    enum Action { case note, assistant }
    let model: ReaderModel
    let annotate: (Action, Position) -> Void
    @Environment(\.palette) private var palette
    @ScaledMetric private var scale: Double = 1.0
    @State private var scroll = ScrollPosition(idType: Int.self)

    var body: some View {
        if let section = model.section, !section.sentences.isEmpty {
            let highlights = Set(model.item?.annotations.filter {
                $0.kind == .highlight && $0.position.section == model.position.section
            }.map { $0.position.sentence } ?? [])
            GeometryReader { viewport in
                let width = min(745, viewport.size.width - 52)
                let textSize = model.preferences.fontSize * scale
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(section.runs) { run in
                            paragraph(section.sentences[run.range], run: run, highlights: highlights)
                                .padding(.top, run.continuation ? 4 : 17)
                                .id(run.id)
                        }
                    }
                    .scrollTargetLayout()
                    .frame(maxWidth: 745, alignment: .leading)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity)
                }
                .scrollPosition($scroll, anchor: .top)
                .onScrollPhaseChange { old, new, context in
                    guard new == .idle, old == .decelerating || old == .interacting else { return }
                    let offset = context.geometry.contentOffset.y + context.geometry.contentInsets.top
                    model.saveViewport(ReadingViewport(position: model.position, topRun: scroll.viewID(type: Int.self),
                                                       offset: offset, width: width, textSize: textSize,
                                                       preferences: model.preferences))
                }
                .accessibilityIdentifier("reader.text")
                .simultaneousGesture(DragGesture(minimumDistance: 48).onEnded { drag in
                    let travel = drag.translation
                    if abs(travel.width) > 85, abs(travel.width) > 2 * abs(travel.height) {
                        model.turn(travel.width < 0)
                    }
                })
                .onChange(of: model.position, initial: true) { previous, position in
                    // Delay until the new lazy stack has received its children.
                    Task { @MainActor in
                        await Task.yield()
                        guard position == model.position else { return }
                        if previous == position, let saved = model.item?.viewport, saved.position == position {
                            if saved.matches(width: width, textSize: textSize, preferences: model.preferences) {
                                scroll.scrollTo(y: saved.offset)
                                return
                            }
                            if let top = saved.topRun, section.runs.contains(where: { $0.id == top }) {
                                scroll.scrollTo(id: top, anchor: .top)
                                return
                            }
                        }
                        if position.sentence == 0 { scroll.scrollTo(edge: .top) }
                        else if let run = section.runs.first(where: { $0.range.contains(position.sentence) }) {
                            scroll.scrollTo(id: run.id, anchor: .center)
                        }
                    }
                }
            }
            .id(model.position.section)
        } else {
            VStack(spacing: 15) {
                ContentUnavailableView("No Text on This Page", systemImage: "doc.text.magnifyingglass")
                if model.item?.format == .pdf {
                    Button(model.recognizing ? "Recognizing Text…" : "Recognize Page Text", systemImage: "text.viewfinder") {
                        model.recognizeCurrentPage()
                    }
                    .disabled(model.recognizing)
                    .buttonStyle(ReaderAction(primary: true))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func paragraph(_ sentences: ArraySlice<String>, run: BookSection.Run, highlights: Set<Int>) -> some View {
        let start = run.id
        var styled = AttributedString()
        for (index, sentence) in sentences.enumerated() {
            let key = start + index
            var part = AttributedString(sentence)
            part.foregroundColor = palette.ink
            part.link = URL(string: "phonon-sentence://select/\(key)")
            if key == model.position.sentence {
                part.backgroundColor = palette.highlight.opacity(palette.dark ? 0.28 : 0.36)
            } else if highlights.contains(key) {
                part.backgroundColor = palette.highlight.opacity(0.20)
                part.underlineStyle = .single
            }
            styled += part
            if index < sentences.count - 1 { styled += AttributedString(" ") }
        }
        let size = model.preferences.fontSize * scale
        let heading = run.style == .heading
        let inset = run.style == .quotation || run.style == .listItem
        let design: Font.Design = run.style == .code ? .monospaced : (model.preferences.serif ? .serif : .default)
        return Text(styled)
            .font(.system(size: size * (heading ? 1.22 : run.style == .caption ? 0.88 : 1),
                          weight: heading ? .semibold : .regular, design: design))
            .italic(run.style == .quotation || run.style == .caption)
            .padding(.leading, inset ? size : 0)
            .overlay(alignment: .topLeading) {
                if run.style == .quotation { Capsule().fill(palette.highlight).frame(width: 3) }
                if run.style == .listItem && !run.continuation { Text("•").font(.system(size: size)) }
            }
            .lineSpacing(size * (model.preferences.lineHeight - 1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.openURL, OpenURLAction { url in
                guard let sentence = Int(url.lastPathComponent) else { return .discarded }
                model.move(to: Position(section: model.position.section, sentence: sentence))
                return .handled
            })
            .contextMenu {
                let sentence = (start..<(start + sentences.count)).contains(model.position.sentence) ? model.position.sentence : start
                let target = Position(section: model.position.section, sentence: sentence)
                Button("Play from Here", systemImage: "play") { model.move(to: target, autoplay: true) }
                Button("Bookmark", systemImage: "bookmark") { model.toggleAnnotation(.bookmark, at: target) }
                Button("Toggle Highlight", systemImage: "highlighter") { model.toggleAnnotation(.highlight, at: target) }
                Button("Add Note", systemImage: "square.and.pencil") { annotate(.note, target) }
                Button("Explain Sentence", systemImage: "sparkles") { annotate(.assistant, target) }
                Button("Copy Paragraph", systemImage: "doc.on.doc") { UIPasteboard.general.string = model.section?.paragraphText(containing: run) }
            }
    }
}

private struct ReaderNavigator: View {
    let model: ReaderModel
    @Binding var selection: ReaderView.Panel
    let jump: (ContentsEntry) -> Void
    let edit: (Annotation) -> Void
    @State private var query = ""
    @State private var exact = false
    @State private var matches: [SearchResult] = []
    @State private var searching = false
    @FocusState private var searchFocus: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            Picker("Navigation", selection: $selection) {
                ForEach(ReaderView.Panel.allCases) {
                    Label($0.rawValue, systemImage: $0.icon).labelStyle(.iconOnly).tag($0)
                }
            }
            .pickerStyle(.segmented)
            .padding(12)
            List {
                switch selection {
                case .contents:
                    Section("Contents") {
                        ForEach(model.book?.contents ?? []) { entry in
                            Button { jump(entry) } label: {
                                Text(entry.title).padding(.leading, CGFloat(min(entry.depth, 4)) * 12)
                            }
                        }
                    }
                case .find:
                    Section("Find in Book") {
                        TextField("Search text", text: $query).focused($searchFocus)
                            .accessibilityIdentifier("reader.searchField")
                        Toggle("Match case", isOn: $exact)
                    }
                    if !query.isEmpty {
                        Section(searching ? "Searching" : (matches.isEmpty ? "No results" : "\(matches.count) results")) {
                            ForEach(matches) { match in
                                Button {
                                    jump(ContentsEntry(title: match.passage, position: match.position))
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(match.passage).lineLimit(3)
                                        Text("Section \(match.position.section + 1)").font(.caption).foregroundStyle(palette.muted)
                                    }
                                }
                            }
                        }
                    }
                case .annotations:
                    Section("Annotations") {
                        if model.item?.annotations.isEmpty != false { Text("No bookmarks, notes, or highlights yet.") }
                        ForEach(model.item?.annotations ?? []) { annotation in
                            Button {
                                if annotation.kind == .ink { edit(annotation) }
                                else { jump(ContentsEntry(title: annotation.quote, position: annotation.position)) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(annotation.kind.rawValue.capitalized, systemImage: annotation.kind == .bookmark ? "bookmark" : "pencil")
                                        .font(.caption).foregroundStyle(palette.muted)
                                    Text(annotation.note.isEmpty ? annotation.quote : annotation.note).lineLimit(3)
                                }
                            }
                            .contextMenu {
                                if annotation.kind == .note || annotation.kind == .ink {
                                    Button("Edit", systemImage: "pencil") { edit(annotation) }
                                }
                                Button("Remove", systemImage: "trash", role: .destructive) { model.removeAnnotation(annotation) }
                            }
                            .swipeActions { Button("Remove", role: .destructive) { model.removeAnnotation(annotation) } }
                        }
                    }
                case .queue:
                    Section("Sentence Queue") {
                        if let sentences = model.section?.sentences {
                            ForEach(sentences.indices, id: \.self) { index in
                                Button {
                                    jump(ContentsEntry(title: sentences[index], position: Position(section: model.position.section, sentence: index)))
                                } label: { Text(sentences[index]).lineLimit(3) }
                                    .listRowBackground(index == model.position.sentence ? palette.surface : Color.clear)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .listStyle(.plain)
        }
        .background(palette.background)
        .task(id: selection) { searchFocus = selection == .find }
        .task(id: SearchRequest(query: query, exact: exact, visible: selection == .find, recognizing: model.recognizing)) {
            guard selection == .find, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let book = model.book else {
                matches = []
                searching = false
                return
            }
            let needle = query
            let matchCase = exact
            searching = true
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { book.search(needle, caseSensitive: matchCase) }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            matches = result
            searching = false
        }
    }

    private struct SearchRequest: Equatable {
        let query: String
        let exact: Bool
        let visible: Bool
        let recognizing: Bool
    }
}

private struct NoteEditor: View {
    @State var annotation: Annotation
    let save: (Annotation) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                if !annotation.quote.isEmpty { Text(annotation.quote).font(.system(.body, design: .serif)) }
                TextEditor(text: $annotation.note).frame(minHeight: 160).accessibilityLabel("Note")
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Reading Note")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(annotation); dismiss() }
                        .disabled(annotation.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
