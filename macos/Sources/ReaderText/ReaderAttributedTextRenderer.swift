import AppKit
import ReaderCore
import ReaderDesign

/// Materializes an AppKit `NSAttributedString` and highlight/selection attribute dictionaries
/// from a ``PreparedSectionLayout`` and ``ReaderThemeStyle``.
@MainActor
public enum ReaderAttributedTextRenderer {
    public static func render(
        layout: PreparedSectionLayout,
        style: ReaderThemeStyle
    ) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: layout.plainText)
        let totalLength = attributed.length
        guard totalLength > 0 else {
            return attributed
        }

        let typography = style.typography
        let palette = style.palette

        // Baseline attributes across the entire string (including paragraph separators).
        let baseFont = typography.readerNSFont(size: typography.bodyPointSize)
        let baseParagraph = makeParagraphStyle(for: .paragraph, typography: typography)
        attributed.addAttributes(
            [
                .font: baseFont,
                .foregroundColor: palette.readerForeground.nsColor,
                .paragraphStyle: baseParagraph,
            ],
            range: NSRange(location: 0, length: totalLength)
        )

        let nsText = layout.plainText as NSString
        for paragraph in layout.paragraphs {
            guard paragraph.utf16Range.location >= 0,
                  paragraph.utf16Range.location <= totalLength else {
                continue
            }
            var range = paragraph.utf16Range
            let end = NSMaxRange(range)
            if end < totalLength, nsText.character(at: end) == 0x000A {
                range.length += 1
            }
            guard range.length > 0, NSMaxRange(range) <= totalLength else {
                continue
            }

            let paragraphStyle = makeParagraphStyle(for: paragraph.kind, typography: typography)
            attributed.addAttribute(.paragraphStyle, value: paragraphStyle, range: range)

            if paragraph.kind == .quote {
                attributed.addAttribute(
                    .backgroundColor,
                    value: palette.quoteBackground.nsColor,
                    range: paragraph.utf16Range
                )
            }
        }

        for run in layout.runs {
            guard run.utf16Range.length > 0,
                  run.utf16Range.location >= 0,
                  NSMaxRange(run.utf16Range) <= totalLength else {
                continue
            }
            let attributes = runAttributes(for: run.kind, style: style)
            attributed.addAttributes(attributes, range: run.utf16Range)
        }

        return attributed
    }

    /// Temporary layout-manager attributes applied to the currently spoken sentence.
    ///
    /// Pairs background/foreground tint with an underline cue (thickened in high contrast or
    /// Differentiate Without Color modes) so active playback is never communicated by color alone.
    public static func highlightAttributes(for style: ReaderThemeStyle) -> [NSAttributedString.Key: Any] {
        let underlineStyle: NSUnderlineStyle = style.accessibility.highlightUsesThickUnderline
            ? .thick
            : .single
        return [
            .backgroundColor: style.palette.highlightBackground.nsColor,
            .foregroundColor: style.palette.highlightForeground.nsColor,
            .underlineStyle: underlineStyle.rawValue,
            .underlineColor: style.palette.playbackAccent.nsColor,
        ]
    }

    /// Selection highlight attributes applied to user drag/keyboard selection independently of playback highlight.
    public static func selectionAttributes(for style: ReaderThemeStyle) -> [NSAttributedString.Key: Any] {
        [
            .backgroundColor: style.palette.selectionBackground.nsColor,
            .foregroundColor: style.palette.selectionForeground.nsColor,
        ]
    }

    private static func makeParagraphStyle(
        for kind: ParagraphKind,
        typography: ReaderTypography
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = typography.paragraphBottomSpacing
        style.lineBreakMode = .byWordWrapping

        switch kind {
        case .heading:
            style.lineHeightMultiple = ReaderTypography.headingLineHeightMultiple
            style.paragraphSpacingBefore = typography.headingTopSpacing
        case .quote:
            style.lineHeightMultiple = ReaderTypography.bodyLineHeightMultiple
            style.firstLineHeadIndent = typography.quoteLeftIndent
            style.headIndent = typography.quoteLeftIndent + 12
        case .listItem:
            style.lineHeightMultiple = ReaderTypography.bodyLineHeightMultiple
            style.firstLineHeadIndent = typography.listItemLeftIndent
            style.headIndent = typography.listItemLeftIndent + 12
        case .paragraph, .caption, .ocr:
            style.lineHeightMultiple = ReaderTypography.bodyLineHeightMultiple
        }
        return style
    }

    private static func runAttributes(
        for kind: StyledTextRunKind,
        style: ReaderThemeStyle
    ) -> [NSAttributedString.Key: Any] {
        let typography = style.typography
        let palette = style.palette

        switch kind {
        case .paragraphText, .listItemText, .ocrText:
            return [
                .font: typography.readerNSFont(size: typography.bodyPointSize),
                .foregroundColor: palette.readerForeground.nsColor,
            ]
        case let .headingText(level):
            return [
                .font: typography.readerNSFont(size: typography.headingPointSize(level: level), bold: true),
                .foregroundColor: palette.readerForeground.nsColor,
            ]
        case .quoteText:
            return [
                .font: typography.readerNSFont(size: typography.bodyPointSize, italic: true),
                .foregroundColor: palette.readerForeground.nsColor,
                .backgroundColor: palette.quoteBackground.nsColor,
            ]
        case .captionText:
            return [
                .font: typography.readerNSFont(size: typography.bodyPointSize, italic: true),
                .foregroundColor: palette.captionForeground.nsColor,
            ]
        case .quoteMarker:
            return [
                .font: typography.readerNSFont(size: typography.bodyPointSize, bold: true),
                .foregroundColor: palette.quoteMarker.nsColor,
                .backgroundColor: palette.quoteBackground.nsColor,
            ]
        case .listMarker:
            return [
                .font: typography.readerNSFont(size: typography.bodyPointSize, bold: true),
                .foregroundColor: palette.listMarker.nsColor,
            ]
        case .ocrTag:
            return [
                .font: typography.uiNSFont(size: typography.ocrTagPointSize, weight: .semibold),
                .foregroundColor: palette.ocrTagForeground.nsColor,
                .backgroundColor: palette.ocrTagBackground.nsColor,
            ]
        case let .placeholder(placeholderKind):
            switch placeholderKind {
            case .needsOCR:
                return [
                    .font: typography.readerNSFont(size: typography.bodyPointSize, bold: false, italic: false),
                    .foregroundColor: palette.badgeWarningForeground.nsColor,
                ]
            case .empty:
                return [
                    .font: typography.readerNSFont(size: typography.bodyPointSize, bold: false, italic: true),
                    .foregroundColor: palette.textMuted.nsColor,
                ]
            }
        }
    }
}
