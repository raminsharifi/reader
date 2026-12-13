import ReaderCore
import SwiftUI

/// Two touching leaves form the play triangle. Opening the seam and straightening
/// their edges turns them into pause bars without replacing the button or its label.
struct PlayPauseGlyph: Shape {
    var separation: CGFloat

    var animatableData: CGFloat {
        get { separation }
        set { separation = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = min(max(separation, 0), 1)
        let unit = min(rect.width, rect.height) / 16
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + x * unit, y: rect.midY + y * unit)
        }

        var path = Path()
        func leaf(left: CGFloat, right: CGFloat, leftHeight: CGFloat, rightHeight: CGFloat) {
            path.move(to: point(left, -leftHeight))
            path.addLine(to: point(right, -rightHeight))
            path.addLine(to: point(right, rightHeight))
            path.addLine(to: point(left, leftHeight))
            path.closeSubpath()
        }
        let seamHeight = 3 + 3 * t
        leaf(left: -4.5, right: 0.75 - 2.75 * t, leftHeight: 6, rightHeight: seamHeight)
        leaf(left: 0.75 + 1.25 * t, right: 6 - 1.5 * t, leftHeight: seamHeight, rightHeight: 6 * t)
        return path
    }
}

struct PlaybackActionIcon: View {
    let state: PlaybackState
    let size: CGFloat
    let reduceMotion: Bool

    var body: some View {
        let glyph = PlayPauseGlyph(separation: state.isActive ? 1 : 0)
        let buffering = state == .buffering
        ZStack {
            glyph.fill(.foreground)
                .overlay {
                    glyph.stroke(.foreground, style: StrokeStyle(lineWidth: size / 10, lineJoin: .round))
                }
                .scaleEffect(buffering ? 0.63 : 1)

            Circle()
                .trim(from: 0, to: buffering ? 0.84 : 0)
                .stroke(.foreground, style: StrokeStyle(lineWidth: size / 11, lineCap: .round))
                .rotationEffect(.degrees(-60))
                .opacity(buffering ? 1 : 0)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: state)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A traveling pulse identifies the transport state. Its shape is decorative
/// and independent of volume, the audio device, or microphone input.
enum PlaybackWave: Equatable {
    case resting, waiting, speaking

    init(state: PlaybackTransportViewState) {
        if state.availability.isLoading || (state.availability.isReady && state.isBuffering) {
            self = .waiting
        } else if state.availability.isReady && state.playbackState == .playing {
            self = .speaking
        } else {
            self = .resting
        }
    }

    func needsTimeline(reduceMotion: Bool) -> Bool {
        !reduceMotion && self != .resting
    }

    func height(at index: Int, seconds: Double) -> CGFloat {
        let distance = Double(index - 2)
        let envelope = 1 - abs(distance) * 0.32
        switch self {
        case .resting:
            return 2 + 3 * envelope
        case .waiting:
            let crest = max(0, cos(2 * .pi * seconds / 1.6 - distance * 0.85))
            return 2 + 5 * crest * crest
        case .speaking:
            let pulse = cos(2 * .pi * seconds / 1.2 - distance * 1.25)
            return 2 + envelope * (8 + 4 * pulse)
        }
    }
}

struct PlaybackWaveView: View {
    let wave: PlaybackWave
    let reduceMotion: Bool

    var body: some View {
        Group {
            if wave.needsTimeline(reduceMotion: reduceMotion) {
                TimelineView(.animation(minimumInterval: 1.0 / 24)) { context in
                    bars(seconds: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                bars(seconds: 0)
            }
        }
        .frame(width: 18, height: 14)
        .allowsHitTesting(false)
    }

    private func bars(seconds: Double) -> some View {
        Path { path in
            for index in 0..<5 {
                let height = wave.height(at: index, seconds: seconds)
                path.addRoundedRect(
                    in: CGRect(x: CGFloat(index * 4), y: 7 - height / 2, width: 2, height: height),
                    cornerSize: CGSize(width: 1, height: 1)
                )
            }
        }
        .fill(.foreground)
    }
}

extension View {
    // A chapter or selection starts a new count. Rolling back to sentence one
    // would make the chapter number appear to move in the wrong direction.
    func resetProgressMotion(for state: PlaybackTransportViewState) -> some View {
        transaction(value: state.currentSectionIndex) { $0.disablesAnimations = true }
            .transaction(value: state.selection.isPresent) { $0.disablesAnimations = true }
    }

    func playbackNumber(_ value: Double, reduceMotion: Bool) -> some View {
        contentTransition(reduceMotion ? .identity : .numericText(value: value))
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: value)
    }
}
