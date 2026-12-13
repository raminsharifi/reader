import Darwin
import Foundation
import ReaderCore
import ReaderDesign
import ReaderState

// MARK: - Privacy & Network Routing Disclosure

/// Known local cache availability for an on-device speech model.
public enum SpeechLocalModelCacheState: Hashable, Sendable {
    /// Required local weights are verified cached on this Mac.
    case cached
    /// Required local weights are known to be missing from the local cache.
    case notCached
    /// Cache state has not been verified for this proposed model (setup may download from Hugging Face).
    case unknown
}

/// Explicit disclosure of how narration and WAV export process document text and whether setup
/// may contact the network, distinguishing local processing from network model installation and
/// distinguishing a configured speech server URL from its physical location.
public enum SpeechPrivacyRoute: Hashable, Sendable {
    case onDevice(cacheState: SpeechLocalModelCacheState, customLocalModelRepo: String?)
    case configuredServer(normalizedURL: String, modelRepo: String?, isLoopback: Bool)
    case invalidServerURL(rawValue: String)

    /// Resolves the privacy and routing disclosure for a given backend URL, optional model repo,
    /// and local cache state using `ReaderCore`'s canonical ``SpeechTarget/normalizeBackendURL(_:)``.
    public static func resolve(
        backend: String,
        repo: String?,
        isDefaultWeightsReady: Bool,
        selectedModelCacheState: SpeechLocalModelCacheState
    ) -> SpeechPrivacyRoute {
        let trimmedBackend = backend.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRepo = repo?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyRepo = (trimmedRepo?.isEmpty == false) ? trimmedRepo : nil

        guard !trimmedBackend.isEmpty else {
            let resolvedCacheState: SpeechLocalModelCacheState
            if let nonEmptyRepo {
                let normalizedRepo = (try? SpeechTarget.normalizeHuggingFaceRepo(nonEmptyRepo)) ?? nonEmptyRepo
                resolvedCacheState = selectedModelCacheState
                return .onDevice(cacheState: resolvedCacheState, customLocalModelRepo: normalizedRepo)
            } else {
                resolvedCacheState = isDefaultWeightsReady ? .cached : .notCached
                return .onDevice(cacheState: resolvedCacheState, customLocalModelRepo: nil)
            }
        }

        do {
            let normalized = try SpeechTarget.normalizeComputeBackend(trimmedBackend)
            let lower = normalized.lowercased()
            let isLoopback = (lower.hasPrefix("http://") || lower.hasPrefix("https://"))
                ? isLoopbackServerURL(normalized)
                : false
            return .configuredServer(
                normalizedURL: normalized,
                modelRepo: nonEmptyRepo,
                isLoopback: isLoopback
            )
        } catch {
            return .invalidServerURL(rawValue: trimmedBackend)
        }
    }

    /// Resolves the privacy route for the currently active ``SpeechSettingsModel/activeTarget``.
    @MainActor
    public static func resolveActive(from settings: SpeechSettingsModel) -> SpeechPrivacyRoute {
        let cacheState: SpeechLocalModelCacheState
        if settings.activeTarget.isRemote {
            cacheState = .unknown
        } else {
            cacheState = settings.isSelectedModelCached ? .cached : .notCached
        }
        return resolve(
            backend: settings.activeTarget.backend,
            repo: settings.activeTarget.model?.repo,
            isDefaultWeightsReady: settings.defaultWeightsReady,
            selectedModelCacheState: cacheState
        )
    }

    /// Resolves the privacy route for the current unsaved draft fields in ``SpeechSettingsModel``.
    ///
    /// For an arbitrary proposed local Hugging Face model that does not match the currently active
    /// local model, local cache availability is truthfully reported as ``SpeechLocalModelCacheState/unknown``
    /// rather than reusing the active model's cache status.
    @MainActor
    public static func resolveDraft(from settings: SpeechSettingsModel) -> SpeechPrivacyRoute {
        let trimmedBackend = settings.backendURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRepo = settings.modelRepoDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmedBackend.isEmpty else {
            return resolve(
                backend: trimmedBackend,
                repo: trimmedRepo.isEmpty ? nil : trimmedRepo,
                isDefaultWeightsReady: settings.defaultWeightsReady,
                selectedModelCacheState: .unknown
            )
        }

        guard !trimmedRepo.isEmpty else {
            return resolve(
                backend: "",
                repo: nil,
                isDefaultWeightsReady: settings.defaultWeightsReady,
                selectedModelCacheState: settings.defaultWeightsReady ? .cached : .notCached
            )
        }

        let normalizedDraftRepo = (try? SpeechTarget.normalizeHuggingFaceRepo(trimmedRepo)) ?? trimmedRepo
        let matchesActiveLocalModel = !settings.activeTarget.isRemote
            && settings.activeTarget.model?.repo == normalizedDraftRepo
        let cacheState: SpeechLocalModelCacheState = matchesActiveLocalModel
            ? (settings.isSelectedModelCached ? .cached : .notCached)
            : .unknown

        return resolve(
            backend: "",
            repo: normalizedDraftRepo,
            isDefaultWeightsReady: settings.defaultWeightsReady,
            selectedModelCacheState: cacheState
        )
    }

    /// Returns `true` when a normalized HTTP/HTTPS server URL targets a loopback host (`localhost`,
    /// `*.localhost`, `127.0.0.0/8`, `::1`, or IPv4-mapped loopback).
    public static func isLoopbackServerURL(_ urlString: String) -> Bool {
        guard let components = URLComponents(string: urlString),
              let host = components.host else {
            return false
        }
        return isLoopbackHost(host)
    }

    /// Returns `true` when a hostname or IP literal refers to the loopback interface.
    public static func isLoopbackHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        if host == "localhost" || host.hasSuffix(".localhost") {
            return true
        }

        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            let address = UInt32(bigEndian: ipv4.s_addr)
            return (address & 0xFF00_0000) == 0x7F00_0000
        }

        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
            guard bytes.count == 16 else { return false }
            // ::1
            if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
                return true
            }
            // ::ffff:127.x.x.x (IPv4-mapped IPv6 loopback)
            if bytes[0..<10].allSatisfy({ $0 == 0 })
                && bytes[10] == 0xFF && bytes[11] == 0xFF
                && bytes[12] == 127 {
                return true
            }
        }

        return false
    }

    /// True when narration and WAV export send document text to a configured HTTP/HTTPS speech server
    /// rather than synthesizing directly inside the local reader process.
    public var usesConfiguredServer: Bool {
        switch self {
        case .onDevice:
            false
        case .configuredServer, .invalidServerURL:
            true
        }
    }

    /// True when the configured speech server URL targets a loopback interface on this Mac.
    public var isLoopbackServer: Bool {
        if case let .configuredServer(_, _, isLoopback) = self {
            return isLoopback
        }
        return false
    }

    /// True when the configured speech server targets a non-loopback host (or unvalidated server URL).
    public var leavesMac: Bool {
        switch self {
        case .onDevice:
            false
        case let .configuredServer(_, _, isLoopback):
            !isLoopback
        case .invalidServerURL:
            true
        }
    }

    /// True when applying or preparing this local configuration may download model files or runtime
    /// packages over the network from Hugging Face.
    public var mayDownloadDuringSetup: Bool {
        switch self {
        case let .onDevice(cacheState, _):
            cacheState != .cached
        case .configuredServer, .invalidServerURL:
            false
        }
    }

    public var badgeVariant: ReaderBadgeVariant {
        switch self {
        case let .onDevice(cacheState, _):
            cacheState == .cached ? .ok : .warning
        case .configuredServer, .invalidServerURL:
            .warning
        }
    }

    public var symbolName: String {
        switch self {
        case let .onDevice(cacheState, _):
            cacheState == .cached ? "lock.shield.fill" : "arrow.down.circle.fill"
        case let .configuredServer(_, _, isLoopback):
            isLoopback ? "server.rack" : "network"
        case .invalidServerURL:
            "exclamationmark.triangle.fill"
        }
    }

    public var headline: String {
        switch self {
        case let .onDevice(cacheState, customLocalModelRepo):
            switch cacheState {
            case .cached:
                return "Local processing on this Mac"
            case .notCached:
                return customLocalModelRepo == nil
                    ? "Local processing · Weights not cached"
                    : "Local processing · Setup may download"
            case .unknown:
                return "Local processing · Cache status unknown"
            }
        case let .configuredServer(_, _, isLoopback):
            return isLoopback
                ? "Configured speech server (loopback)"
                : "Configured speech server"
        case .invalidServerURL:
            return "Configured speech server (URL invalid)"
        }
    }

    public var detailText: String {
        switch self {
        case let .onDevice(cacheState, customLocalModelRepo):
            if let customLocalModelRepo {
                switch cacheState {
                case .cached:
                    return "Document text is processed locally on this Mac using cached Hugging Face model \(customLocalModelRepo). Re-preparing or repairing setup may contact Hugging Face if files are missing."
                case .notCached:
                    return "Document text is processed locally on this Mac once ready, but \(customLocalModelRepo) is not cached locally yet. Applying setup may download model files (and runtime packages if needed) from Hugging Face."
                case .unknown:
                    return "Document text is processed locally on this Mac once ready. Local cache status for \(customLocalModelRepo) is unknown until checked; applying setup may download model files from Hugging Face."
                }
            }
            switch cacheState {
            case .cached:
                return "Document text stays on this Mac for both live narration and WAV export. Bundled Phonon weights are cached locally; no network requests are needed for synthesis."
            case .notCached:
                return "Document text is processed locally on this Mac, but the bundled Phonon weights are not cached locally yet."
            case .unknown:
                return "Document text is processed locally on this Mac once ready; local weight availability is not yet verified."
            }

        case let .configuredServer(normalizedURL, _, isLoopback):
            if isLoopback {
                return "Document text is sent to the configured speech server at \(normalizedURL) whenever you narrate or export WAV audio. Although this URL uses a loopback address, text leaves the reader process and the reader cannot verify server-side forwarding or physical location."
            }
            return "Document text is sent to the configured speech server at \(normalizedURL) whenever you narrate or export WAV audio. The reader cannot verify the server's physical location or data handling; only connect to a server you trust."

        case .invalidServerURL:
            return "Configuring a speech server sends document text to that server instead of synthesizing directly inside the reader. Enter a valid HTTP or HTTPS server URL."
        }
    }

    /// Truthful export disclosure anchored to the immutable route used by an export job.
    public var exportDisclosureText: String {
        switch self {
        case .onDevice:
            return "Audio for this export is synthesized locally on this Mac. Document text is not sent to a speech server."
        case let .configuredServer(normalizedURL, _, isLoopback):
            if isLoopback {
                return "Document text for this export is sent to the configured speech server at \(normalizedURL) (loopback address). Text leaves the reader process and server-side routing cannot be verified."
            }
            return "Document text for this export is sent to the configured speech server at \(normalizedURL). The reader cannot verify the server's physical location or data handling."
        case .invalidServerURL:
            return "This export targets an invalid speech server URL."
        }
    }
}

// MARK: - Draft Validation

/// Live client-side validation snapshot powered directly by `ReaderCore` request validators.
public struct SpeechDraftValidation: Hashable, Sendable {
    public let backendError: ReaderError?
    public let repoError: ReaderError?
    public let normalizedBackend: String?
    public let normalizedRepo: String?

    public var isValid: Bool {
        backendError == nil && repoError == nil
    }

    public var firstError: ReaderError? {
        backendError ?? repoError
    }

    public static func validate(backend: String, repo: String) -> SpeechDraftValidation {
        let trimmedBackend = backend.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)

        let normalizedBackend: String?
        let backendError: ReaderError?
        do {
            normalizedBackend = try SpeechTarget.normalizeComputeBackend(trimmedBackend)
            backendError = nil
        } catch {
            normalizedBackend = nil
            backendError = error
        }

        let normalizedRepo: String?
        let repoError: ReaderError?
        if let resolvedBackend = normalizedBackend, resolvedBackend.isEmpty, !trimmedRepo.isEmpty {
            do {
                normalizedRepo = try SpeechTarget.normalizeHuggingFaceRepo(trimmedRepo)
                repoError = nil
            } catch {
                normalizedRepo = nil
                repoError = error
            }
        } else {
            normalizedRepo = trimmedRepo
            repoError = nil
        }

        return SpeechDraftValidation(
            backendError: backendError,
            repoError: repoError,
            normalizedBackend: normalizedBackend,
            normalizedRepo: normalizedRepo
        )
    }
}

// MARK: - Active Engine Classification

/// Human-readable classification of the active ``SpeechTarget``.
public enum SpeechTargetModeSummary: Hashable, Sendable {
    case bundledLocal
    case localHuggingFace(engine: SpeechEngine)
    case nativeAudioCppServer(isManaged: Bool)
    case legacyReaderServer

    public static func classify(_ target: SpeechTarget) -> SpeechTargetModeSummary {
        if target.usesBundledModel {
            return .bundledLocal
        }
        guard let model = target.model else {
            return target.isRemote ? .legacyReaderServer : .bundledLocal
        }
        if !target.isRemote {
            return .localHuggingFace(engine: model.engine)
        }
        if model.engine == .audioCpp {
            return .nativeAudioCppServer(isManaged: model.isManaged)
        }
        return .legacyReaderServer
    }

    public var badgeTitle: String {
        switch self {
        case .bundledLocal:
            "Bundled Local"
        case .localHuggingFace:
            "Local Hugging Face"
        case let .nativeAudioCppServer(isManaged):
            isManaged ? "audio.cpp · Managed" : "audio.cpp Server"
        case .legacyReaderServer:
            "Reader Speech Server"
        }
    }

    public var symbolName: String {
        switch self {
        case .bundledLocal:
            "waveform"
        case .localHuggingFace:
            "folder.badge.gearshape"
        case .nativeAudioCppServer:
            "server.rack"
        case .legacyReaderServer:
            "network"
        }
    }
}

// MARK: - Voice Selection Presentation

/// Selectable voice choice for the active speech target, preserving Easton, Default,
/// model-advertised voices, and Custom voice ID entry for Phonon models.
public enum SpeechVoiceOption: Hashable, Identifiable, Sendable {
    case preset(rawValue: String, displayName: String)
    case custom

    public var id: String {
        switch self {
        case let .preset(rawValue, _): "preset:\(rawValue)"
        case .custom: "custom"
        }
    }

    public var displayTitle: String {
        switch self {
        case let .preset(_, displayName): displayName
        case .custom: "Custom…"
        }
    }

    public var rawVoiceValue: String? {
        switch self {
        case let .preset(rawValue, _): rawValue
        case .custom: nil
        }
    }
}

/// Pure presentation helpers mapping ``SpeechTarget`` and active voice state to UI options.
public enum SpeechVoicePresentation {
    public static func displayName(for rawVoice: String) -> String {
        let trimmed = rawVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == ReaderPreferences.defaultModelVoice {
            return "Default"
        }
        return trimmed
    }

    public static func options(for target: SpeechTarget) -> [SpeechVoiceOption] {
        var result = target.availableVoices.map { raw in
            SpeechVoiceOption.preset(rawValue: raw, displayName: displayName(for: raw))
        }
        if target.supportsCustomVoice {
            result.append(.custom)
        }
        return result
    }

    public static func selectedOption(activeVoice: String, target: SpeechTarget) -> SpeechVoiceOption {
        let trimmed = activeVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.availableVoices.contains(trimmed) {
            return .preset(rawValue: trimmed, displayName: displayName(for: trimmed))
        }
        if target.supportsCustomVoice {
            return .custom
        }
        let fallback = target.availableVoices.first ?? ReaderPreferences.defaultModelVoice
        return .preset(rawValue: fallback, displayName: displayName(for: fallback))
    }

    public static func canSelectVoice(for target: SpeechTarget) -> Bool {
        options(for: target).count > 1
    }
}

// MARK: - Readiness Badge Mapping

public extension SpeechReadinessBadge {
    var badgeVariant: ReaderBadgeVariant {
        switch self {
        case .starting: .neutral
        case .offlineReady: .ok
        case .modelNotCached: .warning
        case .speechServer: .ok
        }
    }

    var symbolName: String {
        switch self {
        case .starting: "clock"
        case .offlineReady: "checkmark.circle.fill"
        case .modelNotCached: "exclamationmark.triangle.fill"
        case .speechServer: "network"
        }
    }
}

// MARK: - WAV Export Formatting & Sanitization

/// Pure filename, path canonicalization, and speed formatting helpers for WAV export UI.
public enum WAVExportFormatting {
    /// Ensures a suggested filename is safe for macOS save panels and always carries `.wav`.
    public static func normalizedWAVFilename(_ rawFilename: String) -> String {
        var cleaned = rawFilename
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        if cleaned.lowercased().hasSuffix(".wav") {
            cleaned = String(cleaned.dropLast(4))
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return "section.wav"
        }
        return "\(cleaned).wav"
    }

    /// Normalizes a chosen destination URL so exported files always end with `.wav`.
    public static func normalizedWAVURL(_ url: URL) -> URL {
        if url.pathExtension.lowercased() == "wav" {
            return url
        }
        return url.appendingPathExtension("wav")
    }

    /// Resolves symlinks (including parent-directory symlinks and dangling leaf symlinks) and
    /// standardizes path components so file-location comparisons handle aliases deterministically.
    public static func canonicalFileURL(_ url: URL) -> URL {
        let fm = FileManager.default
        var candidate = url.standardizedFileURL

        for _ in 0..<16 {
            // Walk up to the nearest existing ancestor so symlinked ancestors (e.g. /var -> /private/var
            // or symlinked parent folders) are canonicalized even when the final file does not exist yet.
            var existing = candidate
            var trailingComponents: [String] = []
            while !fm.fileExists(atPath: existing.path)
                && (try? fm.attributesOfItem(atPath: existing.path)) == nil {
                let parent = existing.deletingLastPathComponent()
                if parent.path == existing.path {
                    break
                }
                trailingComponents.append(existing.lastPathComponent)
                existing = parent
            }

            var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
            for component in trailingComponents.reversed() {
                resolved.appendPathComponent(component, isDirectory: false)
            }
            resolved = resolved.standardizedFileURL

            // Handle dangling leaf symlinks (where resolvingSymlinksInPath stops at the link itself).
            if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: resolved.path) {
                let next: URL
                if linkTarget.hasPrefix("/") {
                    next = URL(fileURLWithPath: linkTarget).standardizedFileURL
                } else {
                    next = resolved.deletingLastPathComponent()
                        .appendingPathComponent(linkTarget)
                        .standardizedFileURL
                }
                if next.path == resolved.path {
                    return resolved
                }
                candidate = next
                continue
            }

            return resolved
        }

        return candidate
    }

    /// Returns `true` when two file URLs refer to the same filesystem location, accounting for
    /// hardlinks (inode identity), symlinks (including dangling or ancestor symlinks), `/var` vs
    /// `/private/var`, relative `..` segments, Unicode NFC/NFD forms, and volume case sensitivity.
    public static func urlsReferToSameLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        let canonicalLHS = canonicalFileURL(lhs)
        let canonicalRHS = canonicalFileURL(rhs)

        // When both files exist on disk, compare kernel file resource identifiers (handles hardlinks & aliases).
        if let lhsID = fileResourceIdentifier(for: canonicalLHS),
           let rhsID = fileResourceIdentifier(for: canonicalRHS),
           lhsID.isEqual(rhsID) {
            return true
        }

        let lhsPath = canonicalLHS.path.precomposedStringWithCanonicalMapping
        let rhsPath = canonicalRHS.path.precomposedStringWithCanonicalMapping
        if lhsPath == rhsPath {
            return true
        }

        let isCaseSensitive = volumeIsCaseSensitive(near: canonicalLHS)
            ?? volumeIsCaseSensitive(near: canonicalRHS)
            ?? false
        if !isCaseSensitive {
            return lhsPath.caseInsensitiveCompare(rhsPath) == .orderedSame
        }
        return false
    }

    private static func fileResourceIdentifier(for url: URL) -> NSObject? {
        guard let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]),
              let identifier = values.fileResourceIdentifier as? NSObject else {
            return nil
        }
        return identifier
    }

    private static func volumeIsCaseSensitive(near url: URL) -> Bool? {
        let fm = FileManager.default
        var current = url.standardizedFileURL
        while !fm.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                break
            }
            current = parent
        }
        return try? current.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames
    }

    /// Formats narration speed consistently (`"1.00×"`, `"1.40×"`).
    public static func formattedSpeed(_ speed: Double) -> String {
        let clamped: Double
        if speed.isFinite {
            clamped = min(max(speed, ReaderPreferences.speedRange.lowerBound), ReaderPreferences.speedRange.upperBound)
        } else {
            clamped = ReaderPreferences.defaultSpeed
        }
        return String(format: "%.2f×", clamped)
    }

    /// Human-readable unit label matching EPUB chapters vs PDF pages.
    public static func sectionUnitName(for format: DocumentFormat?) -> String {
        switch format {
        case .pdf: "Page"
        case .epub: "Chapter"
        case nil: "Chapter or Page"
        }
    }

    /// Native save panel title matching `desktop/main_window.cpp`.
    public static func savePanelTitle(for format: DocumentFormat?) -> String {
        "Export \(sectionUnitName(for: format)) Audio"
    }

    /// Human-readable sentence count text (`"1 sentence"`, `"12 sentences"`).
    public static func sentenceCountText(_ count: Int) -> String {
        let safe = max(0, count)
        return safe == 1 ? "1 sentence" : "\(safe) sentences"
    }

    /// Percentage text for export progress when `total > 0`.
    public static func progressPercentageText(for progress: ExportProgress?) -> String? {
        guard let progress, progress.total > 0 else { return nil }
        let percent = Int((progress.fractionCompleted * 100.0).rounded())
        return "\(percent)%"
    }
}
