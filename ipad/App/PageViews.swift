import PDFKit
import PencilKit
import ReaderCore
import SwiftUI
import WebKit

struct PDFPagePane: UIViewRepresentable {
    let url: URL
    let index: Int
    let annotations: [Annotation]
    let section: BookSection?
    let sentence: Int
    let onPage: (Int) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.displayBox = .cropBox
        view.autoScales = true
        view.backgroundColor = UIColor(palette.background)
        view.pageOverlayViewProvider = context.coordinator
        context.coordinator.observation = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged, object: view, queue: .main
        ) { [weak view, weak coordinator = context.coordinator] _ in
            guard let view, let coordinator, !coordinator.updating, let page = view.currentPage,
                  let index = view.document?.index(for: page) else { return }
            coordinator.callback(index)
        }
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        let coordinator = context.coordinator
        coordinator.callback = onPage
        coordinator.setAnnotations(annotations)
        coordinator.updating = true
        defer { coordinator.updating = false }
        if coordinator.url != url {
            coordinator.url = url
            view.document = PDFDocument(url: url)
        }
        view.backgroundColor = UIColor(palette.background)
        guard let page = view.document?.page(at: index) else { return }
        if page !== view.currentPage {
            if !reduceMotion, let current = view.currentPage, let document = view.document {
                let turn = CATransition()
                turn.duration = 0.23
                turn.type = .push
                turn.subtype = index > document.index(for: current) ? .fromRight : .fromLeft
                view.layer.add(turn, forKey: "page")
            }
            view.go(to: page)
        }
        coordinator.highlight(in: view, page: page, section: section, sentence: sentence,
                              color: UIColor(palette.highlight).withAlphaComponent(0.42))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, PDFPageOverlayViewProvider {
        var observation: NSObjectProtocol?
        var url: URL?
        var callback: (Int) -> Void = { _ in }
        var updating = false
        private var drawings: [Int: Data] = [:]
        private var visible: [PDFPage: UIImageView] = [:]

        private weak var highlightedPage: PDFPage?
        private var ranges: [NSRange] = []
        private var activeSentence: Int?
        private var tint: UIColor?

        func highlight(in view: PDFView, page: PDFPage, section: BookSection?, sentence: Int, color: UIColor) {
            if page !== highlightedPage {
                highlightedPage = page
                ranges = section?.sourceRanges(in: page.string ?? "") ?? []
                activeSentence = nil
            }
            let target = section == nil ? nil : sentence
            guard target != activeSentence || color != tint || target == nil else { return }
            activeSentence = target
            tint = color
            guard let target, ranges.indices.contains(target),
                  let selection = page.selection(for: ranges[target]) else {
                view.highlightedSelections = nil
                return
            }
            selection.color = color
            view.highlightedSelections = [selection]
        }

        func setAnnotations(_ annotations: [Annotation]) {
            let replacements = annotations.reduce(into: [Int: Data]()) { result, annotation in
                result[annotation.position.section] = annotation.drawing
            }
            guard replacements != drawings else { return }
            drawings = replacements
            for (page, view) in visible { view.image = image(on: page) }
        }

        func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            let overlay = UIImageView(image: image(on: page))
            overlay.contentMode = .scaleToFill
            overlay.isUserInteractionEnabled = false
            visible[page] = overlay
            return overlay
        }

        func pdfView(_ view: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
            visible.removeValue(forKey: page)
        }

        private func image(on page: PDFPage) -> UIImage? {
            guard let index = page.document?.index(for: page), let bytes = drawings[index],
                  let drawing = try? PKDrawing(data: bytes) else { return nil }
            let bounds = page.bounds(for: .cropBox)
            guard bounds.width > 0, bounds.height > 0 else { return nil }
            let frame = CGRect(x: 0, y: 0, width: 1000, height: 1000 * bounds.height / bounds.width)
            return drawing.image(from: frame, scale: 1)
        }

        deinit { if let observation { NotificationCenter.default.removeObserver(observation) } }
    }
}

struct EPUBPagePane: UIViewRepresentable {
    let root: URL
    let source: String
    let fragment: String?
    let jump: (String, String?) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .systemBackground
        let coordinator = context.coordinator
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "PhononOfflineEPUB", encodedContentRuleList: """
            [{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},
             {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},
             {"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}}]
            """
        ) { [weak view, weak coordinator] rules, _ in
            guard let view, let coordinator, let rules else { return }
            view.configuration.userContentController.add(rules)
            coordinator.ready = true
            coordinator.load(view)
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.root = root
        coordinator.source = source
        coordinator.fragment = fragment
        coordinator.jump = jump
        coordinator.load(view)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var root: URL?
        var source = ""
        var fragment: String?
        var jump: (String, String?) -> Void = { _, _ in }
        var ready = false
        private var loaded: URL?

        func load(_ view: WKWebView) {
            guard ready, let root,
                  var target = URLComponents(url: root.appendingPathComponent(source), resolvingAgainstBaseURL: false) else { return }
            target.fragment = fragment
            guard let url = target.url, loaded != url else { return }
            loaded = url
            view.loadFileURL(url, allowingReadAccessTo: root)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = action.request.url, let root else { decisionHandler(.cancel); return }
            let prefix = root.standardizedFileURL.path + "/"
            if target.isFileURL, target.standardizedFileURL.path.hasPrefix(prefix) {
                if action.navigationType == .linkActivated {
                    let relative = String(target.standardizedFileURL.path.dropFirst(prefix.count))
                    if relative == source && target.fragment != nil {
                        decisionHandler(.allow)
                    } else {
                        decisionHandler(.cancel)
                        jump(relative, target.fragment)
                    }
                } else {
                    decisionHandler(.allow)
                }
            } else {
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated, ["http", "https"].contains(target.scheme ?? "") {
                    UIApplication.shared.open(target)
                }
            }
        }
    }
}

struct InkEditor: View {
    let model: ReaderModel
    let source: URL
    let page: Int
    @State private var image: UIImage?
    @State private var drawing = PKDrawing()
    @State private var finger = false
    @State private var color = Color(red: 0.58, green: 0.21, blue: 0.15)
    @State private var erasing = false
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    private var original: Annotation? {
        model.item?.annotations.first { $0.kind == .ink && $0.position.section == page }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let image {
                    GeometryReader { proxy in
                        let ratio = image.size.width / image.size.height
                        let width = max(1, min(proxy.size.width, proxy.size.height * ratio))
                        ZStack {
                            Image(uiImage: image).resizable()
                            DrawingCanvas(drawing: $drawing, width: width, finger: finger, color: UIColor(color), erasing: erasing)
                        }
                        .frame(width: width, height: width / ratio)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .padding(12)
                    HStack {
                        ColorPicker("Ink color", selection: $color, supportsOpacity: false)
                        Toggle("Draw with finger", isOn: $finger)
                        Button(erasing ? "Pen" : "Eraser", systemImage: erasing ? "pencil.tip" : "eraser") { erasing.toggle() }
                        Button("Clear", systemImage: "trash") { drawing = PKDrawing() }
                    }
                    .font(.subheadline)
                    .padding()
                    .background(palette.surface)
                } else {
                    ContentUnavailableView("Page Preview Unavailable", systemImage: "doc")
                }
            }
            .background(palette.background)
            .navigationTitle("Mark Up Page \(page + 1)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if drawing.strokes.isEmpty {
                            if let original { model.removeAnnotation(original) }
                        } else {
                            var annotation = original ?? Annotation(kind: .ink, position: Position(section: page), quote: "Page \(page + 1)")
                            annotation.drawing = drawing.dataRepresentation()
                            model.saveAnnotation(annotation)
                        }
                        dismiss()
                    }
                }
            }
        }
        .task {
            if let data = original?.drawing, let saved = try? PKDrawing(data: data) { drawing = saved }
            image = await Task.detached(priority: .userInitiated) {
                PDFDocument(url: source)?.page(at: page)?.thumbnail(of: CGSize(width: 1400, height: 1800), for: .cropBox)
            }.value
        }
    }
}

private struct DrawingCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let width: CGFloat
    let finger: Bool
    let color: UIColor
    let erasing: Bool

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.scale = width / 1000
        coordinator.binding = $drawing
        canvas.tool = erasing ? PKEraserTool(.vector) : PKInkingTool(.pen, color: color, width: 4)
        canvas.drawingPolicy = finger ? .anyInput : .pencilOnly
        let displayed = drawing.transformed(using: CGAffineTransform(scaleX: coordinator.scale, y: coordinator.scale))
        // Keep PencilKit's live stroke untouched after echoing a delegate update.
        if coordinator.lastDrawing != drawing || coordinator.lastScale != coordinator.scale {
            coordinator.lastDrawing = drawing
            coordinator.lastScale = coordinator.scale
            coordinator.updating = true
            canvas.drawing = displayed
            coordinator.updating = false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var binding: Binding<PKDrawing>?
        var lastDrawing: PKDrawing?
        var scale: CGFloat = 1
        var lastScale: CGFloat = 0
        var updating = false

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !updating, scale > 0 else { return }
            let normalized = canvasView.drawing.transformed(using: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            lastDrawing = normalized
            binding?.wrappedValue = normalized
        }
    }
}
