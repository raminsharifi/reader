import Foundation
import SwiftSoup
import ZIPFoundation

public enum EPUB {
    public struct Publication: Sendable {
        public let book: Book
        public let cover: URL?
    }

    public static func open(_ source: URL, into root: URL, fallbackTitle: String) throws -> Publication {
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) {
            let staging = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            try extract(source, into: staging)
            try fm.moveItem(at: staging, to: root)
        }
        let container = try XML.read(root.appendingPathComponent("META-INF/container.xml"))
        guard let path = container.first("rootfile")?.attributes["full-path"],
              let opf = resource(path, relativeTo: "")?.path else {
            throw ReaderFailure.message("This EPUB has no package document.")
        }
        let package = try XML.read(root.appendingPathComponent(opf))
        let manifest = package.first("manifest")?.children.filter { $0.name == "item" } ?? []
        var items: [String: XML.Node] = [:]
        for item in manifest { if let id = item.attributes["id"] { items[id] = item } }
        let spine = package.first("spine")
        let title = package.first("title")?.plain.nonempty ?? fallbackTitle
        let author = package.first("creator")?.plain ?? ""
        let nav = manifest.first { $0.properties.contains("nav") }
        let ncx = spine?.attributes["toc"].flatMap { items[$0] }
            ?? manifest.first { $0.attributes["media-type"] == "application/x-dtbncx+xml" }
        let links = readContents(nav: nav, ncx: ncx, opf: opf, root: root)
        let readingOrder = spine?.children.compactMap { entry in entry.attributes["idref"].flatMap { items[$0] } } ?? []
        var sections: [BookSection] = []
        var positions: [String: Int] = [:]
        for item in readingOrder {
            try Task.checkCancellation()
            guard let href = item.attributes["href"], let path = resource(href, relativeTo: opf)?.path else { continue }
            let chapter = try XML.readMarkup(root.appendingPathComponent(path))
            let heading = ["h1", "h2", "h3"].compactMap { chapter.first($0)?.plain.nonempty }.first
            let namedLink = links.first { $0.path == path && $0.fragment == nil }
            let name = namedLink?.label ?? heading ?? chapter.first("title")?.plain.nonempty ?? "Chapter \(sections.count + 1)"
            if positions[path] == nil { positions[path] = sections.count }
            sections.append(BookSection(title: name, structured: blocks(in: chapter.first("body") ?? chapter), source: path))
        }
        guard !sections.isEmpty else { throw ReaderFailure.message("This EPUB has no readable chapters.") }
        let contents = links.compactMap { link -> ContentsEntry? in
            guard let section = positions[link.path] else { return nil }
            let sentence = link.fragment.flatMap { sections[section].anchors[$0] } ?? 0
            return ContentsEntry(title: link.label, position: Position(section: section, sentence: sentence),
                                 depth: link.depth, fragment: link.fragment)
        }
        let coverID = package.firstAll("meta").first { $0.attributes["name"] == "cover" }?.attributes["content"]
        let coverItem = manifest.first { $0.properties.contains("cover-image") } ?? coverID.flatMap { items[$0] }
        let cover = coverItem?.attributes["href"].flatMap { resource($0, relativeTo: opf) }
            .map { root.appendingPathComponent($0.path) }
        return Publication(book: Book(title: title, author: author, format: .epub, sections: sections, contents: contents),
                           cover: cover)
    }

    private static func extract(_ source: URL, into root: URL) throws {
        let archive = try Archive(url: source, accessMode: .read)
        var total: UInt64 = 0
        var seen = Set<String>()
        for (index, entry) in archive.enumerated() {
            try Task.checkCancellation()
            guard index < 20_000, entry.uncompressedSize <= 128 * 1_048_576,
                  total <= 512 * 1_048_576 - entry.uncompressedSize else {
                throw ReaderFailure.message("The EPUB expands beyond the supported size.")
            }
            total += entry.uncompressedSize
            guard entry.type == .file else { continue }
            let path = entry.path
            guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
                  path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  seen.insert(path).inserted else {
                throw ReaderFailure.message("The EPUB contains an invalid resource path.")
            }
            let destination = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let crc = try archive.extract(entry, to: destination)
            guard crc == entry.checksum else { throw ReaderFailure.message("An EPUB resource failed its integrity check.") }
        }
    }

    public static func resource(_ reference: String, relativeTo base: String) -> (path: String, fragment: String?)? {
        let parts = reference.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let escaped = parts.first, let path = String(escaped).removingPercentEncoding,
              !path.hasPrefix("/"), !path.contains(":"), !path.contains("\\"), !path.contains("\0") else { return nil }
        var components = path.isEmpty ? base.split(separator: "/") : Array(base.split(separator: "/").dropLast())
        if !path.isEmpty {
            for part in path.split(separator: "/") {
                switch part {
                case ".": continue
                case "..":
                    guard !components.isEmpty else { return nil }
                    components.removeLast()
                default: components.append(part)
                }
            }
        }
        guard !components.isEmpty else { return nil }
        return (components.joined(separator: "/"), parts.count == 2 ? String(parts[1]).removingPercentEncoding : nil)
    }

    private struct Link {
        var label: String
        var path: String
        var fragment: String?
        var depth: Int
    }

    private static func readContents(nav: XML.Node?, ncx: XML.Node?, opf: String, root: URL) -> [Link] {
        func load(_ item: XML.Node?) -> (XML.Node, String)? {
            guard let href = item?.attributes["href"], let path = resource(href, relativeTo: opf)?.path,
                  let xml = try? (item?.properties.contains("nav") == true
                                  ? XML.readMarkup(root.appendingPathComponent(path))
                                  : XML.read(root.appendingPathComponent(path))) else { return nil }
            return (xml, path)
        }
        func link(_ href: String?, _ label: String?, _ base: String, _ depth: Int) -> Link? {
            guard let href, let label = label?.nonempty, let target = resource(href, relativeTo: base) else { return nil }
            return Link(label: label, path: target.path, fragment: target.fragment, depth: depth)
        }
        if let (xml, base) = load(nav),
           let toc = xml.firstAll("nav").first(where: { ($0.attributes["epub:type"] ?? "").split(separator: " ").contains("toc") })
                ?? xml.first("nav") {
            func flatten(_ node: XML.Node, depth: Int) -> [Link] {
                node.children.flatMap { child -> [Link] in
                    if child.name == "li" {
                        let anchor = child.children.first { $0.name == "a" }
                        let current = link(anchor?.attributes["href"], anchor?.plain, base, depth).map { [$0] } ?? []
                        return current + flatten(child, depth: depth + 1)
                    }
                    return flatten(child, depth: depth)
                }
            }
            let result = flatten(toc, depth: 0)
            if !result.isEmpty { return result }
        }
        if let (xml, base) = load(ncx), let toc = xml.first("navmap") {
            func flatten(_ node: XML.Node, depth: Int) -> [Link] {
                node.children.filter { $0.name == "navpoint" }.flatMap { point in
                    let label = point.children.first { $0.name == "navlabel" }?.plain
                    let source = point.children.first { $0.name == "content" }?.attributes["src"]
                    return (link(source, label, base, depth).map { [$0] } ?? []) + flatten(point, depth: depth + 1)
                }
            }
            return flatten(toc, depth: 0)
        }
        return []
    }

    private static func blocks(in body: XML.Node) -> [(String, [String], BookSection.Style)] {
        let boundaries: Set<String> = ["address", "article", "aside", "blockquote", "div", "figcaption", "figure",
                                       "h1", "h2", "h3", "h4", "h5", "h6", "li", "p", "pre", "section", "td"]
        var result: [(String, [String], BookSection.Style)] = []
        var style = BookSection.Style.body
        var buffer = ""
        var anchors: [String] = []
        func flush() {
            if buffer.nonempty != nil {
                result.append((buffer, anchors, style))
                anchors.removeAll()
            }
            buffer = ""
        }
        func walk(_ node: XML.Node) {
            guard !["script", "style", "svg", "noscript"].contains(node.name) else { return }
            let boundary = boundaries.contains(node.name)
            let previous = style
            if boundary {
                flush()
                switch node.name {
                case "h1", "h2", "h3", "h4", "h5", "h6": style = .heading
                case "li": style = .listItem
                case "blockquote": style = .quotation
                case "figcaption": style = .caption
                case "pre": style = .code
                default: break
                }
            }
            if let id = node.attributes["id"] ?? node.attributes["name"] { anchors.append(id) }
            if node.name == "br" { flush() }
            if node.name == "img", let alt = node.attributes["alt"]?.nonempty { buffer += " \(alt) " }
            for piece in node.parts {
                switch piece {
                case .text(let text): buffer += text
                case .element(let child): walk(child)
                }
            }
            if boundary { flush(); style = previous }
        }
        walk(body)
        flush()
        if !anchors.isEmpty { result.append(("", anchors, style)) }
        return result
    }
}

private extension String {
    var nonempty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private final class XML: NSObject, XMLParserDelegate {
    final class Node {
        enum Part { case text(String), element(Node) }
        let name: String
        let attributes: [String: String]
        var parts: [Part] = []
        var children: [Node] {
            parts.compactMap { if case .element(let node) = $0 { return node }; return nil }
        }
        var properties: [Substring] { (attributes["properties"] ?? "").split(whereSeparator: \.isWhitespace) }
        private var text: String {
            parts.map {
                switch $0 { case .text(let text): return text; case .element(let node): return node.text }
            }.joined()
        }
        var plain: String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

        init(_ name: String, _ attributes: [String: String]) {
            self.name = String(name.split(separator: ":").last ?? "").lowercased()
            self.attributes = attributes
        }
        func first(_ name: String) -> Node? {
            if self.name == name { return self }
            for child in children { if let match = child.first(name) { return match } }
            return nil
        }
        func firstAll(_ name: String) -> [Node] {
            (self.name == name ? [self] : []) + children.flatMap { $0.firstAll(name) }
        }
    }

    private let root = Node("root", [:])
    private var stack: [Node] = []

    static func readMarkup(_ url: URL) throws -> Node {
        let bytes = try boundedBytes(url)
        if let xml = try? parseXML(bytes, url: url) { return xml }
        let document = try SwiftSoup.parseHTML(bytes)
        let result = Node("root", [:])
        try appendHTML(document, to: result, depth: 0)
        return result
    }

    private static func appendHTML(_ source: SwiftSoup.Node, to parent: Node, depth: Int) throws {
        guard depth < 128 else { throw ReaderFailure.message("An EPUB chapter has too many nested elements.") }
        for child in source.getChildNodes() {
            if let text = child as? TextNode {
                parent.parts.append(.text(text.getWholeText()))
            } else if let element = child as? Element {
                var attributes: [String: String] = [:]
                for attribute in element.getAttributes()?.asList() ?? [] {
                    attributes[attribute.getKey()] = attribute.getValue()
                }
                let node = Node(element.tagName(), attributes)
                try appendHTML(element, to: node, depth: depth + 1)
                parent.parts.append(.element(node))
            }
        }
    }

    static func read(_ url: URL) throws -> Node {
        try parseXML(boundedBytes(url), url: url)
    }

    private static func boundedBytes(_ url: URL) throws -> Data {
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard bytes.count <= 16 * 1_048_576 else { throw ReaderFailure.message("An EPUB chapter is too large.") }
        return bytes
    }

    private static func parseXML(_ bytes: Data, url: URL) throws -> Node {
        let parser = XMLParser(data: bytes)
        parser.externalEntityResolvingPolicy = .never
        let handler = XML()
        handler.stack.append(handler.root)
        parser.delegate = handler
        guard parser.parse(), handler.stack.count == 1, !handler.root.children.isEmpty else {
            throw ReaderFailure.message("Could not read EPUB resource \(url.lastPathComponent).")
        }
        return handler.root
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard stack.count < 128 else { parser.abortParsing(); return }
        let node = Node(name, attributes)
        stack.last?.parts.append(.element(node))
        stack.append(node)
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if stack.count > 1 { stack.removeLast() }
    }
    func parser(_ parser: XMLParser, foundCharacters text: String) { stack.last?.parts.append(.text(text)) }
    func parser(_ parser: XMLParser, foundCDATA bytes: Data) {
        if let text = String(data: bytes, encoding: .utf8) { stack.last?.parts.append(.text(text)) }
    }
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }
}
