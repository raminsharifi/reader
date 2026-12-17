import CryptoKit
import Foundation

public struct LibraryIndex: Codable, Sendable {
    public var items: [LibraryBook] = []
    public var preferences = Preferences()
    public init() {}
}

public struct LibraryDisk: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }
    public var hasSavedIndex: Bool { FileManager.default.fileExists(atPath: indexURL.path) }
    private var indexURL: URL { root.appendingPathComponent("library.json") }

    public func load() throws -> LibraryIndex {
        guard hasSavedIndex else { return LibraryIndex() }
        return try JSONDecoder().decode(LibraryIndex.self, from: Data(contentsOf: indexURL))
    }

    public func save(_ index: LibraryIndex) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
    }

    public func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func source(_ item: LibraryBook) -> URL {
        folder(item.id).appendingPathComponent("document.\(item.format.rawValue)")
    }
    public func epubRoot(_ item: LibraryBook) -> URL { folder(item.id).appendingPathComponent("epub", isDirectory: true) }
    public func cover(_ item: LibraryBook) -> URL { folder(item.id).appendingPathComponent("cover") }

    public func stage(_ url: URL, for item: LibraryBook) throws {
        try FileManager.default.createDirectory(at: folder(item.id), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: source(item))
    }

    public func stageText(_ text: String, for item: LibraryBook) throws {
        try FileManager.default.createDirectory(at: folder(item.id), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: source(item), options: .atomic)
    }

    public func removeFiles(for item: LibraryBook) throws {
        let target = folder(item.id)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
    }

    public static func fingerprint(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 1_048_576), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize()
    }
}
