import Foundation
import ReaderCore
import ReaderState
import Testing

@Suite("Document Switching, Single Active Worker & Mutating Operations Reconciliation")
@MainActor
struct DocumentSwitchingAndReconciliationTests {
    @Test("Resumes saved position with highlight when chunk > 0 and preserves old document on failed open")
    func resumeAndPreserveOldOnFailedOpen() async {
        let savedEntry = TestFixtures.makeEntry(
            path: "/books/alpha.epub",
            title: "Alpha",
            section: 1,
            chunk: 1,
            totalSections: 2,
            bookmarks: [BookmarkEntry(sectionIndex: 0, chunkIndex: 1, label: "Chapter 1 — Second")]
        )
        let alphaSections = [
            TestFixtures.makeSection(index: 0, title: "Chapter 1", texts: ["One.", "Two."]),
            TestFixtures.makeSection(index: 1, title: "Chapter 2", texts: ["Three.", "Four."]),
        ]

        let backend = MockBackendService(initResult: InitResult(recent: [savedEntry]))
        await backend.setOpenHandler { request in
            if request.path == "/books/broken.epub" {
                throw ReaderError.workerFailure(operation: .open, message: "Corrupt EPUB archive.")
            }
            return TestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Alpha",
                sections: alphaSections,
                entry: savedEntry,
                recent: [savedEntry]
            )
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()

        // Resume via featured welcome entry
        await app.resumeFeaturedDocument()
        #expect(app.document.activeDocument?.id == 1)
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 1))
        #expect(app.document.highlightedChunkIndex == 1)
        #expect(app.library.bookmarks.count == 1)

        // Populate search hits before failed open to verify they are preserved too
        await backend.setSearchHandler { _ in
            SearchDocumentResult(hits: [
                SearchHit(sectionIndex: 0, sectionTitle: "Chapter 1", chunkIndex: 0, snippet: "One."),
            ])
        }
        await app.search(query: "One")
        #expect(app.search.hits.count == 1)

        // Attempt to open a failing document
        await app.openDocument(path: "/books/broken.epub")

        #expect(app.document.openError == .workerFailure(operation: .open, message: "Corrupt EPUB archive."))
        #expect(app.lastError == .workerFailure(operation: .open, message: "Corrupt EPUB archive."))
        // Old document and all its state are preserved intact!
        #expect(app.document.activeDocument?.path == "/books/alpha.epub")
        #expect(app.document.activeDocument?.id == 1)
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 1))
        #expect(app.library.bookmarks.count == 1)
        #expect(app.search.hits.count == 1)

        // Subsequent document-scoped operations still use preserved DocumentID = 1.
        await app.addBookmark()
        let bookmarkReqs = await backend.addBookmarkRequests
        #expect(bookmarkReqs.last?.document == 1)

        await app.shutdown()
    }

    @Test("Rejects empty paths and unsupported URLs without calling worker")
    func validatesPathsAndURLs() async {
        let backend = MockBackendService()
        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()

        await app.openDocument(path: "   ")
        #expect(app.document.openError == .invalidDocumentPath("   "))
        #expect(await backend.openRequests.isEmpty)

        await app.openDocument(url: URL(fileURLWithPath: "/books/notes.txt"))
        #expect(app.document.openError == .invalidDocumentPath("/books/notes.txt"))
        #expect(await backend.openRequests.isEmpty)
        #expect(!AppModel.isSupportedDocumentURL(URL(string: "https://example.com/a.pdf")!))
        #expect(AppModel.isSupportedDocumentURL(URL(fileURLWithPath: "/books/a.PDF")))
        #expect(AppModel.isSupportedDocumentURL(URL(fileURLWithPath: "/books/a.epub")))

        await app.shutdown()
    }

    @Test("Rapid switching coalesces intermediate opens and keeps single active worker document coherent on trailing failure")
    func rapidSwitchingCoalescingAndTrailingFailure() async {
        let gateB = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { request in
            switch request.path {
            case "/books/b.pdf":
                await gateB.enterAndWait()
                return TestFixtures.makeDocument(
                    id: request.document,
                    path: request.path,
                    title: "Book B",
                    format: .pdf,
                    sections: [TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["B page one."], pageNumber: 1)]
                )
            case "/books/d-fail.epub":
                throw ReaderError.workerFailure(operation: .open, message: "Missing file D.")
            default:
                return TestFixtures.makeDocument(
                    id: request.document,
                    path: request.path,
                    title: URL(fileURLWithPath: request.path).deletingPathExtension().lastPathComponent
                )
            }
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/a.epub")
        #expect(app.document.activeDocument?.id == 1)

        // Rapidly switch: B (blocks), then C (coalesced/skipped!), then D (fails after B succeeded on worker!)
        let openB = Task { await app.openDocument(path: "/books/b.pdf") }
        await gateB.waitUntilEntered()
        let openC = Task { await app.openDocument(path: "/books/c.epub") }
        await Task.yield()
        let openD = Task { await app.openDocument(path: "/books/d-fail.epub") }
        await Task.yield()

        await gateB.release()
        await openB.value
        await openC.value
        await openD.value

        // C was completely skipped (never sent to worker!).
        let openPaths = await backend.openRequests.map(\.path)
        #expect(openPaths == ["/books/a.epub", "/books/b.pdf", "/books/d-fail.epub"])

        // Because B succeeded on the worker before D failed, the worker's single active document is B (id=2).
        // AppModel reconciles to B and reports D's error, so subsequent operations match the worker!
        #expect(app.document.activeDocument?.path == "/books/b.pdf")
        #expect(app.document.activeDocument?.id == 2)
        #expect(app.document.openError == .workerFailure(operation: .open, message: "Missing file D."))

        // Verify worker agrees active document is id == 2 by running a document-scoped search!
        await app.search(query: "page")
        #expect(app.search.error == nil)
        #expect(await backend.searchRequests.last?.document == 2)

        // Also verify B's PDF render was activated once the rapid switch settled on B.
        let rendered = await waitUntil { app.pdf.renderedImageData == TestFixtures.samplePNG }
        #expect(rendered)

        await app.shutdown()
    }

    @Test("Rapid switch where first open fails and second succeeds clears stale error and opens second")
    func rapidSwitchFailureSupersededBySuccess() async {
        let gateBad = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { request in
            if request.path == "/books/bad.epub" {
                await gateBad.enterAndWait()
                throw ReaderError.workerFailure(operation: .open, message: "Bad file.")
            }
            return TestFixtures.makeDocument(id: request.document, path: request.path, title: "Good Book")
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/original.epub")

        let first = Task { await app.openDocument(path: "/books/bad.epub") }
        await gateBad.waitUntilEntered()
        let second = Task { await app.openDocument(path: "/books/good.epub") }
        await Task.yield()
        await gateBad.release()
        await first.value
        await second.value

        #expect(app.document.activeDocument?.path == "/books/good.epub")
        #expect(app.document.openError == nil)
        #expect(app.statusMessage == "Opened Good Book")

        await app.shutdown()
    }

    @Test("Position flushes before switching documents and bookmark/recent mutations reconcile cleanly under races")
    func mutatingOperationsReconciliation() async throws {
        let entryA = TestFixtures.makeEntry(path: "/books/a.epub", title: "Book A")
        let entryB = TestFixtures.makeEntry(path: "/books/b.epub", title: "Book B")
        let backend = MockBackendService(initResult: InitResult(recent: [entryA, entryB]))

        let openBGate = TestGate()
        let removeRecentAGate = TestGate()
        let bookmarkAGate = TestGate()

        await backend.setOpenHandler { request in
            if request.path == "/books/b.epub" {
                await openBGate.enterAndWait()
                return TestFixtures.makeDocument(
                    id: request.document,
                    path: "/books/b.epub",
                    title: "Book B",
                    entry: entryB,
                    recent: [entryB, entryA] // Stale snapshot that still includes A!
                )
            }
            return TestFixtures.makeDocument(
                id: request.document,
                path: "/books/a.epub",
                title: "Book A",
                entry: entryA,
                recent: [entryA, entryB]
            )
        }
        await backend.setRemoveRecentHandler { _ in
            await removeRecentAGate.enterAndWait()
            return RecentDocumentsResult(recent: [entryB])
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/a.epub")

        // Move position in A, then verify position is flushed BEFORE open(B) starts.
        await app.navigate(toSection: 1, chunk: 0, highlight: false)

        // Start a bookmark mutation on A that will complete AFTER we switch to B (stale callback test!).
        await backend.setAddBookmarkHandler { request in
            await bookmarkAGate.enterAndWait()
            return BookmarksResult(bookmarks: [
                BookmarkEntry(sectionIndex: request.section, chunkIndex: request.chunk, label: request.label),
            ])
        }
        let staleBookmarkTask = Task { await app.addBookmark() }
        await bookmarkAGate.waitUntilEntered()

        // Start open(B) and concurrently remove A from recents!
        let openBTask = Task { await app.openDocument(path: "/books/b.epub") }
        await openBGate.waitUntilEntered()
        let removeATask = Task { await app.removeRecent(path: "/books/a.epub") }
        await removeRecentAGate.waitUntilEntered()

        // Complete removeRecent(A) FIRST, then open(B) with stale recent list containing A!
        await removeRecentAGate.release()
        await removeATask.value
        await openBGate.release()
        await openBTask.value

        // Now resolve stale bookmark for A (id=1); must NOT pollute B (id=2)!
        await bookmarkAGate.release()
        await staleBookmarkTask.value

        #expect(app.document.activeDocument?.path == "/books/b.epub")
        #expect(app.library.bookmarks.isEmpty)
        // Reconciled recent list must contain B and MUST NOT resurrect deleted A!
        #expect(app.library.recent.map(\.filePath) == ["/books/b.epub"])

        // Verify A's position write occurred before open(B) in backend event log.
        let log = await backend.eventLog
        let posIndex = try #require(log.firstIndex(of: "position:/books/a.epub:1:0"))
        let openBIndex = try #require(log.firstIndex(where: { $0.hasPrefix("open:/books/b.epub") }))
        #expect(posIndex < openBIndex)

        // Verify add + remove bookmark on active B reconciles across document, library, and recent.
        await backend.setAddBookmarkHandler(nil)
        await app.addBookmark(atChunk: 0)
        #expect(app.library.bookmarks.count == 1)
        #expect(app.document.activeDocument?.entry.bookmarks.count == 1)
        #expect(app.library.recent.first?.bookmarks.count == 1)

        let bookmark = try #require(app.library.bookmarks.first)
        await app.removeBookmark(bookmark)
        #expect(app.library.bookmarks.isEmpty)
        #expect(app.document.activeDocument?.entry.bookmarks.isEmpty == true)
        #expect(app.library.recent.first?.bookmarks.isEmpty == true)

        await app.shutdown()
    }
}
