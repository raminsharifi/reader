import ReaderDesign
@testable import ReaderWorkspaceUI
import SwiftUI
import Testing

@Suite("Section turn motion")
struct SectionTurnTests {
    @Test("A jump in either direction draws a mirrored stroke with no ink left at rest")
    func directionalStroke() {
        let forward = SectionTurn(from: 2, to: 17)
        let backward = SectionTurn(from: 17, to: 2)
        for invalid in [CGFloat.nan, .infinity, -.infinity] {
            #expect(forward.segment(at: invalid) == 0...0)
            #expect(backward.segment(at: invalid) == 0...0)
        }
        #expect(forward.segment(at: 0) == 0...0)
        #expect(forward.segment(at: 1) == 1...1)
        #expect(backward.segment(at: 0) == 1...1)
        #expect(backward.segment(at: 1) == 0...0)
        #expect(forward.segment(at: 0.5) == 0.25...0.75)
        for step in 1...16 {
            let t = CGFloat(step) / 16
            let previous = forward.segment(at: t - 1 / 16)
            let next = forward.segment(at: t)
            let reverse = backward.segment(at: t)
            #expect(previous.lowerBound < next.lowerBound)
            #expect(previous.upperBound < next.upperBound)
            #expect(next.upperBound + reverse.lowerBound == 1)
            #expect(next.lowerBound + reverse.upperBound == 1)
        }
    }

    @Test("An explicit theme cannot mask live Reduce Motion and its other accessibility settings survive")
    func motionResolution() {
        for live in [false, true] {
            for injected in [false, true] {
                let style = ReaderThemeStyle(
                    theme: .dark,
                    accessibility: ReaderAccessibilityPreferences(
                        contrast: .increased,
                        reduceMotion: injected,
                        differentiateWithoutColor: true,
                        dynamicTypeSize: .accessibility1,
                        legibilityWeight: .bold
                    )
                )
                let resolved = WorkspaceThemeResolver.resolve(
                    injected: style,
                    theme: .light,
                    fontSize: 18,
                    liveAccessibility: ReaderAccessibilityPreferences(reduceMotion: live)
                )
                #expect(resolved.accessibility.reduceMotion == (live || injected))
                #expect(resolved.accessibility.contrast == .increased)
                #expect(resolved.accessibility.differentiateWithoutColor)
                #expect(resolved.accessibility.dynamicTypeSize == .accessibility1)
                #expect(resolved.accessibility.legibilityWeight == .bold)
                #expect(resolved.theme == .light)
                #expect(resolved.typography.baseFontSize == 18)
            }
        }
    }
}
