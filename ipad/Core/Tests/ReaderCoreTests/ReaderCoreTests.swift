import Foundation
import ReaderCore
import XCTest
import ZIPFoundation

final class ReaderCoreTests: XCTestCase {
    func testCaramelProfilesShareVoiceAndPreserveOlderPreferences() throws {
        var original = Preferences()
        original.profile = .studio
        original.studioVoice = "anna"
        let old = try JSONEncoder().encode(original)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("caramelVoice"))
        var saved = try JSONDecoder().decode(Preferences.self, from: old)
        XCTAssertEqual(saved.localVoice, "anna")
        XCTAssertEqual(saved.profile.sampleRate, 24000)
        saved.profile = .caramel
        XCTAssertEqual(saved.localVoice, "caramel-2-female")
        saved.caramelVoice = "caramel-2-male"
        for (profile, bits) in [(VoiceProfile.caramel, 16), (.caramel8, 8), (.caramel4, 4)] {
            saved.profile = profile
            let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(saved))
            XCTAssertEqual(restored.profile.caramelBits, bits)
            XCTAssertEqual(restored.profile.sampleRate, 48000)
            XCTAssertTrue(restored.profile.downloadable)
            XCTAssertEqual(restored.localVoice, "caramel-2-male")
            XCTAssertFalse(restored.fallbackAllowed)
        }
        saved.profile = .studio
        XCTAssertEqual(saved.localVoice, "anna")
        saved.profile = .battery
        XCTAssertEqual(saved.localVoice, "default")
    }

    func testEPUBSpineMetadataNestedContentsAndUnicode() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("test.epub")
        let archive = try Archive(url: source, accessMode: .create)
        try add("META-INF/container.xml", "<container><rootfile full-path='Book/content.opf'/></container>", to: archive)
        try add("Book/content.opf", """
                <package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata>
                <dc:title>Paper &amp; Ink</dc:title><dc:creator>Amélie</dc:creator></metadata>
                <manifest><item id="toc" properties="nav" href="toc.xhtml"/>
                <item id="b" href="chapters/two.xhtml"/><item id="a" href="chapters/one.xhtml"/>
                <item id="cover" href="cover.png" properties="cover-image"/></manifest>
                <spine><itemref idref="a"/><itemref idref="b"/></spine></package>
                """, to: archive)
        try add("Book/toc.xhtml", """
                <html xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol>
                <li><a href="chapters/one.xhtml">Start</a><ol>
                <li><a href="chapters/two.xhtml#%C3%A9">Second</a></li></ol></li>
                </ol></nav></body></html>
                """, to: archive)
        try add("Book/chapters/one.xhtml", "<html><body><h1>Start</h1><p>A new book. Here is a <em>second</em> sentence.</p></body></html>", to: archive)
        try add("Book/chapters/two.xhtml", "<html><body><p>A&nbsp;bridge.<p id='é'>A caffè in Montréal.</body></html>", to: archive)
        try add("Book/cover.png", "cover contents", to: archive)
        let publication = try EPUB.open(source, into: root.appendingPathComponent("extracted"), fallbackTitle: "Ignored")
        XCTAssertEqual(publication.book.sections[0].runs.map(\.style), [.heading, .body])
        XCTAssertEqual(publication.book.title, "Paper & Ink")
        XCTAssertEqual(publication.book.author, "Amélie")
        XCTAssertEqual(publication.book.sections.map(\.source), ["Book/chapters/one.xhtml", "Book/chapters/two.xhtml"])
        XCTAssertEqual(publication.book.contents.last?.position, Position(section: 1, sentence: 1))
        XCTAssertEqual(publication.book.contents.last?.depth, 1)
        XCTAssertEqual(publication.book.search("MONTRÉAL").first?.passage, "A caffè in Montréal.")
        XCTAssertEqual(publication.cover?.lastPathComponent, "cover.png")
        XCTAssertEqual(publication.book.sections[1].sentences.first, "A bridge.")
    }

    func testLongParagraphTargetsPreserveSentenceAndAnchorIdentity() {
        let text = String(repeating: "A bell rang at the harbour. ", count: 42)
        let section = BookSection(title: "Long", blocks: [(text, []), ("The end.", ["end"])])
        XCTAssertEqual(section.sentences.count, 43)
        XCTAssertEqual(section.anchors["end"], 42)
        XCTAssertEqual(section.runs.flatMap { $0.range }, Array(0..<43))
        XCTAssertTrue(section.runs[1].continuation)
        XCTAssertFalse(section.runs.last!.continuation)
        XCTAssertEqual(section.paragraphText(containing: section.runs[1]), String(text.dropLast()))
    }

    func testPDFHighlightDisambiguatesRepeatedWrappedTextAndSurrogates() {
        let section = BookSection(title: "One", text: "Café 🦊 on the hill. Café 🦊 on the hill.")
        let page = "Café 🦊 on the hill.\n  Café 🦊 on\nthe hill."
        let ranges = section.sourceRanges(in: page)
        XCTAssertEqual(ranges.count, 2)
        XCTAssertEqual(ranges.last.map { (page as NSString).substring(with: $0) }, "Café 🦊 on\nthe hill.")
        XCTAssertTrue(section.sourceRanges(in: "Different OCR text.").isEmpty)
    }

    func testMalformedEPUBCannotEscapeExtractionRoot() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("escape.epub")
        let archive = try Archive(url: source, accessMode: .create)
        try add("../escaped.txt", "outside", to: archive)
        let target = root.appendingPathComponent("extracted")
        XCTAssertThrowsError(try EPUB.open(source, into: target, fallbackTitle: "Bad"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escaped.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertNil(EPUB.resource("https://example.com/test", relativeTo: "a/index.xhtml"))
        XCTAssertNil(EPUB.resource("../../other", relativeTo: "a/index.xhtml"))
        XCTAssertEqual(EPUB.resource("../other.xhtml#target", relativeTo: "a/b/index.xhtml")?.path, "a/other.xhtml")
    }

    func testLibraryRoundTripRetainsAnnotationsProgressAndFallbackScope() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = LibraryDisk(root: root)
        var index = LibraryIndex()
        var item = LibraryBook(format: .pdf, title: "A Page")
        var prefs = Preferences()
        prefs.theme = .sepia
        prefs.profile = .battery
        prefs.serverURL = "https://homelab.example.test"
        prefs.fallbackURL = prefs.serverURL
        item.position = Position(section: 7, sentence: 3)
        item.viewport = ReadingViewport(position: item.position, topRun: 2, offset: 240, width: 725, textSize: 21, preferences: prefs)
        XCTAssertTrue(item.viewport!.matches(width: 725, textSize: 21, preferences: prefs))
        XCTAssertFalse(item.viewport!.matches(width: 500, textSize: 21, preferences: prefs))
        item.recognizedPages[7] = "The page has text."
        item.annotations.append(Annotation(kind: .ink, position: item.position, drawing: Data([1, 2, 3])))
        item.progress = 0.625
        index.preferences = prefs
        index.items = [item]
        try disk.save(index)
        var restored = try disk.load()
        XCTAssertEqual(restored.items, [item])
        XCTAssertEqual(restored.preferences, prefs)
        restored.preferences.serverURL = "https://different.example.test"
        XCTAssertTrue(restored.preferences.fallbackURL.isEmpty)
        XCTAssertFalse(restored.preferences.fallbackAllowed)
    }

    func testEPUBProgressCountsSentencesAndPDFProgressWeightsPages() {
        let sections = [BookSection(title: "First", text: "One sentence. Another sentence. A last sentence."),
                        BookSection(title: "Second", text: ""), BookSection(title: "Third", text: "Final sentence.")]
        let epub = Book(title: "Title", format: .epub, sections: sections)
        let pdf = Book(title: "Title", format: .pdf, sections: sections)
        let last = Position(section: 2)
        XCTAssertEqual(epub.adjacent(to: Position(section: 0, sentence: 2), forward: true), last)
        XCTAssertEqual(epub.adjacent(to: last, forward: false), Position(section: 0, sentence: 2))
        XCTAssertEqual(epub.progress(at: last), 0.75, accuracy: 0.000001)
        XCTAssertEqual(pdf.progress(at: last), 2.0 / 3, accuracy: 0.000001)
        XCTAssertEqual(epub.progress(at: last, finished: true), 1)
        XCTAssertEqual(pdf.progress(at: last, finished: true), 1)
        XCTAssertEqual(pdf.clamp(Position(section: 100, sentence: -4)), last)
        XCTAssertEqual(epub.search("sentence", limit: 2).count, 2)
        XCTAssertEqual(epub.search("Sentence", caseSensitive: true).count, 0)
    }

    func testWAVRoundTripStreamingWriterAndTruncation() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("chapter.wav")
        let wave = try PCM16Wave(sampleRate: 24000, samples: Data([0, 0, 1, 0, 2, 0]))
        let writer = try WaveFileWriter(url: url)
        try writer.append(wave)
        try writer.append(wave)
        XCTAssertThrowsError(try writer.append(PCM16Wave(sampleRate: 16000, samples: Data([1, 2]))))
        try writer.finish()
        let exported = try PCM16Wave(data: Data(contentsOf: url))
        XCTAssertEqual(exported.samples, wave.samples + wave.samples)
        XCTAssertEqual(exported.sampleRate, 24000)
        XCTAssertThrowsError(try PCM16Wave(data: Data(wave.data.dropLast())))
        XCTAssertThrowsError(try PCM16Wave(data: Data("not audio".utf8)))
    }

    func testServerAddressNormalizesButRejectsCredentialsAndQuery() throws {
        XCTAssertEqual(try SpeechClient.normalize("homelab.tailnet.ts.net/"), "https://homelab.tailnet.ts.net")
        XCTAssertEqual(try SpeechClient.normalize("100.64.17.41:8765"), "http://100.64.17.41:8765")
        XCTAssertEqual(try SpeechClient.normalize("https://home.example.test/phonon/"), "https://home.example.test/phonon")
        XCTAssertThrowsError(try SpeechClient.normalize("https://name:password@home.example.test"))
        XCTAssertThrowsError(try SpeechClient.normalize("https://home.example.test?token=value"))
        XCTAssertThrowsError(try SpeechClient.normalize("file:///tmp"))
    }

    private func directory() throws -> URL {
        let result = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        return result
    }

    private func add(_ path: String, _ value: String, to archive: Archive) throws {
        let bytes = Data(value.utf8)
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) { offset, count in
            bytes.subdata(in: Int(offset)..<(Int(offset) + count))
        }
    }
}
