import ImageIO
import ReaderCore
import SwiftUI

struct LibraryView: View {
    @Bindable var model: ReaderModel
    let add: () -> Void
    let quickRead: () -> Void
    let remove: (LibraryBook) -> Void
    @Environment(\.palette) private var palette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    @State private var shelfVisible = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let latest = model.index.items.max(by: { $0.opened < $1.opened }), model.libraryFilter.isEmpty {
                    resumeCard(latest)
                    if model.index.items.count > 1 { recentShelf }
                } else if model.index.items.isEmpty {
                    emptyLibrary
                }
                if !model.index.items.isEmpty {
                    HStack {
                        Text("Your books")
                            .font(.system(.title2, design: .serif, weight: .semibold))
                        Spacer()
                        Menu {
                            Picker("Sort", selection: $model.librarySort) {
                                ForEach(ReaderModel.LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            Label("Sort", systemImage: "arrow.up.arrow.down")
                        }
                    }
                    if model.filteredItems.isEmpty {
                        ContentUnavailableView.search(text: model.libraryFilter)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 155, maximum: 245), spacing: 22)], alignment: .leading, spacing: 26) {
                            ForEach(model.filteredItems) { item in
                                bookTile(item)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 1070, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
        .background(palette.background)
        .navigationTitle("Library")
        .onAppear {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.52)) { shelfVisible = true }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Import Document", systemImage: "plus", action: add)
                    Button("Quick Read", systemImage: "text.badge.plus", action: quickRead)
                } label: { Label("Add", systemImage: "plus") }
            }
        }
        .modifier(LibrarySearch(enabled: !model.index.items.isEmpty, query: $model.libraryFilter))
    }

    private var recentShelf: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recently opened").font(.system(.title2, design: .serif, weight: .semibold))
            ScrollView(.horizontal) {
                LazyHStack(spacing: 16) {
                    ForEach(model.index.items.sorted { $0.opened > $1.opened }.prefix(12)) { item in
                        Button { model.open(item) } label: {
                            BookCover(item: item, url: model.disk.cover(item))
                                .frame(width: 105, height: 148)
                                .shadow(color: palette.ink.opacity(0.15), radius: 5, y: 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)
                        .accessibilityValue(Text(item.progress, format: .percent))
                        .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { remove(item) } }
                        .scrollTransition(.interactive, axis: .horizontal) { [reduceMotion] view, phase in
                            view.rotation3DEffect(.degrees(reduceMotion ? 0 : -24 * phase.value), axis: (x: 0, y: 1, z: 0))
                                .scaleEffect(reduceMotion || phase.isIdentity ? 1 : 0.92)
                        }
                    }
                }
                .padding(.vertical, 12)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }

    private var emptyLibrary: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "book.pages")
                .font(.system(size: 40, weight: .light))
                .rotation3DEffect(.degrees(shelfVisible || reduceMotion ? 0 : -65), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.3)
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text("Start your library")
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
            Text("Import a PDF or EPUB, or paste text to read and listen.")
                .font(.body)
                .foregroundStyle(palette.muted)
            ViewThatFits(in: .horizontal) {
                HStack { intakeActions }
                VStack(alignment: .leading) { intakeActions }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 280, alignment: .leading)
        .padding(28)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private var intakeActions: some View {
        Button("Import Document", systemImage: "plus", action: add)
            .buttonStyle(ReaderAction(primary: true))
            .accessibilityIdentifier("library.import")
        Button("Quick Read", systemImage: "text.badge.plus", action: quickRead)
            .buttonStyle(ReaderAction())
            .accessibilityIdentifier("library.quickRead")
    }

    private func resumeCard(_ item: LibraryBook) -> some View {
        let narrow = type.isAccessibilitySize
        let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 18))
        return layout {
            BookCover(item: item, url: model.disk.cover(item)).frame(width: 87, height: 114)
                .rotation3DEffect(.degrees(shelfVisible || reduceMotion ? 0 : -52), axis: (x: 0, y: 1, z: 0), anchor: .leading)
            VStack(alignment: .leading, spacing: 9) {
                Text("Continue reading").font(.subheadline.weight(.semibold)).foregroundStyle(palette.muted)
                Text(item.title).font(.system(.title, design: .serif, weight: .semibold)).lineLimit(2)
                if !item.author.isEmpty { Text(item.author).foregroundStyle(palette.muted).lineLimit(1) }
                HStack(spacing: 9) {
                    ZStack {
                        Circle().stroke(palette.ink.opacity(0.1), lineWidth: 4)
                        Circle().trim(from: 0, to: shelfVisible || reduceMotion ? CGFloat(item.progress) : 0)
                            .stroke(palette.highlight, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 25, height: 25)
                    Text(item.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Reading progress")
                .accessibilityValue(Text(item.progress, format: .percent))
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
        .onTapGesture { model.open(item) }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.open(item) }
        .accessibilityIdentifier("library.resume")
    }

    private func bookTile(_ item: LibraryBook) -> some View {
        Button { model.open(item) } label: {
            VStack(alignment: .leading, spacing: 8) {
                BookCover(item: item, url: model.disk.cover(item))
                    .aspectRatio(0.74, contentMode: .fit)
                    .shadow(color: palette.ink.opacity(0.12), radius: 5, x: 1, y: 4)
                Text(item.title)
                    .font(.system(.headline, design: .serif))
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    Text(item.format.rawValue.uppercased())
                    if !item.author.isEmpty { Text(item.author).lineLimit(1) }
                    Spacer(minLength: 0)
                    Text(item.progress, format: .percent.precision(.fractionLength(0)))
                }
                .font(.caption)
                .foregroundStyle(palette.muted)
                ProgressView(value: item.progress).tint(palette.highlight)
            }
            .foregroundStyle(palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { remove(item) } }
    }
}

private struct LibrarySearch: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    func body(content: Content) -> some View {
        if enabled { content.searchable(text: $query, prompt: "Title or author") } else { content }
    }
}

private struct BookCover: View {
    let item: LibraryBook
    let url: URL
    @State private var cover: UIImage?
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottomLeading) {
                UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 12, topTrailingRadius: 12)
                    .fill(palette.accent.gradient)
                if let cover {
                    Image(uiImage: cover).resizable().scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    EditorialJacket(title: item.title)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.ink.opacity(0.12)))
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 12, topTrailingRadius: 12))
        }
        .accessibilityHidden(true)
        .task(id: url) {
            cover = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 530
                      ] as CFDictionary) else { return nil as UIImage? }
                return UIImage(cgImage: cg)
            }.value
        }
    }
}

struct QuickReadView: View {
    var model: ReaderModel
    @State private var title = ""
    @State private var text = ""
    @State private var autoplay = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title (optional)", text: $title)
                Section("Text") {
                    TextEditor(text: $text)
                        .frame(minHeight: 170)
                        .accessibilityLabel("Reading text")
                        .accessibilityIdentifier("quickRead.text")
                    PasteButton(payloadType: String.self) { strings in
                        if let pasted = strings.first { text = pasted }
                    }
                    Toggle("Start narration", isOn: $autoplay)
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Quick Read")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open") {
                        model.quickRead(title: title, text: text, autoplay: autoplay)
                        dismiss()
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("quickRead.open")
                }
            }
        }
    }
}

/// The same original typeset jacket is used in the grid, shelf and resume card.
private struct EditorialJacket: View {
    let title: String
    @Environment(\.palette) private var palette

    var body: some View {
        let seed = title.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let variant = Int((seed ^ (seed >> 16)) % 4)
        let ground = [palette.accent, palette.ink, palette.surface, palette.background][variant]
        let ink = variant < 2 ? palette.actionInk : palette.ink
        let ornament = variant < 2 ? palette.actionInk : palette.accent
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            ZStack {
                Rectangle().fill(ground.gradient)
                Canvas { context, size in
                    let center = CGPoint(x: w * 0.52, y: h * 0.31)
                    let radius = min(w * 0.245, h * 0.19)
                    let unit = w / 140
                    for i in 0..<14 {
                        var motif = Path()
                        let t = Double(i) / 14
                        switch variant {
                        case 0, 2:
                            let r = radius * (0.26 + Double((seed >> 8) % 45) / 100)
                            motif.addEllipse(in: CGRect(x: -r, y: -radius, width: 2*r, height: 2*radius))
                            motif = motif.applying(CGAffineTransform(translationX: center.x, y: center.y)
                                .rotated(by: t * .pi))
                        default:
                            let r = radius * (1 - t * 0.85)
                            let x = center.x + t * radius * (variant == 1 ? -0.76 : 0.76)
                            motif.addEllipse(in: CGRect(x: x - r, y: center.y - r, width: r*2, height: r*2))
                        }
                        context.stroke(motif, with: .color(ornament.opacity(0.78)), lineWidth: 0.8 * unit)
                    }
                    let frame = CGRect(x: w * 0.095, y: h * 0.06, width: w * 0.85, height: h * 0.88)
                    context.stroke(Path(frame), with: .color(ornament.opacity(0.66)), lineWidth: unit)
                    var line = Path()
                    line.move(to: CGPoint(x: w * 0.21, y: h * 0.55))
                    line.addLine(to: CGPoint(x: w * 0.83, y: h * 0.55))
                    context.stroke(line, with: .color(ornament.opacity(0.75)), lineWidth: unit)
                }
                Text(title)
                    .font(.system(size: w * 0.105, weight: .semibold, design: .serif))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .minimumScaleFactor(0.62)
                    .foregroundStyle(ink)
                    .frame(width: w * 0.74, height: h * 0.31)
                    .position(x: w * 0.52, y: h * 0.74)
                HStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.35), .white.opacity(0.13), .black.opacity(0.18), .clear],
                                   startPoint: .leading, endPoint: .trailing).frame(width: w * 0.083)
                    Spacer()
                }
            }
        }
    }
}
