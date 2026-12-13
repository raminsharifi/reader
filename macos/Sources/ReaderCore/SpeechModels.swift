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

    public init(id: String, name: String, isInstalled: Bool) {
        self.id = id
        self.name = name
        self.isInstalled = isInstalled
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case isInstalled = "installed"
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
        self.id = id
        self.name = (name?.isEmpty == false ? name! : id)
        self.isInstalled = try container.decodeIfPresent(Bool.self, forKey: .isInstalled) ?? false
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
