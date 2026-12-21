// Laying bodies out for printing: each one turned onto the side that needs the least support, set down on the bed (z = 0), and
// placed side by side so that none overlap. Used when exporting for a slicer; the part itself is not changed.
// The choice of side reads the flat faces only, like the design check: a face tipped more than 45° from upright that is not on the
// bed needs support. Of the six square-on ways to stand, the one that fits the printer, needs the least support and stands on the
// most flat area wins; on a tie the body stays as modelled.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd

public enum PrintLayout {
    /// A flat face: its outward normal, its box and its area.
    public struct Flat: Sendable, Equatable {
        public var normal: SIMD3<Double>
        public var lo: SIMD3<Double>
        public var hi: SIMD3<Double>
        public var area: Double

        public init(normal: SIMD3<Double>, lo: SIMD3<Double>, hi: SIMD3<Double>, area: Double) {
            self.normal = normal; self.lo = lo; self.hi = hi; self.area = area
        }
    }

    /// One way to stand: the direction (in the body as modelled) that faces the bed, and what it costs.
    public struct Side: Sendable, Equatable {
        public var down: SIMD3<Double>
        /// Flat area facing down more steeply than 45° that is not on the bed (mm²).
        public var overhang: Double
        /// Flat area on the bed (mm²).
        public var contact: Double
        /// Whether the body stood this way fits the printer.
        public var fits: Bool
    }

    /// The six ways down, as modelled first.
    public static let downs: [SIMD3<Double>] = [SIMD3(0, 0, -1), SIMD3(0, 0, 1), SIMD3(-1, 0, 0), SIMD3(1, 0, 0), SIMD3(0, -1, 0), SIMD3(0, 1, 0)]

    /// The space between bodies on the bed (mm).
    public static let gap = 10.0

    /// The body's flat faces.
    public static func flats(of body: KBody) -> [Flat] {
        body.faceNames.compactMap { name in
            guard let m = try? body.measure(.face(name)), m.geometry == .plane, let n = m.direction else { return nil }
            return Flat(normal: n, lo: m.bounds.min, hi: m.bounds.max, area: m.size)
        }
    }

    /// The six ways to stand, as modelled first.
    public static func sides(flats: [Flat], min lo: SIMD3<Double>, max hi: SIMD3<Double>, bed: SIMD3<Double>) -> [Side] {
        downs.map { d in
            let i = d.x != 0 ? 0 : d.y != 0 ? 1 : 2
            let s = d[i]
            // How far along `down` a point is: the bed is where the body goes furthest.
            let bedLevel = s > 0 ? hi[i] : -lo[i]
            var overhang = 0.0, contact = 0.0
            for f in flats {
                let facing = s * f.normal[i]
                let nearest = s > 0 ? f.lo[i] : -f.hi[i]  // the face's point least far along `down`
                let onBed = nearest >= bedLevel - 0.01
                if onBed, facing > 0.999 { contact += f.area }
                if !onBed, facing > 0.72, f.area > 2 { overhang += f.area }  // steeper than 45°: a 45° chamfer prints without support
            }
            let size = hi - lo
            let height = size[i]
            let foot = [0, 1, 2].filter { $0 != i }.map { size[$0] }
            let fits = height <= bed.z + 1e-3
                && ((foot[0] <= bed.x + 1e-3 && foot[1] <= bed.y + 1e-3) || (foot[1] <= bed.x + 1e-3 && foot[0] <= bed.y + 1e-3))
            return Side(down: d, overhang: overhang, contact: contact, fits: fits)
        }
    }

    /// The best of the six ways: fits the printer, least support (to the square millimetre), most area on the bed, as modelled.
    public static func best(_ sides: [Side]) -> Side {
        sides.enumerated().min { a, b in
            if a.element.fits != b.element.fits { return a.element.fits }
            let oa = a.element.overhang.rounded(), ob = b.element.overhang.rounded()
            if oa != ob { return oa < ob }
            if abs(a.element.contact - b.element.contact) > 0.5 { return a.element.contact > b.element.contact }
            return a.offset < b.offset
        }!.element
    }

    /// The direction (as modelled) that is best put down on the bed.
    public static func bestDown(of body: KBody, bed: SIMD3<Double>) -> SIMD3<Double> {
        guard let b = tightBounds(body) else { return downs[0] }
        return best(sides(flats: flats(of: body), min: b.min, max: b.max, bed: bed)).down
    }

    /// The turn that brings `down` to point at the bed (−z): an axis and an angle in radians, or nil for none.
    static func turn(bringingDown d: SIMD3<Double>) -> (axis: SIMD3<Double>, angle: Double)? {
        let x = SIMD3(1.0, 0, 0), y = SIMD3(0, 1.0, 0)
        switch d {
        case SIMD3(0, 0, 1): return (x, .pi)
        case SIMD3(1, 0, 0): return (y, .pi / 2)
        case SIMD3(-1, 0, 0): return (y, -.pi / 2)
        case SIMD3(0, 1, 0): return (x, -.pi / 2)
        case SIMD3(0, -1, 0): return (x, .pi / 2)
        default: return nil
        }
    }

    /// The body turned onto its best side and set down on the bed (its lowest point at z = 0). Where it sits across the bed is kept.
    public static func laidFlat(_ body: KBody, bed: SIMD3<Double>) throws -> KBody {
        var out = body
        if let b = tightBounds(body), let t = turn(bringingDown: bestDown(of: body, bed: bed)) {
            out = try out.rotated(about: (b.min + b.max) / 2, axis: t.axis, angle: t.angle)
            // A turn by a right angle the other way round than expected would leave the chosen side on top: check, and turn back over.
            if let c = tightBounds(out) {
                let chosen = best(sides(flats: flats(of: out), min: c.min, max: c.max, bed: bed))
                let onBed = sides(flats: flats(of: out), min: c.min, max: c.max, bed: bed)[0]
                if onBed.overhang.rounded() > chosen.overhang.rounded() {
                    out = try out.rotated(about: (c.min + c.max) / 2, axis: t.axis, angle: .pi)
                }
            }
        }
        guard let b = tightBounds(out) else { return out }
        return try out.translated(SIMD3(0, 0, -b.min.z))
    }

    /// The bodies each laid flat and placed side by side in rows, the group centred on the bed. What does not fit on one bed goes on
    /// further beds beside it (as a slicer's plates sit), each centred the same way.
    /// `turn` (degrees, Print ▸ Turn on bed) turns each body about the vertical once it is laid flat, before they are placed.
    public static func arranged(_ bodies: [KBody], bed: SIMD3<Double>, turn: Double = 0) throws -> [KBody] {
        let laid = try bodies.map { body -> KBody in
            let flat = try laidFlat(body, bed: bed)
            guard turn != 0, let b = tightBounds(flat) else { return flat }
            return try flat.rotated(about: (b.min + b.max) / 2, axis: SIMD3(0, 0, 1), angle: turn * .pi / 180)
        }
        let boxes = laid.map { tightBounds($0) ?? (min: .zero, max: .zero) }
        let dims = boxes.map { $0.max - $0.min }
        let packed = PrintSplitBuilder.pack(dims, in: bed, gap: gap)
        var out: [KBody] = []
        for plate in 0..<packed.plates {
            let members = laid.indices.filter { packed.plate[$0] == plate }
            guard !members.isEmpty else { continue }
            // The group's extent, to centre it.
            var extent = SIMD2<Double>(0, 0)
            for i in members { extent = simd_max(extent, packed.at[i] + SIMD2(dims[i].x, dims[i].y)) }
            let start = SIMD2(bed.x, bed.y) / 2 - extent / 2 + SIMD2(Double(plate) * (bed.x + 2 * gap), 0)
            for i in members {
                let target = start + packed.at[i]
                out.append(try laid[i].translated(SIMD3(target.x - boxes[i].min.x, target.y - boxes[i].min.y, 0)))
            }
        }
        // Back in the order given.
        var ordered = [KBody?](repeating: nil, count: laid.count)
        var next = 0
        for plate in 0..<packed.plates {
            for i in laid.indices where packed.plate[i] == plate { ordered[i] = out[next]; next += 1 }
        }
        return ordered.compactMap { $0 }
    }

    /// The tight box round the body (what Measure shows), or the quick one if that fails.
    static func tightBounds(_ body: KBody) -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        (try? body.measure(.body))?.bounds ?? body.bounds
    }
}
