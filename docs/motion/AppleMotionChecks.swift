import Foundation
import QuartzCore

@main
struct Checks {
    struct Fixture: Decodable {
        struct Geometry: Decodable {
            struct Point: Decodable {
                let q: Double, binding: Int, source: [Double], projected: [Double]
            }
            let stage: [Double], points: [Point]
        }
        let geometry: Geometry
    }
    struct Tokens: Decodable {
        struct Leaf: Decodable { let capDeg: Double, cameraWidths: Double }
        let leaf: Leaf
    }
    @MainActor static func main() throws {
        func read<T: Decodable>(_ file: String) throws -> T {
            try JSONDecoder().decode(T.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        }
        let fixture: Fixture = try read("docs/motion/motion-fixtures.v1.json")
        let tokens: Tokens = try read("docs/motion/motion-tokens.v1.json")
        precondition(tokens.leaf.cameraWidths == 4)
        let page = CALayer(), mask = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let stage = fixture.geometry.stage
        for point in fixture.geometry.points {
            updateTop(page, mask: mask, size: CGSize(width: stage[0], height: stage[1]),
                      q: point.q, rtl: point.binding == -1, projective: true,
                      capDegrees: tokens.leaf.capDeg)
            let x = point.source[0], y = point.source[1], t = page.transform
            let d = t.m14 * x + t.m44
            precondition(abs((x * t.m11 + t.m41) / d - point.projected[0]) < 0.0005)
            precondition(abs((x * t.m12 + y + t.m42) / d - point.projected[1]) < 0.0005)
        }
        let size = CGSize(width: 731.25, height: 815.5)
        for rtl in [false, true] {
            for projective in [false, true] {
                for i in 0...100 {
                    let q = Double(i) / 100
                    updateTop(page, mask: mask, size: size, q: q, rtl: rtl,
                              projective: projective, capDegrees: tokens.leaf.capDeg)
                    let x = rtl ? 0.0 : Double(size.width), t = page.transform
                    let edge = (x * t.m11 + t.m41) / (t.m14 * x + t.m44)
                    let expected = size.width * (rtl ? q : 1 - q)
                    precondition(abs(edge - expected) < 1e-7)
                    precondition(abs((rtl ? mask.frame.minX : mask.frame.maxX) - expected) < 0.001)
                }
            }
        }
        print("Apple motion: \(fixture.geometry.points.count) projected points and 404 edge/clip checks passed")
    }
}
