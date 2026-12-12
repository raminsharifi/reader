import AppKit
import Foundation
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import SwiftUI
import Testing

@Suite("ReaderLibraryUI Presentation, Formatting, Contrast & Identity")
struct LibraryPresentationTests {
    private static func makeSampleEntry(
        path: String = "/Users/reader/Books/pride_and_prejudice.epub",
        title: String = "Pride and Prejudice",
        author: String = "Jane Austen",
        format: DocumentFormat = .epub,
        lastSectionIndex: Int = 2,
        lastChunkIndex: Int = 7,
        totalSections: Int = 12,
        lastOpenedISO: String = "2026-12-12T10:00:00Z",
        bookmarks: [BookmarkEntry] = []
    ) -> LibraryEntry {
        LibraryEntry(
            filePath: path,
            title: title,
            author: author,
            format: format,
            lastSectionIndex: lastSectionIndex,
            lastChunkIndex: lastChunkIndex,
            totalSections: totalSections,
            lastOpenedISO: lastOpenedISO,
            bookmarks: bookmarks
        )
    }

    @Test("LibraryViewState deduplicates entries by filePath, splits featured vs remaining, and gates actions")
    func stateDeduplicationSplittingAndGating() {
        let first = Self.makeSampleEntry(path: "/books/one.epub", title: "Book One")
        let duplicateFirst = Self.makeSampleEntry(path: "/books/one.epub", title: "Book One Duplicate")
        let second = Self.makeSampleEntry(path: "/books/two.pdf", title: "Paper Two", format: .pdf)
        let third = Self.makeSampleEntry(path: "/books/three.epub", title: "Book Three")

        let state = LibraryViewState(
            entries: [first, duplicateFirst, second, third],
            availability: .ready,
            activeDocumentPath: second.filePath,
            removingDocumentPaths: [third.filePath],
            unavailableDocumentPaths: [second.filePath]
        )

        #expect(state.uniqueEntries.count == 3)
        #expect(state.featuredEntry == first)
        #expect(state.remainingRecentEntries == [second, third])

        #expect(state.canOpenDocuments)
        #expect(state.canOpen(first))
        #expect(state.canRemove(first))

        // Unavailable entry cannot be opened, but CAN still be removed from recents
        #expect(state.isActive(second))
        #expect(state.isUnavailable(second))
        #expect(!state.canOpen(second))
        #expect(state.canRemove(second))

        // Removing entry disables both open and duplicate remove
        #expect(state.isRemoving(third))
        #expect(!state.canOpen(third))
        #expect(!state.canRemove(third))

        // Opening any document disables all open actions (matching workerReady_ && !opening_)
        let openingState = LibraryViewState(
            entries: [first, second],
            availability: .ready,
            openingDocumentPath: first.filePath
        )
        #expect(openingState.isOpeningDocument)
        #expect(!openingState.canOpenDocuments)
        #expect(!openingState.canOpen(first))
        #expect(!openingState.canOpen(second))
        #expect(openingState.openingStatusDescription == "Opening Book One…")
    }

    @Test("LibraryEntryPresentation formats EPUB chapters, PDF pages, zero totals, overflow clamping, and fallbacks")
    func entryFormattingAndClamping() {
        let epub = Self.makeSampleEntry(
            path: "/books/dune.epub",
            title: "Dune",
            author: "Frank Herbert",
            format: .epub,
            lastSectionIndex: 3,
            totalSections: 20,
            bookmarks: [
                BookmarkEntry(sectionIndex: 1, chunkIndex: 2, label: "Intro"),
            ]
        )
        let epubPresentation = LibraryEntryPresentation(entry: epub)
        #expect(epubPresentation.displayTitle == "Dune")
        #expect(epubPresentation.displayAuthor == "Frank Herbert")
        #expect(epubPresentation.formatDisplayName == "EPUB")
        #expect(epubPresentation.progressLabel == "Chapter 4 of 20")
        #expect(epubPresentation.compactProgressLabel == "Ch. 4/20")
        #expect(epubPresentation.progressFraction == 0.2)
        #expect(epubPresentation.bookmarkCountText == "1 bookmark")
        #expect(epubPresentation.featuredMetadataLine.contains("EPUB"))
        #expect(epubPresentation.featuredMetadataLine.contains("Chapter 4 of 20"))
        #expect(epubPresentation.featuredMetadataLine.contains("1 bookmark"))

        // PDF with out-of-range section index clamps cleanly to totalSections
        let clampedPDF = Self.makeSampleEntry(
            path: "/papers/scanned_notes.pdf",
            title: "   ",
            author: "Unknown Author",
            format: .pdf,
            lastSectionIndex: 99,
            totalSections: 10,
            bookmarks: [
                BookmarkEntry(sectionIndex: 0, chunkIndex: 0, label: "One"),
                BookmarkEntry(sectionIndex: 1, chunkIndex: 0, label: "Two"),
            ]
        )
        let pdfPresentation = LibraryEntryPresentation(entry: clampedPDF)
        #expect(pdfPresentation.displayTitle == "scanned_notes")
        #expect(pdfPresentation.displayAuthor == nil)
        #expect(pdfPresentation.formatDisplayName == "PDF")
        #expect(pdfPresentation.progressLabel == "Page 10 of 10")
        #expect(pdfPresentation.compactProgressLabel == "p. 10/10")
        #expect(pdfPresentation.progressFraction == 1.0)
        #expect(pdfPresentation.bookmarkCountText == "2 bookmarks")

        // Unknown totalSections (0) omits misleading "of 1"
        let zeroTotal = Self.makeSampleEntry(
            path: "/books/minimal.epub",
            title: "Minimal",
            format: .epub,
            lastSectionIndex: 4,
            totalSections: 0
        )
        let zeroPresentation = LibraryEntryPresentation(entry: zeroTotal)
        #expect(zeroPresentation.progressLabel == "Chapter 5")
        #expect(zeroPresentation.compactProgressLabel == "Ch. 5")
        #expect(zeroPresentation.progressFraction == nil)
    }

    @Test("LibraryEntryPresentation handles Int.max section indices without overflow for both known and unknown totals")
    func intMaxSectionIndicesDoNotOverflow() throws {
        // 1. Known small total with Int.max section index clamps cleanly to total
        let knownTotalEntry = Self.makeSampleEntry(
            path: "/books/extreme_known.epub",
            title: "Extreme Known",
            format: .epub,
            lastSectionIndex: Int.max,
            totalSections: 12
        )
        let knownTotalPres = LibraryEntryPresentation(entry: knownTotalEntry)
        #expect(knownTotalPres.progressLabel == "Chapter 12 of 12")
        #expect(knownTotalPres.compactProgressLabel == "Ch. 12/12")
        #expect(knownTotalPres.progressFraction == 1.0)

        // 2. Known Int.max total with Int.max, Int.max - 1, and Int.max - 2 section indices
        let maxTotalAtMax = Self.makeSampleEntry(
            path: "/papers/max_total.pdf",
            title: "Max Total",
            format: .pdf,
            lastSectionIndex: Int.max,
            totalSections: Int.max
        )
        let maxTotalAtMaxPres = LibraryEntryPresentation(entry: maxTotalAtMax)
        #expect(maxTotalAtMaxPres.progressLabel == "Page \(Int.max) of \(Int.max)")
        #expect(maxTotalAtMaxPres.compactProgressLabel == "p. \(Int.max)/\(Int.max)")
        #expect(maxTotalAtMaxPres.progressFraction == 1.0)

        let maxTotalNearEnd = Self.makeSampleEntry(
            path: "/papers/max_total_near_end.pdf",
            title: "Max Total Near End",
            format: .pdf,
            lastSectionIndex: Int.max - 2,
            totalSections: Int.max
        )
        let maxTotalNearEndPres = LibraryEntryPresentation(entry: maxTotalNearEnd)
        #expect(maxTotalNearEndPres.progressLabel == "Page \(Int.max - 1) of \(Int.max)")
        #expect(maxTotalNearEndPres.compactProgressLabel == "p. \(Int.max - 1)/\(Int.max)")
        #expect((maxTotalNearEndPres.progressFraction ?? -1) >= 0.0)
        #expect((maxTotalNearEndPres.progressFraction ?? 2) <= 1.0)

        // 3. Unknown total (0) with Int.max section index uses unsigned arithmetic without trapping
        let unknownTotalEntry = Self.makeSampleEntry(
            path: "/books/extreme_unknown.epub",
            title: "Extreme Unknown",
            format: .epub,
            lastSectionIndex: Int.max,
            totalSections: 0
        )
        let expectedOneBased = UInt(Int.max) + 1
        let unknownTotalPres = LibraryEntryPresentation(entry: unknownTotalEntry)
        #expect(unknownTotalPres.progressLabel == "Chapter \(expectedOneBased)")
        #expect(unknownTotalPres.compactProgressLabel == "Ch. \(expectedOneBased)")
        #expect(unknownTotalPres.progressFraction == nil)

        // 4. Round-trip via LibraryEntry JSONDecoder (matching ReaderCore LibraryModels:275 acceptance of Int.max)
        let jsonKnown = Data("""
        {
          "file_path": "/books/decoded_known.epub",
          "title": "Decoded Known",
          "format": "epub",
          "last_section_index": \(Int.max),
          "total_sections": 25
        }
        """.utf8)
        let decodedKnown = try JSONDecoder().decode(LibraryEntry.self, from: jsonKnown)
        #expect(decodedKnown.lastSectionIndex == Int.max)
        let decodedKnownPres = LibraryEntryPresentation(entry: decodedKnown)
        #expect(decodedKnownPres.progressLabel == "Chapter 25 of 25")
        #expect(decodedKnownPres.progressFraction == 1.0)

        let jsonUnknown = Data("""
        {
          "file_path": "/papers/decoded_unknown.pdf",
          "title": "Decoded Unknown",
          "format": "pdf",
          "last_section_index": \(Int.max),
          "total_sections": 0
        }
        """.utf8)
        let decodedUnknown = try JSONDecoder().decode(LibraryEntry.self, from: jsonUnknown)
        #expect(decodedUnknown.lastSectionIndex == Int.max)
        let decodedUnknownPres = LibraryEntryPresentation(entry: decodedUnknown)
        #expect(decodedUnknownPres.progressLabel == "Page \(expectedOneBased)")
        #expect(decodedUnknownPres.compactProgressLabel == "p. \(expectedOneBased)")
        #expect(decodedUnknownPres.progressFraction == nil)
    }

    @Test("Monogram derivation handles articles, single words, Unicode/CJK titles, and blank strings")
    func monogramDerivation() {
        #expect(LibraryEntryPresentation.resolvedMonogram(from: "Pride and Prejudice", fallbackFormat: "EPUB") == "PA")
        #expect(LibraryEntryPresentation.resolvedMonogram(from: "The Great Gatsby", fallbackFormat: "EPUB") == "GG")
        #expect(LibraryEntryPresentation.resolvedMonogram(from: "A Brief History", fallbackFormat: "PDF") == "BH")
        #expect(LibraryEntryPresentation.resolvedMonogram(from: "Dune", fallbackFormat: "EPUB") == "DU")
        #expect(LibraryEntryPresentation.resolvedMonogram(from: "銀河鉄道の夜", fallbackFormat: "EPUB") == "銀河")
        #expect(LibraryEntryPresentation.resolvedMonogram(from: "   ...   ", fallbackFormat: "PDF") == "PD")
    }

    @Test("Relative last-opened timestamp formatting is deterministic with referenceDate")
    func deterministicRelativeDates() throws {
        let ref = try #require(ISO8601TimestampParser.parse("2026-12-12T12:00:00Z"))

        let justNow = Self.makeSampleEntry(lastOpenedISO: "2026-12-12T11:59:30Z")
        #expect(LibraryEntryPresentation.resolvedLastOpenedDescription(for: justNow, referenceDate: ref) == "Just now")

        let minutesAgo = Self.makeSampleEntry(lastOpenedISO: "2026-12-12T11:45:00Z")
        #expect(LibraryEntryPresentation.resolvedLastOpenedDescription(for: minutesAgo, referenceDate: ref) == "15 min ago")

        let hoursAgo = Self.makeSampleEntry(lastOpenedISO: "2026-12-12T09:00:00Z")
        #expect(LibraryEntryPresentation.resolvedLastOpenedDescription(for: hoursAgo, referenceDate: ref) == "3 hr ago")

        let yesterday = Self.makeSampleEntry(lastOpenedISO: "2026-12-11T10:00:00Z")
        #expect(LibraryEntryPresentation.resolvedLastOpenedDescription(for: yesterday, referenceDate: ref) == "Yesterday")

        let invalid = Self.makeSampleEntry(lastOpenedISO: "")
        #expect(LibraryEntryPresentation.resolvedLastOpenedDescription(for: invalid, referenceDate: ref) == nil)
    }

    @Test("All typographic cover tones satisfy WCAG AA contrast (>= 4.5:1) across all themes and contrast modes")
    func typographicCoverContrastAcrossAllThemes() {
        for theme in ReaderTheme.allCases {
            for contrast in ReaderContrastMode.allCases {
                let palette = theme.palette(contrast: contrast)
                for tone in LibraryCoverTone.allCases {
                    let colors = tone.resolvedColors(in: palette)
                    let inkContrast = colors.ink.contrastRatio(against: colors.background)
                    let mutedContrast = colors.mutedInk.contrastRatio(against: colors.background)
                    #expect(inkContrast >= 4.5)
                    #expect(mutedContrast >= 4.5)
                }
            }
        }
    }

    @Test("Format tags satisfy WCAG AA contrast (>= 4.5:1) across all themes including Sepia")
    func formatTagContrastAcrossAllThemes() {
        for theme in ReaderTheme.allCases {
            for contrast in ReaderContrastMode.allCases {
                let palette = theme.palette(contrast: contrast)

                for highlighted in [false, true] {
                    let pill = LibraryFormatTagColors.resolvePill(in: palette, isHighlighted: highlighted)
                    let ratio = pill.foreground.contrastRatio(against: pill.background)
                    #expect(
                        ratio >= 4.5,
                        "Pill format tag contrast for \(theme)/\(contrast) highlighted=\(highlighted) was \(ratio)"
                    )
                }

                for isActive in [false, true] {
                    for isHovered in [false, true] {
                        let inline = LibraryFormatTagColors.resolveInline(
                            in: palette,
                            isActive: isActive,
                            isHovered: isHovered
                        )
                        let ratio = inline.foreground.contrastRatio(against: inline.background)
                        #expect(
                            ratio >= 4.5,
                            "Inline format tag contrast for \(theme)/\(contrast) active=\(isActive) hovered=\(isHovered) was \(ratio)"
                        )
                    }
                }
            }
        }

        // Explicitly confirm Sepia standard pill and hovered sidebar tags exceed 4.5:1
        let sepiaPalette = ReaderTheme.sepia.palette(contrast: .standard)
        let sepiaPill = LibraryFormatTagColors.resolvePill(in: sepiaPalette, isHighlighted: false)
        #expect(sepiaPill.foreground.contrastRatio(against: sepiaPill.background) >= 4.5)
        let sepiaHovered = LibraryFormatTagColors.resolveInline(in: sepiaPalette, isActive: false, isHovered: true)
        #expect(sepiaHovered.foreground.contrastRatio(against: sepiaHovered.background) >= 4.5)
    }

    @Test("Welcome hero enabled primary focus ring is clearly separated and high-contrast across all themes")
    func welcomePrimaryFocusRingContrastAcrossAllThemes() {
        for theme in ReaderTheme.allCases {
            for contrast in ReaderContrastMode.allCases {
                let style = ReaderThemeStyle(
                    theme: theme,
                    accessibility: ReaderAccessibilityPreferences(contrast: contrast)
                )
                let palette = style.palette

                for isPressed in [false, true] {
                    let spec = LibraryHeroPrimaryFocusStyle.resolve(
                        style: style,
                        isEnabled: true,
                        isPressed: isPressed
                    )

                    // Outer focus ring must never match fill or resting border and must sit outside the pill
                    #expect(spec.outerFocusRing != spec.fill)
                    #expect(spec.outerFocusRing != spec.restingBorder)
                    #expect(spec.separatorRing != spec.fill)
                    #expect(spec.separatorWidth >= 2)
                    #expect(spec.outerRingWidth >= 2)
                    #expect(spec.outerExpansion > spec.separatorWidth)

                    // Dual-ring boundaries satisfy >= 4.5:1 against fill, separator, and hero card gradient surfaces
                    #expect(spec.separatorRing.contrastRatio(against: spec.fill) >= 4.5)
                    #expect(spec.outerFocusRing.contrastRatio(against: spec.separatorRing) >= 4.5)
                    #expect(spec.outerFocusRing.contrastRatio(against: palette.surface) >= 4.5)
                    #expect(spec.outerFocusRing.contrastRatio(against: palette.highlightBackground) >= 4.5)
                    #expect(spec.outerFocusRing.contrastRatio(against: palette.background) >= 4.5)
                }
            }
        }
    }

    @Test("Accessibility identifiers and cover seeds are deterministic across invocations")
    func deterministicIdentifiersAndSeeds() {
        let pathA = "/Users/reader/My Books/Les Misérables (Vol. 1).epub"
        let pathB = "/Users/reader/My Books/Les Misérables (Vol. 2).epub"

        #expect(LibraryAccessibilityID.entryToken(for: pathA) == LibraryAccessibilityID.entryToken(for: pathA))
        #expect(LibraryAccessibilityID.entryToken(for: pathA) != LibraryAccessibilityID.entryToken(for: pathB))
        #expect(LibraryAccessibilityID.welcomeRecentOpenButton(for: pathA) != LibraryAccessibilityID.welcomeRecentRemoveButton(for: pathA))
        #expect(LibraryAccessibilityID.sidebarOpenButton(for: pathA) != LibraryAccessibilityID.sidebarRemoveButton(for: pathA))

        let entryA = Self.makeSampleEntry(path: pathA, title: "Les Misérables")
        let p1 = LibraryEntryPresentation(entry: entryA)
        let p2 = LibraryEntryPresentation(entry: entryA)
        #expect(p1.coverSeed == p2.coverSeed)
        #expect(p1.coverTone == p2.coverTone)
    }

    @Test("LibraryBannerError adapts ReaderError and WelcomeHeroPresentation models all availability states")
    func bannerErrorAndHeroModes() {
        let banner = LibraryBannerError(error: .workerNotReady, canRetry: true)
        #expect(banner.title == "Unable to Complete Action")
        #expect(banner.message == ReaderError.workerNotReady.errorDescription)
        #expect(banner.canRetry)
        #expect(banner.canDismiss)

        let loadingHero = LibraryPresentationBuilder.welcomeHero(
            for: LibraryViewState(availability: .loading(message: "Indexing library…")),
            hasRetryAction: true
        )
        #expect(loadingHero.mode == .loading)
        #expect(!loadingHero.isPrimaryButtonEnabled)
        #expect(loadingHero.showsProgressSpinner)
        #expect(loadingHero.detail == "Indexing library…")

        let unavailableWithRetry = LibraryPresentationBuilder.welcomeHero(
            for: LibraryViewState(
                availability: .unavailable(title: "Engine Offline", message: "Worker stopped.", canRetry: true)
            ),
            hasRetryAction: true
        )
        #expect(unavailableWithRetry.mode == .unavailable(canRetry: true))
        #expect(unavailableWithRetry.primaryButtonTitle == "Retry")
        #expect(unavailableWithRetry.isPrimaryButtonEnabled)

        let unavailableNoHandler = LibraryPresentationBuilder.welcomeHero(
            for: LibraryViewState(
                availability: .unavailable(title: "Engine Offline", message: "Worker stopped.", canRetry: true)
            ),
            hasRetryAction: false
        )
        #expect(unavailableNoHandler.mode == .unavailable(canRetry: false))
        #expect(!unavailableNoHandler.isPrimaryButtonEnabled)

        let emptyHero = LibraryPresentationBuilder.welcomeHero(for: .empty, hasRetryAction: false)
        #expect(emptyHero.mode == .empty)
        #expect(emptyHero.eyebrow == "GET STARTED")
        #expect(emptyHero.primaryButtonTitle == "Open a document…")
        #expect(emptyHero.isPrimaryButtonEnabled)
        #expect(!emptyHero.showsSecondaryOpenButton)
    }

    @Test("Cover image decoder accepts valid PNG bytes and safely rejects corrupt or empty payloads")
    @MainActor
    func coverImageDecodingValidation() throws {
        #expect(LibraryBookCoverView.decodeCoverImage(from: nil) == nil)
        #expect(LibraryBookCoverView.decodeCoverImage(from: Data()) == nil)
        #expect(LibraryBookCoverView.decodeCoverImage(from: Data("not-an-image".utf8)) == nil)

        let validPNG = try Self.makeSolidPNGData(width: 24, height: 32)
        let decoded = try #require(LibraryBookCoverView.decodeCoverImage(from: validPNG))
        #expect(decoded.size.width > 0)
        #expect(decoded.size.height > 0)
    }

    @Test("LibraryCoverImageCache decodes off the main thread, deduplicates repeated loads, and caches failures")
    func coverCacheOffMainThreadAndDeduplication() async throws {
        let cache = LibraryCoverImageCache(countLimit: 16, totalCostLimit: 4 * 1024 * 1024)
        let pngA = try Self.makeSolidPNGData(width: 32, height: 48)
        let pngB = try Self.makeSolidPNGData(width: 40, height: 60)
        let corrupt = Data("corrupt-cover-payload".utf8)

        // First async load decodes off the main thread
        let firstImage = await cache.loadCGImage(for: pngA)
        #expect(firstImage != nil)
        #expect(firstImage?.width == 32)
        #expect(firstImage?.height == 48)
        #expect(cache.decodeInvocationCount == 1)
        #expect(cache.offMainThreadDecodeCount == 1)

        // Repeated and concurrent loads for the same payload hit the cache without re-decoding
        let secondImage = await cache.loadCGImage(for: pngA)
        #expect(secondImage != nil)
        #expect(cache.decodeInvocationCount == 1)

        async let concurrent1 = cache.loadCGImage(for: pngB)
        async let concurrent2 = cache.loadCGImage(for: pngB)
        let (img1, img2) = await (concurrent1, concurrent2)
        #expect(img1 != nil)
        #expect(img2 != nil)
        #expect(cache.decodeInvocationCount == 2)
        #expect(cache.offMainThreadDecodeCount == 2)

        // Corrupt bytes decode once and cache the negative result to avoid repeated retries
        let corrupt1 = await cache.loadCGImage(for: corrupt)
        let corrupt2 = await cache.loadCGImage(for: corrupt)
        #expect(corrupt1 == nil)
        #expect(corrupt2 == nil)
        #expect(cache.decodeInvocationCount == 3)
        #expect(cache.offMainThreadDecodeCount == 3)

        // Distinct payloads yield distinct cache keys
        #expect(LibraryCoverImageCache.cacheKey(for: pngA) != LibraryCoverImageCache.cacheKey(for: pngB))
    }

    static func makeSolidPNGData(width: Int, height: Int) throws -> Data {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.2, green: 0.55, blue: 0.45, alpha: 1.0).setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
