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
        .readerSurfaceCard()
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
                Image(nsImage: decodedCover)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: width, maxHeight: height)
                    .accessibilityIdentifier(ReaderNavigationAccessibilityID.metadataCoverImage)
                    .accessibilityHidden(true)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: metadata.format == .pdf ? "doc.richtext" : "book.closed")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent.color)
                    Text(metadata.coverFallbackText)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.textMuted.color)
                        .lineLimit(1)
                }
                .padding(4)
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
}
