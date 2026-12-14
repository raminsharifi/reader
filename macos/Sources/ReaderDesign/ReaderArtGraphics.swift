import Foundation
import ReaderCore
import SwiftUI

// MARK: - Deterministic FNV-1a Seed & Collectible Cover Motifs

/// Deterministic 64-bit FNV-1a hashing and motif derivation for generative book covers and ornaments.
public enum GenerativeCoverArtSeed {
    private static let offsetBasis: UInt64 = 14_695_981_039_346_656_037
    private static let prime: UInt64 = 1_099_511_628_211

    /// Computes a deterministic 64-bit FNV-1a hash from `title` and `author`.
    public static func fnv1a64(title: String, author: String = "") -> UInt64 {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let combined = "\(normalizedTitle)|\(normalizedAuthor)"
        var hash = offsetBasis
        for byte in combined.utf8 {
            hash ^= UInt64(byte)
            hash &*= prime
        }
        return hash
    }

    /// Selects one of the 5 collectible art motifs deterministically from `title` and `author`.
    public static func motif(title: String, author: String = "") -> GenerativeCoverMotif {
        let hash = fnv1a64(title: title, author: author)
        let all = GenerativeCoverMotif.allCases
        return all[Int(hash % UInt64(all.count))]
    }

    /// Extracts a normalized `[0, 1]` parameter from `seed` shifted by `salt`.
    public static func unitParameter(_ seed: UInt64, salt: UInt64) -> Double {
        var mixed = seed ^ (salt &* 0x9E37_79B9_7F4A_7C15)
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        mixed ^= (mixed >> 31)
        return Double(mixed & 0xFFFF) / 65535.0
    }
}

/// Collectible art-directed vector cover motifs for coverless EPUB and PDF documents.
public enum GenerativeCoverMotif: Int, Hashable, Sendable, CaseIterable {
    case celestialAstrolabe = 0
    case bauhausChromaticArches = 1
    case botanicalAcousticContours = 2
    case prismaticCrystalLattice = 3
    case horizonSoundscape = 4

    public var displayName: String {
        switch self {
        case .celestialAstrolabe: "Celestial Astrolabe"
        case .bauhausChromaticArches: "Bauhaus Chromatic Arches"
        case .botanicalAcousticContours: "Botanical Acoustic Contours"
        case .prismaticCrystalLattice: "Prismatic Crystal Lattice"
        case .horizonSoundscape: "Horizon Soundscape"
        }
    }
}

// MARK: - Vector Path Primitives

private enum VectorArtPrimitives {
    static func starPath(center: CGPoint, outerRadius: CGFloat, innerRadius: CGFloat, points: Int = 4) -> Path {
        var path = Path()
        let count = max(3, points)
        let totalVertices = count * 2
        for idx in 0..<totalVertices {
            let angle = (Double(idx) * .pi / Double(count)) - (.pi / 2.0)
            let radius = idx.isMultiple(of: 2) ? outerRadius : innerRadius
            let pt = CGPoint(
                x: center.x + CGFloat(cos(angle)) * radius,
                y: center.y + CGFloat(sin(angle)) * radius
            )
            if idx == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        return path
    }

    static func diamondPath(center: CGPoint, halfWidth: CGFloat, halfHeight: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y - halfHeight))
        path.addLine(to: CGPoint(x: center.x + halfWidth, y: center.y))
        path.addLine(to: CGPoint(x: center.x, y: center.y + halfHeight))
        path.addLine(to: CGPoint(x: center.x - halfWidth, y: center.y))
        path.closeSubpath()
        return path
    }
}

// MARK: - 1. Ambient Aurora Backdrop View

/// Density preset for ``AmbientAuroraBackdropView``.
public enum AmbientAuroraVariant: Hashable, Sendable {
    case studio
    case sidebar
    case margin
}

/// Slow-drifting translucent multi-stop Bezier aurora light curtains, delicate astrolabe compass arcs
/// with fine degree ticks, and softly twinkling floating micro-motes.
///
/// Honors Reduce Motion by rendering a poised static composition with zero continuous redraws.
public struct AmbientAuroraBackdropView: View {
    public let variant: AmbientAuroraVariant

    @ResolvedReaderThemeStyle private var style
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(variant: AmbientAuroraVariant = .studio) {
        self.variant = variant
    }

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || style.accessibility.reduceMotion
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: effectiveReduceMotion)) { timeline in
            let phase = effectiveReduceMotion ? 4.2 : timeline.date.timeIntervalSinceReferenceDate
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) { context, size in
                drawBackdrop(in: &context, size: size, time: phase)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawBackdrop(in context: inout GraphicsContext, size: CGSize, time: Double) {
        guard size.width > 16, size.height > 16 else { return }
        let palette = style.palette
        let isDark = palette.colorScheme == .dark
        let baseOpacity: Double = switch variant {
        case .studio: isDark ? 0.22 : 0.14
        case .sidebar: isDark ? 0.14 : 0.09
        case .margin: isDark ? 0.10 : 0.06
        }

        // 1. Multi-stop Bezier aurora light curtains
        let ribbonColors = [
            palette.auroraPrimary.color,
            palette.auroraSecondary.color,
            palette.auroraTertiary.color,
        ]
        for idx in 0..<3 {
            let dIdx = Double(idx)
            let speed = 0.16 + dIdx * 0.05
            let drift = sin(time * speed + dIdx * 1.9)
            let secondaryDrift = cos(time * (speed * 0.8) + dIdx * 1.2)

            let startY = size.height * CGFloat(0.18 + 0.24 * dIdx + 0.06 * drift)
            let endY = size.height * CGFloat(0.30 + 0.20 * dIdx - 0.07 * secondaryDrift)
            let thickness = max(44, min(size.width, size.height) * CGFloat(0.24 - dIdx * 0.03))

            var curtain = Path()
            let p0 = CGPoint(x: -20, y: startY)
            let c1 = CGPoint(
                x: size.width * CGFloat(0.32 + 0.08 * drift),
                y: startY - size.height * CGFloat(0.16 * secondaryDrift)
            )
            let c2 = CGPoint(
                x: size.width * CGFloat(0.68 - 0.07 * secondaryDrift),
                y: endY + size.height * CGFloat(0.15 * drift)
            )
            let p3 = CGPoint(x: size.width + 20, y: endY)

            curtain.move(to: p0)
            curtain.addCurve(to: p3, control1: c1, control2: c2)
            curtain.addLine(to: CGPoint(x: p3.x, y: p3.y + thickness))
            curtain.addCurve(
                to: CGPoint(x: p0.x, y: p0.y + thickness * 0.82),
                control1: CGPoint(x: c2.x, y: c2.y + thickness * 0.9),
                control2: CGPoint(x: c1.x, y: c1.y + thickness * 0.85)
            )
            curtain.closeSubpath()

            let primaryColor = ribbonColors[idx % ribbonColors.count]
            let nextColor = ribbonColors[(idx + 1) % ribbonColors.count]
            let alpha = baseOpacity * (1.0 - dIdx * 0.18)

            context.fill(
                curtain,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: primaryColor.opacity(0.0), location: 0.0),
                        .init(color: primaryColor.opacity(alpha), location: 0.28),
                        .init(color: nextColor.opacity(alpha * 0.85), location: 0.72),
                        .init(color: nextColor.opacity(0.0), location: 1.0),
                    ]),
                    startPoint: CGPoint(x: 0, y: startY),
                    endPoint: CGPoint(x: size.width, y: endY + thickness)
                )
            )
        }

        // 2. Geometric astrolabe / compass arcs with fine degree tick marks
        let arcCenter = CGPoint(
            x: variant == .sidebar ? size.width * 0.88 : size.width * 0.84,
            y: variant == .sidebar ? size.height * 0.14 : size.height * 0.18
        )
        let baseRadius = min(size.width, size.height) * (variant == .studio ? 0.42 : 0.34)
        if baseRadius > 28 {
            let strokeOpacity = isDark ? 0.18 : 0.15
            let arcRotation = time * 0.025

            for ring in 0..<2 {
                let r = baseRadius * CGFloat(1.0 - Double(ring) * 0.24)
                var arc = Path()
                arc.addArc(
                    center: arcCenter,
                    radius: r,
                    startAngle: .radians(0.35 + arcRotation * (ring == 0 ? 1 : -0.7)),
                    endAngle: .radians(2.65 + arcRotation * (ring == 0 ? 1 : -0.7)),
                    clockwise: false
                )
                context.stroke(
                    arc,
                    with: .color(palette.foilAccent.color.opacity(strokeOpacity * (ring == 0 ? 1.0 : 0.75))),
                    style: StrokeStyle(
                        lineWidth: ring == 0 ? 1.0 : 0.75,
                        dash: ring == 0 ? [] : [4, 5]
                    )
                )
            }

            // Fine astrolabe degree ticks along outer arc
            let tickCount = variant == .studio ? 18 : 10
            var ticks = Path()
            for tIdx in 0..<tickCount {
                let angle = 0.42 + Double(tIdx) * (2.1 / Double(max(1, tickCount - 1))) + arcRotation
                let innerR = baseRadius - (tIdx.isMultiple(of: 3) ? 6 : 3)
                let outerR = baseRadius + (tIdx.isMultiple(of: 3) ? 3 : 1.5)
                let cosA = CGFloat(cos(angle))
                let sinA = CGFloat(sin(angle))
                ticks.move(to: CGPoint(x: arcCenter.x + cosA * innerR, y: arcCenter.y + sinA * innerR))
                ticks.addLine(to: CGPoint(x: arcCenter.x + cosA * outerR, y: arcCenter.y + sinA * outerR))
            }
            context.stroke(
                ticks,
                with: .color(palette.foilAccent.color.opacity(strokeOpacity * 0.85)),
                lineWidth: 0.85
            )
        }

        // 3. Softly twinkling floating micro-motes
        let moteCount: Int = switch variant {
        case .studio: 14
        case .sidebar: 7
        case .margin: 5
        }
        for mIdx in 0..<moteCount {
            let seed = UInt64(mIdx + 1) &* 0x517C_C1B7_2722_0A95
            let nx = GenerativeCoverArtSeed.unitParameter(seed, salt: 11)
            let ny = GenerativeCoverArtSeed.unitParameter(seed, salt: 29)
            let twinkle = 0.45 + 0.55 * sin(time * (0.7 + Double(mIdx % 5) * 0.22) + Double(mIdx) * 1.3)
            let driftY = sin(time * 0.28 + Double(mIdx)) * 6.0

            let pt = CGPoint(
                x: size.width * CGFloat(0.06 + nx * 0.88),
                y: size.height * CGFloat(0.08 + ny * 0.84) + CGFloat(driftY)
            )
            let radius: CGFloat = mIdx.isMultiple(of: 4) ? 2.6 : 1.4
            let moteColor = mIdx.isMultiple(of: 2) ? palette.foilAccent.color : palette.auroraPrimary.color
            let moteAlpha = (isDark ? 0.34 : 0.24) * twinkle

            if mIdx.isMultiple(of: 4) {
                let star = VectorArtPrimitives.starPath(
                    center: pt,
                    outerRadius: radius * 1.5,
                    innerRadius: radius * 0.52
                )
                context.fill(star, with: .color(moteColor.opacity(moteAlpha)))
            } else {
                let rect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect), with: .color(moteColor.opacity(moteAlpha)))
            }
        }
    }
}

// MARK: - 2. Generative Book Cover Art & 3D Hardcover Spine Bevel

/// Deterministic art-directed hardcover generator seeded by 64-bit FNV-1a hash of `title + author`.
///
/// Renders 5 distinct collectible vector motifs (*Celestial Astrolabe*, *Bauhaus Chromatic Arches*,
/// *Botanical Acoustic Contours*, *Prismatic Crystal Lattice*, *Horizon Soundscape*) complete with
/// a realistic 3D hardcover French-joint spine groove, metallic foil corner filigree, double-line
/// embossed frame, and crisp typographic monogram badge.
public struct GenerativeBookCoverArtView: View {
    public let title: String
    public let author: String
    public let monogram: String
    public let formatLabel: String?
    public let spineWidth: CGFloat
    public let isCompact: Bool

    @ResolvedReaderThemeStyle private var style

    public init(
        title: String,
        author: String = "",
        monogram: String,
        formatLabel: String? = nil,
        spineWidth: CGFloat = 6.0,
        isCompact: Bool = false
    ) {
        self.title = title
        self.author = author
        self.monogram = monogram
        self.formatLabel = formatLabel
        self.spineWidth = spineWidth
        self.isCompact = isCompact
    }

    public var motif: GenerativeCoverMotif {
        GenerativeCoverArtSeed.motif(title: title, author: author)
    }

    public var seed: UInt64 {
        GenerativeCoverArtSeed.fnv1a64(title: title, author: author)
    }

    public var body: some View {
        let palette = style.palette
        let activeSeed = seed
        let activeMotif = motif

        ZStack {
            Canvas(opaque: true, colorMode: .linear, rendersAsynchronously: false) { context, size in
                drawCoverCanvas(
                    in: &context,
                    size: size,
                    palette: palette,
                    motif: activeMotif,
                    seed: activeSeed
                )
            }

            // Typographic monogram medallion & format crest
            coverTypographyOverlay(palette: palette)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func coverTypographyOverlay(palette: ReaderColorPalette) -> some View {
        GeometryReader { proxy in
            let faceWidth = max(12, proxy.size.width - spineWidth)
            let height = proxy.size.height
            let isLarge = height >= 100
            let badgeSize = min(faceWidth * (isCompact ? 0.68 : 0.56), height * (isLarge ? 0.36 : 0.42))

            VStack(spacing: 0) {
                if !isCompact, let formatLabel, !formatLabel.isEmpty {
                    Text(formatLabel)
                        .font(.system(size: isLarge ? 9.5 : 7.5, weight: .bold, design: .rounded))
                        .tracking(isLarge ? 1.1 : 0.6)
                        .foregroundStyle(palette.text.color.opacity(0.92))
                        .padding(.horizontal, isLarge ? 6 : 4)
                        .padding(.vertical, isLarge ? 2 : 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.surface.color.opacity(0.84))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(palette.foilAccent.color.opacity(0.65), lineWidth: 0.75)
                        )
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, isLarge ? 11 : 6)
                }

                Spacer(minLength: 0)

                // Embossed monogram medallion
                ZStack {
                    Circle()
                        .fill(palette.surface.color.opacity(0.88))
                    Circle()
                        .strokeBorder(palette.foilAccent.color.opacity(0.88), lineWidth: isLarge ? 1.3 : 0.9)
                    if isLarge {
                        Circle()
                            .inset(by: 3)
                            .strokeBorder(palette.accent.color.opacity(0.45), lineWidth: 0.7)
                    }
                    Text(monogram)
                        .font(
                            style.typography.readerSwiftUIFont(
                                size: max(9, (badgeSize * (isCompact ? 0.54 : 0.46)).rounded()),
                                bold: true
                            )
                        )
                        .foregroundStyle(palette.text.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .padding(.horizontal, 2)
                }
                .frame(width: max(16, badgeSize), height: max(16, badgeSize))

                Spacer(minLength: 0)

                if isLarge {
                    // Subtle motif edition bar at foot
                    Capsule(style: .continuous)
                        .fill(palette.foilAccent.color.opacity(0.72))
                        .frame(width: min(36, faceWidth * 0.42), height: 1.5)
                        .padding(.bottom, 11)
                }
            }
            .padding(.leading, spineWidth + 2)
            .padding(.trailing, 2)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func drawCoverCanvas(
        in context: inout GraphicsContext,
        size: CGSize,
        palette: ReaderColorPalette,
        motif: GenerativeCoverMotif,
        seed: UInt64
    ) {
        guard size.width > 6, size.height > 6 else { return }
        let isDark = palette.colorScheme == .dark
        let p1 = GenerativeCoverArtSeed.unitParameter(seed, salt: 3)
        let p2 = GenerativeCoverArtSeed.unitParameter(seed, salt: 7)

        // Base cloth cover gradient
        let baseTop = palette.surfaceAlt.blended(toward: palette.auroraPrimary, fraction: isDark ? 0.24 : 0.16)
        let baseBottom = palette.surface.blended(toward: palette.auroraSecondary, fraction: isDark ? 0.28 : 0.18)
        let fullRect = CGRect(origin: .zero, size: size)
        context.fill(
            Path(fullRect),
            with: .linearGradient(
                Gradient(colors: [baseTop.color, baseBottom.color]),
                startPoint: CGPoint(x: spineWidth, y: 0),
                endPoint: CGPoint(x: size.width, y: size.height)
            )
        )

        // Cover face region (to the right of the French-joint spine)
        let faceRect = CGRect(
            x: spineWidth,
            y: 0,
            width: max(4, size.width - spineWidth),
            height: size.height
        )

        // Clip motif artwork cleanly to the cover face
        var motifLayer = context
        motifLayer.clip(to: Path(faceRect))
        switch motif {
        case .celestialAstrolabe:
            drawCelestialAstrolabe(in: &motifLayer, rect: faceRect, palette: palette, p1: p1, p2: p2)
        case .bauhausChromaticArches:
            drawBauhausArches(in: &motifLayer, rect: faceRect, palette: palette, p1: p1, p2: p2)
        case .botanicalAcousticContours:
            drawBotanicalContours(in: &motifLayer, rect: faceRect, palette: palette, p1: p1, p2: p2)
        case .prismaticCrystalLattice:
            drawPrismaticLattice(in: &motifLayer, rect: faceRect, palette: palette, p1: p1, p2: p2)
        case .horizonSoundscape:
            drawHorizonSoundscape(in: &motifLayer, rect: faceRect, palette: palette, p1: p1, p2: p2)
        }

        // Embossed double-line frame & metallic foil corner filigree (scaled to cover size)
        if !isCompact && faceRect.width >= 34 && faceRect.height >= 48 {
            drawEmbossedFiligreeFrame(in: &context, faceRect: faceRect, palette: palette)
        }

        // 3D Hardcover Spine & French-Joint Groove
        HardcoverSpinePainter.drawSpine(
            in: &context,
            size: size,
            spineWidth: spineWidth,
            palette: palette
        )
    }

    private func drawCelestialAstrolabe(
        in context: inout GraphicsContext,
        rect: CGRect,
        palette: ReaderColorPalette,
        p1: Double,
        p2: Double
    ) {
        let center = CGPoint(
            x: rect.midX,
            y: rect.midY + rect.height * CGFloat((p1 - 0.5) * 0.08)
        )
        let maxR = min(rect.width, rect.height) * 0.44
        let ringColor = palette.foilAccent.color
        let glowColor = palette.auroraPrimary.color

        // Radial nebula glow
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - maxR, y: center.y - maxR, width: maxR * 2, height: maxR * 2)),
            with: .radialGradient(
                Gradient(colors: [glowColor.opacity(0.32), palette.auroraSecondary.color.opacity(0.12), .clear]),
                center: center,
                startRadius: 0,
                endRadius: maxR * 1.15
            )
        )

        // Concentric orbital rings
        for (idx, factor) in [1.0, 0.76, 0.52].enumerated() {
            let r = maxR * CGFloat(factor)
            let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            context.stroke(
                circle,
                with: .color(ringColor.opacity(0.55 - Double(idx) * 0.12)),
                style: StrokeStyle(lineWidth: idx == 0 ? 1.1 : 0.8, dash: idx == 1 ? [3, 3] : [])
            )
        }

        // Golden-ratio crosshairs
        var cross = Path()
        cross.move(to: CGPoint(x: center.x - maxR * 1.12, y: center.y))
        cross.addLine(to: CGPoint(x: center.x + maxR * 1.12, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: center.y - maxR * 1.25))
        cross.addLine(to: CGPoint(x: center.x, y: center.y + maxR * 1.25))
        context.stroke(cross, with: .color(ringColor.opacity(0.34)), lineWidth: 0.75)

        // Orbital star nodes & crescent phase
        for node in 0..<4 {
            let angle = p2 * .pi * 2.0 + Double(node) * (.pi * 0.5 + 0.28)
            let r = maxR * (node.isMultiple(of: 2) ? 1.0 : 0.76)
            let pt = CGPoint(x: center.x + CGFloat(cos(angle)) * r, y: center.y + CGFloat(sin(angle)) * r)
            let star = VectorArtPrimitives.starPath(center: pt, outerRadius: isCompact ? 2.4 : 4.2, innerRadius: isCompact ? 0.9 : 1.5)
            context.fill(star, with: .color(palette.foilAccent.color.opacity(0.88)))
        }
    }

    private func drawBauhausArches(
        in context: inout GraphicsContext,
        rect: CGRect,
        palette: ReaderColorPalette,
        p1: Double,
        p2: Double
    ) {
        // Overlapping geometric half-domes
        let archW = rect.width * 0.84
        let archH = rect.height * 0.56
        let archRect1 = CGRect(x: rect.midX - archW * 0.5, y: rect.maxY - archH, width: archW, height: archH * 1.1)
        let archPath1 = Path(roundedRect: archRect1, cornerRadius: archW * 0.5)
        context.fill(archPath1, with: .color(palette.auroraPrimary.color.opacity(0.34)))

        let archW2 = rect.width * 0.62
        let archH2 = rect.height * 0.42
        let offset = CGFloat((p1 - 0.5) * 0.18) * rect.width
        let archRect2 = CGRect(x: rect.midX - archW2 * 0.5 + offset, y: rect.maxY - archH2, width: archW2, height: archH2 * 1.1)
        context.fill(
            Path(roundedRect: archRect2, cornerRadius: archW2 * 0.5),
            with: .color(palette.auroraSecondary.color.opacity(0.36))
        )

        // Offset chromatic orb
        let orbR = min(rect.width, rect.height) * 0.22
        let orbCenter = CGPoint(
            x: rect.midX + CGFloat((0.5 - p2) * 0.24) * rect.width,
            y: rect.minY + rect.height * 0.28
        )
        context.fill(
            Path(ellipseIn: CGRect(x: orbCenter.x - orbR, y: orbCenter.y - orbR, width: orbR * 2, height: orbR * 2)),
            with: .color(palette.auroraTertiary.color.opacity(0.46))
        )

        // Diagonal architectural beam
        var beam = Path()
        beam.move(to: CGPoint(x: rect.minX, y: rect.maxY * 0.82))
        beam.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.18))
        context.stroke(beam, with: .color(palette.foilAccent.color.opacity(0.55)), lineWidth: isCompact ? 1.2 : 2.0)
    }

    private func drawBotanicalContours(
        in context: inout GraphicsContext,
        rect: CGRect,
        palette: ReaderColorPalette,
        p1: Double,
        p2: Double
    ) {
        let ridgeCount = isCompact ? 4 : 7
        for idx in 0..<ridgeCount {
            let t = Double(idx) / Double(max(1, ridgeCount - 1))
            let baseY = rect.minY + rect.height * CGFloat(0.18 + t * 0.72)
            let amp = rect.height * CGFloat(0.06 + 0.04 * sin(t * .pi + p1 * 2.0))

            var wave = Path()
            wave.move(to: CGPoint(x: rect.minX - 2, y: baseY))
            wave.addCurve(
                to: CGPoint(x: rect.maxX + 2, y: baseY - amp * 0.4),
                control1: CGPoint(x: rect.minX + rect.width * 0.34, y: baseY - amp * 1.4),
                control2: CGPoint(x: rect.minX + rect.width * 0.68, y: baseY + amp * 1.3)
            )
            let strokeColor = idx.isMultiple(of: 2) ? palette.auroraPrimary.color : palette.auroraSecondary.color
            context.stroke(
                wave,
                with: .color(strokeColor.opacity(0.42 + t * 0.22)),
                lineWidth: isCompact ? 1.0 : 1.35
            )
        }

        // Organic central botanical stem & acoustic leaf pairs
        var stem = Path()
        let stemTop = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.16)
        let stemBottom = CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.12)
        stem.move(to: stemBottom)
        stem.addQuadCurve(
            to: stemTop,
            control: CGPoint(x: rect.midX + rect.width * CGFloat((p2 - 0.5) * 0.18), y: rect.midY)
        )
        context.stroke(stem, with: .color(palette.foilAccent.color.opacity(0.62)), lineWidth: 1.1)

        let leafCount = isCompact ? 2 : 3
        for lIdx in 0..<leafCount {
            let ly = rect.minY + rect.height * CGFloat(0.28 + Double(lIdx) * 0.22)
            let span = rect.width * CGFloat(0.24 - Double(lIdx) * 0.03)
            for sign: CGFloat in [-1, 1] {
                var leaf = Path()
                let origin = CGPoint(x: rect.midX, y: ly)
                let tip = CGPoint(x: rect.midX + sign * span, y: ly - rect.height * 0.07)
                leaf.move(to: origin)
                leaf.addQuadCurve(to: tip, control: CGPoint(x: origin.x + sign * span * 0.35, y: ly - rect.height * 0.09))
                leaf.addQuadCurve(to: origin, control: CGPoint(x: origin.x + sign * span * 0.65, y: ly + rect.height * 0.02))
                context.fill(leaf, with: .color(palette.foilAccent.color.opacity(0.32)))
            }
        }
    }

    private func drawPrismaticLattice(
        in context: inout GraphicsContext,
        rect: CGRect,
        palette: ReaderColorPalette,
        p1: Double,
        p2: Double
    ) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outerW = rect.width * 0.42
        let outerH = rect.height * 0.40

        // Inner sacred-geometry radial glow
        context.fill(
            VectorArtPrimitives.diamondPath(center: center, halfWidth: outerW * 1.1, halfHeight: outerH * 1.1),
            with: .radialGradient(
                Gradient(colors: [
                    palette.auroraPrimary.color.opacity(0.42),
                    palette.auroraTertiary.color.opacity(0.18),
                    .clear,
                ]),
                center: center,
                startRadius: 0,
                endRadius: max(outerW, outerH) * 1.15
            )
        )

        // Faceted concentric diamonds & ray lines
        for (idx, scale) in [1.0, 0.70, 0.42].enumerated() {
            let dPath = VectorArtPrimitives.diamondPath(
                center: center,
                halfWidth: outerW * CGFloat(scale),
                halfHeight: outerH * CGFloat(scale)
            )
            let color = idx == 1 ? palette.auroraSecondary.color : palette.foilAccent.color
            context.stroke(dPath, with: .color(color.opacity(0.58 - Double(idx) * 0.1)), lineWidth: idx == 0 ? 1.2 : 0.85)
        }

        // Diagonal crystal refraction rays
        var rays = Path()
        let rayCount = isCompact ? 4 : 8
        for rIdx in 0..<rayCount {
            let angle = (Double(rIdx) * .pi * 2.0 / Double(rayCount)) + p1 * 0.35 + p2 * 0.15
            let len = max(outerW, outerH) * 1.15
            rays.move(to: center)
            rays.addLine(to: CGPoint(x: center.x + CGFloat(cos(angle)) * len, y: center.y + CGFloat(sin(angle)) * len))
        }
        context.stroke(rays, with: .color(palette.foilAccent.color.opacity(0.26)), lineWidth: 0.75)
    }

    private func drawHorizonSoundscape(
        in context: inout GraphicsContext,
        rect: CGRect,
        palette: ReaderColorPalette,
        p1: Double,
        p2: Double
    ) {
        let horizonY = rect.minY + rect.height * CGFloat(0.46 + (p1 - 0.5) * 0.08)
        let sunRadius = min(rect.width, rect.height) * 0.24
        let sunCenter = CGPoint(
            x: rect.midX + rect.width * CGFloat((p2 - 0.5) * 0.14),
            y: horizonY - sunRadius * 0.18
        )

        // Rising sun/moon orb clipped above horizon
        var skyLayer = context
        skyLayer.clip(to: Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: horizonY - rect.minY)))
        let orbRect = CGRect(
            x: sunCenter.x - sunRadius,
            y: sunCenter.y - sunRadius,
            width: sunRadius * 2,
            height: sunRadius * 2
        )
        skyLayer.fill(
            Path(ellipseIn: orbRect),
            with: .linearGradient(
                Gradient(colors: [palette.foilAccent.color.opacity(0.85), palette.auroraPrimary.color.opacity(0.55)]),
                startPoint: CGPoint(x: sunCenter.x, y: orbRect.minY),
                endPoint: CGPoint(x: sunCenter.x, y: horizonY)
            )
        )

        // Horizon line
        var horizon = Path()
        horizon.move(to: CGPoint(x: rect.minX, y: horizonY))
        horizon.addLine(to: CGPoint(x: rect.maxX, y: horizonY))
        context.stroke(horizon, with: .color(palette.foilAccent.color.opacity(0.65)), lineWidth: 1.0)

        // Graduated horizontal acoustic reflection ripples below horizon
        let rippleCount = isCompact ? 4 : 7
        for rIdx in 0..<rippleCount {
            let frac = Double(rIdx + 1) / Double(rippleCount + 1)
            let y = horizonY + (rect.maxY - horizonY) * CGFloat(frac * 0.84)
            let halfSpan = rect.width * CGFloat(0.42 * (1.0 - frac * 0.45))
            var ripple = Path()
            ripple.move(to: CGPoint(x: sunCenter.x - halfSpan, y: y))
            ripple.addLine(to: CGPoint(x: sunCenter.x + halfSpan, y: y))
            let color = rIdx.isMultiple(of: 2) ? palette.foilAccent.color : palette.auroraSecondary.color
            context.stroke(
                ripple,
                with: .color(color.opacity(0.68 * (1.0 - frac * 0.55))),
                style: StrokeStyle(lineWidth: isCompact ? 1.0 : 1.4, lineCap: .round)
            )
        }
    }

    private func drawEmbossedFiligreeFrame(
        in context: inout GraphicsContext,
        faceRect: CGRect,
        palette: ReaderColorPalette
    ) {
        let inset: CGFloat = faceRect.height >= 100 ? 6.5 : 4.0
        let frameRect = faceRect.insetBy(dx: inset, dy: inset)
        guard frameRect.width > 12, frameRect.height > 12 else { return }

        let foil = palette.foilAccent.color
        let outerFrame = Path(roundedRect: frameRect, cornerRadius: 3)
        context.stroke(outerFrame, with: .color(foil.opacity(0.55)), lineWidth: 0.85)

        if faceRect.height >= 100 {
            let innerRect = frameRect.insetBy(dx: 2.5, dy: 2.5)
            context.stroke(
                Path(roundedRect: innerRect, cornerRadius: 2),
                with: .color(foil.opacity(0.32)),
                lineWidth: 0.6
            )

            // Corner diamond pips
            let corners = [
                CGPoint(x: frameRect.minX + 4, y: frameRect.minY + 4),
                CGPoint(x: frameRect.maxX - 4, y: frameRect.minY + 4),
                CGPoint(x: frameRect.minX + 4, y: frameRect.maxY - 4),
                CGPoint(x: frameRect.maxX - 4, y: frameRect.maxY - 4),
            ]
            for pt in corners {
                let pip = VectorArtPrimitives.diamondPath(center: pt, halfWidth: 2.0, halfHeight: 2.0)
                context.fill(pip, with: .color(foil.opacity(0.82)))
            }
        }
    }
}

/// Shared painter & overlay rendering a realistic 3D hardcover French-joint spine groove and specular sweep.
public enum HardcoverSpinePainter {
    public static func drawSpine(
        in context: inout GraphicsContext,
        size: CGSize,
        spineWidth: CGFloat,
        palette: ReaderColorPalette
    ) {
        guard spineWidth > 1, size.height > 2 else { return }
        let isDark = palette.colorScheme == .dark
        let spineRect = CGRect(x: 0, y: 0, width: spineWidth, height: size.height)

        let spineLead = palette.accent.blended(toward: palette.foilAccent, fraction: 0.25)
        let spineCore = palette.accent.blended(toward: palette.background, fraction: isDark ? 0.35 : 0.18)

        context.fill(
            Path(spineRect),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: palette.glassHighlight.color.opacity(isDark ? 0.30 : 0.45), location: 0.0),
                    .init(color: spineLead.color.opacity(0.92), location: 0.25),
                    .init(color: spineCore.color, location: 0.82),
                    .init(color: Color.black.opacity(isDark ? 0.55 : 0.28), location: 1.0),
                ]),
                startPoint: .zero,
                endPoint: CGPoint(x: spineWidth, y: 0)
            )
        )

        // French-joint shadow groove + specular foil crease
        let grooveRect = CGRect(x: spineWidth, y: 0, width: 1.4, height: size.height)
        context.fill(Path(grooveRect), with: .color(Color.black.opacity(isDark ? 0.48 : 0.22)))

        let ridgeRect = CGRect(x: spineWidth + 1.4, y: 0, width: 0.8, height: size.height)
        context.fill(Path(ridgeRect), with: .color(palette.foilAccent.color.opacity(isDark ? 0.42 : 0.55)))
    }
}

/// Overlay applying a 3D hardcover French-joint spine bevel and interactive specular light sweep
/// onto raster cover images as well as generative book covers.
public struct HardcoverBevelOverlayView: View {
    public let spineWidth: CGFloat
    public let isHighlighted: Bool
    public let showSpine: Bool

    @ResolvedReaderThemeStyle private var style

    public init(spineWidth: CGFloat, isHighlighted: Bool = false, showSpine: Bool = true) {
        self.spineWidth = spineWidth
        self.isHighlighted = isHighlighted
        self.showSpine = showSpine
    }

    public var body: some View {
        let palette = style.palette
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            if showSpine {
                HardcoverSpinePainter.drawSpine(
                    in: &context,
                    size: size,
                    spineWidth: spineWidth,
                    palette: palette
                )
            } else {
                // Subtle left hinge shading over raster covers
                let hingeRect = CGRect(x: 0, y: 0, width: max(4, spineWidth * 1.2), height: size.height)
                context.fill(
                    Path(hingeRect),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: palette.glassHighlight.color.opacity(0.32), location: 0.0),
                            .init(color: Color.black.opacity(0.28), location: 0.65),
                            .init(color: palette.glassHighlight.color.opacity(0.18), location: 0.85),
                            .init(color: .clear, location: 1.0),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: hingeRect.maxX, y: 0)
                    )
                )
            }

            if isHighlighted {
                // Diagonal grazing light sheen on hover
                var sheen = Path()
                sheen.move(to: CGPoint(x: size.width * 0.12, y: 0))
                sheen.addLine(to: CGPoint(x: size.width * 0.56, y: 0))
                sheen.addLine(to: CGPoint(x: size.width * 0.24, y: size.height))
                sheen.addLine(to: CGPoint(x: -size.width * 0.10, y: size.height))
                sheen.closeSubpath()

                context.fill(
                    sheen,
                    with: .linearGradient(
                        Gradient(colors: [
                            palette.glassHighlight.color.opacity(0.0),
                            palette.glassHighlight.color.opacity(0.24),
                            palette.foilAccent.color.opacity(0.10),
                            .clear,
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: size.width * 0.6, y: size.height)
                    )
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 3. Live Harmonic Oscilloscope View

/// Real-time 60fps Dual-Ribbon Bezier Oscilloscope & Harmonic Spectrum Canvas for the playback transport deck.
///
/// - When `playbackState == .playing`: multi-harmonic phase-modulated dual sine/cosine Bezier ribbons,
///   mirrored lower reflection, harmonic micro-bars, and glowing center filament scaled by `speed`.
/// - When `playbackState == .buffering`: orbital traveling light wave shimmer.
/// - When paused or idle: calm, poised low-amplitude horizon line with delicate harmonic nodes.
public struct LiveHarmonicOscilloscopeView: View {
    public let playbackState: PlaybackState
    public let speed: Double
    public let isMuted: Bool

    @ResolvedReaderThemeStyle private var style
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        playbackState: PlaybackState,
        speed: Double = 1.0,
        isMuted: Bool = false
    ) {
        self.playbackState = playbackState
        self.speed = speed.isFinite ? min(max(speed, 0.5), 2.0) : 1.0
        self.isMuted = isMuted
    }

    /// Determines whether the 60fps `TimelineView` should actively tick.
    ///
    /// Pauses cleanly at `0 fps` whenever Reduce Motion is enabled, playback is idle/paused,
    /// or active playback is muted (which renders the static resting horizon).
    nonisolated public static func shouldAnimateTimeline(
        playbackState: PlaybackState,
        isMuted: Bool,
        reduceMotion: Bool
    ) -> Bool {
        !reduceMotion && (playbackState == .buffering || (playbackState == .playing && !isMuted))
    }

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || style.accessibility.reduceMotion
    }

    private var shouldAnimate: Bool {
        Self.shouldAnimateTimeline(
            playbackState: playbackState,
            isMuted: isMuted,
            reduceMotion: effectiveReduceMotion
        )
    }

    public var body: some View {
        let isPaused = effectiveReduceMotion || (playbackState != .buffering && (playbackState != .playing || isMuted))
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: isPaused)) { timeline in
            let seconds = !isPaused ? timeline.date.timeIntervalSinceReferenceDate : 1.35
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                drawOscilloscope(in: &context, size: size, seconds: seconds)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawOscilloscope(in context: inout GraphicsContext, size: CGSize, seconds: Double) {
        guard size.width > 12, size.height > 8 else { return }
        let palette = style.palette
        let midY = size.height * 0.5
        let maxAmp = size.height * 0.42
        let rateFactor = 0.72 + (speed - 0.5) * 0.65

        // Center glowing horizon filament
        var horizon = Path()
        horizon.move(to: CGPoint(x: 2, y: midY))
        horizon.addLine(to: CGPoint(x: size.width - 2, y: midY))
        context.stroke(
            horizon,
            with: .linearGradient(
                Gradient(colors: [
                    palette.accent.color.opacity(0.05),
                    palette.accent.color.opacity(playbackState == .playing && !isMuted ? 0.52 : 0.24),
                    palette.accentSecondary.color.opacity(playbackState == .playing && !isMuted ? 0.52 : 0.24),
                    palette.accent.color.opacity(0.05),
                ]),
                startPoint: CGPoint(x: 0, y: midY),
                endPoint: CGPoint(x: size.width, y: midY)
            ),
            lineWidth: 1.0
        )

        let sampleCount = max(20, min(64, Int(size.width / 3.0)))

        switch playbackState {
        case .playing where !isMuted:
            let phaseA = seconds * 4.4 * rateFactor
            let phaseB = -seconds * 3.1 * rateFactor + 1.1

            let primaryPath = ribbonPath(
                size: size,
                samples: sampleCount,
                amplitude: maxAmp,
                phase: phaseA,
                freqA: 2.6,
                freqB: 5.3,
                invert: false
            )
            let secondaryPath = ribbonPath(
                size: size,
                samples: sampleCount,
                amplitude: maxAmp * 0.74,
                phase: phaseB,
                freqA: 3.4,
                freqB: 6.8,
                invert: false
            )
            let reflectionPath = ribbonPath(
                size: size,
                samples: sampleCount,
                amplitude: maxAmp * 0.45,
                phase: phaseA + 0.4,
                freqA: 2.6,
                freqB: 5.3,
                invert: true
            )

            // Subtle mirrored harmonic fill
            var filledWave = primaryPath
            filledWave.addLine(to: CGPoint(x: size.width - 2, y: midY))
            filledWave.addLine(to: CGPoint(x: 2, y: midY))
            filledWave.closeSubpath()
            context.fill(
                filledWave,
                with: .linearGradient(
                    Gradient(colors: [
                        palette.auroraPrimary.color.opacity(0.24),
                        palette.auroraSecondary.color.opacity(0.04),
                    ]),
                    startPoint: CGPoint(x: size.width * 0.5, y: 0),
                    endPoint: CGPoint(x: size.width * 0.5, y: size.height)
                )
            )

            context.stroke(
                reflectionPath,
                with: .color(palette.auroraTertiary.color.opacity(0.32)),
                style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round)
            )
            context.stroke(
                secondaryPath,
                with: .color(palette.accentSecondary.color.opacity(0.75)),
                style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
            )
            context.stroke(
                primaryPath,
                with: .linearGradient(
                    Gradient(colors: [
                        palette.accent.color.opacity(0.35),
                        palette.accent.color,
                        palette.foilAccent.color,
                        palette.accent.color.opacity(0.35),
                    ]),
                    startPoint: CGPoint(x: 0, y: midY),
                    endPoint: CGPoint(x: size.width, y: midY)
                ),
                style: StrokeStyle(lineWidth: 1.85, lineCap: .round, lineJoin: .round)
            )

        case .buffering:
            // Orbital traveling light-wave shimmer
            let shimmerCenter = effectiveReduceMotion
                ? 0.5
                : (0.5 + 0.42 * sin(seconds * 2.4))
            let shimmerPath = ribbonPath(
                size: size,
                samples: sampleCount,
                amplitude: maxAmp * 0.46,
                phase: seconds * 2.8,
                freqA: 2.0,
                freqB: 4.0,
                invert: false
            )
            context.stroke(
                shimmerPath,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: palette.accent.color.opacity(0.12), location: 0.0),
                        .init(color: palette.auroraSecondary.color.opacity(0.85), location: max(0.05, min(0.95, shimmerCenter))),
                        .init(color: palette.accent.color.opacity(0.12), location: 1.0),
                    ]),
                    startPoint: CGPoint(x: 0, y: midY),
                    endPoint: CGPoint(x: size.width, y: midY)
                ),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
            )

            let orbX = 4 + (size.width - 8) * CGFloat(shimmerCenter)
            let orbRect = CGRect(x: orbX - 2.5, y: midY - 2.5, width: 5, height: 5)
            context.fill(Path(ellipseIn: orbRect), with: .color(palette.foilAccent.color))

        default:
            // Calm, poised low-amplitude horizon wave with delicate harmonic nodes
            let restingPath = ribbonPath(
                size: size,
                samples: sampleCount,
                amplitude: maxAmp * 0.22,
                phase: 0.8,
                freqA: 1.8,
                freqB: 3.2,
                invert: false
            )
            context.stroke(
                restingPath,
                with: .color(palette.textMuted.color.opacity(0.45)),
                style: StrokeStyle(lineWidth: 1.15, lineCap: .round)
            )

            for frac in [0.25, 0.5, 0.75] {
                let nx = size.width * CGFloat(frac)
                let dotRect = CGRect(x: nx - 1.5, y: midY - 1.5, width: 3, height: 3)
                context.fill(
                    Path(ellipseIn: dotRect),
                    with: .color(palette.accent.color.opacity(playbackState == .paused ? 0.75 : 0.42))
                )
            }
        }
    }

    private func ribbonPath(
        size: CGSize,
        samples: Int,
        amplitude: CGFloat,
        phase: Double,
        freqA: Double,
        freqB: Double,
        invert: Bool
    ) -> Path {
        let midY = size.height * 0.5
        let usableWidth = max(4, size.width - 4)
        let sign: CGFloat = invert ? -1.0 : 1.0
        var path = Path()

        var previous = CGPoint(x: 2, y: midY)
        path.move(to: previous)

        for idx in 1...samples {
            let t = Double(idx) / Double(samples)
            // Smooth Hann window envelope so both ends taper cleanly to the horizon
            let envelope = sin(t * .pi)
            let shapedEnvelope = envelope * envelope
            let harmonic = 0.65 * sin(t * .pi * 2.0 * freqA + phase)
                + 0.35 * cos(t * .pi * 2.0 * freqB - phase * 0.72)
            let y = midY + sign * amplitude * CGFloat(shapedEnvelope * harmonic)
            let current = CGPoint(x: 2 + usableWidth * CGFloat(t), y: y)
            let midPoint = CGPoint(x: (previous.x + current.x) * 0.5, y: (previous.y + current.y) * 0.5)
            path.addQuadCurve(to: midPoint, control: previous)
            previous = current
        }
        path.addLine(to: previous)
        return path
    }
}

// MARK: - 4. Editorial Chapter Crest, Radial Progress Ring & Ornamental Filigree Divider

/// Crisp circular progress ring gauge with multi-tone gradient arc and glowing endpoint jewel.
public struct RadialProgressRingGauge: View {
    public let fraction: Double
    public let diameter: CGFloat
    public let lineWidth: CGFloat
    public let showsCenterDiamond: Bool

    @ResolvedReaderThemeStyle private var style

    public init(
        fraction: Double,
        diameter: CGFloat = 20,
        lineWidth: CGFloat = 2.4,
        showsCenterDiamond: Bool = true
    ) {
        self.fraction = fraction.isFinite ? min(max(fraction, 0.0), 1.0) : 0.0
        self.diameter = diameter
        self.lineWidth = lineWidth
        self.showsCenterDiamond = showsCenterDiamond
    }

    public var body: some View {
        let palette = style.palette
        ZStack {
            Circle()
                .stroke(palette.border.color.opacity(0.65), lineWidth: lineWidth)

            Circle()
                .trim(from: 0, to: CGFloat(max(fraction, 0.03)))
                .stroke(
                    AngularGradient(
                        colors: [
                            palette.accent.color,
                            palette.accentSecondary.color,
                            palette.foilAccent.color,
                            palette.accent.color,
                        ],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            if showsCenterDiamond {
                Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                    let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                    let r = min(size.width, size.height) * 0.19
                    let star = VectorArtPrimitives.starPath(center: center, outerRadius: r, innerRadius: r * 0.45)
                    context.fill(star, with: .color(palette.foilAccent.color))
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Bespoke vector chapter ornament pairing an astrolabe star crest with a radial progress ring gauge.
public struct EditorialChapterCrestView: View {
    public let progressFraction: Double
    public let isRecognizingOCR: Bool

    @ResolvedReaderThemeStyle private var style

    public init(progressFraction: Double = 0.0, isRecognizingOCR: Bool = false) {
        self.progressFraction = progressFraction
        self.isRecognizingOCR = isRecognizingOCR
    }

    public var body: some View {
        let palette = style.palette
        HStack(spacing: 6) {
            RadialProgressRingGauge(
                fraction: progressFraction,
                diameter: 20,
                lineWidth: 2.2,
                showsCenterDiamond: true
            )

            // Tapered calligraphic rule with orbital pip
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                let midY = size.height * 0.5
                var wing = Path()
                wing.move(to: CGPoint(x: 0, y: midY - 1.2))
                wing.addLine(to: CGPoint(x: size.width - 3, y: midY))
                wing.addLine(to: CGPoint(x: 0, y: midY + 1.2))
                wing.closeSubpath()
                let fill = isRecognizingOCR ? palette.auroraSecondary.color : palette.foilAccent.color
                context.fill(wing, with: .color(fill.opacity(0.75)))

                let pip = CGRect(x: size.width - 2.5, y: midY - 1.25, width: 2.5, height: 2.5)
                context.fill(Path(ellipseIn: pip), with: .color(palette.accent.color))
            }
            .frame(width: 14, height: 12)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Decorative full-width horizontal filigree divider with tapered calligraphic wings and central astrolabe star.
public struct OrnamentalFiligreeDivider: View {
    @ResolvedReaderThemeStyle private var style

    public init() {}

    public var body: some View {
        let palette = style.palette
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            guard size.width > 24, size.height >= 4 else { return }
            let midX = size.width * 0.5
            let midY = size.height * 0.5

            // Subtle base hairline
            var hairline = Path()
            hairline.move(to: CGPoint(x: 0, y: midY))
            hairline.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(hairline, with: .color(palette.border.color.opacity(0.65)), lineWidth: style.borderWidth)

            // Tapered calligraphic wings flanking center emblem
            let wingSpan = min(84, size.width * 0.28)
            for sign: CGFloat in [-1, 1] {
                var wing = Path()
                let innerX = midX + sign * 11
                let outerX = midX + sign * (11 + wingSpan)
                wing.move(to: CGPoint(x: innerX, y: midY - 0.9))
                wing.addLine(to: CGPoint(x: outerX, y: midY))
                wing.addLine(to: CGPoint(x: innerX, y: midY + 0.9))
                wing.closeSubpath()
                context.fill(
                    wing,
                    with: .linearGradient(
                        Gradient(colors: [palette.foilAccent.color.opacity(0.72), palette.accent.color.opacity(0.0)]),
                        startPoint: CGPoint(x: innerX, y: midY),
                        endPoint: CGPoint(x: outerX, y: midY)
                    )
                )

                let pipX = midX + sign * 7.5
                let pipRect = CGRect(x: pipX - 1.1, y: midY - 1.1, width: 2.2, height: 2.2)
                context.fill(Path(ellipseIn: pipRect), with: .color(palette.accentSecondary.color.opacity(0.8)))
            }

            // Central 4-point astrolabe star
            let star = VectorArtPrimitives.starPath(
                center: CGPoint(x: midX, y: midY),
                outerRadius: 3.6,
                innerRadius: 1.3
            )
            context.fill(star, with: .color(palette.foilAccent.color))
        }
        .frame(height: 8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 5. Illustrated Empty Scene View

/// Custom multi-layered vector scene kinds for empty navigation, search, queue, and library panels.
public enum IllustratedEmptySceneKind: String, Hashable, Sendable, CaseIterable {
    case bookmarks
    case search
    case toc
    case queue
    case library
}

/// Custom multi-layered SwiftUI `Canvas` vector illustrations replacing plain single-glyph placeholders.
public struct IllustratedEmptySceneView: View {
    public let kind: IllustratedEmptySceneKind

    @ResolvedReaderThemeStyle private var style
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(kind: IllustratedEmptySceneKind) {
        self.kind = kind
    }

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || style.accessibility.reduceMotion
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: effectiveReduceMotion)) { timeline in
            let time = effectiveReduceMotion ? 2.1 : timeline.date.timeIntervalSinceReferenceDate
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                drawScene(in: &context, size: size, time: time)
            }
        }
        .frame(width: 86, height: 70)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawScene(in context: inout GraphicsContext, size: CGSize, time: Double) {
        guard size.width > 16, size.height > 16 else { return }
        let palette = style.palette
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.52)
        let floatOffset = CGFloat(sin(time * 1.6) * 2.2)

        // Soft aurora halo behind every scene
        let haloR = min(size.width, size.height) * 0.46
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)),
            with: .radialGradient(
                Gradient(colors: [
                    palette.auroraPrimary.color.opacity(0.24),
                    palette.auroraSecondary.color.opacity(0.08),
                    .clear,
                ]),
                center: center,
                startRadius: 2,
                endRadius: haloR
            )
        )

        switch kind {
        case .bookmarks:
            drawBookmarksRibbon(in: &context, center: CGPoint(x: center.x, y: center.y + floatOffset), palette: palette, time: time)
        case .search:
            drawPrismaticLens(in: &context, center: CGPoint(x: center.x, y: center.y + floatOffset * 0.7), palette: palette, time: time)
        case .toc:
            drawArchitecturalScroll(in: &context, center: CGPoint(x: center.x, y: center.y + floatOffset * 0.6), palette: palette)
        case .queue:
            drawHarmonicTuningFork(in: &context, center: center, palette: palette, time: time)
        case .library:
            drawCollectorVolumes(in: &context, center: CGPoint(x: center.x, y: center.y + floatOffset * 0.5), palette: palette, time: time)
        }
    }

    private func drawBookmarksRibbon(
        in context: inout GraphicsContext,
        center: CGPoint,
        palette: ReaderColorPalette,
        time: Double
    ) {
        // 3D silk bookmark ribbon with dovetail notch
        let w: CGFloat = 24
        let h: CGFloat = 42
        let topY = center.y - h * 0.46
        let leftX = center.x - w * 0.5
        let rightX = center.x + w * 0.5
        let bottomY = topY + h

        var ribbon = Path()
        ribbon.move(to: CGPoint(x: leftX, y: topY + 4))
        ribbon.addQuadCurve(to: CGPoint(x: leftX + 4, y: topY), control: CGPoint(x: leftX, y: topY))
        ribbon.addLine(to: CGPoint(x: rightX - 4, y: topY))
        ribbon.addQuadCurve(to: CGPoint(x: rightX, y: topY + 4), control: CGPoint(x: rightX, y: topY))
        ribbon.addLine(to: CGPoint(x: rightX, y: bottomY))
        ribbon.addLine(to: CGPoint(x: center.x, y: bottomY - 9))
        ribbon.addLine(to: CGPoint(x: leftX, y: bottomY))
        ribbon.closeSubpath()

        context.fill(
            ribbon,
            with: .linearGradient(
                Gradient(colors: [palette.accent.color, palette.auroraSecondary.color]),
                startPoint: CGPoint(x: leftX, y: topY),
                endPoint: CGPoint(x: rightX, y: bottomY)
            )
        )
        context.stroke(ribbon, with: .color(palette.foilAccent.color.opacity(0.9)), lineWidth: 1.1)

        // Golden stitch inner line & eyelet
        let eyelet = CGRect(x: center.x - 2.4, y: topY + 5, width: 4.8, height: 4.8)
        context.stroke(Path(ellipseIn: eyelet), with: .color(palette.foilAccent.color), lineWidth: 1.1)

        // Golden tassel cord rising from eyelet
        var tassel = Path()
        tassel.move(to: CGPoint(x: center.x, y: topY + 5))
        tassel.addQuadCurve(
            to: CGPoint(x: center.x + 10, y: topY - 8),
            control: CGPoint(x: center.x + 2, y: topY - 9)
        )
        context.stroke(tassel, with: .color(palette.foilAccent.color), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))

        // Sparkling constellation stars around ribbon
        let stars: [(CGFloat, CGFloat, CGFloat)] = [(-22, -10, 3.8), (22, -4, 4.4), (-18, 12, 2.8), (20, 14, 3.2)]
        for (idx, spec) in stars.enumerated() {
            let pulse = 0.65 + 0.35 * sin(time * 2.2 + Double(idx) * 1.4)
            let pt = CGPoint(x: center.x + spec.0, y: center.y + spec.1)
            let star = VectorArtPrimitives.starPath(
                center: pt,
                outerRadius: spec.2 * CGFloat(pulse),
                innerRadius: spec.2 * 0.38 * CGFloat(pulse)
            )
            context.fill(star, with: .color(palette.foilAccent.color.opacity(0.85)))
        }
    }

    private func drawPrismaticLens(
        in context: inout GraphicsContext,
        center: CGPoint,
        palette: ReaderColorPalette,
        time: Double
    ) {
        let lensCenter = CGPoint(x: center.x - 4, y: center.y - 4)
        let r: CGFloat = 15

        // Refracted multi-color spectrum beams emerging to the right
        let beamColors = [palette.auroraPrimary.color, palette.auroraSecondary.color, palette.auroraTertiary.color]
        for (idx, color) in beamColors.enumerated() {
            let spread = CGFloat(idx - 1) * 7.0
            var beam = Path()
            beam.move(to: CGPoint(x: lensCenter.x + r * 0.6, y: lensCenter.y + CGFloat(idx - 1) * 2.5))
            beam.addLine(to: CGPoint(x: lensCenter.x + r + 24, y: lensCenter.y + spread - 3))
            beam.addLine(to: CGPoint(x: lensCenter.x + r + 24, y: lensCenter.y + spread + 3))
            beam.closeSubpath()
            let shimmer = 0.45 + 0.20 * sin(time * 2.4 + Double(idx))
            context.fill(beam, with: .color(color.opacity(shimmer)))
        }

        // Optical glass fill & rim
        let lensRect = CGRect(x: lensCenter.x - r, y: lensCenter.y - r, width: r * 2, height: r * 2)
        context.fill(Path(ellipseIn: lensRect), with: .color(palette.surfaceAlt.color.opacity(0.75)))
        context.stroke(Path(ellipseIn: lensRect), with: .color(palette.accent.color), lineWidth: 2.2)
        context.stroke(
            Path(ellipseIn: lensRect.insetBy(dx: 2.5, dy: 2.5)),
            with: .color(palette.foilAccent.color.opacity(0.65)),
            lineWidth: 0.85
        )

        // Specular lens reflection arc
        var glare = Path()
        glare.addArc(
            center: lensCenter,
            radius: r - 5,
            startAngle: .degrees(200),
            endAngle: .degrees(260),
            clockwise: false
        )
        context.stroke(glare, with: .color(palette.glassHighlight.color.opacity(0.85)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))

        // Tilted magnifier handle
        var handle = Path()
        handle.move(to: CGPoint(x: lensCenter.x - r * 0.72, y: lensCenter.y + r * 0.72))
        handle.addLine(to: CGPoint(x: lensCenter.x - r * 1.45, y: lensCenter.y + r * 1.45))
        context.stroke(
            handle,
            with: .color(palette.foilAccent.color),
            style: StrokeStyle(lineWidth: 3.4, lineCap: .round)
        )
    }

    private func drawArchitecturalScroll(
        in context: inout GraphicsContext,
        center: CGPoint,
        palette: ReaderColorPalette
    ) {
        // Open manuscript codex spread
        let spreadW: CGFloat = 52
        let spreadH: CGFloat = 36
        let spineTop = CGPoint(x: center.x, y: center.y - spreadH * 0.44)
        let spineBottom = CGPoint(x: center.x, y: center.y + spreadH * 0.48)

        for sign: CGFloat in [-1, 1] {
            var page = Path()
            page.move(to: spineTop)
            page.addQuadCurve(
                to: CGPoint(x: center.x + sign * spreadW * 0.5, y: spineTop.y - 3),
                control: CGPoint(x: center.x + sign * spreadW * 0.25, y: spineTop.y - 5)
            )
            page.addLine(to: CGPoint(x: center.x + sign * spreadW * 0.5, y: spineBottom.y - 3))
            page.addQuadCurve(
                to: spineBottom,
                control: CGPoint(x: center.x + sign * spreadW * 0.25, y: spineBottom.y - 5)
            )
            page.closeSubpath()

            context.fill(page, with: .color(palette.surfaceAlt.color))
            context.stroke(page, with: .color(palette.accent.color.opacity(0.85)), lineWidth: 1.25)

            // Ruled gilded chapter lines on each leaf
            for lineIdx in 0..<4 {
                let ly = spineTop.y + 6 + CGFloat(lineIdx) * 6.0
                var rule = Path()
                let startX = center.x + sign * 5
                let endX = center.x + sign * (lineIdx == 0 ? 15 : 21)
                rule.move(to: CGPoint(x: startX, y: ly))
                rule.addLine(to: CGPoint(x: endX, y: ly))
                let ruleColor = lineIdx == 0 ? palette.foilAccent.color : palette.textMuted.color.opacity(0.65)
                context.stroke(rule, with: .color(ruleColor), style: StrokeStyle(lineWidth: lineIdx == 0 ? 1.5 : 1.0, lineCap: .round))
            }
        }

        // Spine binding & astrolabe crest above
        var spine = Path()
        spine.move(to: spineTop)
        spine.addLine(to: spineBottom)
        context.stroke(spine, with: .color(palette.foilAccent.color), lineWidth: 1.4)

        let star = VectorArtPrimitives.starPath(
            center: CGPoint(x: center.x, y: spineTop.y - 10),
            outerRadius: 4.2,
            innerRadius: 1.6
        )
        context.fill(star, with: .color(palette.foilAccent.color))
    }

    private func drawHarmonicTuningFork(
        in context: inout GraphicsContext,
        center: CGPoint,
        palette: ReaderColorPalette,
        time: Double
    ) {
        // Concentric acoustic ripple arcs flanking the tuning fork
        for ring in 1...3 {
            let r = CGFloat(ring) * 9.5 + CGFloat(sin(time * 2.4 - Double(ring)) * 1.2)
            let alpha = 0.55 - Double(ring) * 0.13
            for (startDeg, endDeg) in [(-42.0, 42.0), (138.0, 222.0)] {
                var arc = Path()
                arc.addArc(
                    center: CGPoint(x: center.x, y: center.y - 5),
                    radius: r,
                    startAngle: .degrees(startDeg),
                    endAngle: .degrees(endDeg),
                    clockwise: false
                )
                let color = ring.isMultiple(of: 2) ? palette.accentSecondary.color : palette.accent.color
                context.stroke(arc, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            }
        }

        // Poised harmonic tuning fork
        var fork = Path()
        let prongTop = center.y - 21
        let bendY = center.y + 1
        let stemBottom = center.y + 20
        fork.move(to: CGPoint(x: center.x - 6, y: prongTop))
        fork.addLine(to: CGPoint(x: center.x - 6, y: bendY - 4))
        fork.addQuadCurve(to: CGPoint(x: center.x, y: bendY + 2), control: CGPoint(x: center.x - 6, y: bendY + 2))
        fork.addQuadCurve(to: CGPoint(x: center.x + 6, y: bendY - 4), control: CGPoint(x: center.x + 6, y: bendY + 2))
        fork.addLine(to: CGPoint(x: center.x + 6, y: prongTop))

        fork.move(to: CGPoint(x: center.x, y: bendY + 2))
        fork.addLine(to: CGPoint(x: center.x, y: stemBottom))

        context.stroke(
            fork,
            with: .linearGradient(
                Gradient(colors: [palette.foilAccent.color, palette.accent.color]),
                startPoint: CGPoint(x: center.x, y: prongTop),
                endPoint: CGPoint(x: center.x, y: stemBottom)
            ),
            style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)
        )

        let baseOrb = CGRect(x: center.x - 2.6, y: stemBottom - 1.5, width: 5.2, height: 5.2)
        context.fill(Path(ellipseIn: baseOrb), with: .color(palette.foilAccent.color))
    }

    private func drawCollectorVolumes(
        in context: inout GraphicsContext,
        center: CGPoint,
        palette: ReaderColorPalette,
        time: Double
    ) {
        // Three stacked collector's volumes with foil spines
        let colors = [palette.auroraTertiary.color, palette.auroraSecondary.color, palette.accent.color]
        for idx in 0..<3 {
            let y = center.y + 12 - CGFloat(idx) * 9.5
            let xOffset = CGFloat(idx == 1 ? -3 : (idx == 2 ? 2 : 0))
            let bookRect = CGRect(x: center.x - 22 + xOffset, y: y - 4, width: 44, height: 7.5)
            let path = Path(roundedRect: bookRect, cornerRadius: 2.2)
            context.fill(path, with: .color(palette.surfaceAlt.color))
            context.stroke(path, with: .color(colors[idx].opacity(0.9)), lineWidth: 1.2)

            let spineBand = CGRect(x: bookRect.minX, y: bookRect.minY, width: 6, height: bookRect.height)
            context.fill(Path(roundedRect: spineBand, cornerRadius: 2), with: .color(colors[idx]))
        }

        // Ascending acoustic wave crest above top book
        var wave = Path()
        let waveY = center.y - 16
        wave.move(to: CGPoint(x: center.x - 16, y: waveY))
        wave.addCurve(
            to: CGPoint(x: center.x + 16, y: waveY),
            control1: CGPoint(x: center.x - 6, y: waveY - 10 * CGFloat(0.8 + 0.2 * sin(time * 2.0))),
            control2: CGPoint(x: center.x + 6, y: waveY + 10 * CGFloat(0.8 + 0.2 * cos(time * 2.0)))
        )
        context.stroke(wave, with: .color(palette.foilAccent.color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
    }
}

// MARK: - 6. CUDA Tunnel & Apple Silicon Hardware Topology Graphic

/// Animated vector diagram for ``ReaderCudaComputeSheet`` visualizing the local Mac workstation
/// (Apple Silicon Metal die) on the left, a multi-core NVIDIA CUDA prism GPU on the right, and an
/// encrypted Bezier SSH tunnel conduit streaming glowing data packets across when connecting/active.
public struct CudaTunnelTopologyGraphicView: View {
    public let isRemoteActive: Bool
    public let isConnecting: Bool
    public let isSSH: Bool

    @ResolvedReaderThemeStyle private var style
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        isRemoteActive: Bool,
        isConnecting: Bool,
        isSSH: Bool = true
    ) {
        self.isRemoteActive = isRemoteActive
        self.isConnecting = isConnecting
        self.isSSH = isSSH
    }

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || style.accessibility.reduceMotion
    }

    public var body: some View {
        let palette = style.palette
        VStack(spacing: 8) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: effectiveReduceMotion)) { timeline in
                let seconds = effectiveReduceMotion ? 1.25 : timeline.date.timeIntervalSinceReferenceDate
                Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                    drawTopology(in: &context, size: size, seconds: seconds, palette: palette)
                }
            }
            .frame(height: 86)

            HStack {
                Label(
                    !isRemoteActive && !isConnecting ? "Apple Silicon / Metal Active" : "Mac Workstation",
                    systemImage: "laptopcomputer"
                )
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(!isRemoteActive && !isConnecting ? palette.accent.color : palette.textMuted.color)

                Spacer(minLength: 8)

                Text(
                    isConnecting
                        ? "Bootstrapping Encrypted SSH Tunnel…"
                        : (isRemoteActive
                            ? (isSSH ? "Encrypted SSH Localhost Conduit" : "Direct Speech Server Link")
                            : "100% On-Device Zero-Network Synthesis")
                )
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(palette.textMuted.color)
                .lineLimit(1)

                Spacer(minLength: 8)

                Label(
                    isRemoteActive ? "NVIDIA CUDA Active" : "Remote CUDA GPU",
                    systemImage: "cpu.fill"
                )
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(isRemoteActive || isConnecting ? palette.foilAccent.color : palette.textMuted.color)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .readerSurfaceCard()
        .accessibilityHidden(true)
    }

    private func drawTopology(
        in context: inout GraphicsContext,
        size: CGSize,
        seconds: Double,
        palette: ReaderColorPalette
    ) {
        guard size.width > 120, size.height > 40 else { return }
        let leftCenter = CGPoint(x: 56, y: size.height * 0.54)
        let rightCenter = CGPoint(x: size.width - 56, y: size.height * 0.54)
        let tunnelActive = isRemoteActive || isConnecting
        let localMacLit = !tunnelActive

        // 1. Curved Encrypted Bezier Conduit between Mac and CUDA nodes
        let startPt = CGPoint(x: leftCenter.x + 34, y: leftCenter.y)
        let endPt = CGPoint(x: rightCenter.x - 34, y: rightCenter.y)
        let archLift: CGFloat = min(22, size.height * 0.28)
        let ctrl1 = CGPoint(x: startPt.x + (endPt.x - startPt.x) * 0.30, y: leftCenter.y - archLift)
        let ctrl2 = CGPoint(x: startPt.x + (endPt.x - startPt.x) * 0.70, y: rightCenter.y - archLift)

        var conduit = Path()
        conduit.move(to: startPt)
        conduit.addCurve(to: endPt, control1: ctrl1, control2: ctrl2)

        context.stroke(
            conduit,
            with: .linearGradient(
                Gradient(colors: [
                    palette.accent.color.opacity(tunnelActive ? 0.85 : 0.22),
                    palette.auroraSecondary.color.opacity(tunnelActive ? 0.90 : 0.18),
                    palette.auroraPrimary.color.opacity(tunnelActive ? 0.90 : 0.22),
                ]),
                startPoint: startPt,
                endPoint: endPt
            ),
            style: StrokeStyle(
                lineWidth: tunnelActive ? 2.2 : 1.3,
                lineCap: .round,
                dash: isConnecting ? [6, 5] : (tunnelActive ? [] : [4, 6])
            )
        )

        // Streaming encrypted data packets when connecting or connected
        if tunnelActive {
            let packetCount = 4
            for pIdx in 0..<packetCount {
                let rawT = (seconds * (isConnecting ? 0.55 : 0.72) + Double(pIdx) / Double(packetCount))
                    .truncatingRemainder(dividingBy: 1.0)
                let t = rawT < 0 ? rawT + 1.0 : rawT
                let pt = cubicBezierPoint(t: CGFloat(t), p0: startPt, p1: ctrl1, p2: ctrl2, p3: endPt)

                let glowRect = CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12)
                context.fill(
                    Path(ellipseIn: glowRect),
                    with: .radialGradient(
                        Gradient(colors: [palette.foilAccent.color.opacity(0.75), .clear]),
                        center: pt,
                        startRadius: 0,
                        endRadius: 6
                    )
                )
                let coreRect = CGRect(x: pt.x - 2.3, y: pt.y - 2.3, width: 4.6, height: 4.6)
                context.fill(Path(ellipseIn: coreRect), with: .color(palette.foilAccent.color))
            }
        }

        // Encryption shield badge at apex of tunnel
        let apex = cubicBezierPoint(t: 0.5, p0: startPt, p1: ctrl1, p2: ctrl2, p3: endPt)
        let badgeRect = CGRect(x: apex.x - 9, y: apex.y - 9, width: 18, height: 18)
        context.fill(Path(ellipseIn: badgeRect), with: .color(palette.surfaceAlt.color))
        context.stroke(
            Path(ellipseIn: badgeRect),
            with: .color(tunnelActive ? palette.foilAccent.color : palette.border.color),
            lineWidth: 1.1
        )
        let lockDiamond = VectorArtPrimitives.diamondPath(center: apex, halfWidth: 3.5, halfHeight: 4.2)
        context.fill(
            lockDiamond,
            with: .color(tunnelActive ? palette.foilAccent.color : palette.textMuted.color.opacity(0.6))
        )

        // 2. Left Node: Mac Workstation & Local Apple Silicon Metal Core
        drawMacNode(in: &context, center: leftCenter, isPrimaryActive: localMacLit, seconds: seconds, palette: palette)

        // 3. Right Node: Multi-Core NVIDIA CUDA Prism GPU Chip
        drawCudaChipNode(in: &context, center: rightCenter, isActive: tunnelActive, seconds: seconds, palette: palette)
    }

    private func drawMacNode(
        in context: inout GraphicsContext,
        center: CGPoint,
        isPrimaryActive: Bool,
        seconds: Double,
        palette: ReaderColorPalette
    ) {
        if isPrimaryActive {
            let pulse = 28 + CGFloat(sin(seconds * 2.2) * 3.0)
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - pulse, y: center.y - pulse, width: pulse * 2, height: pulse * 2)),
                with: .radialGradient(
                    Gradient(colors: [palette.accent.color.opacity(0.30), .clear]),
                    center: center,
                    startRadius: 2,
                    endRadius: pulse
                )
            )
        }

        let screenRect = CGRect(x: center.x - 23, y: center.y - 16, width: 46, height: 28)
        let screenPath = Path(roundedRect: screenRect, cornerRadius: 4.5)
        context.fill(screenPath, with: .color(palette.surfaceAlt.color))
        context.stroke(
            screenPath,
            with: .color(isPrimaryActive ? palette.accent.color : palette.border.color),
            lineWidth: isPrimaryActive ? 1.7 : 1.1
        )

        // Base deck
        var base = Path()
        base.move(to: CGPoint(x: center.x - 28, y: screenRect.maxY + 3))
        base.addLine(to: CGPoint(x: center.x + 28, y: screenRect.maxY + 3))
        context.stroke(
            base,
            with: .color(isPrimaryActive ? palette.foilAccent.color : palette.border.color),
            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
        )

        // Inner Apple Silicon Metal core die
        let dieRect = CGRect(x: center.x - 7, y: screenRect.midY - 7, width: 14, height: 14)
        context.fill(
            Path(roundedRect: dieRect, cornerRadius: 2.5),
            with: .color(isPrimaryActive ? palette.accent.color.opacity(0.88) : palette.textMuted.color.opacity(0.35))
        )
    }

    private func drawCudaChipNode(
        in context: inout GraphicsContext,
        center: CGPoint,
        isActive: Bool,
        seconds: Double,
        palette: ReaderColorPalette
    ) {
        if isActive {
            let pulse = 30 + CGFloat(cos(seconds * 2.6) * 3.5)
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - pulse, y: center.y - pulse, width: pulse * 2, height: pulse * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        palette.auroraPrimary.color.opacity(0.34),
                        palette.auroraSecondary.color.opacity(0.14),
                        .clear,
                    ]),
                    center: center,
                    startRadius: 2,
                    endRadius: pulse
                )
            )
        }

        let chipRect = CGRect(x: center.x - 22, y: center.y - 18, width: 44, height: 36)
        let chipPath = Path(roundedRect: chipRect, cornerRadius: 5)
        context.fill(chipPath, with: .color(palette.surfaceAlt.color))
        context.stroke(
            chipPath,
            with: .color(isActive ? palette.auroraPrimary.color : palette.border.color),
            lineWidth: isActive ? 1.8 : 1.1
        )

        // PCIe / chip pins top & bottom
        var pins = Path()
        for idx in 0..<5 {
            let px = chipRect.minX + 7 + CGFloat(idx) * 7.5
            pins.move(to: CGPoint(x: px, y: chipRect.minY - 3.5))
            pins.addLine(to: CGPoint(x: px, y: chipRect.minY))
            pins.move(to: CGPoint(x: px, y: chipRect.maxY))
            pins.addLine(to: CGPoint(x: px, y: chipRect.maxY + 3.5))
        }
        context.stroke(pins, with: .color(isActive ? palette.foilAccent.color : palette.border.color), lineWidth: 1.3)

        // 3×2 glowing tensor-core prism grid inside chip
        for row in 0..<2 {
            for col in 0..<3 {
                let cx = chipRect.minX + 7.5 + CGFloat(col) * 11.0
                let cy = chipRect.minY + 7.5 + CGFloat(row) * 11.5
                let coreRect = CGRect(x: cx, y: cy, width: 7.5, height: 7.5)
                let shimmer = isActive ? (0.65 + 0.35 * sin(seconds * 4.0 + Double(row * 3 + col))) : 0.25
                let coreColor = (row + col).isMultiple(of: 2) ? palette.auroraPrimary.color : palette.auroraSecondary.color
                context.fill(Path(roundedRect: coreRect, cornerRadius: 1.6), with: .color(coreColor.opacity(shimmer)))
            }
        }
    }

    private func cubicBezierPoint(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint) -> CGPoint {
        let u = 1.0 - t
        let tt = t * t
        let uu = u * u
        let uuu = uu * u
        let ttt = tt * t
        return CGPoint(
            x: uuu * p0.x + 3 * uu * t * p1.x + 3 * u * tt * p2.x + ttt * p3.x,
            y: uuu * p0.y + 3 * uu * t * p1.y + 3 * u * tt * p2.y + ttt * p3.y
        )
    }
}

// MARK: - 7. Welcome Hero Sculpture, Mini Wave Badge, OCR Laser Bar & WAV Liquid Wave

/// Animated Open-Book-to-Acoustic-Constellation Vector Sculpture layered in the Welcome Hero.
///
/// Renders a 3D perspective open book spread at the base releasing ascending Bezier harmonic ribbons
/// and constellation star nodes into the air.
public struct WelcomeAcousticBookSculptureView: View {
    public let opacityScale: Double

    @ResolvedReaderThemeStyle private var style
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(opacityScale: Double = 1.0) {
        self.opacityScale = min(max(opacityScale, 0.1), 1.0)
    }

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || style.accessibility.reduceMotion
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: effectiveReduceMotion)) { timeline in
            let seconds = effectiveReduceMotion ? 3.2 : timeline.date.timeIntervalSinceReferenceDate
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                drawSculpture(in: &context, size: size, seconds: seconds)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawSculpture(in context: inout GraphicsContext, size: CGSize, seconds: Double) {
        guard size.width > 40, size.height > 40 else { return }
        let palette = style.palette
        let centerX = size.width * 0.52
        let spineBottom = CGPoint(x: centerX, y: size.height * 0.86)
        let spineTop = CGPoint(x: centerX, y: size.height * 0.66)
        let wingW = min(size.width * 0.42, 86)

        // Radial aura rising from the open spread
        let auraCenter = CGPoint(x: centerX, y: size.height * 0.48)
        let auraR = min(size.width, size.height) * 0.48
        context.fill(
            Path(ellipseIn: CGRect(x: auraCenter.x - auraR, y: auraCenter.y - auraR, width: auraR * 2, height: auraR * 2)),
            with: .radialGradient(
                Gradient(colors: [
                    palette.auroraPrimary.color.opacity(0.24 * opacityScale),
                    palette.auroraSecondary.color.opacity(0.10 * opacityScale),
                    .clear,
                ]),
                center: auraCenter,
                startRadius: 4,
                endRadius: auraR
            )
        )

        // Ascending acoustic Bezier ribbons & constellation nodes emerging from book pages
        let ribbonColors = [palette.accent.color, palette.auroraSecondary.color, palette.foilAccent.color]
        for rIdx in 0..<3 {
            let dIdx = Double(rIdx)
            let sway = CGFloat(sin(seconds * 1.1 + dIdx * 1.7) * 12.0)
            let start = CGPoint(x: centerX + CGFloat(rIdx - 1) * 10, y: spineTop.y + 4)
            let topPt = CGPoint(
                x: centerX + CGFloat(rIdx - 1) * 28 + sway,
                y: size.height * CGFloat(0.10 + dIdx * 0.05)
            )
            var ribbon = Path()
            ribbon.move(to: start)
            ribbon.addCurve(
                to: topPt,
                control1: CGPoint(x: centerX - 30 + sway, y: size.height * 0.48),
                control2: CGPoint(x: centerX + 32 - sway, y: size.height * 0.26)
            )
            context.stroke(
                ribbon,
                with: .linearGradient(
                    Gradient(colors: [
                        ribbonColors[rIdx].opacity(0.15 * opacityScale),
                        ribbonColors[rIdx].opacity(0.78 * opacityScale),
                        palette.foilAccent.color.opacity(0.30 * opacityScale),
                    ]),
                    startPoint: start,
                    endPoint: topPt
                ),
                style: StrokeStyle(lineWidth: rIdx == 0 ? 1.9 : 1.35, lineCap: .round)
            )

            // Star node at crest of each acoustic ribbon
            let starSize: CGFloat = rIdx == 0 ? 4.6 : 3.4
            let star = VectorArtPrimitives.starPath(
                center: topPt,
                outerRadius: starSize,
                innerRadius: starSize * 0.38
            )
            context.fill(star, with: .color(palette.foilAccent.color.opacity(0.88 * opacityScale)))
        }

        // Harmonic constellation arc connecting floating nodes
        var arc = Path()
        arc.addArc(
            center: CGPoint(x: centerX, y: spineTop.y),
            radius: size.height * 0.44,
            startAngle: .degrees(218),
            endAngle: .degrees(322),
            clockwise: false
        )
        context.stroke(
            arc,
            with: .color(palette.foilAccent.color.opacity(0.32 * opacityScale)),
            style: StrokeStyle(lineWidth: 0.9, dash: [3, 4])
        )

        // 3D perspective open book leaves (base spread + fluttering upper leaves)
        for layer in [0, 1] {
            let lift = CGFloat(layer) * 5.0 + (layer == 1 ? CGFloat(sin(seconds * 1.5) * 1.8) : 0)
            for sign: CGFloat in [-1, 1] {
                var leaf = Path()
                leaf.move(to: spineTop)
                leaf.addQuadCurve(
                    to: CGPoint(x: centerX + sign * wingW, y: spineTop.y - 10 - lift),
                    control: CGPoint(x: centerX + sign * wingW * 0.45, y: spineTop.y - 16 - lift)
                )
                leaf.addLine(to: CGPoint(x: centerX + sign * (wingW + 6), y: spineBottom.y - 10 - lift))
                leaf.addQuadCurve(
                    to: spineBottom,
                    control: CGPoint(x: centerX + sign * wingW * 0.48, y: spineBottom.y - 14 - lift)
                )
                leaf.closeSubpath()

                let fill = layer == 0
                    ? palette.surfaceAlt.color.opacity(0.86 * opacityScale)
                    : palette.surface.color.opacity(0.92 * opacityScale)
                context.fill(leaf, with: .color(fill))
                context.stroke(
                    leaf,
                    with: .color((layer == 1 ? palette.accent.color : palette.foilAccent.color).opacity(0.78 * opacityScale)),
                    lineWidth: layer == 1 ? 1.35 : 0.95
                )
            }
        }
    }
}

/// Miniature 4-bar harmonic wave badge indicating the active playing/selected chapter or sentence
/// in `DocumentTOCView` and `SentenceQueuePanelView`.
public struct MiniHarmonicWaveBadgeView: View {
    public let isAnimating: Bool

    @ResolvedReaderThemeStyle private var style
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(isAnimating: Bool = true) {
        self.isAnimating = isAnimating
    }

    nonisolated public static func shouldAnimateTimeline(isAnimating: Bool, reduceMotion: Bool) -> Bool {
        isAnimating && !reduceMotion
    }

    private var shouldRunTimeline: Bool {
        Self.shouldAnimateTimeline(
            isAnimating: isAnimating,
            reduceMotion: systemReduceMotion || style.accessibility.reduceMotion
        )
    }

    public var body: some View {
        let palette = style.palette
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !shouldRunTimeline)) { timeline in
            let t = shouldRunTimeline ? timeline.date.timeIntervalSinceReferenceDate : 0.65
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                let barCount = 4
                let barWidth: CGFloat = 2.0
                let spacing = max(1.5, (size.width - CGFloat(barCount) * barWidth) / CGFloat(barCount - 1))
                let midY = size.height * 0.5

                for idx in 0..<barCount {
                    let phase = t * 5.2 + Double(idx) * 1.15
                    let norm = shouldRunTimeline
                        ? (0.35 + 0.65 * abs(sin(phase)))
                        : [0.45, 0.92, 0.68, 0.40][idx]
                    let barH = max(3.0, size.height * CGFloat(norm))
                    let x = CGFloat(idx) * (barWidth + spacing)
                    let rect = CGRect(x: x, y: midY - barH * 0.5, width: barWidth, height: barH)
                    let color = idx.isMultiple(of: 2) ? palette.playbackAccent.color : palette.foilAccent.color
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.0), with: .color(color))
                }
            }
        }
        .frame(width: 14, height: 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Animated holographic laser-scan shimmer bar rendered along the bottom edge of the active OCR banner.
public struct HolographicLaserScanBarView: View {
    @ResolvedReaderThemeStyle private var style
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init() {}

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || style.accessibility.reduceMotion
    }

    public var body: some View {
        let palette = style.palette
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: effectiveReduceMotion)) { timeline in
            let t = effectiveReduceMotion ? 0.5 : timeline.date.timeIntervalSinceReferenceDate
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                guard size.width > 8, size.height > 0 else { return }
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.border.color.opacity(0.35)))

                let centerFrac = effectiveReduceMotion ? 0.5 : (0.5 + 0.46 * sin(t * 2.3))
                let beamSpan: CGFloat = max(48, size.width * 0.28)
                let beamCenter = size.width * CGFloat(centerFrac)
                let beamRect = CGRect(x: beamCenter - beamSpan * 0.5, y: 0, width: beamSpan, height: size.height)

                context.fill(
                    Path(beamRect),
                    with: .linearGradient(
                        Gradient(colors: [
                            .clear,
                            palette.auroraSecondary.color.opacity(0.85),
                            palette.foilAccent.color,
                            palette.auroraPrimary.color.opacity(0.85),
                            .clear,
                        ]),
                        startPoint: CGPoint(x: beamRect.minX, y: 0),
                        endPoint: CGPoint(x: beamRect.maxX, y: 0)
                    )
                )
            }
        }
        .frame(height: 2.5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Animated dual-layer liquid sine-wave progress capsule graphic for WAV Export progress sheets & banners.
public struct LiquidWaveProgressGraphicView: View {
    public let fraction: Double?
    public let isAnimating: Bool

    @ResolvedReaderThemeStyle private var style
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(fraction: Double?, isAnimating: Bool = true) {
        if let fraction, fraction.isFinite {
            self.fraction = min(max(fraction, 0.0), 1.0)
        } else {
            self.fraction = nil
        }
        self.isAnimating = isAnimating
    }

    private var shouldAnimate: Bool {
        isAnimating && !systemReduceMotion && !style.accessibility.reduceMotion
    }

    public var body: some View {
        let palette = style.palette
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldAnimate)) { timeline in
            let seconds = shouldAnimate ? timeline.date.timeIntervalSinceReferenceDate : 1.1
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                drawLiquidTank(in: &context, size: size, seconds: seconds, palette: palette)
            }
        }
        .frame(height: 26)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawLiquidTank(
        in context: inout GraphicsContext,
        size: CGSize,
        seconds: Double,
        palette: ReaderColorPalette
    ) {
        guard size.width > 12, size.height > 8 else { return }
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.surfaceAlt.color.opacity(0.65)))

        let fillFrac = fraction ?? (0.35 + 0.25 * (0.5 + 0.5 * sin(seconds * 1.4)))
        let fillWidth = max(6, size.width * CGFloat(fillFrac))

        // Clip liquid waves horizontally to fillWidth (vertical waves undulating along top & right crest)
        var liquidLayer = context
        liquidLayer.clip(to: Path(CGRect(x: 0, y: 0, width: fillWidth, height: size.height)))

        for waveIdx in 0..<2 {
            let phase = seconds * (waveIdx == 0 ? 3.4 : -2.5) + Double(waveIdx) * 1.4
            let baseTop = size.height * (waveIdx == 0 ? 0.24 : 0.30)
            let amp: CGFloat = 2.6
            var wavePath = Path()
            wavePath.move(to: CGPoint(x: 0, y: size.height))
            let steps = max(16, Int(size.width / 8))
            for s in 0...steps {
                let x = size.width * CGFloat(s) / CGFloat(steps)
                let y = baseTop + amp * CGFloat(sin(Double(x) * 0.055 + phase))
                wavePath.addLine(to: CGPoint(x: x, y: y))
            }
            wavePath.addLine(to: CGPoint(x: size.width, y: size.height))
            wavePath.closeSubpath()

            let colorA = waveIdx == 0 ? palette.auroraPrimary.color : palette.accent.color
            let colorB = waveIdx == 0 ? palette.auroraSecondary.color : palette.foilAccent.color
            liquidLayer.fill(
                wavePath,
                with: .linearGradient(
                    Gradient(colors: [
                        colorA.opacity(waveIdx == 0 ? 0.42 : 0.78),
                        colorB.opacity(waveIdx == 0 ? 0.52 : 0.88),
                    ]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: fillWidth, y: size.height)
                )
            )
        }

        // Specular crest highlight at leading liquid edge
        let crestRect = CGRect(x: max(0, fillWidth - 2), y: 0, width: 2, height: size.height)
        context.fill(Path(crestRect), with: .color(palette.foilAccent.color.opacity(0.85)))
    }
}
