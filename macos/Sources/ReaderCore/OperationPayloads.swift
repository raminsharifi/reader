import Foundation

/// Exact worker operation names supported by `desktop_reader.worker`.
public enum WorkerOperation: String, Hashable, Codable, Sendable, CaseIterable {
    case initialize = "init"
    case configureSpeech = "configure_speech"
    case listSpeechModels = "list_speech_models"
    case chunkSelection = "chunk_selection"
    case preferences = "preferences"
    case position = "position"
    case removeRecent = "remove_recent"
    case open = "open"
    case bookmark = "bookmark"
    case removeBookmark = "remove_bookmark"
    case search = "search"
    case render = "render"
    case ocr = "ocr"
    case synthesize = "synthesize"
    case export = "export"
}

/// Empty object payload (`{}`) returned by operations such as `preferences` and `position`.
public struct EmptyOperationResult: Hashable, Codable, Sendable {
    public init() {}

    public init(from decoder: any Decoder) throws {
        _ = try decoder.container(keyedBy: DynamicCodingKey.self)
    }

    public func encode(to encoder: any Encoder) throws {
        _ = encoder.container(keyedBy: DynamicCodingKey.self)
    }
}

/// Result payload of the `init` operation.
public struct InitResult: Hashable, Codable, Sendable {
    public let preferences: ReaderPreferences
    public let recent: [LibraryEntry]
    public let ocrEngines: [OCREngine]
    public let weightsReady: Bool
    public let selectedModelCached: Bool

    public init(
        preferences: ReaderPreferences = .default,
        recent: [LibraryEntry] = [],
        ocrEngines: [OCREngine] = [],
        weightsReady: Bool = false,
        selectedModelCached: Bool = false
    ) {
        self.preferences = preferences
        self.recent = recent
        self.ocrEngines = ocrEngines
        self.weightsReady = weightsReady
        self.selectedModelCached = selectedModelCached
    }

    public var isOCRAvailable: Bool {
        !ocrEngines.isEmpty
    }

    /// Mirrors `MainWindow::refreshSpeechControls()` local readiness check.
    public var isSelectedSpeechModelCached: Bool {
        preferences.speechModel == nil ? weightsReady : selectedModelCached
    }

    enum CodingKeys: String, CodingKey {
        case preferences
        case recent
        case ocrEngines = "ocr_engines"
        case weightsReady = "weights_ready"
        case selectedModelCached = "selected_model_cached"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.preferences = try container.decodeIfPresent(StartupReaderPreferencesDecoder.self, forKey: .preferences)?.preferences ?? .default
        self.recent = try LossyArrayCoding.decodeIfPresent(
            LibraryEntry.self,
            from: container,
            forKey: .recent
        ) ?? []
        self.ocrEngines = try container.decodeIfPresent([OCREngine].self, forKey: .ocrEngines) ?? []
        self.weightsReady = try container.decodeIfPresent(Bool.self, forKey: .weightsReady) ?? false
        self.selectedModelCached = try container.decodeIfPresent(Bool.self, forKey: .selectedModelCached) ?? false
    }
}

/// Request arguments for `configure_speech`.
public struct ConfigureSpeechRequest: Hashable, Codable, Sendable {
    public static let localDefault = ConfigureSpeechRequest(backend: "", repo: "")

    public let backend: String
    public let repo: String

    public init(backend: String = "", repo: String = "") {
        self.backend = backend
        self.repo = repo
    }

    /// Validates local/remote speech settings before invoking the worker.
    public func validated() throws(ReaderError) -> ConfigureSpeechRequest {
        let normalizedBackend = try SpeechTarget.normalizeComputeBackend(backend)
        let trimmedRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedBackend.isEmpty && !trimmedRepo.isEmpty {
            let normalizedRepo = try SpeechTarget.normalizeHuggingFaceRepo(trimmedRepo)
            return ConfigureSpeechRequest(backend: "", repo: normalizedRepo)
        }
        return ConfigureSpeechRequest(backend: normalizedBackend, repo: trimmedRepo)
    }
}

/// Result payload of `configure_speech`.
public struct ConfigureSpeechResult: Hashable, Codable, Sendable {
    public let preferences: SpeechPreferencesUpdate
    public let weightsReady: Bool

    public init(preferences: SpeechPreferencesUpdate, weightsReady: Bool) {
        self.preferences = preferences
        self.weightsReady = weightsReady
    }

    enum CodingKeys: String, CodingKey {
        case preferences
        case weightsReady = "weights_ready"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.preferences = try container.decode(SpeechPreferencesUpdate.self, forKey: .preferences)
        self.weightsReady = try container.decodeIfPresent(Bool.self, forKey: .weightsReady) ?? false
    }
}

/// Request arguments for `list_speech_models`.
public struct ListSpeechModelsRequest: Hashable, Codable, Sendable {
    public let backend: String

    public init(backend: String) {
        self.backend = backend
    }

    public func validated() throws(ReaderError) -> ListSpeechModelsRequest {
        let normalized = try SpeechTarget.normalizeComputeBackend(backend)
        guard !normalized.isEmpty else {
            throw .invalidBackendURL(backend)
        }
        return ListSpeechModelsRequest(backend: normalized)
    }
}

/// Result payload of `list_speech_models`.
public struct ListSpeechModelsResult: Hashable, Codable, Sendable {
    public let models: [SpeechCatalogEntry]

    public init(models: [SpeechCatalogEntry]) {
        self.models = models
    }
}

/// Request arguments for `chunk_selection`.
public struct ChunkSelectionRequest: Hashable, Codable, Sendable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

/// Result payload of `chunk_selection`.
public struct ChunkSelectionResult: Hashable, Codable, Sendable {
    public let texts: [String]

    public init(texts: [String]) {
        self.texts = texts
    }
}

/// Request arguments for `position`.
public struct UpdatePositionRequest: Hashable, Codable, Sendable {
    public let path: String
    public let section: Int
    public let chunk: Int

    public init(path: String, section: Int, chunk: Int) {
        self.path = path
        self.section = max(0, section)
        self.chunk = max(0, chunk)
    }

    public init(path: String, position: ReadingPosition) {
        self.init(path: path, section: position.sectionIndex, chunk: position.chunkIndex)
    }

    public var position: ReadingPosition {
        ReadingPosition(sectionIndex: section, chunkIndex: chunk)
    }
}

/// Request arguments for `remove_recent`.
public struct RemoveRecentRequest: Hashable, Codable, Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }
}

/// Result payload of `remove_recent`.
public struct RecentDocumentsResult: Hashable, Codable, Sendable {
    public let recent: [LibraryEntry]

    public init(recent: [LibraryEntry]) {
        self.recent = recent
    }

    enum CodingKeys: String, CodingKey {
        case recent
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.recent = try LossyArrayCoding.decode(
            LibraryEntry.self,
            from: container,
            forKey: .recent
        )
    }
}

/// Request arguments for `open`.
public struct OpenDocumentRequest: Hashable, Codable, Sendable {
    public let path: String
    public let document: DocumentID

    public init(path: String, document: DocumentID) {
        self.path = path
        self.document = document
    }
}

/// Request arguments for `bookmark`.
public struct AddBookmarkRequest: Hashable, Codable, Sendable {
    public let document: DocumentID
    public let section: Int
    public let chunk: Int
    public let label: String

    public init(document: DocumentID, section: Int, chunk: Int, label: String) {
        self.document = document
        self.section = max(0, section)
        self.chunk = max(0, chunk)
        self.label = label
    }

    public init(document: DocumentID, position: ReadingPosition, label: String) {
        self.init(document: document, section: position.sectionIndex, chunk: position.chunkIndex, label: label)
    }

    public var position: ReadingPosition {
        ReadingPosition(sectionIndex: section, chunkIndex: chunk)
    }
}

/// Request arguments for `remove_bookmark`.
public struct RemoveBookmarkRequest: Hashable, Codable, Sendable {
    public let document: DocumentID
    public let section: Int
    public let chunk: Int

    public init(document: DocumentID, section: Int, chunk: Int) {
        self.document = document
        self.section = max(0, section)
        self.chunk = max(0, chunk)
    }

    public init(document: DocumentID, position: ReadingPosition) {
        self.init(document: document, section: position.sectionIndex, chunk: position.chunkIndex)
    }

    public var position: ReadingPosition {
        ReadingPosition(sectionIndex: section, chunkIndex: chunk)
    }
}

/// Result payload of `bookmark` and `remove_bookmark`.
public struct BookmarksResult: Hashable, Codable, Sendable {
    public let bookmarks: [BookmarkEntry]

    public init(bookmarks: [BookmarkEntry]) {
        self.bookmarks = bookmarks
    }
}

/// Request arguments for `search`.
public struct SearchDocumentRequest: Hashable, Codable, Sendable {
    public let document: DocumentID
    public let query: String

    public init(document: DocumentID, query: String) {
        self.document = document
        self.query = query
    }
}

/// Result payload of `search`.
public struct SearchDocumentResult: Hashable, Codable, Sendable {
    public let hits: [SearchHit]

    public init(hits: [SearchHit]) {
        self.hits = hits
    }
}

/// Request arguments for `render`.
public struct RenderPageRequest: Hashable, Codable, Sendable {
    public let document: DocumentID
    public let section: Int
    public let scale: Double

    public init(document: DocumentID, section: Int, scale: Double) {
        self.document = document
        self.section = max(0, section)
        self.scale = scale
    }
}

/// Result payload of `render` (`{"image": "<base64 png>"}`).
public struct RenderPageResult: Hashable, Codable, Sendable {
    public let imageData: Data

    public init(imageData: Data) {
        self.imageData = imageData
    }

    public var isEmpty: Bool {
        imageData.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case image
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let encoded = try container.decode(String.self, forKey: .image)
        self.imageData = try WireBase64Coding.decode(
            encoded,
            field: CodingKeys.image.rawValue,
            codingPath: container.codingPath + [CodingKeys.image]
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(WireBase64Coding.encode(imageData), forKey: .image)
    }
}

/// Request arguments for `ocr`.
public struct OCRSectionRequest: Hashable, Codable, Sendable {
    public let document: DocumentID
    public let section: Int

    public init(document: DocumentID, section: Int) {
        self.document = document
        self.section = max(0, section)
    }
}

/// Result payload of `ocr`.
public struct OCRSectionResult: Hashable, Codable, Sendable {
    public let section: DocumentSection

    public init(section: DocumentSection) {
        self.section = section
    }
}

/// Request arguments for `synthesize` (also usable as a `Hashable` playback cache key).
public struct SynthesizeSpeechRequest: Hashable, Codable, Sendable {
    public let text: String
    public let voice: String
    public let language: String
    public let speed: Double
    public let target: SpeechTarget

    public init(
        text: String,
        voice: String,
        language: String = "en",
        speed: Double = 1.0,
        target: SpeechTarget = .localDefault
    ) {
        self.text = text
        self.voice = voice
        self.language = SpeechTarget.normalizeSpeechLanguage(language)
        self.speed = speed
        self.target = target
    }

    /// Builds a synthesis request from preferences and document language matching `MainWindow::speechRequest`.
    public init(
        text: String,
        preferences: ReaderPreferences,
        documentLanguage: String,
        usesLivePlaybackRate: Bool
    ) {
        self.init(
            text: text,
            voice: preferences.activeVoice,
            language: documentLanguage,
            speed: usesLivePlaybackRate ? 1.0 : preferences.clampedSpeed,
            target: preferences.speechTarget
        )
    }

    enum CodingKeys: String, CodingKey {
        case text
        case voice
        case language = "lang"
        case speed
        case backend
        case model
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let text = try container.decode(String.self, forKey: .text)
        let voice = try container.decode(String.self, forKey: .voice)
        let language = try container.decodeIfPresent(String.self, forKey: .language) ?? "en"
        let speed = try container.decode(Double.self, forKey: .speed)
        guard speed.isFinite, speed > 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .speed,
                in: container,
                debugDescription: "SynthesizeSpeechRequest 'speed' must be a finite positive number."
            )
        }
        let backend = try container.decodeIfPresent(String.self, forKey: .backend) ?? ""
        let model = try EmptyObjectSpeechModelCoding.decodeIfPresent(from: container, forKey: .model)
        if backend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let model,
           !model.isCompatibleWithLocalBackend {
            throw DecodingError.dataCorruptedError(
                forKey: .model,
                in: container,
                debugDescription: "SynthesizeSpeechRequest cannot pair an empty backend with a remote or pathless model descriptor."
            )
        }
        self.init(
            text: text,
            voice: voice,
            language: language,
            speed: speed,
            target: SpeechTarget(backend: backend, model: model)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encode(voice, forKey: .voice)
        try container.encode(language, forKey: .language)
        try container.encode(speed, forKey: .speed)
        try container.encode(target.backend, forKey: .backend)
        try EmptyObjectSpeechModelCoding.encode(target.model, to: &container, forKey: .model)
    }
}

/// Result payload of `synthesize` (`{"wav": "<base64 wav>"}`).
public struct SynthesizeSpeechResult: Hashable, Codable, Sendable {
    public let wavData: Data

    public init(wavData: Data) {
        self.wavData = wavData
    }

    public var isEmpty: Bool {
        wavData.isEmpty
    }

    /// Checks for a standard RIFF/WAVE header (`RIFF....WAVE`).
    public var isValidRIFFWave: Bool {
        guard wavData.count >= 12 else { return false }
        let riff = wavData.prefix(4)
        let wave = wavData[wavData.index(wavData.startIndex, offsetBy: 8)..<wavData.index(wavData.startIndex, offsetBy: 12)]
        return riff.elementsEqual([0x52, 0x49, 0x46, 0x46]) // "RIFF"
            && wave.elementsEqual([0x57, 0x41, 0x56, 0x45]) // "WAVE"
    }

    enum CodingKeys: String, CodingKey {
        case wav
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let encoded = try container.decode(String.self, forKey: .wav)
        self.wavData = try WireBase64Coding.decode(
            encoded,
            field: CodingKeys.wav.rawValue,
            codingPath: container.codingPath + [CodingKeys.wav]
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(WireBase64Coding.encode(wavData), forKey: .wav)
    }
}

/// Request arguments for `export`.
public struct ExportAudioRequest: Hashable, Codable, Sendable {
    public let path: String
    public let texts: [String]
    public let voice: String
    public let language: String
    public let speed: Double
    public let target: SpeechTarget

    public init(
        path: String,
        texts: [String],
        voice: String,
        language: String = "en",
        speed: Double = 1.0,
        target: SpeechTarget = .localDefault
    ) {
        self.path = path
        self.texts = texts
        self.voice = voice
        self.language = SpeechTarget.normalizeSpeechLanguage(language)
        self.speed = speed
        self.target = target
    }

    /// Builds an export request from preferences and document language matching `MainWindow::exportSection`.
    public init(
        path: String,
        texts: [String],
        preferences: ReaderPreferences,
        documentLanguage: String
    ) {
        self.init(
            path: path,
            texts: texts,
            voice: preferences.activeVoice,
            language: documentLanguage,
            speed: preferences.clampedSpeed,
            target: preferences.speechTarget
        )
    }

    public func validated() throws(ReaderError) -> ExportAudioRequest {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw .invalidDocumentPath(path)
        }
        guard !texts.isEmpty else {
            throw .emptyExportText
        }
        return self
    }

    enum CodingKeys: String, CodingKey {
        case path
        case texts
        case voice
        case language = "lang"
        case speed
        case backend
        case model
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let path = try container.decode(String.self, forKey: .path)
        let texts = try container.decode([String].self, forKey: .texts)
        let voice = try container.decode(String.self, forKey: .voice)
        let language = try container.decodeIfPresent(String.self, forKey: .language) ?? "en"
        let speed = try container.decode(Double.self, forKey: .speed)
        guard speed.isFinite, speed > 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .speed,
                in: container,
                debugDescription: "ExportAudioRequest 'speed' must be a finite positive number."
            )
        }
        let backend = try container.decodeIfPresent(String.self, forKey: .backend) ?? ""
        let model = try EmptyObjectSpeechModelCoding.decodeIfPresent(from: container, forKey: .model)
        if backend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let model,
           !model.isCompatibleWithLocalBackend {
            throw DecodingError.dataCorruptedError(
                forKey: .model,
                in: container,
                debugDescription: "ExportAudioRequest cannot pair an empty backend with a remote or pathless model descriptor."
            )
        }
        self.init(
            path: path,
            texts: texts,
            voice: voice,
            language: language,
            speed: speed,
            target: SpeechTarget(backend: backend, model: model)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(texts, forKey: .texts)
        try container.encode(voice, forKey: .voice)
        try container.encode(language, forKey: .language)
        try container.encode(speed, forKey: .speed)
        try container.encode(target.backend, forKey: .backend)
        try EmptyObjectSpeechModelCoding.encode(target.model, to: &container, forKey: .model)
    }
}

/// Result payload of `export`.
public struct ExportAudioResult: Hashable, Codable, Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }
}
