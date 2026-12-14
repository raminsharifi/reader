import Foundation
import ReaderDesign
import SwiftUI

/// A single soft crest travels completely off both ends, leaving the original mark at rest.
struct SoundMarkSweep {
    let progress: Double

    func intensity(at position: Double) -> Double {
        guard progress > 0, progress < 1 else { return 0 }
        let radius = 0.22
        let center = progress * (1 + 2 * radius) - radius
        let distance = abs(position - center) / radius
        return distance < 1 ? 0.5 + 0.5 * cos(.pi * distance) : 0
    }
}

/// Animated Open-Book-to-Acoustic-Constellation Vector Sculpture & harmonic envelope sound mark
/// rendered in the Welcome & Library Hero.
public struct PhononSoundMarkView: View {
    private let style: ReaderThemeStyle
    private let opacityScale: Double
    private let sweepProgress: Double
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(style: ReaderThemeStyle, opacityScale: Double = 1.0) {
        self.init(style: style, opacityScale: opacityScale, sweepProgress: 1)
    }

    init(style: ReaderThemeStyle, opacityScale: Double, sweepProgress: Double) {
        self.style = style
        self.opacityScale = min(max(opacityScale, 0.1), 1.0)
        self.sweepProgress = sweepProgress
    }

    public var body: some View {
        ZStack {
            WelcomeAcousticBookSculptureView(opacityScale: opacityScale * 0.92)
                .readerThemeStyle(style)

            SoundMarkDrawing(
                style: style,
                opacityScale: opacityScale * 0.86,
                reduced: LibraryMotion(style: style, systemReduceMotion: systemReduceMotion).reduced,
                animatableData: sweepProgress
            )
            .offset(y: -12)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct SoundMarkDrawing: View, Animatable {
    let style: ReaderThemeStyle
    let opacityScale: Double
    let reduced: Bool
    var animatableData: Double

    var body: some View {
        let sweep = SoundMarkSweep(progress: reduced ? 1 : animatableData)
        let palette = style.palette
        let minimumOpacity = style.accessibility.contrast == .increased ? 0.42 : 0.28

        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            guard size.width > 4, size.height > 4 else { return }
            let count = max(5, Int(size.width / 8.0))
            let step = size.width / CGFloat(count)
            let midY = size.height * 0.5
            let lineWidth = max(1.5, step * 0.50)

            for index in 0..<count {
                let t = Double(index) / Double(count)
                let envelope = pow(sin(t * Double.pi), 1.5)
                let level = abs(cos(t * 10.0) * sin(t * 41.0))
                let crest = sweep.intensity(at: t)
                let restingHeight = 0.02 + envelope * (0.075 + 0.38 * level)
                let halfHeight = size.height * (restingHeight + (0.48 - restingHeight) * crest * 0.38)
                let x = (CGFloat(index) + 0.5) * step

                var path = Path()
                path.move(to: CGPoint(x: x, y: midY - halfHeight))
                // Each stroke bows like a page before straightening back into the waveform.
                path.addQuadCurve(
                    to: CGPoint(x: x, y: midY + halfHeight),
                    control: CGPoint(x: x + step * 1.65 * crest * envelope, y: midY)
                )

                let restingAlpha = (minimumOpacity + (1.0 - minimumOpacity) * envelope) * opacityScale
                let alpha = restingAlpha + (1 - restingAlpha) * crest * 0.75
                let baseTone = palette.accent.blended(toward: palette.auroraSecondary, fraction: abs(t - 0.5) * 1.1)
                let strokeTone = crest > 0
                    ? baseTone.blended(toward: palette.foilAccent, fraction: crest * 0.65)
                    : baseTone
                context.stroke(
                    path,
                    with: .color(strokeTone.color.opacity(alpha)),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
            }
        }
    }
}
