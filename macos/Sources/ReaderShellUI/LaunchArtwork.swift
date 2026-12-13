import ReaderDesign
import SwiftUI

/// A ruled surface between two cubic edges. The fore-edge leads at the top
/// while the heel lags behind. All ink uses the same projection as its leaf.
private struct Leaf {
    struct Row {
        let spine, first, second, tip: CGPoint

        func point(_ t: Double) -> CGPoint {
            let s = 1 - t
            func cubic(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
                s * s * s * a + 3 * s * t * (s * b + t * c) + t * t * t * d
            }
            return CGPoint(
                x: cubic(spine.x, first.x, second.x, tip.x),
                y: cubic(spine.y, first.y, second.y, tip.y)
            )
        }
    }

    let angle: Double
    let elevation: Double

    init(turn: Double) {
        angle = .pi * turn
        elevation = sin(angle)
    }

    func row(_ v: Double) -> Row {
        let y = -49 + 157 * v
        let width = 158 + 26 * v
        let projection = cos(angle)
        let bend = elevation * projection * (0.37 - 0.22 * v)
        return Row(
            spine: CGPoint(x: 0, y: y),
            first: CGPoint(x: width * (0.24 * projection - bend * 0.62), y: y - 36 - elevation * 33),
            second: CGPoint(x: width * (0.64 * projection - bend), y: y - 55 - elevation * 69),
            tip: CGPoint(
                x: width * (projection * (1 + (v - 0.5) * 0.22 * elevation)),
                y: y - 21 + 7 * v - (116 - 14 * v) * elevation
            )
        )
    }

    var outline: Path {
        let top = row(0), bottom = row(1)
        var path = Path()
        path.move(to: top.spine)
        path.addCurve(to: top.tip, control1: top.first, control2: top.second)
        path.addLine(to: bottom.tip)
        path.addCurve(to: bottom.spine, control1: bottom.second, control2: bottom.first)
        path.closeSubpath()
        return path
    }
}

struct LaunchArtwork {
    let frame: LaunchFrame
    let palette: ReaderColorPalette

    private var ink: Color { palette.text.color }
    private var accent: ThemeColor {
        palette.theme == .sepia ? ReaderColorPalette.palette(for: .light, contrast: palette.contrast).accent : palette.accent
    }
    private var mint: Color { accent.color }
    private var dark: Bool { palette.colorScheme == .dark }
    private var contrast: Bool { palette.contrast == .increased }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let scale = min(size.width / 1050, size.height / 730, 1.6)
        guard scale > 0 else { return }
        context.translateBy(x: size.width / 2, y: size.height * 0.47)
        context.scaleBy(x: scale, y: scale)

        // Broad reflected light around the binding, then behind the sound mark.
        let glow = CGPoint(x: 0, y: -48 * frame.settle)
        context.fill(
            Path(ellipseIn: CGRect(x: -366, y: glow.y - 366, width: 732, height: 732)),
            with: .radialGradient(
                Gradient(colors: [mint.opacity(dark ? 0.105 : 0.055), mint.opacity(0)]),
                center: glow, startRadius: 0, endRadius: 366
            )
        )

        let fold = (1 - frame.opening) * 0.46
        let left = Leaf(turn: 1 - fold), right = Leaf(turn: fold)
        if frame.bookOpacity > 0 {
            var layer = context
            layer.opacity = frame.bookOpacity
            layer.drawLayer { book in
                drawSpread(in: &book, left: left, right: right)
            }
        }
        drawType(in: context, leaf: left, left: true)
        drawType(in: context, leaf: right, left: false)

        // Opaque moving leaves occlude the flat type and each other.
        let turning = (0..<3).map { frame.turn($0) }.filter { $0 > 0 && $0 < 1 }
        for progress in turning.sorted(by: { abs($0 - 0.5) > abs($1 - 0.5) }) {
            let leaf = Leaf(turn: fold + progress * (1 - 2 * fold))
            var shadow = context
            shadow.clip(to: progress < 0.5 ? right.outline : left.outline)
            shadow.translateBy(x: 9 * leaf.elevation, y: 19 * leaf.elevation)
            shadow.addFilter(.blur(radius: 8))
            shadow.fill(leaf.outline, with: .color(.black.opacity(leaf.elevation * 0.28)))
            drawPage(in: context, leaf: leaf)
            drawType(in: context, leaf: leaf, left: progress > 0.5, moving: true)
        }
        if frame.letter(0) > 0 {
            drawWordmark(in: context)
        }
    }

    private func drawSpread(in context: inout GraphicsContext, left: Leaf, right: Leaf) {
        var shadow = context
        shadow.scaleBy(x: 1, y: 0.14)
        shadow.translateBy(x: 0, y: 840)
        let shade = Color.black.opacity(dark ? 0.64 : 0.24)
        shadow.fill(
            Path(ellipseIn: CGRect(x: -224, y: -224, width: 448, height: 448)),
            with: .radialGradient(Gradient(colors: [shade, shade.opacity(0)]),
                                  center: .zero, startRadius: 0, endRadius: 224)
        )
        for leaf in [left, right] {
            let path = leaf.outline
            // Page block and projecting cover, each following the camber at the gutter.
            for index in (1...6).reversed() {
                var layer = context
                let depth = Double(index)
                layer.translateBy(x: 0, y: 3 * depth)
                layer.scaleBy(x: 1 + 0.007 * depth, y: 1)
                layer.fill(path, with: .color(palette.surface.color))
                layer.stroke(path, with: .color(mint.opacity(index == 6 ? 0.98 : 0.46)),
                             lineWidth: index == 6 ? 2.5 : 0.85)
            }
            drawPage(in: context, leaf: leaf)
        }
    }

    private func drawPage(in context: GraphicsContext, leaf: Leaf) {
        let path = leaf.outline
        let surface = palette.surface.color
        let mid = leaf.row(0.5)
        let gutter = dark ? palette.background.color : palette.border.color
        let edge = dark ? palette.surfaceAlt.color : palette.readerBackground.color
        context.fill(path, with: .linearGradient(
            Gradient(stops: [
                .init(color: gutter, location: 0),
                .init(color: surface, location: 0.17),
                .init(color: edge, location: 0.62),
                .init(color: surface, location: 1),
            ]), startPoint: mid.spine, endPoint: mid.tip
        ))
        // The band of grazing light moves across the curved sheet as it rotates.
        let x = cos(leaf.angle) * 50
        let highlight = mid.point(0.54 + 0.26 * cos(leaf.angle))
        context.fill(path, with: .linearGradient(
            Gradient(colors: [mint.opacity(0), mint.opacity(0.045 + 0.13 * leaf.elevation), mint.opacity(0)]),
            startPoint: CGPoint(x: highlight.x - x, y: highlight.y + 45 * leaf.elevation),
            endPoint: CGPoint(x: highlight.x + x, y: highlight.y - 45 * leaf.elevation)
        ))
        context.stroke(path, with: .color(mint.opacity(contrast ? 1 : 0.82)), lineWidth: 1.45)
    }

    private func drawType(in context: GraphicsContext, leaf: Leaf, left: Bool, moving: Bool = false) {
        var context = context
        if moving { context.clip(to: leaf.outline) }
        // Six broken lines of type per page. Read each column top to bottom,
        // keeping neighbours together as the strokes rotate into sound.
        for line in 0..<6 {
            let row = leaf.row(0.19 + 0.12 * Double(line))
            for column in 0..<6 {
                let i = (column + (left ? 0 : 6)) * 6 + line
                let t = Double(i) / 72
                let lift = moving ? 0 : frame.lift(column: t, line: line)
                let u = 0.163 + 0.134 * Double(left ? 5 - column : column)
                let span = 0.04 + 0.018 * cos(Double(i) * 7.3)
                let a = row.point(u - span), b = row.point(u + span)
                let center = row.point(u)
                // Match PhononSoundMarkView's acoustic envelope at rest.
                let envelope = pow(sin(t * .pi), 1.5)
                let level = abs(cos(t * 10) * sin(t * 41))
                let half = (158 - 22 * frame.settle) * (0.02 + envelope * (0.075 + 0.38 * level))
                let sweep = exp(-pow((frame.seconds - 6.96 - 2.04 * t) / 0.16, 2))
                let x = (Double(i) - 35.5) * (8.45 - 1.85 * frame.settle)
                let y = -163 + 110 * frame.settle
                let arc = sin(lift * .pi) * (38 + 18 * sin(6 * t))
                func projected(_ p: CGPoint, _ sign: Double) -> CGPoint {
                    CGPoint(x: p.x + (x - p.x) * lift,
                            y: p.y + (y + sign * half * (1 + 0.14 * sweep) - p.y) * lift - arc)
                }
                var path = Path()
                path.move(to: projected(a, -1))
                path.addQuadCurve(to: projected(b, 1), control: projected(center, 0))
                let base = contrast ? 0.9 : 0.54 + 0.23 * cos(Double(line))
                let alpha = base + (0.32 + 0.68 * envelope - base) * lift
                let color = accent.blended(toward: palette.text, fraction: sweep * 0.96).color
                let width = 1.65 + 1.8 * lift
                context.stroke(path, with: .color(color.opacity(alpha)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
        }
    }
}

private extension LaunchArtwork {
    func drawWordmark(in context: GraphicsContext) {
        for (index, glyph) in Lettering.phonon.enumerated() {
            let reveal = frame.letter(index)
            guard reveal > 0 else { continue }
            var letter = context
            let tracking = 7 * (1 - reveal)
            letter.translateBy(x: glyph.origin - 182 + tracking, y: 22 + 16 * (1 - reveal))
            letter.opacity = reveal
            letter.fill(glyph.path, with: .color(ink), style: FillStyle(eoFill: true))
        }
    }
}

/// Original lettering with bracketed serifs, oblique counters and a common
/// shoulder for h and n. The baseline is 84, with a one-point round overshoot.
private enum Lettering {
    static let phonon: [(origin: Double, path: Path)] = [
        (0, capitalP), (61, shoulder(tall: true)), (124, roundO),
        (183, shoulder(tall: false)), (246, roundO), (305, shoulder(tall: false)),
    ]

    static let capitalP = Path { p in
        p.move(to: CGPoint(x: 1, y: 84))
        p.addLine(to: CGPoint(x: 1, y: 81))
        p.addQuadCurve(to: CGPoint(x: 11, y: 72), control: CGPoint(x: 11, y: 81))
        p.addLine(to: CGPoint(x: 11, y: 19))
        p.addQuadCurve(to: CGPoint(x: 1, y: 10), control: CGPoint(x: 11, y: 10))
        p.addLine(to: CGPoint(x: 1, y: 7))
        p.addLine(to: CGPoint(x: 32, y: 7))
        p.addCurve(to: CGPoint(x: 61, y: 28), control1: CGPoint(x: 51, y: 7), control2: CGPoint(x: 61, y: 14))
        p.addCurve(to: CGPoint(x: 23, y: 51), control1: CGPoint(x: 61, y: 46), control2: CGPoint(x: 44, y: 54))
        p.addLine(to: CGPoint(x: 23, y: 72))
        p.addQuadCurve(to: CGPoint(x: 36, y: 81), control: CGPoint(x: 23, y: 81))
        p.addLine(to: CGPoint(x: 36, y: 84))
        p.closeSubpath()
        p.move(to: CGPoint(x: 23, y: 12))
        p.addCurve(to: CGPoint(x: 48, y: 29), control1: CGPoint(x: 40, y: 9), control2: CGPoint(x: 48, y: 15))
        p.addCurve(to: CGPoint(x: 23, y: 47), control1: CGPoint(x: 48, y: 44), control2: CGPoint(x: 38, y: 49))
        p.closeSubpath()
    }

    static func shoulder(tall: Bool) -> Path {
        Path { p in
            let top: Double = tall ? 0 : 30
            p.move(to: CGPoint(x: 0, y: 84))
            p.addLine(to: CGPoint(x: 0, y: 81))
            p.addQuadCurve(to: CGPoint(x: 8, y: 74), control: CGPoint(x: 8, y: 81))
            p.addLine(to: CGPoint(x: 8, y: top + 15))
            p.addQuadCurve(to: CGPoint(x: 0, y: top + 8), control: CGPoint(x: 8, y: top + 8))
            p.addLine(to: CGPoint(x: 0, y: top + 5))
            p.addLine(to: CGPoint(x: 19, y: top))
            p.addLine(to: CGPoint(x: 19, y: 39))
            p.addCurve(to: CGPoint(x: 37, y: 30), control1: CGPoint(x: 25, y: 33), control2: CGPoint(x: 31, y: 30))
            p.addQuadCurve(to: CGPoint(x: 52, y: 48), control: CGPoint(x: 52, y: 30))
            p.addLine(to: CGPoint(x: 52, y: 74))
            p.addQuadCurve(to: CGPoint(x: 60, y: 81), control: CGPoint(x: 52, y: 81))
            p.addLine(to: CGPoint(x: 60, y: 84))
            p.addLine(to: CGPoint(x: 34, y: 84))
            p.addLine(to: CGPoint(x: 34, y: 81))
            p.addQuadCurve(to: CGPoint(x: 41, y: 74), control: CGPoint(x: 41, y: 81))
            p.addLine(to: CGPoint(x: 41, y: 50))
            p.addCurve(to: CGPoint(x: 19, y: 44), control1: CGPoint(x: 41, y: 33), control2: CGPoint(x: 30, y: 34))
            p.addLine(to: CGPoint(x: 19, y: 74))
            p.addQuadCurve(to: CGPoint(x: 26, y: 81), control: CGPoint(x: 19, y: 81))
            p.addLine(to: CGPoint(x: 26, y: 84))
            p.closeSubpath()
        }
    }

    static let roundO = Path { p in
        p.addEllipse(in: CGRect(x: 1, y: 30, width: 52, height: 55))
        p.addEllipse(in: CGRect(x: -14, y: -23.5, width: 28, height: 47),
                     transform: CGAffineTransform(translationX: 27, y: 57.5).rotated(by: -0.15))
    }
}
