// A sheet of paper in a photo: where its corners are says how the camera looked at it, so every point of the photo has a place on the
// sheet in millimetres. The photo is read into a map of how unlike paper each spot of the sheet is, which PhotoOutline.swift takes the
// outlines from. Finding the sheet in the photo is the app's work (PhotoReader.swift).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The paper the object lies on.
public enum PaperSheet: String, CaseIterable, Sendable {
    case a4, letter

    public var title: String { self == .a4 ? "A4" : "US Letter" }
    public var short: Double { self == .a4 ? 210 : 215.9 }
    public var long: Double { self == .a4 ? 297 : 279.4 }
}

/// How the camera saw a sheet: from millimetres on the sheet (from its first corner, x along the first side, y down the last) to pixels.
public struct SheetView: Sendable, Equatable {
    /// The four corners in the photo, going round clockwise as seen there (x right, y down).
    public let corners: [SIMD2<Double>]
    /// The sheet along its first side and along the next, mm.
    public let size: SIMD2<Double>
    /// The 3 × 3 matrix, row by row.
    private let m: [Double]

    /// Nil when the corners don't go round clockwise or make a shape no sheet can have.
    public init?(corners c: [SIMD2<Double>], size: SIMD2<Double>) {
        guard c.count == 4, Self.turnsRight(c) else { return nil }
        let d1 = c[1] - c[2], d2 = c[3] - c[2], s = c[0] - c[1] + c[2] - c[3]
        let den = vcross(d1, d2)
        guard abs(den) > 1e-9 else { return nil }
        let g = vcross(s, d2) / den, h = vcross(d1, s) / den
        let a = c[1] - c[0] + g * c[1], b = c[3] - c[0] + h * c[3]
        corners = c
        self.size = size
        m = [a.x / size.x, b.x / size.y, c[0].x, a.y / size.x, b.y / size.y, c[0].y, g / size.x, h / size.y, 1]
    }

    /// Whether four corners go round clockwise (y down) with every corner pointing outwards.
    public static func turnsRight(_ c: [SIMD2<Double>]) -> Bool {
        (0..<4).allSatisfy { vcross(c[($0 + 1) % 4] - c[$0], c[($0 + 2) % 4] - c[($0 + 1) % 4]) > 1 }
    }

    public func pixel(_ p: SIMD2<Double>) -> SIMD2<Double> {
        let w = m[6] * p.x + m[7] * p.y + m[8]
        return SIMD2((m[0] * p.x + m[1] * p.y + m[2]) / w, (m[3] * p.x + m[4] * p.y + m[5]) / w)
    }

    /// Where on the sheet a pixel lies, mm.
    public func millimetres(_ q: SIMD2<Double>) -> SIMD2<Double> {
        // Two equations in x and y: the pixel's own, multiplied out.
        let a = m[0] - q.x * m[6], b = m[1] - q.x * m[7], c = q.x * m[8] - m[2]
        let d = m[3] - q.y * m[6], e = m[4] - q.y * m[7], f = q.y * m[8] - m[5]
        let det = a * e - b * d
        guard abs(det) > 1e-300 else { return .zero }
        return SIMD2((c * e - b * f) / det, (a * f - c * d) / det)
    }

    // MARK: the camera

    /// The sheet's two directions as the camera saw them, in units of the focal length, and the first corner.
    private func columns(_ photo: SIMD2<Double>, focal: Double) -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let mid = photo / 2
        func column(_ k: Int) -> SIMD3<Double> { SIMD3((m[k] - mid.x * m[6 + k]) / focal, (m[3 + k] - mid.y * m[6 + k]) / focal, m[6 + k]) }
        return (column(0), column(1), column(2))
    }

    /// Where the camera was: over which point of the sheet, and how high, mm. `focal` is the lens in pixels of this photo.
    public func camera(photo: SIMD2<Double>, focal: Double) -> (foot: SIMD2<Double>, height: Double) {
        let (a, b, t) = columns(photo, focal: focal)
        let scale = 2 / (Self.length(a) + Self.length(b))
        let x = a * scale, y = b * scale, o = t * scale
        let z = SIMD3(x.y * y.z - x.z * y.y, x.z * y.x - x.x * y.z, x.x * y.y - x.y * y.x)
        func dot(_ p: SIMD3<Double>, _ q: SIMD3<Double>) -> Double { p.x * q.x + p.y * q.y + p.z * q.z }
        return (SIMD2(-dot(x, o), -dot(y, o)), abs(dot(z, o)))
    }

    /// How badly the corners fit a real sheet of this size in front of a real camera: 0 is a perfect fit. Without the lens the best of the
    /// usual ones is taken.
    public func misfit(photo: SIMD2<Double>, focal: Double?) -> Double {
        let side = max(photo.x, photo.y)
        let lenses = focal.map { [$0] } ?? (0...24).map { side * 0.6 * pow(6, Double($0) / 24) }
        return lenses.map { f in
            let (a, b, _) = columns(photo, focal: f)
            let la = Self.length(a), lb = Self.length(b)
            return abs(a.x * b.x + a.y * b.y + a.z * b.z) / (la * lb) + abs(log(la / lb))
        }.min()!
    }

    private static func length(_ v: SIMD3<Double>) -> Double { (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot() }

    /// The view of `sheet` with these corners, lying the way round that fits a real camera better. (The sides' lengths in the photo don't
    /// tell: at 45° a sheet's long side looks as short as its short one.)
    public static func best(_ sheet: PaperSheet, corners: [SIMD2<Double>], photo: SIMD2<Double>, focal: Double?) -> SheetView? {
        let ways = [SIMD2(sheet.short, sheet.long), SIMD2(sheet.long, sheet.short)].compactMap { SheetView(corners: corners, size: $0) }
        return ways.min { $0.misfit(photo: photo, focal: focal) < $1.misfit(photo: photo, focal: focal) }
    }
}

/// Numbers on a grid over the sheet.
public struct SheetGrid: Sendable {
    public let width: Int
    public let height: Int
    /// Between two neighbours, mm.
    public let step: Double
    /// Where the first one is, mm.
    public let origin: SIMD2<Double>
    public var values: [Float]

    public init(width: Int, height: Int, step: Double, origin: SIMD2<Double> = .zero, values: [Float]? = nil) {
        self.width = width; self.height = height; self.step = step; self.origin = origin
        self.values = values ?? [Float](repeating: 0, count: width * height)
    }

    /// The value at a point, between its four neighbours; past the edge the edge's.
    public func at(_ p: SIMD2<Double>) -> Double {
        let x = min(max((p.x - origin.x) / step, 0), Double(width - 1) - 1e-6), y = min(max((p.y - origin.y) / step, 0), Double(height - 1) - 1e-6)
        let i = Int(x), j = Int(y), u = x - Double(i), v = y - Double(j), k = j * width + i
        let top = Double(values[k]) * (1 - u) + Double(values[k + 1]) * u
        let bottom = Double(values[k + width]) * (1 - u) + Double(values[k + width + 1]) * u
        return top * (1 - v) + bottom * v
    }
}

extension SheetView {
    /// The gap between two spots looked at, mm: finer than a photo of a whole sheet shows.
    public static let gridStep = 0.25

    /// How unlike the paper each spot of the sheet is: 0 as white as the paper round it, 1 black. A colour counts by the light it lacks
    /// most, so a yellow pencil stands out as a black one does. `pixels`: BGRA, 8 bits each, no gaps between the rows.
    public func unlikePaper(pixels: [UInt8], width: Int, height: Int) -> SheetGrid {
        let step = Self.gridStep
        let nx = Int((size.x / step).rounded(.down)) + 1, ny = Int((size.y / step).rounded(.down)) + 1
        var grid = SheetGrid(width: nx, height: ny, step: step)
        guard width > 1, height > 1, pixels.count >= width * height * 4 else { return grid }
        let m = self.m, size = self.size
        pixels.withUnsafeBufferPointer { px in
            /// The photo's three colours at a place on the sheet.
            func colour(_ x: Double, _ y: Double) -> (Double, Double, Double) {
                let w = m[6] * x + m[7] * y + m[8]
                let u = min(max((m[0] * x + m[1] * y + m[2]) / w - 0.5, 0), Double(width) - 1.001)
                let v = min(max((m[3] * x + m[4] * y + m[5]) / w - 0.5, 0), Double(height) - 1.001)
                let i = Int(u), j = Int(v), fu = u - Double(i), fv = v - Double(j)
                let k = (j * width + i) * 4, below = k + width * 4
                let a = (1 - fu) * (1 - fv), b = fu * (1 - fv), c = (1 - fu) * fv, d = fu * fv
                let blue = Double(px[k]) * a + Double(px[k + 4]) * b + Double(px[below]) * c + Double(px[below + 4]) * d
                let green = Double(px[k + 1]) * a + Double(px[k + 5]) * b + Double(px[below + 1]) * c + Double(px[below + 5]) * d
                let red = Double(px[k + 2]) * a + Double(px[k + 6]) * b + Double(px[below + 2]) * c + Double(px[below + 6]) * d
                return (blue, green, red)
            }
            let paper = PaperLight(size: size, colour: colour)
            grid.values.withUnsafeMutableBufferPointer { out in
                nonisolated(unsafe) let out = out
                nonisolated(unsafe) let colour = colour
                DispatchQueue.concurrentPerform(iterations: ny) { j in
                    let y = Double(j) * step
                    let row = paper.row(y)
                    for i in 0..<nx {
                        let x = Double(i) * step
                        let c = colour(x, y)
                        let b = c.0 / max(row.0.0 + x * (row.0.1 + x * row.0.2), 1)
                        let g = c.1 / max(row.1.0 + x * (row.1.1 + x * row.1.2), 1)
                        let r = c.2 / max(row.2.0 + x * (row.2.1 + x * row.2.2), 1)
                        out[j * nx + i] = Float(min(max(1 - min(b, min(g, r)), 0), 1))
                    }
                }
            }
        }
        return grid
    }
}

/// How bright the bare paper is, all over the sheet: light from a window falls off across it, so what counts as white is not the same
/// everywhere. A gentle bowl (a quadratic in x and y) for each colour, fitted to the spots that are paper.
private struct PaperLight {
    /// For blue, green and red: 1, x, y, x², xy, y².
    var fit: [[Double]] = [[255, 0, 0, 0, 0, 0], [255, 0, 0, 0, 0, 0], [255, 0, 0, 0, 0, 0]]

    init(size: SIMD2<Double>, colour: (Double, Double) -> (Double, Double, Double)) {
        // Spots 6 mm apart, each the brighter half of a few looks, so that print or grain doesn't darken it.
        var at: [SIMD2<Double>] = [], seen: [[Double]] = []
        let cell = 6.0
        for y in stride(from: cell, to: size.y - cell / 2, by: cell) {
            for x in stride(from: cell, to: size.x - cell / 2, by: cell) {
                var looks: [(Double, Double, Double)] = []
                for v in -1...1 { for u in -1...1 { looks.append(colour(x + Double(u) * 1.7, y + Double(v) * 1.7)) } }
                looks.sort { $0.0 + $0.1 + $0.2 > $1.0 + $1.1 + $1.2 }
                let top = looks.prefix(5)
                at.append(SIMD2(x, y) / 100)
                seen.append([top.reduce(0) { $0 + $1.0 } / 5, top.reduce(0) { $0 + $1.1 } / 5, top.reduce(0) { $0 + $1.2 } / 5])
            }
        }
        guard at.count > 20 else { return }
        let terms = at.map { [1, $0.x, $0.y, $0.x * $0.x, $0.x * $0.y, $0.y * $0.y] }
        let light = seen.map { $0[0] + $0[1] + $0[2] }
        // Objects and shadows are darker than the paper, never brighter: what lies above the bowl pulls at it far harder than what lies
        // below, so it rises to the paper. Then what is clearly below is left out.
        var weights = [Double](repeating: 1, count: at.count)
        for round in 0..<24 {
            guard let f = Self.solve(terms, light, weights) else { return }
            for i in at.indices {
                let there = Self.value(f, terms[i])
                weights[i] = round < 18 ? (light[i] > there ? 1 : 0.03) : (light[i] > there * 0.94 ? 1 : 0)
            }
        }
        for c in 0..<3 {
            guard let f = Self.solve(terms, seen.map { $0[c] }, weights) else { return }
            // Back from decimetres to millimetres.
            fit[c] = [f[0], f[1] / 100, f[2] / 100, f[3] / 1e4, f[4] / 1e4, f[5] / 1e4]
        }
    }

    /// The bowl along one row, as a quadratic in x, for each colour.
    func row(_ y: Double) -> ((Double, Double, Double), (Double, Double, Double), (Double, Double, Double)) {
        func along(_ f: [Double]) -> (Double, Double, Double) { (f[0] + f[2] * y + f[5] * y * y, f[1] + f[4] * y, f[3]) }
        return (along(fit[0]), along(fit[1]), along(fit[2]))
    }

    private static func value(_ f: [Double], _ t: [Double]) -> Double { zip(f, t).reduce(0) { $0 + $1.0 * $1.1 } }

    /// Weighted least squares.
    private static func solve(_ terms: [[Double]], _ y: [Double], _ w: [Double]) -> [Double]? {
        var a = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6)
        for (i, t) in terms.enumerated() where w[i] > 0 {
            for r in 0..<6 {
                for c in 0..<6 { a[r][c] += w[i] * t[r] * t[c] }
                a[r][6] += w[i] * t[r] * y[i]
            }
        }
        return solveLinear(a)
    }
}

/// Solves n equations (each row its n factors and then the right side); nil when they don't settle it.
func solveLinear(_ rows: [[Double]]) -> [Double]? {
    var a = rows
    let n = a.count
    for i in 0..<n {
        guard let p = (i..<n).max(by: { abs(a[$0][i]) < abs(a[$1][i]) }), abs(a[p][i]) > 1e-9 else { return nil }
        a.swapAt(i, p)
        for r in 0..<n where r != i {
            let k = a[r][i] / a[i][i]
            if k != 0 { for c in i...n { a[r][c] -= k * a[i][c] } }
        }
    }
    return (0..<n).map { a[$0][n] / a[$0][$0] }
}
