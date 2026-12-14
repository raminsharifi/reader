import AppKit
import ReaderCore
import ReaderDesign
import SwiftUI

/// Native SwiftUI metadata and cover card for the currently opened EPUB or PDF document.
public struct BookMetadataCardView: View {
    private let metadata: BookMetadataPresentation?

    @ResolvedNavigationThemeStyle private var style
    @State private var decodedCover: NSImage?

    public init(metadata: BookMetadataPresentation?) {
        self.metadata = metadata
    }

    public var body: some View {
        let palette = style.palette
        let scale = min(max(style.typography.dynamicTypeScale, 1.0), 1.28)
        let coverWidth = (52.0 * scale).rounded()
        let coverHeight = (70.0 * scale).rounded()

        Group {
            if let metadata {
                HStack(alignment: .top, spacing: 12) {
                    coverThumbnail(
                        metadata: metadata,
                        width: coverWidth,
                        height: coverHeight,
                        palette: palette
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text(metadata.resolvedTitle)
                            .font(style.typography.uiTitleFont)
                            .foregroundStyle(palette.text.color)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(metadata.resolvedTitle)

                        if !metadata.resolvedAuthor.isEmpty {
                            Text(metadata.resolvedAuthor)
                                .font(style.typography.uiMutedFont)
                                .foregroundStyle(palette.textMuted.color)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !metadata.resolvedPublisher.isEmpty {
                            Text(metadata.resolvedPublisher)
                                .font(style.typography.uiBadgeFont)
                                .foregroundStyle(palette.textMuted.color)
                                .lineLimit(1)
                        }

                        Text(metadata.detailsText)
                            .font(style.typography.uiBadgeFont)
                            .foregroundStyle(palette.textMuted.color)
                            .lineLimit(1)

                        if let progress = metadata.sectionProgressText {
                            Text(progress)
                                .font(style.typography.uiBadgeFont)
                                .foregroundStyle(palette.accent.color)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(metadata.accessibilitySummary)
            } else {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.surfaceAlt.color)
                        .frame(width: coverWidth, height: coverHeight)
                        .overlay(
                            Image(systemName: "book.closed")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(palette.textMuted.color)
                                .accessibilityHidden(true)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
                        )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("No document open")
                            .font(style.typography.uiTitleFont)
                            .foregroundStyle(palette.text.color)
                        Text("Open an EPUB or PDF to inspect its contents.")
                            .font(style.typography.uiMutedFont)
                            .foregroundStyle(palette.textMuted.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("No document open. Open an EPUB or PDF to inspect its contents.")
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            palette.surface.color,
                            palette.highlightBackground.color.opacity(0.28),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.metadataCard)
        .onChange(of: metadata?.coverImageData, initial: true) { _, newData in
            decodedCover = BookCoverDecoder.decodeImage(from: newData)
        }
    }

    @ViewBuilder
    private func coverThumbnail(
        metadata: BookMetadataPresentation,
        width: CGFloat,
        height: CGFloat,
        palette: ReaderColorPalette
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            shape
                .fill(palette.surfaceAlt.color)

            if let decodedCover {
                ZStack {
                    Image(nsImage: decodedCover)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: height)
                        .clipped()

                    HardcoverBevelOverlayView(spineWidth: 4.5, isHighlighted: false, showSpine: false)
                        .readerThemeStyle(style)
                }
                .accessibilityIdentifier(ReaderNavigationAccessibilityID.metadataCoverImage)
                .accessibilityHidden(true)
            } else {
                GenerativeBookCoverArtView(
                    title: metadata.resolvedTitle,
                    author: metadata.resolvedAuthor,
                    monogram: Self.monogram(from: metadata.resolvedTitle, fallback: metadata.coverFallbackText),
                    formatLabel: metadata.coverFallbackText,
                    spineWidth: 4.5,
                    isCompact: false
                )
                .readerThemeStyle(style)
                .frame(width: width, height: height)
                .accessibilityIdentifier(ReaderNavigationAccessibilityID.metadataCoverFallback)
                .accessibilityHidden(true)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
    }

    private static func monogram(from title: String, fallback: String) -> String {
        let words = title
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        if words.count >= 2 {
            let a = words[0].first.map { String($0).uppercased() } ?? ""
            let b = words[1].first.map { String($0).uppercased() } ?? ""
            if !(a + b).isEmpty { return a + b }
        }
        if let first = words.first {
            let prefix = String(first.prefix(2)).uppercased()
            if !prefix.isEmpty { return prefix }
        }
        return String(fallback.prefix(2)).uppercased()
    }
}
