import Foundation

/// Art-directed visual reading theme identifier preserving backward-compatible wire keys
/// (`.dark`, `.light`, `.sepia`) alongside creative multi-tone studio palettes.
public enum ReaderTheme: String, Hashable, Codable, Sendable, CaseIterable {
    case dark = "dark"
    case abyss = "abyss"
    case solaris = "solaris"
    case sakura = "sakura"
    case matcha = "matcha"
    case nordic = "nordic"
    case sepia = "sepia"
    case light = "light"

    public var displayName: String {
        switch self {
        case .dark: "Obsidian Emerald"
        case .abyss: "Bioluminescent Abyss"
        case .solaris: "Solaris Sunset"
        case .sakura: "Cyber-Sakura Dusk"
        case .matcha: "Kyoto Moss & Gold"
        case .nordic: "Nordic Glacier"
        case .sepia: "Illuminated Vellum"
        case .light: "Atelier Porcelain"
        }
    }

    /// Concise 1-word label for compact inline gem pills where full titles appear on hover/VoiceOver.
    public var shortDisplayName: String {
        switch self {
        case .dark: "Emerald"
        case .abyss: "Abyss"
        case .solaris: "Solaris"
        case .sakura: "Sakura"
        case .matcha: "Matcha"
        case .nordic: "Nordic"
        case .sepia: "Vellum"
        case .light: "Porcelain"
        }
    }

    /// Evocative art-direction subtitle surfaced in the Palette Studio gallery and tooltips.
    public var moodSubtitle: String {
        switch self {
        case .dark: "Volcanic ink & luminous mint-jade"
        case .abyss: "Mariana indigo & bioluminescent cyan"
        case .solaris: "Velvet plum-umber & molten coral"
        case .sakura: "Tokyo twilight & electric blossom"
        case .matcha: "Cedar-moss night & kintsugi gold"
        case .nordic: "Frosted arctic mist & borealis emerald"
        case .sepia: "Gilded parchment & antique gold-leaf"
        case .light: "Alabaster paper & studio ultramarine"
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let value = ReaderTheme(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported reader theme '\(raw)'."
            )
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// PDF workspace display mode matching `library_store.py` and `MainWindow`.
public enum PDFViewMode: String, Hashable, Codable, Sendable, CaseIterable {
    case split = "split"
    case text = "text"
    case page = "page"

    public var displayName: String {
        switch self {
        case .split: "Split View"
        case .text: "Text View"
        case .page: "Page View"
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let value = PDFViewMode(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported PDF view mode '\(raw)'."
            )
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Wire preference keys stored in `library.json`.
///
/// `speech_backend` and `speech_model` are transitioned atomically via `configure_speech`;
/// all other keys may be updated via the `preferences` operation.
public enum PreferenceKey: String, Hashable, Codable, Sendable, CaseIterable {
    case theme = "theme"
    case fontSize = "font_size"
    case voice = "voice"
    case speed = "speed"
    case volume = "volume"
    case autoAdvanceSections = "auto_advance_sections"
    case autoOCRScannedPDF = "auto_ocr_scanned_pdf"
    case pdfViewMode = "pdf_view_mode"
    case speechBackend = "speech_backend"
    case speechModel = "speech_model"
    case speechModelVoice = "speech_model_voice"
}

/// Immutable user preferences synchronized with `desktop_reader.library_store.LibraryStore`.
public struct ReaderPreferences: Hashable, Codable, Sendable {
    public static let defaultFontSize = 16
    public static let defaultSpeed = 1.0
    public static let defaultVolume = 1.0
    public static let fontSizeRange = 11...32
    public static let speedRange = 0.5...2.0
    public static let volumeRange = 0.0...1.0
    public static let defaultVoice = "Easton"
    public static let defaultModelVoice = "default"
    public static let `default` = ReaderPreferences()

    static func isValidFontSize(_ value: Int) -> Bool {
        value > 0
    }

    static func isValidSpeed(_ value: Double) -> Bool {
        value.isFinite && value > 0
    }

    static func isValidVolume(_ value: Double) -> Bool {
        value.isFinite && value >= 0
    }

    static func normalizedFontSize(_ value: Int) -> Int {
        isValidFontSize(value) ? value : defaultFontSize
    }

    static func normalizedSpeed(_ value: Double) -> Double {
        isValidSpeed(value) ? value : defaultSpeed
    }

    static func normalizedVolume(_ value: Double) -> Double {
        isValidVolume(value) ? value : defaultVolume
    }

    static func clampedFontSize(_ value: Int) -> Int {
        min(max(value, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    static func clampedSpeed(_ value: Double) -> Double {
        guard value.isFinite else {
            return defaultSpeed
        }
        return min(max(value, speedRange.lowerBound), speedRange.upperBound)
    }

    static func clampedVolume(_ value: Double) -> Double {
        guard value.isFinite else {
            return defaultVolume
        }
        return min(max(value, volumeRange.lowerBound), volumeRange.upperBound)
    }

    public let theme: ReaderTheme
    public let fontSize: Int
    public let voice: String
    public let speed: Double
    public let volume: Double
    public let autoAdvanceSections: Bool
    public let autoOCRScannedPDF: Bool
    public let pdfViewMode: PDFViewMode
    public let speechBackend: String
    public let speechModel: SpeechModel?
    public let speechModelVoice: String

    public init(
        theme: ReaderTheme = .dark,
        fontSize: Int = ReaderPreferences.defaultFontSize,
        voice: String = ReaderPreferences.defaultVoice,
        speed: Double = ReaderPreferences.defaultSpeed,
        volume: Double = ReaderPreferences.defaultVolume,
        autoAdvanceSections: Bool = true,
        autoOCRScannedPDF: Bool = false,
        pdfViewMode: PDFViewMode = .split,
        speechBackend: String = "",
        speechModel: SpeechModel? = nil,
        speechModelVoice: String = ReaderPreferences.defaultModelVoice
    ) {
        self.theme = theme
        self.fontSize = Self.normalizedFontSize(fontSize)
        self.voice = voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultVoice
            : voice
        self.speed = Self.normalizedSpeed(speed)
        self.volume = Self.normalizedVolume(volume)
        self.autoAdvanceSections = autoAdvanceSections
        self.autoOCRScannedPDF = autoOCRScannedPDF
        self.pdfViewMode = pdfViewMode
        if speechBackend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let speechModel,
           !speechModel.isCompatibleWithLocalBackend {
            self.speechBackend = ""
            self.speechModel = nil
        } else {
            self.speechBackend = speechBackend
            self.speechModel = speechModel
        }
        self.speechModelVoice = speechModelVoice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultModelVoice
            : speechModelVoice
    }

    public var speechTarget: SpeechTarget {
        SpeechTarget(backend: speechBackend, model: speechModel)
    }

    public var activeVoicePreferenceKey: PreferenceKey {
        speechModel == nil ? .voice : .speechModelVoice
    }

    public var activeVoice: String {
        if speechModel == nil {
            return voice.isEmpty ? Self.defaultVoice : voice
        }
        return speechModelVoice.isEmpty ? Self.defaultModelVoice : speechModelVoice
    }

    public var clampedFontSize: Int {
        Self.clampedFontSize(fontSize)
    }

    public var clampedSpeed: Double {
        Self.clampedSpeed(speed)
    }

    public var clampedVolume: Double {
        Self.clampedVolume(volume)
    }

    public func applying(_ patch: PreferencesPatch) -> ReaderPreferences {
        ReaderPreferences(
            theme: patch.theme ?? theme,
            fontSize: patch.fontSize ?? fontSize,
            voice: patch.voice ?? voice,
            speed: patch.speed ?? speed,
            volume: patch.volume ?? volume,
            autoAdvanceSections: patch.autoAdvanceSections ?? autoAdvanceSections,
            autoOCRScannedPDF: patch.autoOCRScannedPDF ?? autoOCRScannedPDF,
            pdfViewMode: patch.pdfViewMode ?? pdfViewMode,
            speechBackend: speechBackend,
            speechModel: speechModel,
            speechModelVoice: patch.speechModelVoice ?? speechModelVoice
        )
    }

    public func applying(_ update: SpeechPreferencesUpdate) -> ReaderPreferences {
        ReaderPreferences(
            theme: theme,
            fontSize: fontSize,
            voice: voice,
            speed: speed,
            volume: volume,
            autoAdvanceSections: autoAdvanceSections,
            autoOCRScannedPDF: autoOCRScannedPDF,
            pdfViewMode: pdfViewMode,
            speechBackend: update.speechBackend,
            speechModel: update.speechModel,
            speechModelVoice: update.speechModelVoice
        )
    }

    enum CodingKeys: String, CodingKey {
        case theme
        case fontSize = "font_size"
        case voice
        case speed
        case volume
        case autoAdvanceSections = "auto_advance_sections"
        case autoOCRScannedPDF = "auto_ocr_scanned_pdf"
        case pdfViewMode = "pdf_view_mode"
        case speechBackend = "speech_backend"
        case speechModel = "speech_model"
        case speechModelVoice = "speech_model_voice"
    }

    public init(from decoder: any Decoder) throws {
        try self.init(from: decoder, recoverNonPositiveSpeed: false)
    }

    init(from decoder: any Decoder, recoverNonPositiveSpeed: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.theme = try container.decodeIfPresent(ReaderTheme.self, forKey: .theme) ?? .dark

        let decodedFontSize = try container.decodeIfPresent(Int.self, forKey: .fontSize) ?? Self.defaultFontSize
        guard Self.isValidFontSize(decodedFontSize) else {
            throw DecodingError.dataCorruptedError(
                forKey: .fontSize,
                in: container,
                debugDescription: "Preference 'font_size' must be positive."
            )
        }
        self.fontSize = decodedFontSize

        let decodedVoice = try container.decodeIfPresent(String.self, forKey: .voice) ?? Self.defaultVoice
        self.voice = decodedVoice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultVoice
            : decodedVoice

        let decodedSpeed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? Self.defaultSpeed
        if Self.isValidSpeed(decodedSpeed) {
            self.speed = decodedSpeed
        } else if recoverNonPositiveSpeed {
            self.speed = Self.defaultSpeed
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .speed,
                in: container,
                debugDescription: "Preference 'speed' must be a finite positive number."
            )
        }

        let decodedVolume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? Self.defaultVolume
        guard Self.isValidVolume(decodedVolume) else {
            throw DecodingError.dataCorruptedError(
                forKey: .volume,
                in: container,
                debugDescription: "Preference 'volume' must be a finite non-negative number."
            )
        }
        self.volume = decodedVolume

        self.autoAdvanceSections = try container.decodeIfPresent(Bool.self, forKey: .autoAdvanceSections) ?? true
        self.autoOCRScannedPDF = try container.decodeIfPresent(Bool.self, forKey: .autoOCRScannedPDF) ?? false
        self.pdfViewMode = try container.decodeIfPresent(PDFViewMode.self, forKey: .pdfViewMode) ?? .split
        let decodedBackend = try container.decodeIfPresent(String.self, forKey: .speechBackend) ?? ""
        let decodedModel = try EmptyObjectSpeechModelCoding.decodeIfPresent(from: container, forKey: .speechModel)
        if decodedBackend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let decodedModel,
           !decodedModel.isCompatibleWithLocalBackend {
            throw DecodingError.dataCorruptedError(
                forKey: .speechModel,
                in: container,
                debugDescription: "Local speech backend cannot be paired with a remote or pathless speech_model descriptor."
            )
        }
        self.speechBackend = decodedBackend
        self.speechModel = decodedModel

        let decodedModelVoice = try container.decodeIfPresent(String.self, forKey: .speechModelVoice) ?? Self.defaultModelVoice
        self.speechModelVoice = decodedModelVoice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultModelVoice
            : decodedModelVoice
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        guard Self.isValidFontSize(fontSize) else {
            throw EncodingError.invalidValue(
                fontSize,
                EncodingError.Context(
                    codingPath: container.codingPath + [CodingKeys.fontSize],
                    debugDescription: "Preference 'font_size' must be positive."
                )
            )
        }
        guard Self.isValidSpeed(speed) else {
            throw EncodingError.invalidValue(
                speed,
                EncodingError.Context(
                    codingPath: container.codingPath + [CodingKeys.speed],
                    debugDescription: "Preference 'speed' must be a finite positive number."
                )
            )
        }
        guard Self.isValidVolume(volume) else {
            throw EncodingError.invalidValue(
                volume,
                EncodingError.Context(
                    codingPath: container.codingPath + [CodingKeys.volume],
                    debugDescription: "Preference 'volume' must be a finite non-negative number."
                )
            )
        }
        if speechBackend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let speechModel,
           !speechModel.isCompatibleWithLocalBackend {
            throw EncodingError.invalidValue(
                speechModel,
                EncodingError.Context(
                    codingPath: container.codingPath + [CodingKeys.speechModel],
                    debugDescription: "Local speech backend cannot be paired with a remote or pathless speech_model descriptor."
                )
            )
        }
        try container.encode(theme, forKey: .theme)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(voice, forKey: .voice)
        try container.encode(speed, forKey: .speed)
        try container.encode(volume, forKey: .volume)
        try container.encode(autoAdvanceSections, forKey: .autoAdvanceSections)
        try container.encode(autoOCRScannedPDF, forKey: .autoOCRScannedPDF)
        try container.encode(pdfViewMode, forKey: .pdfViewMode)
        try container.encode(speechBackend, forKey: .speechBackend)
        try EmptyObjectSpeechModelCoding.encode(speechModel, to: &container, forKey: .speechModel)
        try container.encode(speechModelVoice, forKey: .speechModelVoice)
    }
}

/// Decodes persisted `ReaderPreferences` during startup (`InitResult` / `LibrarySnapshot`),
/// recovering nonpositive stored global `speed` values to ``ReaderPreferences/defaultSpeed``
/// while preserving all other fields and strict validation checks.
struct StartupReaderPreferencesDecoder: Decodable {
    let preferences: ReaderPreferences

    init(from decoder: any Decoder) throws {
        self.preferences = try ReaderPreferences(from: decoder, recoverNonPositiveSpeed: true)
    }
}

/// Partial preferences payload for the `preferences` worker operation.
///
/// Intentionally excludes `speech_backend` and `speech_model`, which must transition coherently
/// through `configure_speech` (``ConfigureSpeechRequest`` / ``SpeechPreferencesUpdate``) so
/// local initialization never sees an empty backend paired with a remote model descriptor.
public struct PreferencesPatch: Hashable, Codable, Sendable {
    public let theme: ReaderTheme?
    public let fontSize: Int?
    public let voice: String?
    public let speed: Double?
    public let volume: Double?
    public let autoAdvanceSections: Bool?
    public let autoOCRScannedPDF: Bool?
    public let pdfViewMode: PDFViewMode?
    public let speechModelVoice: String?

    public init(
        theme: ReaderTheme? = nil,
        fontSize: Int? = nil,
        voice: String? = nil,
        speed: Double? = nil,
        volume: Double? = nil,
        autoAdvanceSections: Bool? = nil,
        autoOCRScannedPDF: Bool? = nil,
        pdfViewMode: PDFViewMode? = nil,
        speechModelVoice: String? = nil
    ) {
        self.theme = theme
        self.fontSize = fontSize.flatMap { ReaderPreferences.isValidFontSize($0) ? $0 : nil }
        self.voice = voice
        self.speed = speed.flatMap { ReaderPreferences.isValidSpeed($0) ? $0 : nil }
        self.volume = volume.flatMap { ReaderPreferences.isValidVolume($0) ? $0 : nil }
        self.autoAdvanceSections = autoAdvanceSections
        self.autoOCRScannedPDF = autoOCRScannedPDF
        self.pdfViewMode = pdfViewMode
        self.speechModelVoice = speechModelVoice
    }

    public var isEmpty: Bool {
        theme == nil
            && fontSize == nil
            && voice == nil
            && speed == nil
            && volume == nil
            && autoAdvanceSections == nil
            && autoOCRScannedPDF == nil
            && pdfViewMode == nil
            && speechModelVoice == nil
    }

    public static func theme(_ value: ReaderTheme) -> PreferencesPatch {
        PreferencesPatch(theme: value)
    }

    public static func fontSize(_ value: Int) -> PreferencesPatch {
        PreferencesPatch(fontSize: ReaderPreferences.clampedFontSize(value))
    }

    public static func voice(_ value: String, for target: SpeechTarget = .localDefault) -> PreferencesPatch {
        switch target.voicePreferenceKey {
        case .speechModelVoice:
            PreferencesPatch(speechModelVoice: value)
        default:
            PreferencesPatch(voice: value)
        }
    }

    public static func speed(_ value: Double) -> PreferencesPatch {
        guard value.isFinite else {
            return PreferencesPatch()
        }
        return PreferencesPatch(speed: ReaderPreferences.clampedSpeed(value))
    }

    public static func volume(_ value: Double) -> PreferencesPatch {
        guard value.isFinite else {
            return PreferencesPatch()
        }
        return PreferencesPatch(volume: ReaderPreferences.clampedVolume(value))
    }

    public static func autoAdvanceSections(_ value: Bool) -> PreferencesPatch {
        PreferencesPatch(autoAdvanceSections: value)
    }

    public static func autoOCRScannedPDF(_ value: Bool) -> PreferencesPatch {
        PreferencesPatch(autoOCRScannedPDF: value)
    }

    public static func pdfViewMode(_ value: PDFViewMode) -> PreferencesPatch {
        PreferencesPatch(pdfViewMode: value)
    }

    enum CodingKeys: String, CodingKey {
        case theme
        case fontSize = "font_size"
        case voice
        case speed
        case volume
        case autoAdvanceSections = "auto_advance_sections"
        case autoOCRScannedPDF = "auto_ocr_scanned_pdf"
        case pdfViewMode = "pdf_view_mode"
        case speechBackend = "speech_backend"
        case speechModel = "speech_model"
        case speechModelVoice = "speech_model_voice"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.speechBackend) {
            throw DecodingError.dataCorruptedError(
                forKey: .speechBackend,
                in: container,
                debugDescription: "Preference 'speech_backend' cannot be patched directly; use configure_speech."
            )
        }
        if container.contains(.speechModel) {
            throw DecodingError.dataCorruptedError(
                forKey: .speechModel,
                in: container,
                debugDescription: "Preference 'speech_model' cannot be patched directly; use configure_speech."
            )
        }
        self.theme = try container.decodeIfPresent(ReaderTheme.self, forKey: .theme)
        let decodedFontSize = try container.decodeIfPresent(Int.self, forKey: .fontSize)
        if let decodedFontSize, !ReaderPreferences.isValidFontSize(decodedFontSize) {
            throw DecodingError.dataCorruptedError(
                forKey: .fontSize,
                in: container,
                debugDescription: "Preference 'font_size' must be positive."
            )
        }
        self.fontSize = decodedFontSize
        self.voice = try container.decodeIfPresent(String.self, forKey: .voice)
        let decodedSpeed = try container.decodeIfPresent(Double.self, forKey: .speed)
        if let decodedSpeed, !ReaderPreferences.isValidSpeed(decodedSpeed) {
            throw DecodingError.dataCorruptedError(
                forKey: .speed,
                in: container,
                debugDescription: "Preference 'speed' must be a finite positive number."
            )
        }
        self.speed = decodedSpeed
        let decodedVolume = try container.decodeIfPresent(Double.self, forKey: .volume)
        if let decodedVolume, !ReaderPreferences.isValidVolume(decodedVolume) {
            throw DecodingError.dataCorruptedError(
                forKey: .volume,
                in: container,
                debugDescription: "Preference 'volume' must be a finite non-negative number."
            )
        }
        self.volume = decodedVolume
        self.autoAdvanceSections = try container.decodeIfPresent(Bool.self, forKey: .autoAdvanceSections)
        self.autoOCRScannedPDF = try container.decodeIfPresent(Bool.self, forKey: .autoOCRScannedPDF)
        self.pdfViewMode = try container.decodeIfPresent(PDFViewMode.self, forKey: .pdfViewMode)
        self.speechModelVoice = try container.decodeIfPresent(String.self, forKey: .speechModelVoice)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(theme, forKey: .theme)
        if let fontSize {
            guard ReaderPreferences.isValidFontSize(fontSize) else {
                throw EncodingError.invalidValue(
                    fontSize,
                    EncodingError.Context(
                        codingPath: container.codingPath + [CodingKeys.fontSize],
                        debugDescription: "Preference 'font_size' must be positive."
                    )
                )
            }
            try container.encode(fontSize, forKey: .fontSize)
        }
        try container.encodeIfPresent(voice, forKey: .voice)
        if let speed {
            guard ReaderPreferences.isValidSpeed(speed) else {
                throw EncodingError.invalidValue(
                    speed,
                    EncodingError.Context(
                        codingPath: container.codingPath + [CodingKeys.speed],
                        debugDescription: "Preference 'speed' must be a finite positive number."
                    )
                )
            }
            try container.encode(speed, forKey: .speed)
        }
        if let volume {
            guard ReaderPreferences.isValidVolume(volume) else {
                throw EncodingError.invalidValue(
                    volume,
                    EncodingError.Context(
                        codingPath: container.codingPath + [CodingKeys.volume],
                        debugDescription: "Preference 'volume' must be a finite non-negative number."
                    )
                )
            }
            try container.encode(volume, forKey: .volume)
        }
        try container.encodeIfPresent(autoAdvanceSections, forKey: .autoAdvanceSections)
        try container.encodeIfPresent(autoOCRScannedPDF, forKey: .autoOCRScannedPDF)
        try container.encodeIfPresent(pdfViewMode, forKey: .pdfViewMode)
        try container.encodeIfPresent(speechModelVoice, forKey: .speechModelVoice)
    }
}
