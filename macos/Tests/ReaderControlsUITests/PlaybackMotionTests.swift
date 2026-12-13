import AppKit
@testable import ReaderControlsUI
import ReaderCore
import ReaderDesign
import SwiftUI
import Testing

extension ReaderControlsUITestSuites {
    @Suite("Playback motion")
    @MainActor
    struct PlaybackMotionTests {
        @Test("The play triangle opens to two distinct pause bars inside the same icon bounds")
        func glyphGeometry() {
            let bounds = CGRect(x: 10, y: 10, width: 16, height: 16)
            let play = PlayPauseGlyph(separation: 0).path(in: bounds)
            let pause = PlayPauseGlyph(separation: 1).path(in: bounds)
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            #expect(play.contains(center))
            #expect(!pause.contains(center))
            #expect(!play.contains(CGPoint(x: 21, y: 14)))
            #expect(pause.contains(CGPoint(x: 21, y: 14)))
            #expect(pause.contains(CGPoint(x: 15, y: 14)))

            var glyph = PlayPauseGlyph(separation: 0)
            for step in 0...16 {
                glyph.animatableData = CGFloat(step) / 16
                let path = glyph.path(in: bounds)
                #expect(bounds.contains(path.boundingRect))
                #expect(path.contains(CGPoint(x: 15, y: 18)))
                #expect(path.contains(CGPoint(x: 21, y: 18)))
            }
        }

        @Test("Only active playback and loading have a clock, and either motion preference stops it")
        func activityAndMotionPreferences() {
            let scenarios: [(PlaybackTransportAvailability, PlaybackState, PlaybackWave)] = [
                (.ready, .idle, .resting),
                (.ready, .paused, .resting),
                (.ready, .buffering, .waiting),
                (.ready, .playing, .speaking),
                (.loading(), .idle, .waiting),
                (.loading(), .buffering, .waiting),
                (.noDocument(), .buffering, .resting),
                (.unavailable(), .buffering, .resting),
                (.unavailable(), .playing, .resting),
            ]
            for (availability, state, expected) in scenarios {
                let snapshot = PlaybackTransportViewState(availability: availability, playbackState: state)
                let wave = PlaybackWave(state: snapshot)
                #expect(wave == expected)
                #expect(wave.needsTimeline(reduceMotion: false) == (expected != .resting))
                #expect(!wave.needsTimeline(reduceMotion: true))
            }

            for live in [false, true] {
                for injected in [false, true] {
                    let style = ReaderThemeStyle(
                        theme: .sepia,
                        accessibility: ReaderAccessibilityPreferences(contrast: .increased, reduceMotion: injected)
                    )
                    let resolved = ResolvedControlsThemeStyle.resolve(
                        injected: style,
                        liveAccessibility: ReaderAccessibilityPreferences(reduceMotion: live)
                    )
                    #expect(resolved.accessibility.reduceMotion == (live || injected))
                    #expect(resolved.accessibility.contrast == .increased)
                    #expect(resolved.theme == .sepia)
                }
            }
        }

        @Test("The pulse travels in order and stays within the fixed status slot")
        func waveGeometry() {
            for wave in [PlaybackWave.speaking, .waiting, .resting] {
                for index in 0..<5 {
                    for step in 0...48 {
                        #expect((2...14).contains(wave.height(at: index, seconds: Double(step) / 24)))
                    }
                }
            }
            let wave = PlaybackWave.speaking
            #expect(wave.height(at: 1, seconds: 0) == wave.height(at: 3, seconds: 0))
            #expect(wave.height(at: 1, seconds: 0.2) < wave.height(at: 3, seconds: 0.2))
            #expect(PlaybackWave.resting.height(at: 2, seconds: 0) == PlaybackWave.resting.height(at: 2, seconds: 1))
        }

        @Test("Playback changes preserve the button and neighbor frames while VoiceOver gets current actions and progress",
              arguments: [false, true])
        func hostedStateChanges(reduceMotion: Bool) throws {
            var presses = 0
            let actions = PlaybackTransportActions(onPlayPause: { presses += 1 })
            func bar(_ state: PlaybackState, index: Int) -> some View {
                PlaybackTransportBar(
                    state: PlaybackTransportViewState(
                        availability: .ready,
                        playbackState: state,
                        totalSections: 1,
                        currentChunkIndex: index,
                        totalChunks: 10
                    ),
                    actions: actions,
                    layoutMode: .fixed(.regular)
                )
                .readerThemeStyle(ReaderThemeStyle(theme: .dark, accessibility: .init(reduceMotion: reduceMotion)))
            }
            let fixture = HostedControlsFixture(rootView: bar(.idle, index: 0))
            defer { fixture.close() }
            func element(_ identifier: String) throws -> AnyObject {
                try #require(fixture.accessibilityElement(identifier: identifier))
            }
            let buttonID = ControlsAccessibilityID.playPauseButton
            let stopID = ControlsAccessibilityID.stopButton
            let buttonFrame = fixture.windowFrame(of: try element(buttonID))
            let stopFrame = fixture.windowFrame(of: try element(stopID))
            let states: [(PlaybackState, String, String)] = [
                (.buffering, "Pause", "Generating narration"),
                (.playing, "Pause", "Playing"),
                (.paused, "Play", "Paused"),
                (.idle, "Play", "Stopped"),
            ]
            for (index, item) in states.enumerated() {
                let (state, title, value) = item
                fixture.update(rootView: bar(state, index: index))
                let button = try element(buttonID)
                let stop = try element(stopID)
                #expect(fixture.windowFrame(of: button) == buttonFrame)
                #expect(fixture.windowFrame(of: stop) == stopFrame)
                #expect(HostedControlsFixture.accessibilityLabel(of: button) == title)
                #expect(HostedControlsFixture.accessibilityValueString(of: button) == value)
                let badge = fixture.accessibilityElement(identifier: ControlsAccessibilityID.bufferingIndicator)
                #expect((badge != nil) == (state == .buffering))
                let progress = try element(ControlsAccessibilityID.progressBar)
                #expect(HostedControlsFixture.accessibilityValueString(of: progress) == "Sentence \(index + 1) of 10, \((index + 1) * 10)%")
                #expect(fixture.pressAccessibilityElement(identifier: buttonID))
            }
            #expect(presses == states.count)
        }
    }
}
