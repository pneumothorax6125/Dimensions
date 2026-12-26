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
    /// Lying on a round side counts as no support, as only flat faces are read, but there it rolls. So that is out when another way stands
    /// flat with hardly anything over the air, like a round box with only a narrow groove in its wall.
    public static func best(_ sides: [Side]) -> Side {
        let stands = sides.contains { $0.fits && $0.contact >= 1 && $0.overhang <= 0.2 * $0.contact }
        return sides.enumerated().filter { !stands || $0.element.contact >= 1 }.min { a, b in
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

    /// How a body as modelled is moved to where it prints: turned about the origin, then shifted. The view draws the bodies with it, so
    /// what is seen in Print is what the file gets.
    public struct Pose: Sendable, Equatable {
        public var turn = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        public var shift = SIMD3<Double>.zero

        public init() {}

        public func point(_ p: SIMD3<Double>) -> SIMD3<Double> { turn.act(p) + shift }

        /// The same, then turned by `angle` (radians) about `axis` through `centre`.
        func turned(about centre: SIMD3<Double>, axis: SIMD3<Double>, angle: Double) -> Pose {
            let more = simd_quatd(angle: angle, axis: axis)
            var out = self
            out.turn = more * turn
            out.shift = more.act(shift - centre) + centre
            return out
        }

        func shifted(_ d: SIMD3<Double>) -> Pose {
            var out = self
            out.shift += d
            return out
        }
    }

    /// A body where it prints, and the move that put it there.
    public struct Laid: Sendable {
        public var body: KBody
        public var pose = Pose()

        public init(_ body: KBody) { self.body = body }

        /// The tight box round it.
        public var box: (min: SIMD3<Double>, max: SIMD3<Double>)? { tightBounds(body) }
        /// Its tight box's size, mm.
        public var size: SIMD3<Double> { box.map { $0.max - $0.min } ?? .zero }

        mutating func rotate(about centre: SIMD3<Double>, axis: SIMD3<Double>, angle: Double) throws {
            body = try body.rotated(about: centre, axis: axis, angle: angle)
            pose = pose.turned(about: centre, axis: axis, angle: angle)
        }

        mutating func translate(_ d: SIMD3<Double>) throws {
            body = try body.translated(d)
            pose = pose.shifted(d)
        }
    }

    /// The body turned onto its best side and set down on the bed (its lowest point at z = 0). Where it sits across the bed is kept.
    /// `down`: the direction (in the body as modelled) the user put on the bed instead of the best one, which need not be square-on.
    public static func laid(_ body: KBody, bed: SIMD3<Double>, down: SIMD3<Double>? = nil) throws -> Laid {
        var out = Laid(body)
        if let down {
            if let b = tightBounds(body), let t = Regenerator.turnToFaceDown(down) {
                try out.rotate(about: (b.min + b.max) / 2, axis: t.axis, angle: t.angle)
            }
        } else if let b = tightBounds(body), let t = turn(bringingDown: bestDown(of: body, bed: bed)) {
            try out.rotate(about: (b.min + b.max) / 2, axis: t.axis, angle: t.angle)
            // A turn by a right angle the other way round than expected would leave the chosen side on top: check, and turn back over.
            if let c = tightBounds(out.body) {
                let ways = sides(flats: flats(of: out.body), min: c.min, max: c.max, bed: bed)
                if ways[0].overhang.rounded() > best(ways).overhang.rounded() {
                    try out.rotate(about: (c.min + c.max) / 2, axis: t.axis, angle: .pi)
                }
            }
        }
        if let b = tightBounds(out.body) { try out.translate(SIMD3(0, 0, -b.min.z)) }
        return out
    }

    public static func laidFlat(_ body: KBody, bed: SIMD3<Double>) throws -> KBody { try laid(body, bed: bed).body }

    /// Bodies placed on the bed: each one where it prints, which plate it is on, and how many plates that takes.
    public struct Plates: Sendable {
        public var bodies: [Laid]
        public var plate: [Int]
        public var count: Int

        public init(bodies: [Laid] = [], plate: [Int] = [], count: Int = 0) {
            self.bodies = bodies; self.plate = plate; self.count = count
        }
    }

    /// Where the front left corner of a plate is: further plates stand to the right of the first, as in a slicer.
    public static func corner(ofPlate i: Int, bed: SIMD3<Double>) -> SIMD2<Double> { SIMD2(Double(i) * (bed.x + 2 * gap), 0) }

    /// The bodies each laid flat and placed side by side in rows, the group centred on the bed. What does not fit on one bed goes on
    /// further beds beside it (as a slicer's plates sit), each centred the same way.
    /// `turn` (degrees, Print ▸ Turn on bed) turns each body about the vertical once it is laid flat, before they are placed.
    /// `downs`: for each body the direction the user put on the bed; nil (or none given) puts it on its best side.
    /// `groups`: which of them (by their place in `bodies`) go together as they stand, like the two parts of a printed hinge; nil: none.
    public static func arranged(_ bodies: [KBody], bed: SIMD3<Double>, turn: Double = 0, downs: [SIMD3<Double>?] = [], groups: [[Int]]? = nil) throws -> [KBody] {
        try plates(laid(bodies, bed: bed, downs: downs, groups: groups), bed: bed, turn: turn, groups: groups).bodies.map(\.body)
    }

    /// Each body turned onto its side and set down. A group is turned as one: as it is drawn, since that is how what holds it together
    /// was made to print, or onto the side the user picked on one of its bodies.
    public static func laid(_ bodies: [KBody], bed: SIMD3<Double>, downs: [SIMD3<Double>?] = [], groups: [[Int]]? = nil) throws -> [Laid] {
        func down(_ i: Int) -> SIMD3<Double>? { i < downs.count ? downs[i] : nil }
        var out = bodies.map { Laid($0) }
        for group in groups ?? bodies.indices.map({ [$0] }) {
            if group.count == 1 {
                out[group[0]] = try laid(bodies[group[0]], bed: bed, down: down(group[0]))
                continue
            }
            if let picked = group.lazy.compactMap(down).first, let b = tightBounds(group.map { bodies[$0] }), let t = Regenerator.turnToFaceDown(picked) {
                for i in group { try out[i].rotate(about: (b.min + b.max) / 2, axis: t.axis, angle: t.angle) }
            }
            if let b = tightBounds(group.map { out[$0].body }) { for i in group { try out[i].translate(SIMD3(0, 0, -b.min.z)) } }
        }
        return out
    }

    /// The bodies as often as they are printed: the first of each in the order given, then the further copies, each of which says which
    /// body it is one of. Parts that go together (`groups`) are copied together, as often as the one that is wanted most.
    public static func copies(_ counts: [Int], groups: [[Int]]? = nil) -> (sources: [Int], groups: [[Int]]?) {
        let groups = groups ?? counts.indices.map { [$0] }
        var sources = Array(counts.indices), all = groups
        for group in groups {
            for _ in 1..<max(1, group.map { counts[$0] }.max() ?? 1) {
                all.append(group.indices.map { sources.count + $0 })
                sources += group
            }
        }
        return (sources, all)
    }

    /// The same, for bodies already laid flat. `places`: where the user put each body (that of a group's first counts for the group);
    /// the ones without a place go on plates of their own after those.
    public static func plates(_ flat: [Laid], bed: SIMD3<Double>, turn: Double = 0, groups: [[Int]]? = nil, places: [PrintPlace?] = []) throws -> Plates {
        var bodies = flat
        let groups = groups ?? bodies.indices.map { [$0] }
        func box(_ group: [Int]) -> (min: SIMD3<Double>, max: SIMD3<Double>)? { tightBounds(group.map { bodies[$0].body }) }
        for group in groups {
            func turnFlat(by angle: Double) throws {
                guard let b = box(group) else { return }
                for i in group { try bodies[i].rotate(about: (b.min + b.max) / 2, axis: SIMD3(0, 0, 1), angle: angle) }
            }
            if turn != 0 { try turnFlat(by: turn * .pi / 180) }
            // Longer than a bed that isn't square, but not than its other side: across it.
            let size = box(group).map { $0.max - $0.min } ?? .zero
            if size.x > bed.x || size.y > bed.y, size.y <= bed.x, size.x <= bed.y { try turnFlat(by: .pi / 2) }
        }
        let boxes = groups.map { box($0) ?? (min: .zero, max: .zero) }
        let dims = boxes.map { $0.max - $0.min }
        var plates = Array(repeating: 0, count: bodies.count), taken = 0, loose: [Int] = []
        for (g, group) in groups.enumerated() {
            guard let first = group.first, first < places.count, let place = places[first] else { loose.append(g); continue }
            let plate = max(0, place.plate), middle = corner(ofPlate: plate, bed: bed) + SIMD2(place.x, place.y)
            taken = max(taken, plate + 1)
            for i in group {
                plates[i] = plate
                try bodies[i].translate(SIMD3(middle.x - (boxes[g].min.x + boxes[g].max.x) / 2, middle.y - (boxes[g].min.y + boxes[g].max.y) / 2, 0))
            }
        }
        guard !loose.isEmpty else { return Plates(bodies: bodies, plate: plates, count: taken) }
        let packed = PrintSplitBuilder.pack(loose.map { dims[$0] }, in: bed, gap: gap)
        for plate in 0..<packed.plates {
            let members = loose.indices.filter { packed.plate[$0] == plate }
            guard !members.isEmpty else { continue }
            // What is on the plate, to centre it.
            var extent = SIMD2<Double>(0, 0)
            for m in members { extent = simd_max(extent, packed.at[m] + SIMD2(dims[loose[m]].x, dims[loose[m]].y)) }
            let start = SIMD2(bed.x, bed.y) / 2 - extent / 2 + corner(ofPlate: taken + plate, bed: bed)
            for m in members {
                let g = loose[m], target = start + packed.at[m]
                for i in groups[g] {
                    plates[i] = taken + plate
                    try bodies[i].translate(SIMD3(target.x - boxes[g].min.x, target.y - boxes[g].min.y, 0))
                }
            }
        }
        return Plates(bodies: bodies, plate: plates, count: taken + packed.plates)
    }

    /// The tight box round several bodies.
    static func tightBounds(_ bodies: [KBody]) -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        bodies.compactMap { tightBounds($0) }.reduce(nil) { all, b in all.map { (simd_min($0.min, b.min), simd_max($0.max, b.max)) } ?? b }
    }

    /// The tight box round the body (what Measure shows), or the quick one if that fails.
    static func tightBounds(_ body: KBody) -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        (try? body.measure(.body))?.bounds ?? body.bounds
    }
}
