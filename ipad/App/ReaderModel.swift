import AVFoundation
import Foundation
import Observation
import ReaderCore
import UIKit

@MainActor
@Observable
final class ReaderModel {
    var index: LibraryIndex
    private(set) var book: Book?
    private(set) var selectedID: UUID?
    private(set) var position = Position()
    private(set) var fragment: String?
    private(set) var loading = false
    private(set) var recognizingPage: Int?
    var recognizing: Bool { recognizingPage != nil }
    private(set) var exportProgress: Double?
    private(set) var downloadProgress: Double?
    private(set) var serverProgress: String?
    private(set) var serverFraction: Double?
    private(set) var catalog: ServerCatalog?
    private(set) var installedVersion = 0
    var sharedFile: ShareFile?
    var error: String?
    var libraryFilter = ""
    var librarySort: LibrarySort = .recent

    enum LibrarySort: String, CaseIterable, Identifiable {
        case recent = "Recently opened", title = "Title", progress = "Reading progress"
        var id: Self { self }
    }

    struct ShareFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    let disk: LibraryDisk
    let voices: VoiceAssets
    let narration: Narration
    private let speech: SpeechClient
    private let exportService: SpeechRender
    private let knownModels: [String: String]
    private var openedTask: Task<Void, Never>?
    private var openRequest = UUID()
    private var ocrTask: Task<Void, Never>?
    private var ocrRequest = UUID()
    private var exportingCaramel = false
    private var exportTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var serverTask: Task<Void, Never>?
    private var libraryWritable = true

    init(root: URL) {
        let disk = LibraryDisk(root: root.appendingPathComponent("Library", isDirectory: true))
        let voices = VoiceAssets(root: root.appendingPathComponent("Models", isDirectory: true))
        let speech = SpeechClient()
        self.disk = disk
        self.voices = voices
        self.speech = speech
        self.narration = Narration(service: SpeechRender(server: speech, models: voices))
        self.exportService = SpeechRender(server: speech, models: voices)
        if let url = Bundle.main.url(forResource: "audio_cpp_catalog", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let map = try? JSONDecoder().decode([String: String].self, from: data) {
            knownModels = map
        } else {
            knownModels = [:]
        }
        do {
            index = try disk.load()
            if !disk.hasSavedIndex, VoiceAssets.supportsCaramel,
               voices.installed(.caramel, voice: "caramel-2-female") {
                index.preferences.profile = .caramel
            }
        } catch {
            index = LibraryIndex()
            self.error = "Could not open the library. " + error.localizedDescription
            libraryWritable = false
        }

        narration.onError = { [weak self] error in self?.error = error.localizedDescription }
        narration.onStep = { [weak self] forward in self?.step(forward) }
        narration.onAdvance = { [weak self] in self?.advance() ?? false }
        narration.remoteToggle = { [weak self] play in
            guard let self else { return }
            if play == true && (self.narration.phase == .playing || self.narration.phase == .loading) { return }
            self.togglePlayback()
        }
    }

    var preferences: Preferences { index.preferences }
    var item: LibraryBook? { index.items.first { $0.id == selectedID } }
    var section: BookSection? {
        guard let book, book.sections.indices.contains(position.section) else { return nil }
        return book.sections[position.section]
    }

    var filteredItems: [LibraryBook] {
        let query = libraryFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = index.items.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.author.localizedCaseInsensitiveContains(query)
        }
        switch librarySort {
        case .recent: return entries.sorted { $0.opened > $1.opened }
        case .title: return entries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .progress: return entries.sorted { ($0.progress, $0.opened) > ($1.progress, $1.opened) }
        }
    }

    func updatePreference<T>(_ field: WritableKeyPath<Preferences, T>, _ value: T) {
        let previous = preferences
        index.preferences[keyPath: field] = value
        if previous.profile != preferences.profile || previous.localVoice != preferences.localVoice ||
            previous.appleVoice != preferences.appleVoice || previous.fallbackURL != preferences.fallbackURL ||
            previous.serverURL != preferences.serverURL || previous.serverModel != preferences.serverModel ||
            previous.serverVoice != preferences.serverVoice {
            narration.stop()
            if previous.profile != preferences.profile { narration.releaseVoice() }
        } else if previous.speed != preferences.speed {
            narration.setSpeed(preferences.speed)
        }
        UIApplication.shared.isIdleTimerDisabled = preferences.keepAwake && book != nil
        persist()
    }

    func importFile(_ url: URL) {
        guard libraryWritable else { return }
        let format: BookFormat
        switch url.pathExtension.lowercased() {
        case "pdf": format = .pdf
        case "epub": format = .epub
        case "txt", "text": format = .text
        default: error = "Choose a PDF, EPUB, or plain text file."; return
        }
        let proposed = LibraryBook(format: format, title: url.deletingPathExtension().lastPathComponent)
        let prior = index.items.filter { $0.format == format }
        let disk = disk
        beginOpen { () -> (LibraryBook, Documents.Opened, Bool) in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let fingerprint = try LibraryDisk.fingerprint(url)
            for entry in prior {
                try Task.checkCancellation()
                let stored = try? LibraryDisk.fingerprint(disk.source(entry))
                if stored == fingerprint {
                    return (entry, try Documents.open(entry, disk: disk), false)
                }
            }
            do {
                try disk.stage(url, for: proposed)
                let opened = try Documents.open(proposed, disk: disk)
                try Task.checkCancellation()
                return (proposed, opened, true)
            } catch {
                try? disk.removeFiles(for: proposed)
                throw error
            }
        }
    }

    func quickRead(title: String, text: String, autoplay: Bool) {
        guard libraryWritable, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = LibraryBook(format: .text, title: name.isEmpty ? "Quick Read" : name)
        let disk = disk
        beginOpen(autoplay: autoplay) {
            do {
                try disk.stageText(text, for: item)
                let opened = try Documents.open(item, disk: disk)
                try Task.checkCancellation()
                return (item, opened, true)
            } catch {
                try? disk.removeFiles(for: item)
                throw error
            }
        }
    }

    private var importingShares = false

    func receiveSharedText(from group: URL) async {
        guard libraryWritable, !importingShares else { return }
        importingShares = true
        defer { importingShares = false }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: group, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "txt" {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
                if !index.items.contains(where: { $0.id == id }) {
                    let disk = disk
                    let item = try await Task.detached(priority: .utility) {
                        let text = try String(contentsOf: file, encoding: .utf8)
                        let line = text.split(whereSeparator: \.isNewline).first
                        let title = line.map { String($0.prefix(70)) } ?? "Shared text"
                        let item = LibraryBook(id: id, format: .text, title: title)
                        try disk.stageText(text, for: item)
                        return item
                    }.value
                    var updated = index
                    updated.items.append(item)
                    try disk.save(updated)
                    index = updated
                }
                try FileManager.default.removeItem(at: file)
            }
        } catch { self.error = "Could not import shared text. " + error.localizedDescription }
    }

    func open(_ item: LibraryBook) {
        if selectedID == item.id { return }
        let disk = disk
        beginOpen { (item, try Documents.open(item, disk: disk), false) }
    }

    private func beginOpen(autoplay: Bool = false,
                           operation: @escaping @Sendable () throws -> (LibraryBook, Documents.Opened, Bool)) {
        openedTask?.cancel()
        let request = UUID()
        openRequest = request
        loading = true
        let disk = disk
        let worker = Task.detached(priority: .userInitiated, operation: operation)
        openedTask = Task {
            defer { if openRequest == request { loading = false } }
            do {
                var (entry, opened, created) = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard openRequest == request, !Task.isCancelled else {
                    if created { try? disk.removeFiles(for: entry) }
                    return
                }
                if !created {
                    guard let current = index.items.first(where: { $0.id == entry.id }) else { return }
                    entry = current
                }
                closeCurrent()
                entry.title = opened.book.title
                entry.author = opened.book.author
                entry.position = opened.book.clamp(entry.position)
                entry.progress = entry.finished ? 1 : opened.book.progress(at: entry.position)
                entry.opened = .now
                if let cover = opened.cover, !FileManager.default.fileExists(atPath: disk.cover(entry).path) {
                    try? cover.write(to: disk.cover(entry), options: .atomic)
                }
                if let existing = index.items.firstIndex(where: { $0.id == entry.id }) {
                    index.items[existing] = entry
                } else {
                    index.items.append(entry)
                }
                book = opened.book
                selectedID = entry.id
                position = entry.position
                UIApplication.shared.isIdleTimerDisabled = preferences.keepAwake
                persist()
                if autoplay { togglePlayback() }
            } catch {
                if !Task.isCancelled, openRequest == request { self.error = error.localizedDescription }
            }
        }
    }

    func close() {
        openedTask?.cancel()
        openRequest = UUID()
        loading = false
        closeCurrent()
    }

    private func closeCurrent() {
        narration.stop()
        ocrTask?.cancel()
        ocrRequest = UUID()
        recognizingPage = nil
        selectedID = nil
        book = nil
        position = Position()
        fragment = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func remove(_ item: LibraryBook) {
        guard libraryWritable else { return }
        if selectedID == item.id { close() }
        var proposed = index
        proposed.items.removeAll { $0.id == item.id }
        do {
            try disk.save(proposed)
            index = proposed
            try disk.removeFiles(for: item)
        } catch { self.error = error.localizedDescription }
    }

    func move(to newPosition: Position, fragment: String? = nil, autoplay: Bool? = nil) {
        guard let book else { return }
        let play = autoplay ?? (narration.phase == .playing || narration.phase == .loading)
        narration.stop()
        updatePosition(book.clamp(newPosition))
        self.fragment = fragment
        if play { playCurrent() }
    }

    func step(_ forward: Bool) {
        guard let next = book?.adjacent(to: position, forward: forward) else { return }
        move(to: next)
    }

    func turn(_ forward: Bool) {
        guard let book else { return }
        let next = position.section + (forward ? 1 : -1)
        guard book.sections.indices.contains(next) else { return }
        move(to: Position(section: next))
    }

    func togglePlayback() {
        switch narration.phase {
        case .playing, .loading: narration.pause()
        case .paused: narration.resume()
        case .stopped:
            if book?.sentence(at: position) == nil,
               let next = book?.adjacent(to: position, forward: true) {
                updatePosition(next)
            }
            playCurrent()
        }
    }

    private func advance() -> Bool {
        guard let next = book?.adjacent(to: position, forward: true) else {
            updatePosition(position, finished: true)
            return false
        }
        updatePosition(next)
        return playCurrent(continuation: true)
    }

    @discardableResult
    private func playCurrent(continuation: Bool = false) -> Bool {
        if preferences.profile.caramelBits != nil && !narration.usingFallback &&
            UIApplication.shared.applicationState == .background { return false }
        guard let book, let sentence = book.sentence(at: position) else {
            if book != nil { error = "There is no text to narrate here. Try OCR on a scanned page." }
            return false
        }
        if item?.finished == true { updatePosition(position) }
        let next = book.adjacent(to: position, forward: true).flatMap { book.sentence(at: $0) }
        narration.play(title: book.title, passage: sentence, next: next, preferences: preferences, continuation: continuation)
        return true
    }

    func saveViewport(_ viewport: ReadingViewport) {
        guard viewport.position == position, viewport != item?.viewport else { return }
        updateItem { $0.viewport = viewport }
    }

    private func updatePosition(_ value: Position, finished: Bool = false) {
        guard let book else { return }
        if value.section != position.section { fragment = nil }
        position = value
        updateItem {
            $0.viewport = nil
            $0.position = value
            $0.finished = finished
            $0.progress = finished ? 1 : book.progress(at: value)
        }
    }

    func toggleAnnotation(_ kind: Annotation.Kind, at position: Position? = nil) {
        let target = position ?? self.position
        if let existing = item?.annotations.first(where: { $0.kind == kind && $0.position == target }) {
            removeAnnotation(existing)
        } else {
            saveAnnotation(Annotation(kind: kind, position: target, quote: book?.sentence(at: target) ?? section?.title ?? ""))
        }
    }

    func saveAnnotation(_ annotation: Annotation) {
        updateItem {
            if let index = $0.annotations.firstIndex(where: { $0.id == annotation.id }) {
                $0.annotations[index] = annotation
            } else {
                $0.annotations.append(annotation)
            }
        }
    }

    func removeAnnotation(_ annotation: Annotation) {
        updateItem { $0.annotations.removeAll { $0.id == annotation.id } }
    }

    func recognizeCurrentPage() {
        guard let item, item.format == .pdf, !recognizing else { return }
        let page = position.section
        let source = disk.source(item)
        let request = UUID()
        recognizingPage = page
        ocrRequest = request
        let worker = Task.detached(priority: .userInitiated) { try Documents.recognizePDF(at: source, page: page) }
        ocrTask = Task {
            defer { if ocrRequest == request { recognizingPage = nil } }
            do {
                let text = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, ocrRequest == request, item.id == selectedID, var book else { return }
                if position.section == page { narration.stop() }
                book.sections[page] = BookSection(title: book.sections[page].title, text: text)
                self.book = book
                position = book.clamp(position)
                let restoredProgress = book.progress(at: position, finished: self.item?.finished == true)
                updateItem {
                    if $0.viewport?.position.section == page { $0.viewport = nil }
                    $0.recognizedPages[page] = text
                    $0.position = position
                    $0.progress = restoredProgress
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    func exportChapter() {
        guard exportTask == nil, let item, let section, !section.sentences.isEmpty else { return }
        exportProgress = 0
        let preferences = preferences
        let sentences = section.sentences
        let label = "\(item.title) - \(section.title)"
            .components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: "-")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent(String(label.prefix(100)) + ".wav")
        exportingCaramel = preferences.profile.caramelBits != nil
        exportTask = Task {
            defer { exportTask = nil; exportProgress = nil; exportingCaramel = false }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let source = preferences.speed == 1 ? url : folder.appendingPathComponent("unadjusted.wav")
                try await renderExport(source, sentences: sentences, preferences: preferences)
                if preferences.speed != 1 {
                    let worker = Task.detached(priority: .userInitiated) {
                        try AudioExport.adjustSpeed(of: source, to: url, speed: preferences.speed)
                    }
                    try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    try FileManager.default.removeItem(at: source)
                }
                try Task.checkCancellation()
                sharedFile = ShareFile(url: url)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func renderExport(_ url: URL, sentences: [String], preferences: Preferences) async throws {
        try await AudioExport.render(url, sentences: sentences, preferences: preferences, service: exportService) { [weak self] progress in
            self?.exportProgress = progress
        }
    }

    func suspendGPUWork() {
        if preferences.profile.caramelBits != nil && !narration.usingFallback {
            // Stop at the current sentence so an interrupted Metal pull can be discarded.
            narration.stop()
            narration.releaseVoice()
        }
        if exportingCaramel {
            cancelExport()
            error = "Caramel-2 export stopped. Keep Phonon open while exporting this voice."
        }
    }

    func cancelExport() { exportTask?.cancel() }

    func useLocalVoice(_ profile: VoiceProfile, voice: String) {
        if profile == .studio { updatePreference(\.studioVoice, voice) }
        if profile.caramelBits != nil { updatePreference(\.caramelVoice, voice) }
        updatePreference(\.profile, profile)
    }

    func downloadVoice(_ profile: VoiceProfile, voice: String) {
        guard downloadTask == nil else { return }
        downloadProgress = 0
        downloadTask = Task { [weak self] in
            guard let self else { return }
            defer { downloadProgress = nil; downloadTask = nil }
            do {
                try await voices.install(profile, voice: voice) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, let current = self.downloadProgress else { return }
                        self.downloadProgress = max(fraction, current)
                    }
                }
                try Task.checkCancellation()
                useLocalVoice(profile, voice: voice)
                installedVersion += 1
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    func cancelDownload() { downloadTask?.cancel() }

    func refreshServer(_ value: String) { beginServer(value, requested: nil) }
    func configureServer(_ value: String, model: String) { beginServer(value, requested: model) }

    private func beginServer(_ value: String, requested: String?) {
        guard serverTask == nil else { return }
        let base: String
        do { base = try SpeechClient.normalize(value) }
        catch { self.error = error.localizedDescription; return }
        if base != preferences.serverURL { catalog = nil }
        serverProgress = requested == nil ? "Connecting to server" : "Loading model"
        serverTask = Task {
            defer { serverTask = nil; serverProgress = nil; serverFraction = nil }
            do {
                if let requested {
                    let choice = try await speech.configure(base, model: requested, known: knownModels) { [weak self] label, value in
                        await self?.reportServer(label, value)
                    }
                    try Task.checkCancellation()
                    updatePreference(\.serverURL, base)
                    updatePreference(\.serverModel, choice)
                    if !choice.voices.contains(preferences.serverVoice) {
                        updatePreference(\.serverVoice, choice.voices.first ?? "default")
                    }
                    catalog = try? await speech.catalog(base, known: knownModels)
                } else {
                    let result = try await speech.catalog(base, known: knownModels)
                    try Task.checkCancellation()
                    updatePreference(\.serverURL, base)
                    catalog = result
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func reportServer(_ label: String, _ fraction: Double?) {
        serverProgress = label
        serverFraction = fraction
    }

    func cancelServer() { serverTask?.cancel() }

    private func updateItem(_ update: (inout LibraryBook) -> Void) {
        guard let id = selectedID, let index = self.index.items.firstIndex(where: { $0.id == id }) else { return }
        update(&self.index.items[index])
        persist()
    }

    private func persist() {
        guard libraryWritable else { return }
        do { try disk.save(index) }
        catch { self.error = error.localizedDescription }
    }
}
