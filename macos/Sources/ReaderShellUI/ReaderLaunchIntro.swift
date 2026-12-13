import QuartzCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Art direction lives on a monotonic clock. None of these cues drive worker state.
struct LaunchFrame {
    static let duration = 10.0
    static let still = LaunchFrame(seconds: 9.1)

    let seconds: Double

    func ease(_ start: Double, _ end: Double) -> Double {
        let t = min(1, max(0, (seconds - start) / (end - start)))
        return t * t * t * (10 + t * (6 * t - 15))
    }

    var opening: Double { ease(-0.4, 1.55) }
    var bookOpacity: Double { 1 - ease(5.25, 6.95) }
    var settle: Double { ease(5.65, 7.65) }
    // Restore the reader's real colors while the stage is still opaque.
    var revealingReader: Bool { seconds >= 9.05 }
    var opacity: Double { 1 - ease(9.15, Self.duration) }
    var finished: Bool { seconds >= Self.duration }

    func turn(_ index: Int) -> Double {
        let start = [0.65, 1.39, 2.13][index]
        return ease(start, start + 2.05)
    }

    func lift(column: Double, line: Int) -> Double {
        let start = 4.18 + 0.97 * column + 0.084 * Double(line)
        return ease(start, start + 1.04)
    }

    func letter(_ index: Int) -> Double {
        let start = 5.96 + 0.19 * Double(index)
        return ease(start, start + 1.1)
    }
}

struct ReaderLaunchPresentation: ViewModifier {
    let shellModel: ReaderShellModel
    let reduceMotion: Bool
    @State private var revealingReader = false

    func body(content: Content) -> some View {
        let showIntro = shellModel.shouldShowLaunchIntro(reduceMotion: reduceMotion)
        content
            .disabled(showIntro && !revealingReader)
            .allowsHitTesting(!showIntro)
            .accessibilityHidden(showIntro)
            .overlay {
                if showIntro {
                    ReaderLaunchIntro(shellModel: shellModel, reduceMotion: reduceMotion,
                                      revealingReader: $revealingReader)
                }
            }
            .onChange(of: showIntro, initial: true) { _, visible in
                // A dismissed intro must stay gone even after a retry or a cancelled sheet.
                if !visible {
                    revealingReader = false
                    shellModel.dismissLaunchIntro()
                }
            }
    }
}

struct ReaderLaunchIntro: View {
    let shellModel: ReaderShellModel
    let reduceMotion: Bool
    @Binding var revealingReader: Bool

    var body: some View {
        let status = Self.status(for: shellModel.appModel)
        let start = shellModel.launchIntroStart
        TimelineView(.animation(paused: reduceMotion)) { _ in
            let elapsed = start.map { CACurrentMediaTime() - $0 } ?? 0
            let frame = reduceMotion ? LaunchFrame.still : LaunchFrame(seconds: elapsed)
            LaunchStage(frame: frame, status: status, skip: shellModel.dismissLaunchIntro)
                .onChange(of: !reduceMotion && frame.revealingReader, initial: true) { _, revealing in
                    revealingReader = revealing
                }
                .onChange(of: frame.finished, initial: true) { _, finished in
                    if finished { shellModel.dismissLaunchIntro() }
                }
        }
        .onAppear { shellModel.beginLaunchIntro(at: CACurrentMediaTime()) }
    }

    // The worker returns these together. In particular, a configured server isn't a
    // connectivity check, and an empty library is still a successfully loaded library.
    static func status(for model: AppModel) -> String {
        guard model.isWorkerReady else { return "Opening library and checking reading tools and narration…" }
        let ocr = model.ocr.isAvailable ? "OCR available" : "OCR unavailable"
        let narration = switch model.speechSettings.readinessBadge {
        case .starting: "Checking narration…"
        case .offlineReady: "Offline narration ready"
        case .modelNotCached: "Narration model not cached"
        case .speechServer: "Narration server configured"
        }
        return "Library ready   ·   \(ocr)   ·   \(narration)"
    }
}

struct LaunchStage: View {
    let frame: LaunchFrame
    let status: String
    let skip: () -> Void
    @Environment(\.readerThemeStyle) private var style
    @FocusState private var skipFocused: Bool

    var body: some View {
        let palette = style.palette
        ZStack {
            palette.background.color
                .ignoresSafeArea()
            Canvas { context, size in
                LaunchArtwork(frame: frame, palette: palette).draw(in: &context, size: size)
            }
            .accessibilityHidden(true)
            VStack {
                HStack {
                    Spacer()
                    Button(action: skip) {
                        HStack(spacing: 7) {
                            Text("Skip")
                            Image(systemName: "escape").accessibilityHidden(true)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                    }
                    .foregroundStyle(palette.text.color)
                    .focusable()
                    .focused($skipFocused)
                    .onAppear { skipFocused = true }
                    .onKeyPress(.tab) { .handled }
                    .onKeyPress(keys: [.space, .return]) { _ in
                        skip()
                        return .handled
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Skip introduction")
                    .accessibilityIdentifier(ShellAccessibilityID.skipLaunchIntro)
                    .help("Skip introduction (Esc)")
                }
                Spacer()
                Text(status)
                    .font(style.typography.uiBodyFont)
                    .foregroundStyle(palette.textMuted.color)
                    .multilineTextAlignment(.center)
                    .accessibilityLabel("Phonon. \(status)")
                    .accessibilityIdentifier(ShellAccessibilityID.launchStatus)
                    .padding(.bottom, 18)
            }
            .padding(24)
        }
        .environment(\.colorScheme, palette.colorScheme)
        .opacity(frame.opacity)
    }
}
