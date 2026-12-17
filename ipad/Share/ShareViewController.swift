import UIKit
import UniformTypeIdentifiers

/// Only the extension inbox is shared. Books, annotations and speech settings
/// stay in the containing app's private container.
final class ShareViewController: UIViewController {
    private let status = UILabel()
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 250/255, green: 246/255, blue: 240/255, alpha: 1)
        status.text = "Saving to Phonon…"
        status.textColor = UIColor(red: 40/255, green: 35/255, blue: 33/255, alpha: 1)
        status.font = .preferredFont(forTextStyle: .headline)
        status.adjustsFontForContentSizeCategory = true
        status.numberOfLines = 0
        status.textAlignment = .center
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        NSLayoutConstraint.activate([
            status.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let context = extensionContext else { return }
        started = true
        Task {
            do {
                var passages: [String] = []
                for item in context.inputItems.compactMap({ $0 as? NSExtensionItem }) {
                    let sources = (item.attachments ?? []).filter { $0.canLoadObject(ofClass: NSString.self) }
                    if sources.isEmpty, let text = item.attributedContentText?.string {
                        passages.append(text)
                    }
                    for source in sources {
                        let text: String = try await withCheckedThrowingContinuation { continuation in
                            source.loadObject(ofClass: NSString.self) { value, error in
                                if let value = value as? String { continuation.resume(returning: value) }
                                else { continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile)) }
                            }
                        }
                        passages.append(text)
                    }
                }
                let text = passages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, let group = FileManager.default.containerURL(
                    forSecurityApplicationGroupIdentifier: "group.com.phonon.reader.ipad"
                ) else { throw CocoaError(.fileWriteUnknown) }
                let file = group.appendingPathComponent(UUID().uuidString + ".txt")
                try await Task.detached {
                    try Data(text.utf8).write(to: file, options: [.atomic, .completeFileProtection])
                }.value
                context.completeRequest(returningItems: nil)
            } catch {
                context.cancelRequest(withError: error)
            }
        }
    }
}
