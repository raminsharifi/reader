import Foundation
import PDFKit
import ReaderCore
import UIKit
import Vision
import os

enum Documents {
    struct Opened: Sendable {
        let book: Book
        let cover: Data?
    }

    static func open(_ item: LibraryBook, disk: LibraryDisk) throws -> Opened {
        switch item.format {
        case .epub:
            let publication = try EPUB.open(disk.source(item), into: disk.epubRoot(item), fallbackTitle: item.title)
            let cover = publication.cover.flatMap { url -> Data? in
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size < 16 * 1_048_576 else { return nil }
                return try? Data(contentsOf: url)
            }
            return Opened(book: publication.book, cover: cover)
        case .pdf:
            guard let pdf = PDFDocument(url: disk.source(item)), !pdf.isLocked, pdf.pageCount > 0 else {
                throw ReaderFailure.message("This PDF is locked, damaged, or has no pages.")
            }
            let title = (pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? item.title
            let author = pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? ""
            let sections = try (0..<pdf.pageCount).map { index in
                try Task.checkCancellation()
                return autoreleasepool {
                    let page = pdf.page(at: index)
                    let text = item.recognizedPages[index] ?? page?.string ?? ""
                    // A PDF often wraps each physical line. Combine lines within logical paragraph breaks.
                    let joined = text.components(separatedBy: "\n\n").map {
                        $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    }.joined(separator: "\n")
                    return BookSection(title: "Page \(index + 1)", text: joined)
                }
            }
            var contents: [ContentsEntry] = []
            func outline(_ node: PDFOutline, depth: Int) {
                guard depth < 32 else { return }
                for index in 0..<node.numberOfChildren {
                    guard let child = node.child(at: index) else { continue }
                    let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                    if let label = child.label, let page = destination?.page {
                        let index = pdf.index(for: page)
                        if sections.indices.contains(index) {
                            contents.append(ContentsEntry(title: label, position: Position(section: index), depth: depth))
                        }
                    }
                    outline(child, depth: depth + 1)
                }
            }
            if let root = pdf.outlineRoot { outline(root, depth: 0) }
            let cover = pdf.page(at: 0)?.thumbnail(of: CGSize(width: 310, height: 440), for: .cropBox).jpegData(compressionQuality: 0.85)
            return Opened(book: Book(title: title, author: author, format: .pdf, sections: sections, contents: contents), cover: cover)
        case .text:
            let data = try Data(contentsOf: disk.source(item))
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReaderFailure.message("This text file has no readable text.")
            }
            let paragraph = text.split(whereSeparator: \.isNewline)
            let sections = stride(from: 0, to: paragraph.count, by: 80).map { index in
                BookSection(title: index == 0 ? item.title : "Part \(index / 80 + 1)",
                        text: paragraph[index..<min(index + 80, paragraph.count)].joined(separator: "\n"))
            }
            return Opened(book: Book(title: item.title, format: .text, sections: sections), cover: nil)
        }
    }

    static func recognizePDF(at url: URL, page index: Int) throws -> String {
        guard let pdf = PDFDocument(url: url), let page = pdf.page(at: index) else {
            throw ReaderFailure.message("Could not open the PDF page.")
        }
        try Task.checkCancellation()
        let trace = OSSignpostID(log: speechLog)
        os_signpost(.begin, log: speechLog, name: "Vision OCR", signpostID: trace)
        defer { os_signpost(.end, log: speechLog, name: "Vision OCR", signpostID: trace) }
        // Render in pixels. PDFPage.thumbnail takes points, so a Retina
        // display can multiply the backing raster and Vision input size.
        guard let reference = page.pageRef else { throw ReaderFailure.message("Could not render this page.") }
        let bounds = reference.getBoxRect(.cropBox)
        let rotated = reference.rotationAngle % 180 != 0
        let width = rotated ? bounds.height : bounds.width
        let height = rotated ? bounds.width : bounds.height
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            throw ReaderFailure.message("The PDF page is empty.")
        }
        let scale = min(2500 / max(width, height), 5)
        let size = CGRect(x: 0, y: 0, width: ceil(width * scale), height: ceil(height * scale))
        guard let bitmap = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ReaderFailure.message("Could not allocate a PDF page for OCR.")
        }
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(size)
        bitmap.concatenate(reference.getDrawingTransform(.cropBox, rect: size, rotate: 0, preserveAspectRatio: true))
        bitmap.drawPDFPage(reference)
        try Task.checkCancellation()
        guard let image = bitmap.makeImage() else { throw ReaderFailure.message("Could not render this page.") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.preferBackgroundProcessing = ProcessInfo.processInfo.thermalState == .serious ||
            ProcessInfo.processInfo.isLowPowerModeEnabled
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        guard !lines.isEmpty else { throw ReaderFailure.message("OCR could not find any text on this page.") }
        return lines.joined(separator: " ")
    }
}
