import Foundation
import ReaderCore

/// Thread-safe registry for active task cancellation, enabling `@MainActor` models to cancel
/// background tasks safely from `nonisolated deinit` under Swift 6 strict concurrency without
/// introducing retain cycles.
final class CancellationRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [String: Task<Void, Never>] = [:]

    init() {}

    func set(_ task: Task<Void, Never>?, forKey key: String) {
        let previous: Task<Void, Never>?
        lock.lock()
        previous = tasks[key]
        if let task {
            tasks[key] = task
        } else {
            tasks.removeValue(forKey: key)
        }
        lock.unlock()
        previous?.cancel()
    }

    func task(forKey key: String) -> Task<Void, Never>? {
        lock.lock()
        let task = tasks[key]
        lock.unlock()
        return task
    }

    func clear(forKey key: String, ifMatching expected: Task<Void, Never>? = nil) {
        lock.lock()
        if let expected {
            if tasks[key] == expected {
                tasks.removeValue(forKey: key)
            }
        } else {
            tasks.removeValue(forKey: key)
        }
        lock.unlock()
    }

    func cancel(forKey key: String) {
        let previous: Task<Void, Never>?
        lock.lock()
        previous = tasks.removeValue(forKey: key)
        lock.unlock()
        previous?.cancel()
    }

    func cancelAll() {
        let allTasks: [Task<Void, Never>]
        lock.lock()
        allTasks = Array(tasks.values)
        tasks.removeAll()
        lock.unlock()
        for task in allTasks {
            task.cancel()
        }
    }
}

extension PreferencesPatch {
    /// Merges a newer patch onto `self`, preferring non-nil fields from `newer`.
    func merging(_ newer: PreferencesPatch) -> PreferencesPatch {
        PreferencesPatch(
            theme: newer.theme ?? theme,
            fontSize: newer.fontSize ?? fontSize,
            voice: newer.voice ?? voice,
            speed: newer.speed ?? speed,
            volume: newer.volume ?? volume,
            autoAdvanceSections: newer.autoAdvanceSections ?? autoAdvanceSections,
            autoOCRScannedPDF: newer.autoOCRScannedPDF ?? autoOCRScannedPDF,
            pdfViewMode: newer.pdfViewMode ?? pdfViewMode,
            speechModelVoice: newer.speechModelVoice ?? speechModelVoice
        )
    }
}

enum ErrorNormalizer {
    static func normalize(
        _ error: any Error,
        operation: WorkerOperation? = nil,
        fallback: ((String) -> ReaderError)? = nil
    ) -> ReaderError {
        if error is CancellationError {
            return .cancelled
        }
        if let readerError = error as? ReaderError {
            return readerError
        }
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fallback {
            return fallback(message)
        }
        return .workerFailure(operation: operation, message: message)
    }
}

enum BookmarkLabelFormatter {
    static let maxPreviewLength = 52

    static func makeLabel(sectionTitle: String, chunkText: String?) -> String {
        let baseTitle = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = baseTitle.isEmpty ? "Passage" : baseTitle
        guard let chunkText, !chunkText.isEmpty else {
            return resolvedTitle
        }
        let preview = String(chunkText.prefix(maxPreviewLength))
        return "\(resolvedTitle) — \(preview)"
    }
}

enum SupportedDocumentPath {
    static func isSupportedFileURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ext == DocumentFormat.epub.rawValue || ext == DocumentFormat.pdf.rawValue
    }

    static func displayFileName(forPath path: String) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? path : name
    }
}
