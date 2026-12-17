import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct PhononApp: App {
    @State private var model: ReaderModel
    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG || PHONON_PROFILE
        if ProcessInfo.processInfo.arguments.contains(where: { $0 == "--ui-testing" || $0 == "--integration-smoke" }) {
            model = ReaderModel(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            return
        }
        #endif
        model = ReaderModel(root: support.appendingPathComponent("Phonon", isDirectory: true))
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .onOpenURL { model.importFile($0) }
                #if DEBUG || PHONON_PROFILE
                .task { await DebugSmoke.runIfRequested() }
                #endif
        }
    }
}

private enum RootSheet: String, Identifiable {
    case quickRead, appearance, voice, server
    var id: Self { self }
}

struct RootView: View {
    @Bindable var model: ReaderModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var compactColumn = NavigationSplitViewColumn.detail
    @State private var sheet: RootSheet?
    @State private var importFile = false
    @State private var deleteCandidate: LibraryBook?

    private var palette: Palette { Palette(model.preferences.theme) }

    var body: some View {
        let selectedID = model.selectedID
        let isLoading = model.loading
        let recent = model.index.items.sorted { $0.opened > $1.opened }.prefix(12)
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
            sidebar(recent)
                .navigationSplitViewColumnWidth(min: 220, ideal: 255, max: 330)
        } detail: {
            Group {
                if let selectedID {
                    ReaderView(model: model, showLibrary: model.close, showAppearance: { sheet = .appearance },
                               showVoice: { sheet = .voice })
                        .id(selectedID)
                } else {
                    LibraryView(model: model, add: { importFile = true }, quickRead: { sheet = .quickRead },
                                remove: { deleteCandidate = $0 })
                }
            }
            .background(palette.background)
            .overlay {
                if isLoading {
                    ProgressView("Opening document")
                        .padding(22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: scenePhase) { _, phase in
            #if !targetEnvironment(simulator)
            caramel_set_foreground(phase != .background)
            #endif
            if phase == .background { model.suspendGPUWork() }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active, !ProcessInfo.processInfo.arguments.contains("--ui-testing"),
                  !ProcessInfo.processInfo.arguments.contains("--integration-smoke"),
                  let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.phonon.reader.ipad") else { return }
            await model.receiveSharedText(from: group)
        }
        .onChange(of: selectedID) { _, id in
            if id != nil { compactColumn = .detail }
        }
        .environment(\.palette, palette)
        .preferredColorScheme(palette.dark ? .dark : .light)
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
        .fileImporter(isPresented: $importFile, allowedContentTypes: [.pdf, .epub, .plainText]) { result in
            switch result {
            case .success(let url): model.importFile(url)
            case .failure(let error): model.error = error.localizedDescription
            }
        }
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .quickRead: QuickReadView(model: model)
                case .appearance: SettingsView(model: model, pane: .appearance)
                case .voice: SettingsView(model: model, pane: .voice)
                case .server: SettingsView(model: model, pane: .server)
                }
            }
            .readerError($model.error)
        }
        .sheet(item: $model.sharedFile) { file in
            ShareSheet(items: [file.url])
        }
        .readerError(Binding(get: { sheet == nil ? model.error : nil }, set: { model.error = $0 }))
        .confirmationDialog("Remove from your library?", isPresented: Binding(get: { deleteCandidate != nil }, set: {
            if !$0 { deleteCandidate = nil }
        }), titleVisibility: .visible, presenting: deleteCandidate) { item in
            Button("Remove \(item.title)", role: .destructive) { model.remove(item); deleteCandidate = nil }
        } message: { _ in
            Text("This removes the imported copy and its reading progress and annotations.")
        }
    }

    private func sidebar(_ recent: ArraySlice<LibraryBook>) -> some View {
        List {
            Section {
                Button { model.close(); compactColumn = .detail } label: { Label("Library", systemImage: "books.vertical") }
                Button { importFile = true } label: { Label("Import Document", systemImage: "plus") }
                    .keyboardShortcut("o", modifiers: .command)
                Button { sheet = .quickRead } label: { Label("Quick Read", systemImage: "text.badge.plus") }
                    .keyboardShortcut("n", modifiers: .command)
            }
            if !recent.isEmpty {
                Section("Recently Opened") {
                    ForEach(recent) { item in
                        Button { model.open(item); compactColumn = .detail } label: {
                            Label(item.title, systemImage: item.format == .pdf ? "doc.richtext" : "book.closed")
                                .lineLimit(2)
                        }
                        .listRowBackground(model.selectedID == item.id ? palette.surface : Color.clear)
                        .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { deleteCandidate = item } }
                    }
                }
            }
            Section("Settings") {
                Button { sheet = .appearance } label: { Label("Appearance", systemImage: "textformat.size") }
                    .keyboardShortcut(",", modifiers: .command)
                Button { sheet = .voice } label: { Label("Voice", systemImage: "waveform") }
                Button { sheet = .server } label: { Label("Homelab Server", systemImage: "server.rack") }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .navigationTitle("Phonon")
    }
}

private extension View {
    func readerError(_ message: Binding<String?>) -> some View {
        alert("Phonon", isPresented: Binding(get: { message.wrappedValue != nil }, set: {
            if !$0 { message.wrappedValue = nil }
        })) {
            Button("OK", role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
