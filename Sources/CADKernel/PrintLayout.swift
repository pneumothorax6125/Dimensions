// Laying bodies out for printing: each one turned onto the side that needs the least support, set down on the bed (z = 0), and
// placed side by side so that none overlap. Used when exporting for a slicer; the part itself is not changed.
// The choice of side reads the body's surface: what is tipped more than 45° from upright and not on the bed needs support. Of the ways to
// stand (square-on, or on a big flat face), one that fits the printer and stands steadily wins, then the least support and height;
// when there is little in it the body stays as modelled.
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
        /// How high it stands, mm.
        public var height = 0.0
        /// It stays standing while it prints: enough plastic (and low supports) on the bed, a foot not much narrower than it is tall, and
        /// its middle over it.
        public var steady = true
        /// The way it is drawn.
        public var asModelled = false

        public init(down: SIMD3<Double>, overhang: Double, contact: Double, fits: Bool, height: Double = 0, steady: Bool = true, asModelled: Bool = false) {
            self.down = down; self.overhang = overhang; self.contact = contact; self.fits = fits
            self.height = height; self.steady = steady; self.asModelled = asModelled
        }

        /// What the way costs: the area supports have to fill, and the time height takes. Turning a part from how it is drawn has to be
        /// worth something too.
        var cost: Double { PrintLayout.cost(hanging: overhang, height: height, contact: contact) + (asModelled ? 0 : 30) }
    }

    /// What a way to stand costs, in mm² of support: what hangs (next to nothing needs none), the time height takes, less a little for a
    /// broad foot, which holds on to the bed.
    public static func cost(hanging: Double, height: Double, contact: Double) -> Double {
        (hanging < 20 ? 0 : hanging) + 3 * height - 0.03 * contact
    }

    /// A foot under this area (mm²), or this many times narrower than the part is tall, comes loose or wobbles. The print check warns by the
    /// same two numbers.
    public static let smallestFoot = 100.0, mostTallness = 6.0
    /// Supports up to this tall (mm) steady a part; taller ones wobble along with it.
    static let lowSupport = 30.0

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

    /// The ways a body can stand, as modelled first: square-on, and on each of its big flat faces however they lie (an arm drawn at a slant
    /// lies flat all the same). Read off its surface, so that a round underside counts as well as a flat one.
    public static func sides(of body: KBody, bed: SIMD3<Double>) -> [Side] {
        guard let mesh = try? body.tessellate(), !mesh.indices.isEmpty else { return [] }
        let p = stride(from: 0, to: mesh.positions.count - 2, by: 3).map {
            SIMD3(Double(mesh.positions[$0]), Double(mesh.positions[$0 + 1]), Double(mesh.positions[$0 + 2]))
        }
        struct Triangle { var a: Int, b: Int, c: Int, normal: SIMD3<Double>, area: Double, weight: Double }
        let weight = hangingWeights(mesh)
        var triangles: [Triangle] = [], middle = SIMD3<Double>.zero, volume = 0.0
        for t in 0..<mesh.indices.count / 3 {
            let i = (0..<3).map { Int(mesh.indices[3 * t + $0]) }
            let (a, b, c) = (p[i[0]], p[i[1]], p[i[2]]), n = simd_cross(b - a, c - a), twice = simd_length(n)
            guard twice > 1e-9 else { continue }
            triangles.append(Triangle(a: i[0], b: i[1], c: i[2], normal: n / twice, area: twice / 2, weight: weight[Int(mesh.triangleFace[t])]))
            let v = simd_dot(a, simd_cross(b, c)) / 6
            volume += v
            middle += v * (a + b + c) / 4
        }
        middle = abs(volume) > 1e-9 ? middle / volume : p.reduce(.zero, +) / Double(max(p.count, 1))

        var ways = downs
        let flat = flats(of: body), biggest = flat.map(\.area).max() ?? 0
        for f in flat.sorted(by: { $0.area > $1.area }).prefix(12) where f.area >= 0.1 * biggest {
            let d = simd_normalize(f.normal)
            if !ways.contains(where: { simd_dot($0, d) > 0.9999 }) { ways.append(d) }
        }
        return ways.enumerated().map { n, down in
            let along = p.map { simd_dot($0, down) }
            let level = along.max() ?? 0, height = level - (along.min() ?? 0)
            var hanging = 0.0, contact = 0.0, held = 0.0, foot: [SIMD3<Double>] = []
            for t in triangles {
                let facing = simd_dot(t.normal, down)
                guard facing > 0.72 else { continue }  // steeper than 45°: a 45° chamfer prints without support
                if min(along[t.a], along[t.b], along[t.c]) > level - 0.02 {
                    if facing > 0.999 { contact += t.area; foot += [p[t.a], p[t.b], p[t.c]] }
                } else {
                    hanging += t.weight * t.area * facing
                    // Low supports under a flat face hold the part up as a foot does: a deck with a lip under it lies on them all over.
                    // (Under a round one they don't: a shaft still stands on its end.)
                    if t.weight == 1, facing > 0.99999, min(along[t.a], along[t.b], along[t.c]) > level - lowSupport { held += t.area * facing; foot += [p[t.a], p[t.b], p[t.c]] }
                }
            }
            let x = simd_normalize(simd_cross(down, abs(down.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))), y = simd_cross(down, x)
            var narrow = foot.isEmpty ? 0 : Double.infinity, over = !foot.isEmpty
            for k in 0..<12 where !foot.isEmpty {
                let a = Double(k) * .pi / 12, way = cos(a) * x + sin(a) * y, at = simd_dot(middle, way)
                var lo = Double.infinity, hi = -Double.infinity
                for q in foot { let v = simd_dot(q, way); lo = min(lo, v); hi = max(hi, v) }
                narrow = min(narrow, hi - lo)
                if at < lo || at > hi { over = false }
            }
            let steady = over && (height <= 10 || (contact + held >= smallestFoot && height <= mostTallness * narrow))
            // The room it takes, turned as the export turns it.
            let turned = simd_quatd(from: down, to: SIMD3(0, 0, -1)), flat = p.map { turned.act($0) }
            let size = flat.reduce(SIMD3(repeating: -Double.infinity), simd_max) - flat.reduce(SIMD3(repeating: Double.infinity), simd_min)
            let fits = height <= bed.z + 1e-3
                && ((size.x <= bed.x + 1e-3 && size.y <= bed.y + 1e-3) || (size.y <= bed.x + 1e-3 && size.x <= bed.y + 1e-3))
            return Side(down: down, overhang: hanging, contact: contact, fits: fits, height: height, steady: steady, asModelled: n == 0)
        }
    }

    /// How much of each face counts when it hangs in the air, 0 to 1, by its place in the mesh's `faceNames`. The roof of a small hole or a
    /// screw's countersink bridges, so it takes no support. A strip a line or two wide (the side of a thread, a small round) mostly holds on
    /// to the layer beside it.
    public static func hangingWeights(_ mesh: Mesh) -> [Double] {
        struct Face { var area = 0.0, middle = SIMD3<Double>.zero, lo = SIMD3(repeating: Double.infinity), hi = SIMD3(repeating: -Double.infinity), inward = 0.0, rim: [SIMD2<UInt32>: Int] = [:] }
        var faces = [Face](repeating: Face(), count: mesh.faceNames.count)
        func point(_ i: UInt32) -> SIMD3<Double> {
            let k = 3 * Int(i)
            return SIMD3(Double(mesh.positions[k]), Double(mesh.positions[k + 1]), Double(mesh.positions[k + 2]))
        }
        func each(_ body: (Int, [UInt32], [SIMD3<Double>], SIMD3<Double>) -> Void) {
            for t in 0..<mesh.indices.count / 3 {
                let i = (0..<3).map { mesh.indices[3 * t + $0] }, q = i.map(point)
                body(Int(mesh.triangleFace[t]), i, q, simd_cross(q[1] - q[0], q[2] - q[0]) / 2)
            }
        }
        each { f, i, q, n in
            let area = simd_length(n)
            faces[f].area += area
            faces[f].middle += area * (q[0] + q[1] + q[2]) / 3
            for k in 0..<3 {
                faces[f].lo = simd_min(faces[f].lo, q[k]); faces[f].hi = simd_max(faces[f].hi, q[k])
                faces[f].rim[SIMD2(min(i[k], i[(k + 1) % 3]), max(i[k], i[(k + 1) % 3])), default: 0] += 1
            }
        }
        for f in faces.indices where faces[f].area > 0 { faces[f].middle /= faces[f].area }
        // A hole's wall looks at its own middle, a peg's away from it, and a flat face does neither.
        each { f, _, q, n in faces[f].inward -= simd_dot(n, (q[0] + q[1] + q[2]) / 3 - faces[f].middle) }
        return faces.map { f in
            guard f.area > 0 else { return 1 }
            let size = f.hi - f.lo, middling = size.x + size.y + size.z - size.min() - size.max()
            if middling <= 10.5, f.inward > 0.05 * f.area * middling { return 0 }
            let rim = f.rim.reduce(0.0) { $0 + ($1.value == 1 ? simd_distance(point($1.key.x), point($1.key.y)) : 0) }
            return rim > 0 && 2 * f.area / rim < 2.5 ? 0.2 : 1
        }
    }

    /// The best of the ways: it fits the printer, has something to stand on and stays standing, and then costs least in supports and height.
    /// Lying on a round side, or standing on a tip, it rolls or falls over: a way with next to nothing flat on the bed is out when another one
    /// has something to stand on, whatever support that takes.
    public static func best(_ sides: [Side]) -> Side {
        let most = sides.filter(\.fits).map(\.contact).max() ?? 0, least = max(1, 0.02 * most)
        return sides.enumerated().filter { most < 1 || $0.element.contact >= least }.min { a, b in
            if a.element.fits != b.element.fits { return a.element.fits }
            if a.element.steady != b.element.steady { return a.element.steady }
            let ca = a.element.cost.rounded(), cb = b.element.cost.rounded()
            if ca != cb { return ca < cb }
            if abs(a.element.contact - b.element.contact) > 0.5 { return a.element.contact > b.element.contact }
            return a.offset < b.offset
        }!.element
    }

    /// The direction (as modelled) that is best put down on the bed.
    public static func bestDown(of body: KBody, bed: SIMD3<Double>) -> SIMD3<Double> {
        let ways = sides(of: body, bed: bed)
        return ways.isEmpty ? downs[0] : best(ways).down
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
        case SIMD3(0, 0, -1): return nil
        default: return Regenerator.turnToFaceDown(d)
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
        public private(set) var body: KBody
        public private(set) var pose = Pose()
        /// The tight box round it. Measured when the body is made or turned, and kept: the view asks for it on every frame, and
        /// measuring a body with curved faces takes longer than a frame has.
        public private(set) var box: (min: SIMD3<Double>, max: SIMD3<Double>)?

        public init(_ body: KBody) { self.body = body; box = tightBounds(body) }

        /// Its tight box's size, mm.
        public var size: SIMD3<Double> { box.map { $0.max - $0.min } ?? .zero }

        mutating func rotate(about centre: SIMD3<Double>, axis: SIMD3<Double>, angle: Double) throws {
            body = try body.rotated(about: centre, axis: axis, angle: angle)
            pose = pose.turned(about: centre, axis: axis, angle: angle)
            box = tightBounds(body)
        }

        mutating func translate(_ d: SIMD3<Double>) throws {
            body = try body.translated(d)
            pose = pose.shifted(d)
            box = box.map { ($0.min + d, $0.max + d) }
        }
    }

    /// The box round several laid bodies.
    static func box(of laid: [Laid]) -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        laid.compactMap(\.box).reduce(nil) { all, b in all.map { (simd_min($0.min, b.min), simd_max($0.max, b.max)) } ?? b }
    }

    /// The body turned onto its best side and set down on the bed (its lowest point at z = 0). Where it sits across the bed is kept.
    /// `down`: the direction (in the body as modelled) the user put on the bed instead of the best one, which need not be square-on.
    public static func laid(_ body: KBody, bed: SIMD3<Double>, down: SIMD3<Double>? = nil) throws -> Laid {
        try laid(Laid(body), bed: bed, down: down)
    }

    private static func laid(_ start: Laid, bed: SIMD3<Double>, down: SIMD3<Double>?) throws -> Laid {
        var out = start
        if let down {
            if let b = start.box, let t = Regenerator.turnToFaceDown(down) {
                try out.rotate(about: (b.min + b.max) / 2, axis: t.axis, angle: t.angle)
            }
        } else if let b = start.box {
            let side = bestDown(of: start.body, bed: bed)
            if let t = turn(bringingDown: side) {
                try out.rotate(about: (b.min + b.max) / 2, axis: t.axis, angle: t.angle)
                // Turned the other way round than meant, the chosen side is on top: turn it back over.
                if out.pose.turn.act(side).z > 0.9, let c = out.box { try out.rotate(about: (c.min + c.max) / 2, axis: t.axis, angle: .pi) }
            }
        }
        if let b = out.box { try out.translate(SIMD3(0, 0, -b.min.z)) }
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
                out[group[0]] = try laid(out[group[0]], bed: bed, down: down(group[0]))
                continue
            }
            if let picked = group.lazy.compactMap(down).first, let b = box(of: group.map { out[$0] }), let t = Regenerator.turnToFaceDown(picked) {
                for i in group { try out[i].rotate(about: (b.min + b.max) / 2, axis: t.axis, angle: t.angle) }
            }
            if let b = box(of: group.map { out[$0] }) { for i in group { try out[i].translate(SIMD3(0, 0, -b.min.z)) } }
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
        func box(_ group: [Int]) -> (min: SIMD3<Double>, max: SIMD3<Double>)? { PrintLayout.box(of: group.map { bodies[$0] }) }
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

    /// The tight box round the body (what Measure shows), or the quick one if that fails.
    static func tightBounds(_ body: KBody) -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        (try? body.measure(.body))?.bounds ?? body.bounds
    }
}
