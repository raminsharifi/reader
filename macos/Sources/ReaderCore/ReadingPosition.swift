import Foundation

/// A zero-based `(sectionIndex, chunkIndex)` cursor inside an opened document.
public struct ReadingPosition: Hashable, Comparable, Codable, Sendable {
    public let sectionIndex: Int
    public let chunkIndex: Int

    public static let start = ReadingPosition(sectionIndex: 0, chunkIndex: 0)

    public init(sectionIndex: Int, chunkIndex: Int) {
        self.sectionIndex = max(0, sectionIndex)
        self.chunkIndex = max(0, chunkIndex)
    }

    public static func < (lhs: ReadingPosition, rhs: ReadingPosition) -> Bool {
        if lhs.sectionIndex != rhs.sectionIndex {
            return lhs.sectionIndex < rhs.sectionIndex
        }
        return lhs.chunkIndex < rhs.chunkIndex
    }

    enum CodingKeys: String, CodingKey {
        case sectionIndex = "section_index"
        case chunkIndex = "chunk_index"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let section = try container.decode(Int.self, forKey: .sectionIndex)
        let chunk = try container.decode(Int.self, forKey: .chunkIndex)
        guard section >= 0, chunk >= 0 else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "ReadingPosition indices must be non-negative (got section \(section), chunk \(chunk))."
                )
            )
        }
        self.sectionIndex = section
        self.chunkIndex = chunk
    }
}

/// Playback lifecycle state mirroring `desktop/playback.h`.
public enum PlaybackState: String, Hashable, Codable, Sendable, CaseIterable {
    case idle
    case buffering
    case playing
    case paused

    public var isActive: Bool {
        self == .playing || self == .buffering
    }

    public var isStopped: Bool {
        self == .idle
    }
}

/// Asynchronous events emitted by an ``AudioPlaybackServicing`` implementation.
public enum PlaybackEvent: Hashable, Sendable {
    case stateChanged(PlaybackState)
    case finished
    case failed(ReaderError)
}

/// Progress update reported while exporting section audio to WAV (`[done, total]`).
public struct ExportProgress: Hashable, Codable, Sendable {
    public let completed: Int
    public let total: Int

    public init(completed: Int, total: Int) {
        self.completed = max(0, completed)
        self.total = max(0, total)
    }

    public var fractionCompleted: Double {
        guard total > 0 else { return 0.0 }
        return min(max(Double(completed) / Double(total), 0.0), 1.0)
    }

    public var isComplete: Bool {
        total > 0 && completed >= total
    }

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        let completed = try container.decode(Int.self)
        let total = try container.decode(Int.self)
        guard container.isAtEnd else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "ExportProgress expects a 2-element array [completed, total]."
            )
        }
        guard completed >= 0, total >= 0 else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "ExportProgress counts must be non-negative."
            )
        }
        self.completed = completed
        self.total = total
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(completed)
        try container.encode(total)
    }
}

/// Phase reported during `configure_speech` model setup (`"downloading"`, `"loading"`, etc.).
public struct ModelConfigurationPhase: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public static let downloading: ModelConfigurationPhase = "downloading"
    public static let loading: ModelConfigurationPhase = "loading"
    public static let sshHandshake: ModelConfigurationPhase = "ssh_handshake"
    public static let verifyingCudaGPU: ModelConfigurationPhase = "verifying_cuda_gpu"
    public static let startingRemoteServer: ModelConfigurationPhase = "starting_remote_server"
    public static let forwardingTunnel: ModelConfigurationPhase = "forwarding_tunnel"

    public var description: String {
        rawValue
    }
}

/// Progress update emitted during `configure_speech` (`{"phase": ..., "percent": ...}`).
///
/// The worker reports `-1` when percentage is indeterminate; ``percent`` maps negative values to `nil`.
public struct ModelConfigurationProgress: Hashable, Codable, Sendable {
    public let phase: ModelConfigurationPhase
    public let percent: Int?

    public init(phase: ModelConfigurationPhase, percent: Int? = nil) {
        self.phase = phase
        if let percent, percent >= 0 {
            self.percent = min(percent, 100)
        } else {
            self.percent = nil
        }
    }

    public var isIndeterminate: Bool {
        percent == nil
    }

    enum CodingKeys: String, CodingKey {
        case phase
        case percent
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawPhase = try container.decode(String.self, forKey: .phase)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPhase.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .phase,
                in: container,
                debugDescription: "ModelConfigurationProgress phase must not be empty."
            )
        }
        self.phase = ModelConfigurationPhase(rawValue: rawPhase)
        if let rawPercent = try container.decodeIfPresent(Int.self, forKey: .percent), rawPercent >= 0 {
            self.percent = min(rawPercent, 100)
        } else {
            self.percent = nil
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(phase.rawValue, forKey: .phase)
        try container.encode(percent ?? -1, forKey: .percent)
    }
}
