import Foundation
import ReaderDesign
import SwiftUI

/// Acoustic envelope sound mark matching `Waveform` (`QWidget#SoundMark`) in `desktop/main_window.cpp`.
public struct PhononSoundMarkView: View {
    private let style: ReaderThemeStyle
    private let opacityScale: Double

    public init(style: ReaderThemeStyle, opacityScale: Double = 1.0) {
        self.style = style
        self.opacityScale = min(max(opacityScale, 0.1), 1.0)
    }

    public var body: some View {
        let accent = style.palette.accent.color
        let minimumOpacity = style.accessibility.contrast == .increased ? 0.42 : 0.28

        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            guard size.width > 4, size.height > 4 else { return }
            let count = max(5, Int(size.width / 8.0))
            let step = size.width / CGFloat(count)
            let midY = size.height * 0.5
            let lineWidth = max(1.5, step * 0.52)

            for index in 0..<count {
                let t = Double(index) / Double(count)
                let envelope = pow(sin(t * Double.pi), 1.5)
                let level = abs(cos(t * 10.0) * sin(t * 41.0))
                let halfHeight = size.height * CGFloat(0.02 + envelope * (0.075 + 0.38 * level))
                let x = (CGFloat(index) + 0.5) * step

                var path = Path()
                path.move(to: CGPoint(x: x, y: midY - halfHeight))
                path.addLine(to: CGPoint(x: x, y: midY + halfHeight))

                let alpha = (minimumOpacity + (1.0 - minimumOpacity) * envelope) * opacityScale
                context.stroke(
                    path,
                    with: .color(accent.opacity(alpha)),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
            }
        }
        .accessibilityHidden(true)
    }
}
