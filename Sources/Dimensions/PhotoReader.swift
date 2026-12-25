// Reads a photo for File ▸ Import ▸ Outline From Photo and finds the sheet of paper in it. Apple's Vision framework says roughly where the
// sheet is; its corners are then taken from the paper's own edges in the full photo. Everything happens on this Mac.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CoreGraphics
import Foundation
import ImageIO
import simd
import Vision

/// A photo as it is meant to be seen: turned the way the camera was held.
struct ObjectPhoto: Sendable {
    let image: CGImage
    /// A smaller one for the window, quick to draw.
    let preview: CGImage
    /// BGRA, 8 bits each.
    let pixels: [UInt8]
    let width: Int
    let height: Int
    /// The lens, in pixels of this photo; nil when the file doesn't say.
    let focal: Double?

    var size: SIMD2<Double> { SIMD2(Double(width), Double(height)) }

    /// Nil when the data isn't a picture.
    init?(_ data: Data) {
        guard let image = ReferenceImage.decode(data), let read = ReferenceImage.premultipliedPixels(image) else { return nil }
        self.image = image
        preview = ReferenceImage.decode(data, maxPixels: 1600) ?? image
        (pixels, width, height) = read
        // A camera notes its lens as the one that would see as much on 35 mm film, whose picture is 43.27 mm from corner to corner.
        var lens: Double?
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let mm = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue, mm > 5, mm < 2000 { lens = mm }
        let across = (Double(read.width) * Double(read.width) + Double(read.height) * Double(read.height)).squareRoot()
        focal = lens.map { $0 / 43.27 * across }
    }

    /// How bright it is at a point, 0 to 255.
    private func light(_ p: SIMD2<Double>) -> Double {
        let u = min(max(p.x - 0.5, 0), Double(width) - 1.001), v = min(max(p.y - 0.5, 0), Double(height) - 1.001)
        let i = Int(u), j = Int(v), fu = u - Double(i), fv = v - Double(j)
        func at(_ i: Int, _ j: Int) -> Double {
            let k = (min(j, height - 1) * width + min(i, width - 1)) * 4
            return 0.114 * Double(pixels[k]) + 0.587 * Double(pixels[k + 1]) + 0.299 * Double(pixels[k + 2])
        }
        return (at(i, j) * (1 - fu) + at(i + 1, j) * fu) * (1 - fv) + (at(i, j + 1) * (1 - fu) + at(i + 1, j + 1) * fu) * fv
    }

    // MARK: the sheet

    /// The four corners of the sheet, clockwise from the one at the top left of the photo; nil when there is no sheet to be seen.
    func findSheet() -> [SIMD2<Double>]? {
        let handler = VNImageRequestHandler(cgImage: image)
        let document = VNDetectDocumentSegmentationRequest()
        let rectangles = VNDetectRectanglesRequest()
        rectangles.minimumAspectRatio = 0.3
        rectangles.maximumAspectRatio = 1
        rectangles.quadratureTolerance = 40
        rectangles.minimumSize = 0.2
        rectangles.minimumConfidence = 0.3
        rectangles.maximumObservations = 8
        try? handler.perform([document])
        try? handler.perform([rectangles])
        let seen = (document.results ?? []) + (rectangles.results ?? [])
        let sheets = seen.compactMap { r -> [SIMD2<Double>]? in
            // Vision counts from the bottom left, 0 to 1.
            let c = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft].map { SIMD2(Double($0.x) * size.x, (1 - Double($0.y)) * size.y) }
            guard let rough = Self.ordered(c) else { return nil }
            return edges(near: rough)
        }
        // The object itself can be a rectangle: the sheet is the largest.
        return sheets.max { Self.area($0) < Self.area($1) }
    }

    /// The corners clockwise as seen in the photo, the one nearest its top left first; nil if they make no sheet.
    static func ordered(_ c: [SIMD2<Double>]) -> [SIMD2<Double>]? {
        let mid = c.reduce(.zero, +) / 4
        let round = c.sorted { atan2($0.y - mid.y, $0.x - mid.x) < atan2($1.y - mid.y, $1.x - mid.x) }
        guard let first = round.indices.min(by: { round[$0].x + round[$0].y < round[$1].x + round[$1].y }) else { return nil }
        let out = (0..<4).map { round[(first + $0) % 4] }
        return SheetView.turnsRight(out) ? out : nil
    }

    private static func area(_ c: [SIMD2<Double>]) -> Double {
        let a = c[2] - c[0], b = c[3] - c[1]
        return abs(a.x * b.y - a.y * b.x) / 2
    }

    /// The corners set to where the paper's edges really meet: along each side the step from paper to table is looked for in many places, and
    /// a line laid through them. Nil when these are not the sides of something brighter than what is round it.
    private func edges(near rough: [SIMD2<Double>]) -> [SIMD2<Double>]? {
        var corners = rough
        // First over a wide strip, then nearer and nearer.
        for (round, reach) in [0.03, 0.01, 0.004].enumerated() {
            var lines: [(through: SIMD2<Double>, along: SIMD2<Double>)] = []
            var clear = 0
            for k in 0..<4 {
                let a = corners[k], b = corners[(k + 1) % 4], length = simd_length(b - a)
                guard length > 60 else { return nil }
                let along = (b - a) / length, out = SIMD2(along.y, -along.x)  // clockwise with y down: the outside is on the left
                let wide = max(length * reach, 4)
                var steps: [(at: SIMD2<Double>, rise: Double)] = []
                for s in 0..<80 {
                    let p = a + (b - a) * (0.04 + 0.92 * Double(s) / 79)
                    if let found = step(at: p, along: along, out: out, reach: wide) { steps.append(found) }
                }
                guard steps.count >= 24, let line = Self.line(steps.map(\.at)) else {
                    // One side can be unclear (the object lies over it, white on white); it stays where Vision saw it.
                    lines.append((a, along))
                    continue
                }
                clear += 1
                lines.append(line)
            }
            guard clear >= 3 else { return nil }
            var next: [SIMD2<Double>] = []
            for k in 0..<4 {
                let p = lines[(k + 3) % 4], q = lines[k]
                let turn = p.along.x * q.along.y - p.along.y * q.along.x
                guard abs(turn) > 0.1 else { return nil }
                let d = q.through - p.through
                let meet = p.through + p.along * ((d.x * q.along.y - d.y * q.along.x) / turn)
                // Not further than it was looked for: then a line went astray.
                guard simd_length(meet - corners[k]) < max(size.x, size.y) * (round == 0 ? 0.08 : 0.03) else { return nil }
                next.append(meet)
            }
            guard SheetView.turnsRight(next) else { return nil }
            corners = next
        }
        return corners
    }

    /// The sharpest step from bright (inside) to dark (outside) near a point of a side.
    private func step(at p: SIMD2<Double>, along: SIMD2<Double>, out: SIMD2<Double>, reach: Double) -> (at: SIMD2<Double>, rise: Double)? {
        let tick = max(0.5, reach / 30), n = Int(reach / tick) + 3
        let row = (-n...n).map { k -> Double in
            let q = p + out * (Double(k) * tick)
            guard q.x > 0, q.y > 0, q.x < size.x, q.y < size.y else { return .nan }
            return (light(q - along * 1.5) + light(q) + light(q + along * 1.5)) / 3
        }
        let rise = row.indices.map { i -> Double in i < 2 || i > row.count - 3 ? 0 : (row[i - 2] + row[i - 1] - row[i + 1] - row[i + 2]) / 2 }
        guard let k = rise.indices.filter({ rise[$0].isFinite }).max(by: { rise[$0] < rise[$1] }), k > 1, k < row.count - 2, rise[k] > 14,
              row[k - 2] > 90 else { return nil }
        // Between the ticks: the top of a parabola through the three round it.
        let l = rise[k - 1], m = rise[k], r = rise[k + 1], den = l - 2 * m + r
        let shift = den < -1e-9 && l.isFinite && r.isFinite ? min(max((l - r) / (2 * den), -1), 1) : 0
        return (p + out * ((Double(k - n) + shift) * tick), m)
    }

    /// The line through most of the points: those that lie far off (the object, a shadow, a curled corner) lose their say.
    private static func line(_ p: [SIMD2<Double>]) -> (through: SIMD2<Double>, along: SIMD2<Double>)? {
        // To begin with, the line between two of the points that has the most others near it.
        var best: (count: Int, a: SIMD2<Double>, d: SIMD2<Double>)?
        let near = max(1.5, simd_length(p[p.count - 1] - p[0]) * 0.0015)
        for i in stride(from: 0, to: p.count, by: 2) {
            for j in stride(from: i + p.count / 4, to: p.count, by: 2) {
                let d = simd_normalize(p[j] - p[i])
                let count = p.count { abs(d.x * ($0.y - p[i].y) - d.y * ($0.x - p[i].x)) < near }
                if count > best?.count ?? 0 { best = (count, p[i], d) }
            }
        }
        guard var (_, a, d) = best, best!.count * 2 > p.count else { return nil }
        for _ in 0..<4 {
            let kept = p.filter { abs(d.x * ($0.y - a.y) - d.y * ($0.x - a.x)) < near }
            guard kept.count > 8 else { return nil }
            let mid = kept.reduce(.zero, +) / Double(kept.count)
            var xx = 0.0, xy = 0.0, yy = 0.0
            for q in kept { let e = q - mid; xx += e.x * e.x; xy += e.x * e.y; yy += e.y * e.y }
            let turn = atan2(2 * xy, xx - yy) / 2
            let t = SIMD2(cos(turn), sin(turn))
            (a, d) = (mid, simd_dot(t, d) < 0 ? -t : t)
        }
        return (a, d)
    }
}
