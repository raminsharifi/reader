import ReaderDesign
import SwiftUI

/// An explicit theme may predate a change to the system motion setting.
struct LibraryMotion {
    let reduced: Bool

    init(style: ReaderThemeStyle, systemReduceMotion: Bool) {
        reduced = systemReduceMotion || style.accessibility.reduceMotion
    }

    var response: Animation? { reduced ? nil : .spring(duration: 0.30, bounce: 0.12) }
    var sweep: Animation? { reduced ? nil : .linear(duration: 0.68) }

    func lift(for size: LibraryBookCoverSize, highlighted: Bool) -> CGFloat {
        guard highlighted, !reduced else { return 0 }
        switch size {
        case .compact: return 1.5
        case .regular: return 2.5
        case .featured: return 4
        }
    }
}

/// Only the jacket moves. The label, focus border and hover region stay in place.
struct LibraryCoverHighlight: ViewModifier {
    let size: LibraryBookCoverSize
    let style: ReaderThemeStyle
    let highlighted: Bool
    let motion: LibraryMotion

    func body(content: Content) -> some View {
        let lift = motion.lift(for: size, highlighted: highlighted)
        content
            .overlay {
                ZStack {
                    if highlighted {
                        HardcoverBevelOverlayView(
                            spineWidth: size.spineWidth,
                            isHighlighted: true,
                            showSpine: false
                        )
                        .readerThemeStyle(style)
                        .clipShape(RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous))
                    }

                    RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    style.palette.foilAccent.color,
                                    style.palette.auroraSecondary.color.opacity(0.45),
                                    style.palette.accent.color,
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: style.metrics.emphasizedBorderWidth
                        )
                        .opacity(highlighted ? 0.95 : 0)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .rotationEffect(.degrees(-0.65 * lift), anchor: .bottomLeading)
            .offset(y: -lift)
            .animation(motion.response, value: highlighted)
    }
}
