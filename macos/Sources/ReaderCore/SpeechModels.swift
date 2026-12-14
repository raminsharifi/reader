import Foundation

/// Speech engine identifier reported by `desktop_reader.speech` and `app.speech_models`.
public struct SpeechEngine: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public static let unspecified: SpeechEngine = ""
    public static let phonon: SpeechEngine = "phonon"
    public static let transformers: SpeechEngine = "transformers"
    public static let audioCpp: SpeechEngine = "audio.cpp"

    public var description: String {
        rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.rawValue = try container.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Configured local or remote speech model metadata (`speech_model` in preferences and requests).
public struct SpeechModel: Hashable, Codable, Sendable {
    public let repo: String
    public let engine: SpeechEngine
    public let path: String?
    public let device: String
    public let revision: String
    public let languages: [String]
    public let voices: [String]
    public let isManaged: Bool

    public init(
        repo: String,
        engine: SpeechEngine = .unspecified,
        path: String? = nil,
        device: String = "",
        revision: String = "",
        languages: [String] = [],
        voices: [String] = ["default"],
        isManaged: Bool = false
    ) {
        self.repo = repo
        self.engine = engine
        self.path = path
        self.device = device
        self.revision = revision
        self.languages = languages
        self.voices = voices
        self.isManaged = isManaged
    }

    /// Mirrors `MainWindow::refreshSpeechControls()` custom-voice eligibility.
    public var supportsCustomVoice: Bool {
        engine == .phonon
    }

    /// Whether this descriptor can be loaded locally by Python `app.speech_models.SpeechModel.from_dict`.
    ///
    /// Local models require a non-empty snapshot `path` and must not set the remote-only `managed` flag.
    public var isCompatibleWithLocalBackend: Bool {
        guard let path else { return false }
        return !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isManaged
    }

    /// Ordered unique selectable voices for this model, always starting with `"default"`.
    public var availableVoices: [String] {
        var seen: Set<String> = ["default"]
        var result: [String] = ["default"]
        for voice in voices {
            let trimmed = voice.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    enum CodingKeys: String, CodingKey {
        case repo
        case engine
        case path
        case device
        case revision
        case languages
        case voices
        case isManaged = "managed"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let repo = try container.decode(String.self, forKey: .repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .repo,
                in: container,
                debugDescription: "SpeechModel 'repo' must be a non-empty string."
            )
        }
        self.repo = repo
        self.engine = try container.decodeIfPresent(SpeechEngine.self, forKey: .engine) ?? .unspecified
        self.path = try container.decodeIfPresent(String.self, forKey: .path)
        self.device = try container.decodeIfPresent(String.self, forKey: .device) ?? ""
        self.revision = try container.decodeIfPresent(String.self, forKey: .revision) ?? ""
        self.languages = try container.decodeIfPresent([String].self, forKey: .languages) ?? []
        self.voices = try container.decodeIfPresent([String].self, forKey: .voices) ?? ["default"]
        self.isManaged = try container.decodeIfPresent(Bool.self, forKey: .isManaged) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(repo, forKey: .repo)
        try container.encode(engine, forKey: .engine)
        // Omit `path` for remote models and omit `managed` when false so local
        // Python `SpeechModel.from_dict(**data)` never receives unexpected keys.
        if let path {
            try container.encode(path, forKey: .path)
        }
        try container.encode(device, forKey: .device)
        try container.encode(revision, forKey: .revision)
        try container.encode(languages, forKey: .languages)
        try container.encode(voices, forKey: .voices)
        if isManaged {
            try container.encode(true, forKey: .isManaged)
        }
    }
}

/// Resolved narration target pairing an optional private speech server URL with an optional model.
public struct SpeechTarget: Hashable, Codable, Sendable {
    public let backend: String
    public let model: SpeechModel?

    public static let localDefault = SpeechTarget(backend: "", model: nil)

    public init(backend: String = "", model: SpeechModel? = nil) {
        self.backend = backend
        self.model = model
    }

    public var isRemote: Bool {
        !backend.isEmpty
    }

    /// True when `backend` targets a remote CUDA machine over SSH (e.g. `user@gpu-host` or
    /// `ssh://user@host:2222`) rather than local hardware (`""`) or a direct `http(s)://` server.
    public var isRemoteCudaSSH: Bool {
        let trimmed = backend.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        return !lower.hasPrefix("http://") && !lower.hasPrefix("https://")
    }

    public var usesBundledModel: Bool {
        backend.isEmpty && model == nil
    }

    /// Whether `backend` and `model` form a valid pair for `desktop_reader.speech.SpeechTarget.from_request`.
    public var isCoherentWithBackend: Bool {
        if backend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return model?.isCompatibleWithLocalBackend ?? true
        }
        return true
    }

    public var supportsCustomVoice: Bool {
        guard let model else { return true }
        return model.supportsCustomVoice
    }

    public var voicePreferenceKey: PreferenceKey {
        model == nil ? .voice : .speechModelVoice
    }

    public var availableVoices: [String] {
        if let model {
            return model.availableVoices
        }
        return [ReaderPreferences.defaultVoice, ReaderPreferences.defaultModelVoice]
    }

    enum CodingKeys: String, CodingKey {
        case backend
        case model
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let backend = try container.decodeIfPresent(String.self, forKey: .backend) ?? ""
        let model = try EmptyObjectSpeechModelCoding.decodeIfPresent(from: container, forKey: .model)
        if backend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let model,
           !model.isCompatibleWithLocalBackend {
            throw DecodingError.dataCorruptedError(
                forKey: .model,
                in: container,
                debugDescription: "Local speech target cannot pair an empty backend with a remote or pathless model descriptor."
            )
        }
        self.backend = backend
        self.model = model
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(backend, forKey: .backend)
        try EmptyObjectSpeechModelCoding.encode(model, to: &container, forKey: .model)
    }

    /// Normalizes a speech backend URL matching `desktop_reader.speech.normalize_backend`.
    public static func normalizeBackendURL(_ rawValue: String) throws(ReaderError) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ""
        }
        if trimmed.contains(where: \.isWhitespace) {
            throw .invalidBackendURL(rawValue)
        }
        guard let components = URLComponents(string: trimmed) else {
            throw .invalidBackendURL(rawValue)
        }
        guard
            let rawScheme = components.scheme?.lowercased(),
            rawScheme == "http" || rawScheme == "https",
            let host = components.host, !host.isEmpty,
            components.user == nil,
            components.password == nil,
            components.percentEncodedQuery == nil,
            components.percentEncodedFragment == nil
        else {
            throw .invalidBackendURL(rawValue)
        }
        if let port = components.port, !(1...65535).contains(port) {
            throw .invalidBackendURL(rawValue)
        }

        var normalized = URLComponents()
        normalized.scheme = rawScheme
        normalized.percentEncodedHost = components.percentEncodedHost
        normalized.port = components.port

        var path = components.percentEncodedPath
        while path.hasSuffix("/") {
            path.removeLast()
        }
        normalized.percentEncodedPath = path

        guard let result = normalized.string else {
            throw .invalidBackendURL(rawValue)
        }
        return result
    }

    /// Normalizes a compute/speech backend target supporting empty local hardware (`""`),
    /// HTTP/HTTPS speech server URLs (`https://...`), and SSH CUDA machine addresses
    /// (`user@gpu-host`, `gpu-host:2222`, `ssh://user@host:2222`, or `~/.ssh/config` host aliases).
    public static func normalizeComputeBackend(_ rawValue: String) throws(ReaderError) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ""
        }
        if trimmed.contains(where: \.isWhitespace)
            || trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            || trimmed.hasPrefix("-")
        {
            throw .invalidBackendURL(rawValue)
        }

        if let schemeRange = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
            if scheme == "http" || scheme == "https" {
                return try normalizeBackendURL(trimmed)
            }
            guard scheme == "ssh", let components = URLComponents(string: trimmed) else {
                throw .invalidBackendURL(rawValue)
            }
            guard components.password == nil,
                  components.percentEncodedQuery == nil,
                  components.percentEncodedFragment == nil
            else {
                throw .invalidBackendURL(rawValue)
            }
            let path = components.percentEncodedPath
            guard path.isEmpty || path == "/" else {
                throw .invalidBackendURL(rawValue)
            }
            guard let host = components.host, !host.isEmpty, isValidSSHHost(host) else {
                throw .invalidBackendURL(rawValue)
            }
            if let user = components.user {
                guard !user.isEmpty, isValidSSHUser(user) else {
                    throw .invalidBackendURL(rawValue)
                }
            }
            if let port = components.port, !(1...65535).contains(port) {
                throw .invalidBackendURL(rawValue)
            }

            var out = "ssh://"
            if let user = components.user, !user.isEmpty {
                out += "\(user)@"
            }
            out += components.percentEncodedHost ?? host
            if let port = components.port {
                out += ":\(port)"
            }
            return out
        }

        let forbiddenCharacters = CharacterSet(charactersIn: ";|&$`<>()\\'\"*?!~{}#/")
        if trimmed.unicodeScalars.contains(where: { forbiddenCharacters.contains($0) }) {
            throw .invalidBackendURL(rawValue)
        }

        let strippedBody: String
        if trimmed.lowercased().hasPrefix("ssh:") {
            strippedBody = String(trimmed.dropFirst(4))
        } else {
            strippedBody = trimmed
        }
        guard !strippedBody.isEmpty, !strippedBody.hasPrefix("-") else {
            throw .invalidBackendURL(rawValue)
        }

        let remainder: String
        if let atIndex = strippedBody.firstIndex(of: "@") {
            let user = String(strippedBody[..<atIndex])
            let afterAt = String(strippedBody[strippedBody.index(after: atIndex)...])
            guard !user.isEmpty, !afterAt.isEmpty, !afterAt.contains("@"), isValidSSHUser(user) else {
                throw .invalidBackendURL(rawValue)
            }
            remainder = afterAt
        } else {
            remainder = strippedBody
        }

        if remainder.hasPrefix("[") {
            guard let closeIndex = remainder.firstIndex(of: "]") else {
                throw .invalidBackendURL(rawValue)
            }
            let ipv6Inner = String(remainder[remainder.index(after: remainder.startIndex)..<closeIndex])
            guard !ipv6Inner.isEmpty, ipv6Inner.contains(":"), isValidIPv6Literal(ipv6Inner) else {
                throw .invalidBackendURL(rawValue)
            }
            let tail = String(remainder[remainder.index(after: closeIndex)...])
            if !tail.isEmpty {
                guard tail.hasPrefix(":"),
                      let port = Int(tail.dropFirst()),
                      (1...65535).contains(port)
                else {
                    throw .invalidBackendURL(rawValue)
                }
            }
        } else if let lastColon = remainder.lastIndex(of: ":") {
            if remainder.firstIndex(of: ":") != lastColon {
                guard isValidIPv6Literal(remainder) else {
                    throw .invalidBackendURL(rawValue)
                }
            } else {
                let hostPart = String(remainder[..<lastColon])
                let portPart = String(remainder[remainder.index(after: lastColon)...])
                guard isValidSSHHost(hostPart),
                      let port = Int(portPart),
                      (1...65535).contains(port)
                else {
                    throw .invalidBackendURL(rawValue)
                }
            }
        } else {
            guard isValidSSHHost(remainder) else {
                throw .invalidBackendURL(rawValue)
            }
        }

        return strippedBody
    }

    private static func isValidSSHUser(_ user: String) -> Bool {
        let scalars = Array(user.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= 128, !user.hasPrefix("-") else {
            return false
        }
        return scalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x2B:
                true
            default:
                false
            }
        }
    }

    private static func isValidSSHHost(_ rawHost: String) -> Bool {
        var host = rawHost
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
            return isValidIPv6Literal(host)
        }
        if host.contains(":") {
            return isValidIPv6Literal(host)
        }
        let scalars = Array(host.unicodeScalars)
        guard !scalars.isEmpty,
              scalars.count <= 253,
              !host.hasPrefix("-"),
              !host.hasPrefix("."),
              !host.hasSuffix("-"),
              !host.contains("..")
        else {
            return false
        }
        return scalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F:
                true
            default:
                false
            }
        }
    }

    private static func isValidIPv6Literal(_ literal: String) -> Bool {
        let scalars = Array(literal.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= 64, literal.contains(":") else {
            return false
        }
        return scalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x30...0x39, 0x41...0x46, 0x61...0x66, 0x3A, 0x2E:
                true
            default:
                false
            }
        }
    }

    /// Normalizes a Hugging Face repo ID, `hf://` URI, or model page URL matching `app.speech_models.normalize_repo`.
    public static func normalizeHuggingFaceRepo(_ rawValue: String) throws(ReaderError) -> String {
        var candidate = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.contains("://") {
            guard let components = URLComponents(string: candidate), let scheme = components.scheme?.lowercased() else {
                throw .invalidModelRepository(rawValue)
            }
            if scheme == "hf" {
                candidate = (components.host ?? "") + components.path
            } else if scheme == "https",
                      let host = components.host?.lowercased(),
                      host == "huggingface.co" || host == "www.huggingface.co" {
                candidate = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            } else {
                throw .invalidModelRepository(rawValue)
            }
        }

        let parts = candidate.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts.allSatisfy(isValidRepoPart) else {
            throw .invalidModelRepository(rawValue)
        }
        return candidate
    }

    /// Normalizes a document language tag (e.g. `"en-US"`, `"fr_CA"`) to the base speech language code.
    public static func normalizeSpeechLanguage(_ documentLanguage: String) -> String {
        let cleaned = documentLanguage
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard !cleaned.isEmpty else {
            return "en"
        }
        let primary = cleaned.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true).first
        return primary.map(String.init) ?? "en"
    }

    private static func isValidRepoPart(_ part: String) -> Bool {
        let scalars = Array(part.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= 96 else { return false }
        guard !part.contains("--"), !part.contains("..") else { return false }
        guard let first = scalars.first, let last = scalars.last else { return false }
        guard isRepoEdgeScalar(first), isRepoEdgeScalar(last) else { return false }
        return scalars.allSatisfy(isRepoBodyScalar)
    }

    private static func isRepoEdgeScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: // 0-9, A-Z, a-z, _
            true
        default:
            false
        }
    }

    private static func isRepoBodyScalar(_ scalar: UnicodeScalar) -> Bool {
        isRepoEdgeScalar(scalar) || scalar.value == 0x2D || scalar.value == 0x2E // -, .
    }
}

/// An offline TTS model entry returned by `list_speech_models`.
public struct SpeechCatalogEntry: Hashable, Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let isInstalled: Bool
    /// Optional pre-download hardware runnability score (`1...100`) supplied by the worker.
    public let runScore: Int?
    /// Optional concise hardware fit label (`"Instant"`, `"Fast"`, `"Smooth"`, `"Good"`, `"Heavy"`, `"Low VRAM"`, `"NPU Only"`).
    public let runFitLabel: String?
    /// Optional human-readable model release date (`"Nov 2025"`, `"Mar 2026"`, `"Oct 2026"`).
    public let releaseDate: String?
    /// Optional estimated download / weight footprint in MiB.
    public let sizeMB: Int?

    public init(
        id: String,
        name: String,
        isInstalled: Bool,
        runScore: Int? = nil,
        runFitLabel: String? = nil,
        releaseDate: String? = nil,
        sizeMB: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.isInstalled = isInstalled
        self.runScore = runScore.map { min(max($0, 1), 100) }
        let trimmedFit = runFitLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.runFitLabel = (trimmedFit?.isEmpty == false) ? trimmedFit : nil
        let trimmedDate = releaseDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.releaseDate = (trimmedDate?.isEmpty == false) ? trimmedDate : nil
        self.sizeMB = sizeMB.map { max($0, 1) }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case isInstalled = "installed"
        case runScore = "run_score"
        case runFitLabel = "run_fit"
        case releaseDate = "release_date"
        case sizeMB = "size_mb"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .id,
                in: container,
                debugDescription: "SpeechCatalogEntry 'id' must not be empty."
            )
        }
        let name = try container.decodeIfPresent(String.self, forKey: .name)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let rawScore = try container.decodeIfPresent(Int.self, forKey: .runScore)
        let rawFit = try container.decodeIfPresent(String.self, forKey: .runFitLabel)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let rawDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let rawSize = try container.decodeIfPresent(Int.self, forKey: .sizeMB)

        self.id = id
        self.name = (name?.isEmpty == false ? name! : id)
        self.isInstalled = try container.decodeIfPresent(Bool.self, forKey: .isInstalled) ?? false
        self.runScore = (rawScore ?? 0) > 0 ? min(max(rawScore!, 1), 100) : nil
        self.runFitLabel = (rawFit?.isEmpty == false) ? rawFit : nil
        self.releaseDate = (rawDate?.isEmpty == false) ? rawDate : nil
        self.sizeMB = (rawSize ?? 0) > 0 ? rawSize : nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(isInstalled, forKey: .isInstalled)
        try container.encodeIfPresent(runScore, forKey: .runScore)
        try container.encodeIfPresent(runFitLabel, forKey: .runFitLabel)
        try container.encodeIfPresent(releaseDate, forKey: .releaseDate)
        try container.encodeIfPresent(sizeMB, forKey: .sizeMB)
    }
}

/// Hardware target profile used to score how smoothly a TTS model will run before downloading.
public struct SpeechModelHardwareProfile: Hashable, Sendable {
    public let deviceKind: String
    public let usableMemoryMB: Int

    public init(deviceKind: String, usableMemoryMB: Int) {
        self.deviceKind = deviceKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.usableMemoryMB = max(1024, usableMemoryMB)
    }

    /// Detects this Mac's physical unified/system memory and Metal vs CPU capability.
    public static func localMac() -> SpeechModelHardwareProfile {
        let totalMB = Int(ProcessInfo.processInfo.physicalMemory / 1_048_576)
        #if arch(arm64)
        let usable = min(max((totalMB * 72) / 100, 4096), 196_608)
        return SpeechModelHardwareProfile(deviceKind: "metal", usableMemoryMB: usable)
        #else
        let usable = min(max((totalMB * 60) / 100, 3072), 131_072)
        return SpeechModelHardwareProfile(deviceKind: "cpu", usableMemoryMB: usable)
        #endif
    }

    /// Profile for a remote CUDA SSH or `audio.cpp` speech server.
    public static func remoteServer(device: String? = nil, usableMemoryMB: Int? = nil) -> SpeechModelHardwareProfile {
        let normalized = (device ?? "cuda").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedDevice = normalized.isEmpty ? "cuda" : normalized
        let defaultMB: Int
        switch resolvedDevice {
        case "metal", "mps":
            defaultMB = 16_384
        case "cuda", "rocm":
            defaultMB = 12_288
        default:
            defaultMB = 8_192
        }
        return SpeechModelHardwareProfile(
            deviceKind: resolvedDevice,
            usableMemoryMB: usableMemoryMB ?? defaultMB
        )
    }

    public var isGPUAccelerated: Bool {
        switch deviceKind {
        case "cuda", "metal", "mps", "rocm", "vulkan":
            true
        default:
            false
        }
    }
}

/// Resolved pre-download score, fit tier, release date, and size for a ``SpeechCatalogEntry``.
public struct SpeechModelAssessment: Hashable, Sendable {
    public let score: Int
    public let fitLabel: String
    public let releaseDate: String
    public let sizeMB: Int

    public init(score: Int, fitLabel: String, releaseDate: String, sizeMB: Int) {
        self.score = min(max(score, 1), 100)
        self.fitLabel = fitLabel
        self.releaseDate = releaseDate
        self.sizeMB = max(1, sizeMB)
    }
}

/// Deterministic hardware compatibility scorer, release-date resolver, and downloaded-first sorter.
public enum SpeechModelCatalogScorer {
    private static let monthAbbreviations = [
        "", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    public static func assess(
        _ entry: SpeechCatalogEntry,
        hardware: SpeechModelHardwareProfile
    ) -> SpeechModelAssessment {
        let lowerID = entry.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let resolvedDate = entry.releaseDate ?? resolveReleaseDate(lowerID: lowerID, lowerName: lowerName)
        let resolvedSize = entry.sizeMB ?? estimateSizeMB(lowerID: lowerID, lowerName: lowerName)

        if let wireScore = entry.runScore, let wireFit = entry.runFitLabel {
            return SpeechModelAssessment(
                score: wireScore,
                fitLabel: wireFit,
                releaseDate: resolvedDate,
                sizeMB: resolvedSize
            )
        }

        if lowerID.contains("rk3588") || lowerName.contains("rk3588") || lowerName.contains("rknn") {
            if !hardware.deviceKind.contains("rk3588") && !hardware.deviceKind.contains("rknn") {
                return SpeechModelAssessment(
                    score: entry.runScore ?? 15,
                    fitLabel: entry.runFitLabel ?? "NPU Only",
                    releaseDate: resolvedDate,
                    sizeMB: resolvedSize
                )
            }
        }

        if lowerID == "vocos_mel_24khz" || lowerID == "auk_vae_f32" {
            return SpeechModelAssessment(
                score: entry.runScore ?? 58,
                fitLabel: entry.runFitLabel ?? "Vocoder",
                releaseDate: resolvedDate,
                sizeMB: resolvedSize
            )
        }

        let runtimeMB = Double(resolvedSize) * 1.28 + 180.0
        let memRatio = runtimeMB / Double(max(1024, hardware.usableMemoryMB))
        if memRatio > 1.05 {
            let low = Int((34.0 - (memRatio - 1.05) * 22.0).rounded())
            return SpeechModelAssessment(
                score: entry.runScore ?? min(max(low, 12), 34),
                fitLabel: entry.runFitLabel ?? "Low VRAM",
                releaseDate: resolvedDate,
                sizeMB: resolvedSize
            )
        }

        var raw: Double
        if hardware.isGPUAccelerated {
            switch resolvedSize {
            case ...95: raw = 98.0
            case ...220: raw = 95.0
            case ...550: raw = 91.0
            case ...950: raw = 88.0
            case ...1650: raw = 83.0
            case ...2600: raw = 79.0
            case ...4600: raw = 73.0
            case ...7200: raw = 63.0
            default: raw = 54.0
            }
        } else {
            switch resolvedSize {
            case ...95: raw = 92.0
            case ...220: raw = 87.0
            case ...550: raw = 78.0
            case ...950: raw = 71.0
            case ...1650: raw = 61.0
            case ...2600: raw = 52.0
            default: raw = 39.0
            }
        }

        let isQuant = ["q8", "q4", "q3", "q2", "iq3", "ptq"].contains { lowerID.contains($0) }
        if lowerID.contains("phonon_31m") || lowerID == "gradium/phonon-31m-en"
            || lowerID.contains("turbo") || lowerID.contains("flash") || lowerID.contains("nano")
        {
            raw += 1.5
        }
        if isQuant {
            raw += hardware.isGPUAccelerated ? 1.5 : 2.5
        }
        if memRatio > 0.78 {
            raw -= (memRatio - 0.78) * 65.0 + 8.0
        } else if memRatio > 0.55 {
            raw -= (memRatio - 0.55) * 32.0
        }

        let finalScore = entry.runScore ?? min(max(Int(raw.rounded()), 18), 99)
        let fit: String
        if let wireFit = entry.runFitLabel {
            fit = wireFit
        } else {
            switch finalScore {
            case 93...100: fit = "Instant"
            case 84...92: fit = "Fast"
            case 75...83: fit = "Smooth"
            case 62...74: fit = "Good"
            case 42...61: fit = "Heavy"
            default: fit = "Low VRAM"
            }
        }

        return SpeechModelAssessment(
            score: finalScore,
            fitLabel: fit,
            releaseDate: resolvedDate,
            sizeMB: resolvedSize
        )
    }

    /// Stable sort placing **downloaded (`isInstalled == true`) models first** (with the active
    /// installed model at the very top), then ordering by highest hardware run score and name.
    public static func sortedDownloadedFirst(
        _ entries: [SpeechCatalogEntry],
        activeID: String? = nil,
        hardware: SpeechModelHardwareProfile
    ) -> [SpeechCatalogEntry] {
        let decorated = entries.enumerated().map { index, entry in
            (index: index, entry: entry, score: assess(entry, hardware: hardware).score)
        }
        return decorated.sorted { lhs, rhs in
            if lhs.entry.isInstalled != rhs.entry.isInstalled {
                return lhs.entry.isInstalled && !rhs.entry.isInstalled
            }
            let lhsActive = lhs.entry.isInstalled && (activeID == lhs.entry.id)
            let rhsActive = rhs.entry.isInstalled && (activeID == rhs.entry.id)
            if lhsActive != rhsActive {
                return lhsActive && !rhsActive
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            let cmp = lhs.entry.name.localizedCaseInsensitiveCompare(rhs.entry.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.index < rhs.index
        }.map(\.entry)
    }

    public static func estimateSizeMB(lowerID: String, lowerName: String) -> Int {
        let combined = "\(lowerID) \(lowerName)"
        let paramsM: Double
        if combined.contains("294k") {
            paramsM = 0.3
        } else if lowerID.hasPrefix("sanotts_")
            || ["1.40m", "1.46m", "1.50m", "1.56m", "1.57m", "1.83m", "2.27m"].contains(where: { combined.contains($0) })
        {
            paramsM = 2.0
        } else if combined.contains("_2m_") || combined.contains(" 2m ") {
            paramsM = 2.5
        } else if combined.contains("_7m_") || combined.contains(" 7m ") {
            paramsM = 7.5
        } else if combined.contains("18m") {
            paramsM = 18.0
        } else if combined.contains("31m") || lowerID == "gradium/phonon-31m-en" {
            paramsM = 31.0
        } else if combined.contains("40m") {
            paramsM = 40.0
        } else if combined.contains("50m") {
            paramsM = 50.0
        } else if combined.contains("80m") || combined.contains("82m") || lowerID.contains("kokoro") {
            paramsM = 82.0
        } else if combined.contains("100m") {
            paramsM = 100.0
        } else if combined.contains("150m") {
            paramsM = 150.0
        } else if combined.contains("357m") || lowerID.contains("magpie") {
            paramsM = 357.0
        } else if combined.contains("7b") {
            paramsM = 7000.0
        } else if combined.contains("4b") {
            paramsM = 4000.0
        } else if combined.contains("2b") {
            paramsM = 2000.0
        } else if combined.contains("1.7b") || combined.contains("1_7b") {
            paramsM = 1700.0
        } else if combined.contains("1.5b") || combined.contains("1_5b") {
            paramsM = 1500.0
        } else if combined.contains(" 1b ") || combined.contains("_1b_") {
            paramsM = 1000.0
        } else if ["600m", "0.6b", "0_6b", "06b"].contains(where: { combined.contains($0) }) {
            paramsM = 600.0
        } else if ["500m", "0.5b", "0_5b"].contains(where: { combined.contains($0) }) {
            paramsM = 500.0
        } else if lowerID.hasPrefix("kitten_tts") {
            paramsM = 42.0
        } else if lowerID.hasPrefix("pocket_tts") {
            paramsM = 75.0
        } else if lowerID.hasPrefix("piper_") || lowerID.contains("mms-tts") {
            paramsM = 36.0
        } else if lowerID == "vocos_mel_24khz"
            || ["tiny_voca", "inflect_micro", "kale_tts"].contains(where: { lowerID.contains($0) })
        {
            paramsM = 28.0
        } else if lowerID.hasPrefix("fish_drama3_small") {
            paramsM = 900.0
        } else if lowerID.hasPrefix("fish_drama3") || lowerID.hasPrefix("minimax_h3") {
            paramsM = 2800.0
        } else if ["fish_audio_s2", "voxcpm2", "moss_tts", "firered", "zonos2"].contains(where: { lowerID.hasPrefix($0) }) {
            paramsM = 1100.0
        } else if lowerID.hasPrefix("xtts_v2") {
            paramsM = 470.0
        } else {
            paramsM = 550.0
        }

        let bpp: Double
        if ["iq3", "q2_", "q3_"].contains(where: { combined.contains($0) }) {
            bpp = 0.48
        } else if combined.contains("q4") || combined.contains("ptq") {
            bpp = 0.65
        } else if combined.contains("q8") {
            bpp = 1.12
        } else if combined.contains("f16") || combined.contains("bf16") {
            bpp = 2.05
        } else if combined.contains("f32") || combined.contains("fp32") {
            bpp = 3.95
        } else {
            bpp = 2.15
        }

        let overhead = paramsM < 120.0 ? 28.0 : 95.0
        return min(max(Int((paramsM * bpp + overhead).rounded()), 12), 28_000)
    }

    public static func resolveReleaseDate(lowerID: String, lowerName: String) -> String {
        if let embedded = extractEmbeddedYearMonth(from: lowerID) ?? extractEmbeddedYearMonth(from: lowerName) {
            return formatMonthYear(year: embedded.year, month: embedded.month)
        }

        let rules: [([String], (Int, Int))] = [
            (["vietneu_tts_v3", "vieneu_v3"], (2026, 7)),
            (["lfm3_audio"], (2026, 5)),
            (["fish_drama3", "irodori_tts_v4", "kitten_tts2", "kitten_tts_2", "minimax_h3"], (2026, 4)),
            (["voxtral_", "voxcpm2", "ming3_", "ming_3_0", "dots_tts"], (2026, 3)),
            (["audio8_tts", "confucius4_tts", "firered", "index_tts2_5", "kugelaudio", "miotts", "omnivoice",
              "pocket_tts_small", "supertonic_3", "voxmel_tts", "zonos3"], (2026, 2)),
            (["auk_", "fish_audio_s2", "inflect_micro", "kale_tts", "libra_tts", "moss_tts", "plapre_3",
              "qwen3_tts", "soprano_1_1", "sopro_v2"], (2026, 1)),
            (["cosyvoice3", "gigaedge_tts", "irodori_tts_500m", "irodori_tts_600m", "m5_tts", "pocket_tts"], (2025, 12)),
            (["phonon_31m", "phonon_40m", "gradium/phonon", "dramabox", "echo_tts", "habibi_", "lfm2_audio",
              "neutts_2e", "voicetut_tts"], (2025, 11)),
            (["maya1", "reverb_tts", "sanotts_", "vevo2"], (2025, 10)),
            (["chatterbox_turbo", "index_tts2", "tiny_voca", "vibevoice", "voxcpm1"], (2025, 9)),
            (["kitten_tts_mini", "zipvoice", "zonos2"], (2025, 8)),
            (["breeze_tts_2", "higgs_audio"], (2025, 7)),
            (["magpie_tts"], (2025, 6)),
            (["chatterbox", "glm_tts"], (2025, 5)),
            (["outetts"], (2025, 4)),
            (["orpheus"], (2025, 3)),
            (["kokoro"], (2025, 1)),
            (["xtts"], (2023, 11)),
            (["piper_"], (2023, 9)),
            (["vocos_mel_24khz"], (2023, 6)),
            (["mms-tts"], (2023, 5)),
        ]
        for (keys, ym) in rules {
            if keys.contains(where: { lowerID.hasPrefix($0) || lowerID.contains($0) }) {
                return formatMonthYear(year: ym.0, month: ym.1)
            }
        }
        return "Dec 2025"
    }

    private static func formatMonthYear(year: Int, month: Int) -> String {
        let clamped = min(max(month, 1), 12)
        return "\(monthAbbreviations[clamped]) \(year)"
    }

    private static func extractEmbeddedYearMonth(from text: String) -> (year: Int, month: Int)? {
        let utf8 = Array(text.utf8)
        guard utf8.count >= 6 else { return nil }
        for idx in 0...(utf8.count - 6) {
            if utf8[idx] == 0x32, utf8[idx + 1] == 0x30, utf8[idx + 2] == 0x32,
               utf8[idx + 3] >= 0x30, utf8[idx + 3] <= 0x39
            {
                let year = 2020 + Int(utf8[idx + 3] - 0x30)
                let remStart = idx + 4
                let mStart: Int
                if remStart < utf8.count, utf8[remStart] == 0x2D {
                    mStart = remStart + 1
                } else {
                    mStart = remStart
                }
                guard mStart + 1 < utf8.count,
                      utf8[mStart] >= 0x30, utf8[mStart] <= 0x39,
                      utf8[mStart + 1] >= 0x30, utf8[mStart + 1] <= 0x39
                else {
                    continue
                }
                let month = Int(utf8[mStart] - 0x30) * 10 + Int(utf8[mStart + 1] - 0x30)
                if (1...12).contains(month) {
                    return (year, month)
                }
            }
        }
        return nil
    }
}

/// Coherent speech preference subset returned by `configure_speech`.
///
/// Enforces that `speech_backend` and `speech_model` transition together so a local backend
/// can never retain a remote descriptor lacking `path` or carrying `managed: true`.
public struct SpeechPreferencesUpdate: Hashable, Codable, Sendable {
    public static let localDefault = SpeechPreferencesUpdate()

    public let speechBackend: String
    public let speechModel: SpeechModel?
    public let speechModelVoice: String

    /// Creates a reset update targeting the bundled local default speech model.
    public init() {
        self.speechBackend = ""
        self.speechModel = nil
        self.speechModelVoice = ReaderPreferences.defaultModelVoice
    }

    /// Creates a validated coherent speech configuration transition.
    public init(
        speechBackend: String,
        speechModel: SpeechModel?,
        speechModelVoice: String = ReaderPreferences.defaultModelVoice
    ) throws(ReaderError) {
        let normalizedBackend = try SpeechTarget.normalizeComputeBackend(speechBackend)
        if normalizedBackend.isEmpty {
            if let speechModel, !speechModel.isCompatibleWithLocalBackend {
                throw .modelConfigurationFailed(
                    message: "Local speech configuration requires a model with a local path and managed=false."
                )
            }
        } else if speechModel == nil {
            throw .modelConfigurationFailed(
                message: "Remote speech backend configuration requires a speech model descriptor."
            )
        }
        let trimmedVoice = speechModelVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        self.speechBackend = normalizedBackend
        self.speechModel = speechModel
        self.speechModelVoice = trimmedVoice.isEmpty ? ReaderPreferences.defaultModelVoice : trimmedVoice
    }

    public var speechTarget: SpeechTarget {
        SpeechTarget(backend: speechBackend, model: speechModel)
    }

    enum CodingKeys: String, CodingKey {
        case speechBackend = "speech_backend"
        case speechModel = "speech_model"
        case speechModelVoice = "speech_model_voice"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawBackend = try container.decodeIfPresent(String.self, forKey: .speechBackend) ?? ""
        let normalizedBackend: String
        do {
            normalizedBackend = try SpeechTarget.normalizeComputeBackend(rawBackend)
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .speechBackend,
                in: container,
                debugDescription: "Invalid speech_backend URL '\(rawBackend)'."
            )
        }
        let decodedModel = try EmptyObjectSpeechModelCoding.decodeIfPresent(from: container, forKey: .speechModel)
        if normalizedBackend.isEmpty {
            if let decodedModel, !decodedModel.isCompatibleWithLocalBackend {
                throw DecodingError.dataCorruptedError(
                    forKey: .speechModel,
                    in: container,
                    debugDescription: "Local speech configuration cannot pair an empty speech_backend with a remote or pathless speech_model."
                )
            }
        } else if decodedModel == nil {
            throw DecodingError.dataCorruptedError(
                forKey: .speechModel,
                in: container,
                debugDescription: "Remote speech configuration requires a non-empty speech_model."
            )
        }
        let rawVoice = try container.decodeIfPresent(String.self, forKey: .speechModelVoice) ?? ReaderPreferences.defaultModelVoice
        let trimmedVoice = rawVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        self.speechBackend = normalizedBackend
        self.speechModel = decodedModel
        self.speechModelVoice = trimmedVoice.isEmpty ? ReaderPreferences.defaultModelVoice : trimmedVoice
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(speechBackend, forKey: .speechBackend)
        try EmptyObjectSpeechModelCoding.encode(speechModel, to: &container, forKey: .speechModel)
        try container.encode(speechModelVoice, forKey: .speechModelVoice)
    }
}
