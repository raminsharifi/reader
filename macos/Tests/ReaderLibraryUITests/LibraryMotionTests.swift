import Foundation
import ReaderDesign
@testable import ReaderLibraryUI
import SwiftUI
import Testing

@Suite("Welcome and library motion")
struct LibraryMotionTests {
    @Test("The crest moves left to right, has a finite footprint and leaves both endpoints at rest")
    func soundMarkSweep() {
        for bar in 0...24 {
            let position = Double(bar) / 24
            #expect(SoundMarkSweep(progress: 0).intensity(at: position) == 0)
            #expect(SoundMarkSweep(progress: 1).intensity(at: position) == 0)
        }
        let early = SoundMarkSweep(progress: 0.25)
        let middle = SoundMarkSweep(progress: 0.5)
        let late = SoundMarkSweep(progress: 0.75)
        #expect(early.intensity(at: 0.15) > 0.9)
        #expect(early.intensity(at: 0.5) == 0)
        #expect(middle.intensity(at: 0.5) == 1)
        #expect(middle.intensity(at: 0.4) > middle.intensity(at: 0.3))
        #expect(late.intensity(at: 0.85) > 0.9)
        #expect(late.intensity(at: 0.5) == 0)
    }

    @Test("The rendered sweep returns to the same pixels and stays still under injected Reduce Motion")
    @MainActor
    func renderedSweep() throws {
        func pixels(progress: Double, reduced: Bool) throws -> Data {
            let style = ReaderThemeStyle(theme: .dark, accessibility: .init(reduceMotion: reduced))
            let mark = SoundMarkDrawing(
                style: style,
                opacityScale: 0.42,
                reduced: LibraryMotion(style: style, systemReduceMotion: false).reduced,
                animatableData: progress
            )
            .frame(width: 192, height: 128)
            let renderer = ImageRenderer(content: mark)
            let data = try #require(renderer.cgImage?.dataProvider?.data)
            return data as Data
        }

        let resting = try pixels(progress: 1, reduced: false)
        let starting = try pixels(progress: 0, reduced: false)
        let crest = try pixels(progress: 0.5, reduced: false)
        let reduced = try pixels(progress: 0.5, reduced: true)
        #expect(resting == starting)
        #expect(crest != resting)
        #expect(reduced == resting)
    }

    @Test("Either motion preference disables the welcome sweep, artwork transition and all jacket movement")
    func coverAndWelcomeMotion() {
        for system in [false, true] {
            for injected in [false, true] {
                let style = ReaderThemeStyle(
                    theme: .sepia,
                    accessibility: ReaderAccessibilityPreferences(reduceMotion: injected)
                )
                let motion = LibraryMotion(style: style, systemReduceMotion: system)
                let shouldMove = !system && !injected
                #expect((motion.sweep != nil) == shouldMove)
                #expect((motion.response != nil) == shouldMove)
                for size in [LibraryBookCoverSize.compact, .regular, .featured] {
                    #expect(motion.lift(for: size, highlighted: false) == 0)
                    let lift = motion.lift(for: size, highlighted: true)
                    #expect((lift > 0) == shouldMove)
                    #expect(lift <= size.baseDimensions.height * 0.05)
                }
            }
        }
    }
}
