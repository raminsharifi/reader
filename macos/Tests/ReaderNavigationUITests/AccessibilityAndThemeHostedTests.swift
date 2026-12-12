import AppKit
import Foundation
import ReaderCore
import ReaderDesign
import ReaderNavigationUI
import SwiftUI
import Testing

@Suite("ReaderNavigationUI Themes, Dynamic Type, Reduced Motion & Accessibility", .serialized)
@MainActor
struct AccessibilityAndThemeHostedTests {
    @Test("Sidebar and Sentence Queue render cleanly across all themes, contrast modes, reduced motion, and Dynamic Type")
    func themesContrastReducedMotionAndDynamicTypeMatrix() throws {
        let doc = OpenedDocument(
            id: DocumentID(rawValue: 42),
            path: "/books/accessibility.pdf",
            title: "Accessible Monograph",
            author: "Grace Hopper",
            format: .pdf,
            sections: [
                DocumentSection(
                    index: 0,
                    title: "Page 1",
                    chunks: [
                        SpeechChunk(index: 0, text: "First accessible sentence."),
                        SpeechChunk(index: 1, text: "Second OCR sentence.", isOCR: true),
                    ]
                ),
            ],
            toc: [
                TOCEntry(title: "Introduction", sectionIndex: 0, children: [
                    TOCEntry(title: "Overview", sectionIndex: 0),
                ]),
            ],
            entry: LibraryEntry(
                filePath: "/books/accessibility.pdf",
                title: "Accessible Monograph",
                author: "Grace Hopper",
                format: .pdf,
                totalSections: 1,
                bookmarks: [
                    BookmarkEntry(sectionIndex: 0, chunkIndex: 1, label: "Important Note"),
                ]
            )
        )

        let sidebarPresentation = DocumentNavigationPresentation(
            document: doc,
            position: ReadingPosition(sectionIndex: 0, chunkIndex: 1),
            search: .loaded(
                query: "sentence",
                hits: [
                    SearchHit(
                        sectionIndex: 0,
                        sectionTitle: "Page 1",
                        chunkIndex: 0,
                        snippet: "First accessible sentence."
                    ),
                ]
            )
        )
        let queuePresentation = SentenceQueuePresentation.section(
            documentID: doc.id,
            section: doc.sections[0],
            format: .pdf,
            activeChunkIndex: 1,
            playbackState: .buffering
        )

        let accessibilityConfigs: [ReaderAccessibilityPreferences] = [
            .standard,
            ReaderAccessibilityPreferences(
                contrast: .increased,
                reduceMotion: true,
                differentiateWithoutColor: true,
                dynamicTypeSize: .accessibility3,
                legibilityWeight: .bold
            ),
        ]

        for theme in ReaderTheme.allCases {
            for accessibility in accessibilityConfigs {
                let style = ReaderThemeStyle(theme: theme, fontSize: 18, accessibility: accessibility)

                for tab in ReaderSidebarTab.allCases {
                    let sidebar = DocumentNavigationSidebarView(
                        presentation: sidebarPresentation,
                        selectedTab: .constant(tab),
                        searchQuery: .constant("sentence"),
                        actions: .none
                    )
                    .readerThemeStyle(style)

                    let (sidebarWindow, sidebarHost) = HostedTestHelpers.makeHostedWindow(
                        rootView: sidebar,
                        size: NSSize(width: 280, height: 520)
                    )
                    defer { HostedTestHelpers.closeWindow(sidebarWindow) }
                    #expect(sidebarHost.fittingSize.width >= 254)
                    #expect(
                        HostedTestHelpers.findElement(
                            in: sidebarHost,
                            identifier: ReaderNavigationAccessibilityID.sidebar
                        ) != nil
                    )
                    #expect(
                        HostedTestHelpers.findElement(
                            in: sidebarHost,
                            identifier: ReaderNavigationAccessibilityID.metadataCard
                        ) != nil
                    )
                }

                let queue = SentenceQueuePanelView(
                    presentation: queuePresentation,
                    actions: .none
                )
                .readerThemeStyle(style)

                let (queueWindow, queueHost) = HostedTestHelpers.makeHostedWindow(
                    rootView: queue,
                    size: NSSize(width: 250, height: 420)
                )
                defer { HostedTestHelpers.closeWindow(queueWindow) }
                #expect(queueHost.fittingSize.width >= 210)
                let activeID = SentenceQueueItemID.sectionChunk(documentID: doc.id, sectionIndex: 0, chunkIndex: 1)
                let activeRow = try #require(
                    HostedTestHelpers.findElement(
                        in: queueHost,
                        identifier: ReaderNavigationAccessibilityID.queueRow(activeID)
                    )
                )
                let label = HostedTestHelpers.accessibilityLabel(of: activeRow) ?? ""
                #expect(label.contains("Generating narration"))
                #expect(label.contains("OCR recognized"))
                #expect(HostedTestHelpers.isAccessibilitySelected(activeRow))
            }
        }
    }
}
