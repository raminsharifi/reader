import Foundation

public enum ReaderFailure: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

public enum BookFormat: String, Codable, Sendable {
    case pdf, epub, text
}

public enum ReaderLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case text = "Text", split = "Split", page = "Page"
    public var id: Self { self }
}

public enum VoiceProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case caramel = "Caramel-2 · Original"
    case caramel8 = "Caramel-2 · 8-bit"
    case caramel4 = "Caramel-2 · 4-bit"
    case studio = "Local Studio"
    case battery = "Local Battery Saver"
    case system = "Apple Voice"
    case server = "Homelab Server"
    public var id: Self { self }
    public var caramelBits: Int? {
        switch self {
        case .caramel: return 16
        case .caramel8: return 8
        case .caramel4: return 4
        default: return nil
        }
    }
    public var sampleRate: Int { caramelBits == nil ? 24000 : 48000 }
    public var downloadable: Bool { caramelBits != nil || self == .studio || self == .battery }
}

public enum Theme: String, Codable, CaseIterable, Identifiable, Sendable {
    case light = "Warm Editorial"
    case atelier = "Atelier Porcelain"
    case dark = "Obsidian Emerald"
    case amoled = "Abyssal OLED Neon"
    case abyss = "Bioluminescent Abyss"
    case solaris = "Solaris Sunset"
    case sakura = "Cyber-Sakura Dusk"
    case matcha = "Kyoto Moss & Gold"
    case nordic = "Nordic Glacier"
    case sepia = "Illuminated Vellum"
    public var id: Self { self }
}

public struct Preferences: Codable, Equatable, Sendable {
    public var theme: Theme = .light
    public var fontSize: Double = 21
    public var lineHeight: Double = 1.55
    public var serif = true
    public var keepAwake = true
    public var compactPlayer = false
    public var layout: ReaderLayout = .text
    public var profile: VoiceProfile = .system
    public var speed = 1.0
    public var studioVoice = "alba"
    public var caramelVoice: String?
    public var localVoice: String {
        if profile.caramelBits != nil { return caramelVoice ?? "caramel-2-female" }
        return profile == .studio ? studioVoice : "default"
    }
    public var appleVoice = ""
    public var serverURL = "" {
        didSet {
            if oldValue != serverURL {
                fallbackURL = ""
                serverModel = nil
                serverVoice = "default"
            }
        }
    }
    public var fallbackURL = ""
    public var serverModel: ServerModel?
    public var serverVoice = "default"
    public init() {}
    public var fallbackAllowed: Bool {
        profile.downloadable && !serverURL.isEmpty && serverURL == fallbackURL && serverModel != nil
    }
}

public struct Position: Codable, Hashable, Sendable {
    public var section: Int
    public var sentence: Int
    public init(section: Int = 0, sentence: Int = 0) {
        self.section = section
        self.sentence = sentence
    }
}

public struct Annotation: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case bookmark, highlight, note, ink }
    public var id: UUID
    public var kind: Kind
    public var position: Position
    public var quote: String
    public var note: String
    public var drawing: Data?
    public init(id: UUID = UUID(), kind: Kind, position: Position, quote: String = "", note: String = "", drawing: Data? = nil) {
        self.id = id
        self.kind = kind
        self.position = position
        self.quote = quote
        self.note = note
        self.drawing = drawing
    }
}

/// Keep manual scrolling independent of the narrated sentence. A pixel offset
/// is reusable only when the line wrapping and type metrics are unchanged.
public struct ReadingViewport: Codable, Equatable, Sendable {
    public let position: Position
    public let topRun: Int?
    public let offset: Double
    public let width: Double
    public let textSize: Double
    public let spacing: Double
    public let serif: Bool

    public init(position: Position, topRun: Int?, offset: Double, width: Double, textSize: Double, preferences: Preferences) {
        self.position = position
        self.topRun = topRun
        self.offset = max(0, offset)
        self.width = width
        self.textSize = textSize
        spacing = preferences.lineHeight
        serif = preferences.serif
    }

    public func matches(width: Double, textSize: Double, preferences: Preferences) -> Bool {
        abs(width - self.width) < 1 && textSize == self.textSize &&
            preferences.lineHeight == spacing && preferences.serif == serif
    }
}

public struct LibraryBook: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let format: BookFormat
    public var title: String
    public var author: String
    public var added: Date = .now
    public var opened: Date = .now
    public var position = Position()
    public var viewport: ReadingViewport?
    public var finished = false
    public var progress = 0.0
    public var annotations: [Annotation] = []
    public var recognizedPages: [Int: String] = [:]
    public init(id: UUID = UUID(), format: BookFormat, title: String, author: String = "") {
        self.id = id
        self.format = format
        self.title = title
        self.author = author
    }
}

public struct BookSection: Sendable {
    public let title: String
    public enum Style: Sendable { case body, heading, listItem, quotation, caption, code }
    public struct Run: Identifiable, Sendable {
        public let range: Range<Int>
        public let style: Style
        public let continuation: Bool
        public var id: Int { range.lowerBound }
    }
    public let runs: [Run]
    public let sentences: [String]
    public let source: String?
    public let anchors: [String: Int]

    public init(title: String, text: String, source: String? = nil) {
        self.init(title: title, blocks: text.components(separatedBy: .newlines).map { ($0, []) }, source: source)
    }

    public init(title: String, blocks: [(text: String, anchors: [String])], source: String? = nil) {
        self.init(title: title, structured: blocks.map { ($0.text, $0.anchors, .body) }, source: source)
    }

    init(title: String, structured blocks: [(text: String, anchors: [String], style: Style)], source: String?) {
        self.title = title
        self.source = source
        var runs: [Run] = []
        var sentences: [String] = []
        var anchors: [String: Int] = [:]
        for block in blocks {
            for anchor in block.anchors where anchors[anchor] == nil {
                anchors[anchor] = sentences.count
            }
            let pieces = Self.splitSentences(block.text)
            // Bound each scroll target so a long paragraph cannot keep the active
            // sentence several screens away. Splitting never changes narration IDs.
            var start = sentences.count
            var length = 0
            var continuation = false
            for piece in pieces {
                if length > 0 && length + piece.utf8.count > 210 {
                    runs.append(Run(range: start..<sentences.count, style: block.style, continuation: continuation))
                    start = sentences.count
                    continuation = true
                    length = 0
                }
                sentences.append(piece)
                length += piece.utf8.count + 1
            }
            if sentences.count > start {
                runs.append(Run(range: start..<sentences.count, style: block.style, continuation: continuation))
            }
        }
        self.runs = runs
        self.sentences = sentences
        self.anchors = anchors.mapValues { min($0, max(0, sentences.count - 1)) }
    }

    /// PDFKit indexes the original UTF-16 page, including physical line breaks.
    /// Consume words in order so repeated sentences highlight the right instance.
    public func sourceRanges(in original: String) -> [NSRange] {
        let words = original.split(whereSeparator: \.isWhitespace)
        var offset = 0
        var ranges: [NSRange] = []
        for sentence in sentences {
            let first = offset
            for word in sentence.split(whereSeparator: \.isWhitespace) {
                guard offset < words.count, words[offset] == word else { return [] }
                offset += 1
            }
            guard first < offset else { return [] }
            ranges.append(NSRange(words[first].startIndex..<words[offset - 1].endIndex, in: original))
        }
        return ranges
    }

    public func paragraphText(containing run: Run) -> String {
        guard let index = runs.firstIndex(where: { $0.id == run.id }) else { return "" }
        let start = runs[...index].last(where: { !$0.continuation })?.id ?? run.id
        let end = runs.dropFirst(index + 1).first(where: { !$0.continuation })?.id ?? sentences.count
        return sentences[start..<end].joined(separator: " ")
    }

    private static func splitSentences(_ text: String) -> [String] {
        var result: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { sentence, _, _, _ in
            guard let sentence else { return }
            let clean = sentence.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !clean.isEmpty { result.append(clean) }
        }
        return result
    }
}

public struct ContentsEntry: Identifiable, Sendable {
    public let id = UUID()
    public var title: String
    public var position: Position
    public var depth: Int
    public var fragment: String?
    public init(title: String, position: Position, depth: Int = 0, fragment: String? = nil) {
        self.title = title
        self.position = position
        self.depth = depth
        self.fragment = fragment
    }
}

public struct SearchResult: Identifiable, Sendable {
    public var id: Position { position }
    public let position: Position
    public let passage: String
}

public struct Book: Sendable {
    public var title: String
    public var author: String
    public var format: BookFormat
    public var sections: [BookSection] {
        didSet { sentenceOffsets = Self.makeSentenceOffsets(sections) }
    }
    public var contents: [ContentsEntry]
    private var sentenceOffsets: [Int]

    public init(title: String, author: String = "", format: BookFormat, sections: [BookSection], contents: [ContentsEntry] = []) {
        self.title = title
        self.author = author
        self.format = format
        self.sections = sections
        self.sentenceOffsets = Self.makeSentenceOffsets(sections)
        self.contents = contents.isEmpty ? sections.enumerated().map {
            ContentsEntry(title: $0.element.title, position: Position(section: $0.offset))
        } : contents
    }

    private static func makeSentenceOffsets(_ sections: [BookSection]) -> [Int] {
        sections.reduce(into: [0]) { offsets, section in
            offsets.append((offsets.last ?? 0) + section.sentences.count)
        }
    }

    public func clamp(_ position: Position) -> Position {
        guard !sections.isEmpty else { return Position() }
        let section = min(max(0, position.section), sections.count - 1)
        let sentence = min(max(0, position.sentence), max(0, sections[section].sentences.count - 1))
        return Position(section: section, sentence: sentence)
    }

    public func adjacent(to position: Position, forward: Bool) -> Position? {
        guard sections.indices.contains(position.section) else { return nil }
        let index = position.sentence + (forward ? 1 : -1)
        if sections[position.section].sentences.indices.contains(index) {
            return Position(section: position.section, sentence: index)
        }
        var section = position.section + (forward ? 1 : -1)
        while sections.indices.contains(section) {
            if !sections[section].sentences.isEmpty {
                return Position(section: section, sentence: forward ? 0 : sections[section].sentences.count - 1)
            }
            section += forward ? 1 : -1
        }
        return nil
    }

    public func sentence(at position: Position) -> String? {
        guard sections.indices.contains(position.section),
              sections[position.section].sentences.indices.contains(position.sentence) else { return nil }
        return sections[position.section].sentences[position.sentence]
    }

    public func progress(at position: Position, finished: Bool = false) -> Double {
        guard !sections.isEmpty else { return 0 }
        let position = clamp(position)
        let step = position.sentence + (finished ? 1 : 0)
        if format == .pdf {
            let page = Double(step) / Double(max(1, sections[position.section].sentences.count))
            return (Double(position.section) + page) / Double(sections.count)
        }
        let passed = sentenceOffsets[position.section]
        let total = sentenceOffsets.last ?? 0
        return min(1, Double(passed + step) / Double(max(1, total)))
    }

    public func search(_ query: String, caseSensitive: Bool = false, limit: Int = 200) -> [SearchResult] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, limit > 0 else { return [] }
        var results: [SearchResult] = []
        for (section, value) in sections.enumerated() {
            if Task.isCancelled { return [] }
            for (sentence, passage) in value.sentences.enumerated() {
                if passage.range(of: needle, options: caseSensitive ? [] : [.caseInsensitive]) != nil {
                    results.append(SearchResult(position: Position(section: section, sentence: sentence), passage: passage))
                    if results.count == limit { return results }
                }
            }
        }
        return results
    }
}
