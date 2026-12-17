// Standalone reference, outside the product targets. Use a 27 SDK for the scene branch.
import QuartzCore
#if os(macOS)
import AppKit
typealias DisplayHost = NSWindow
#elseif os(iOS)
import UIKit
typealias DisplayHost = UIWindowScene
#endif

// The window coordinator owns this driver and calls stop() on detach.
// The tick drains events at now, paints at target, and returns true only for more visible work.
@MainActor
final class MotionFrames: NSObject {
    private var link: CADisplayLink?
    private let tick: (Double, Double) -> Bool

    init(tick: @escaping (Double, Double) -> Bool) { self.tick = tick }

    func request(on host: DisplayHost, range: CAFrameRateRange = .default) -> Bool {
        if let link {
            if link.preferredFrameRateRange != range { link.preferredFrameRateRange = range }
            link.isPaused = false
            return true
        }
        let action = #selector(frame(_:))
        #if os(macOS)
        let source = host.displayLink(target: self, selector: action)
        #else
        let candidate: CADisplayLink?
        if #available(iOS 27, *) {
            candidate = host.displayLink(target: self, selector: action)
        } else {
            candidate = host.screen.displayLink(withTarget: self, selector: action)
        }
        guard let source = candidate else { return false }
        #endif
        link = source
        source.preferredFrameRateRange = range
        source.add(to: .main, forMode: .common)
        return true
    }

    @objc private func frame(_ source: CADisplayLink) {
        guard source === link, !source.isPaused else { return }
        let now = CACurrentMediaTime()
        let more = tick(now, max(now, source.targetTimestamp))
        if source === link && !more { source.isPaused = true }
    }

    func stop() {
        link?.invalidate()
        link = nil
    }
}

// Same full-stage, zero-anchor layer and stationary parent mask as Phase 2.
// Set contents on acquisition only. The caller batches both panes and bands
// inside one CATransaction with actions disabled. Lighting is separate.
@MainActor
func updateTop(_ page: CALayer, mask: CALayer, size: CGSize,
               q: Double, rtl: Bool, projective: Bool, capDegrees: Double) {
    let w = Double(size.width), h = Double(size.height)
    precondition(w.isFinite && h.isFinite && w > 0 && h > 0 && (0...1).contains(q))
    let shift = w * q
    mask.frame = CGRect(x: rtl ? shift : 0, y: 0, width: w - shift, height: h)
    var t = CATransform3DIdentity
    if projective {
        let theta = q * capDegrees * (.pi / 180)
        let c = cos(theta), k = sin(theta) / (4 * w)
        let offset = (w - shift) * (1 - w * k) - w * c
        t.m11 = rtl ? c + w * k : c
        t.m41 = rtl ? w * (1 - w * k - c) - offset : offset
        t.m12 = (rtl ? 0.5 : -0.5) * h * k
        t.m42 = rtl ? -0.5 * h * w * k : 0
        t.m14 = rtl ? k : -k
        t.m44 = rtl ? 1 - w * k : 1
    } else {
        t.m41 = rtl ? shift : -shift
    }
    page.transform = t
}
