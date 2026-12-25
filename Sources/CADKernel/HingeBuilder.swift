// Builds a Hinge between two parts that stand side by side, with the construction and sizes of the assistant's tested recipe
// (AIRecipes.hinge): the first part gets the two outer knuckles with the pin through them, the second the middle knuckle, with a gap all
// round the pin. It prints together with the parts, as they stand.
//
// The recipe has the hinge on two flat leaves. Here an arm goes from each knuckle to the side of its part. The pin's middle is halfway
// between the parts and level with their tops, so they fold shut top against top. Under the knuckles the arms slope at 45°, so nothing
// hangs in the air when it prints.
//
// Seen along the pin, y goes from the first part to the second and z up, both from the pin's middle.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

/// Where a hinge came to be: its pin's middle line, for checking that it turns.
public struct HingeInfo: Sendable {
    public var first: FeatureID
    public var second: FeatureID
    /// A point on the pin's middle line, and the way it runs. Turned about it by a positive angle, the second part folds onto the first.
    public var origin: SIMD3<Double>
    public var axis: SIMD3<Double>
}

enum HingeBuilder {
    /// How far an arm goes into its part, so that they are one.
    static let bite = 0.5
    /// The least of a part's side an arm has to hold on to, in height.
    static let leastHold = 1.5
    /// The least plastic round the pin's hole.
    static let leastWall = 0.8
    /// Parts further apart than this are not beside each other.
    static let reach = 40.0

    struct Sizes {
        var radius: Double, pin: Double, knuckle: Double, gap: Double, position: Double
        var length: Double { 3 * knuckle + 2 * gap }
        /// The least room between the parts.
        var room: Double { 2 * (radius + gap) }

        init(_ f: HingeFeature, _ p: ParameterValues) throws {
            func mm(_ s: String) throws -> Double { try p.value(of: s, kind: .length) }
            radius = try mm(f.diameter) / 2; pin = try mm(f.pin) / 2; knuckle = try mm(f.knuckle); gap = try mm(f.gap); position = try mm(f.position)
            guard gap >= 0.1, gap <= 2 else { throw KernelError(message: "the gap in the hinge has to be between 0.1 and 2 mm") }
            guard pin >= 1 else { throw KernelError(message: "the hinge's pin has to be at least 2 mm thick, or it breaks") }
            guard knuckle >= 3 else { throw KernelError(message: "each part of the hinge has to be at least 3 mm long") }
            guard radius - pin - gap >= leastWall - 1e-6 else {
                throw KernelError(message: "the hinge is too thin for its pin: make it at least \(SnapLidBuilder.mm(2 * (pin + gap + leastWall))) mm across, or the pin thinner")
            }
        }
    }

    /// The side of a part, as seen from the hinge.
    struct Side {
        var body: KBody
        var face: String
        var frame: Frame
        var bounds: (min: SIMD3<Double>, max: SIMD3<Double>)
        /// Its top and the bottom of the side itself.
        var top: Double, faceTop: Double, faceBottom: Double, bottom: Double

        init(_ body: KBody, _ face: String) throws {
            self.body = body; self.face = face
            let m = try body.measure(.face(face))
            guard m.geometry == .plane else { throw KernelError(message: "a hinge needs a flat side to sit on, and this one is curved") }
            frame = try body.faceFrame(face)
            guard abs(simd_normalize(frame.normal).z) < 0.001 else {
                throw KernelError(message: "a hinge goes on an upright side of a part, and this side slopes or faces up or down")
            }
            // A hinge that is there already may have cut the side in two ("side", "side#2"): it is still one side.
            let whole = face.prefix { $0 != "#" }
            bounds = body.faceNames.reduce(m.bounds) { all, name in
                guard name != face, name.prefix(while: { $0 != "#" }) == whole, let b = (try? body.measure(.face(name)))?.bounds else { return all }
                return (simd_min(all.min, b.min), simd_max(all.max, b.max))
            }
            guard let all = PrintLayout.tightBounds(body) else { throw KernelError(message: "the part is empty") }
            top = all.max.z; bottom = all.min.z; faceTop = bounds.max.z; faceBottom = bounds.min.z
        }

        /// How far the side runs along a level direction.
        func span(_ x: SIMD3<Double>) -> (lo: Double, hi: Double) {
            // An upright flat side: its box's ends along that direction are its own.
            let a = simd_dot(SIMD3(bounds.min.x, bounds.min.y, 0), x), b = simd_dot(SIMD3(bounds.max.x, bounds.max.y, 0), x)
            let c = simd_dot(SIMD3(bounds.min.x, bounds.max.y, 0), x), d = simd_dot(SIMD3(bounds.max.x, bounds.min.y, 0), x)
            // Of the box's two diagonals, the side lies along the longer reach.
            return abs(a - b) >= abs(c - d) ? (min(a, b), max(a, b)) : (min(c, d), max(c, d))
        }
    }

    /// Where the hinge goes: the pin's middle line starts at `origin` and runs along `x`; `y` is from the first part to the second.
    struct Place {
        var origin: SIMD3<Double>, x: SIMD3<Double>, y: SIMD3<Double>
        /// Half the way between the parts.
        var half: Double

        func prism(_ outline: [SIMD2<Double>], _ from: Double, _ to: Double, _ id: String) throws -> KBody {
            let s = try KSketch(frame: Frame(origin: origin + x * from, normal: x, xAxis: y))
            for i in outline.indices { try s.addLine("l\(i)", outline[i], outline[(i + 1) % outline.count]) }
            guard let region = try s.buildRegions().first else { throw KernelError(message: "the hinge could not be drawn") }
            return try KBody.extrude([s.profile(region.index)], direction: x, distance: to - from, featureID: id)
        }

        func rod(_ radius: Double, _ from: Double, _ to: Double, _ id: String) throws -> KBody {
            try KBody.primitive(.cylinder(diameter: 2 * radius, height: to - from), on: Frame(origin: origin + x * from, normal: x, xAxis: y), featureID: id)
        }
    }

    /// The gap between two sides that face each other, if they do: parallel, the second in front of the first.
    static func between(_ a: Side, _ b: Side) -> Double? {
        let n = simd_normalize(a.frame.normal)
        guard simd_dot(n, simd_normalize(b.frame.normal)) < -0.9999 else { return nil }
        return simd_dot(b.frame.origin - a.frame.origin, n)
    }

    /// What two sides share: how far apart they are, and for how long they run along each other.
    static func shared(_ a: Side, _ b: Side) -> (apart: Double, length: Double)? {
        guard let apart = between(a, b) else { return nil }
        let x = simd_normalize(simd_cross(simd_normalize(a.frame.normal), SIMD3(0, 0, 1))), p = a.span(x), q = b.span(x)
        return (apart, min(p.hi, q.hi) - max(p.lo, q.lo))
    }

    /// `others`: the hinges these two parts have already. All of them must turn about one line, or the parts would not turn at all.
    static func place(_ a: Side, _ b: Side, _ s: Sizes, others: [HingeInfo] = []) throws -> Place {
        let y = simd_normalize(a.frame.normal), x = simd_normalize(simd_cross(y, SIMD3(0, 0, 1)))
        guard let apart = between(a, b) else { throw KernelError(message: "the two sides don't face each other any more, so there is no place for the hinge") }
        guard apart > 0 else { throw KernelError(message: "the two parts are not side by side: put them next to each other, with \(SnapLidBuilder.mm(s.room)) mm between them") }
        guard apart >= s.room - 1e-6 else {
            throw KernelError(message: "there are only \(SnapLidBuilder.mm(apart)) mm between the two parts, and the hinge needs \(SnapLidBuilder.mm(s.room)). "
                              + "Move them \(up(s.room - apart)) mm further apart, or make the hinge thinner")
        }
        guard apart <= reach else { throw KernelError(message: "the two parts are \(SnapLidBuilder.mm(apart)) mm apart, too far for a hinge. Put them \(SnapLidBuilder.mm(s.room)) mm from each other") }
        let p = a.span(x), q = b.span(x)
        let lo = max(p.lo, q.lo), hi = min(p.hi, q.hi)
        guard hi - lo >= s.length - 1e-6 else {
            throw KernelError(message: "the two sides only run along each other for \(SnapLidBuilder.mm(max(hi - lo, 0))) mm, and the hinge is \(SnapLidBuilder.mm(s.length)) mm long")
        }
        let start = (lo + hi) / 2 + s.position - s.length / 2
        guard start >= lo - 1e-6, start + s.length <= hi + 1e-6 else { throw KernelError(message: "that far along, the hinge sticks out past the end of a part") }
        // Folded over, the second part's top comes down on the first's when the pin is level with the middle of the two.
        var z = max(min(a.bottom, b.bottom) + s.radius, (a.top + b.top) / 2)
        let wall = simd_dot(a.frame.origin, y)
        if let first = others.first {
            guard abs(simd_dot(first.axis, x)) > 0.9999, abs(simd_dot(first.origin, y) - wall - apart / 2) < 0.01 else {
                throw KernelError(message: "the two parts have a hinge on another side already, and with both they could not turn")
            }
            z = first.origin.z
        }
        return Place(origin: x * start + y * (wall + apart / 2) + SIMD3(0, 0, z), x: x, y: y, half: apart / 2)
    }

    /// Rounded up to a tenth, so doing as it says is enough.
    private static func up(_ v: Double) -> String { SnapLidBuilder.mm((v * 10 - 1e-6).rounded(.up) / 10) }

    /// An arm from the pin's middle to a side, seen along the pin; `way` is −1 for the first part and 1 for the second. Drawn as if the
    /// side were at positive x, then turned round for the first.
    static func arm(_ side: Side, _ way: Double, _ p: Place, _ s: Sizes) throws -> (outline: [SIMD2<Double>], hold: [SIMD2<Double>]) {
        let r = s.radius, t = r / 2.0.squareRoot()
        let top = min(0, side.faceTop - p.origin.z), floor = side.faceBottom - p.origin.z
        /// The underside: at 45°, touching the knuckle's round at (−t, −t).
        func under(_ x: Double) -> Double { -x - 2 * t }
        let wall = p.half, end = wall + bite
        let low = max(under(wall), floor)
        guard side.faceTop - side.faceBottom >= leastHold else {
            throw KernelError(message: "the side is only \(SnapLidBuilder.mm(side.faceTop - side.faceBottom)) mm high, too little for a hinge to hold on to")
        }
        guard top - low >= leastHold else {
            throw KernelError(message: "the tops of the two parts are too different in height (\(SnapLidBuilder.mm(side.top)) mm here) for a hinge that folds them shut. Make them about as high as each other")
        }
        var out: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(r, 0), SIMD2(wall, top), SIMD2(end, top), SIMD2(end, under(end)), SIMD2(-t, -t)]
        if top > -1e-9 { out.remove(at: 1); out.remove(at: 1) }  // all level: one line
        out = above(floor, out)
        let hold = [SIMD2(wall, top), SIMD2(end, top), SIMD2(end, low), SIMD2(wall, low)]
        return (out.map { SIMD2(way * $0.x, $0.y) }, hold.map { SIMD2(way * $0.x, $0.y) })
    }

    /// What of an outline is above a level.
    private static func above(_ level: Double, _ p: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var out: [SIMD2<Double>] = []
        func put(_ q: SIMD2<Double>) { if out.last.map({ simd_distance($0, q) > 1e-6 }) ?? true { out.append(q) } }
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            if a.y >= level { put(a) }
            if (a.y > level) != (b.y > level), abs(a.y - b.y) > 1e-9 { put(a + (b - a) * ((level - a.y) / (b.y - a.y))) }
        }
        if out.count > 1, simd_distance(out[0], out[out.count - 1]) < 1e-6 { out.removeLast() }
        return out
    }

    /// The two halves: what is added to the first part, and to the second.
    static func build(_ a: Side, _ b: Side, _ p: Place, _ s: Sizes, id: String) throws -> (first: KBody, second: KBody) {
        let k = s.knuckle, far = 2 * k + 2 * s.gap
        func half(_ side: Side, _ way: Double, _ ranges: [(Double, Double)], _ name: String) throws -> KBody {
            let shape = try arm(side, way, p, s)
            var out: KBody?
            for (i, range) in ranges.enumerated() {
                let hold = try p.prism(shape.hold, range.0, range.1, "\(id).hold")
                guard try side.body.boolean(hold, SK_COMMON).volume > 0.98 * hold.volume else {
                    throw KernelError(message: "the side of a part isn't solid where the hinge holds on to it. Move the hinge along, or close the opening there")
                }
                let one = try p.rod(s.radius, range.0, range.1, "\(id).\(name)\(i)").boolean(p.prism(shape.outline, range.0, range.1, "\(id).arm\(name)\(i)"), SK_FUSE)
                out = try out?.boolean(one, SK_FUSE) ?? one
            }
            return out!
        }
        let first = try half(a, -1, [(0, k), (far, s.length)], "outer").boolean(p.rod(s.pin, k / 2, s.length - k / 2, "\(id).pin"), SK_FUSE)
        let middle = (k + s.gap, 2 * k + s.gap)
        let second = try half(b, 1, [middle], "middle").boolean(p.rod(s.pin + s.gap, middle.0 - 1, middle.1 + 1, "\(id).bore"), SK_CUT)
        return (first, second)
    }
}

extension Regenerator {
    static func hinge(_ f: HingeFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard f.face.body != f.other.body else { throw KernelError(message: "both sides are on the same part: a hinge goes between two") }
        guard let i = r.bodies.firstIndex(where: { $0.id == f.face.body }), let j = r.bodies.firstIndex(where: { $0.id == f.other.body }) else {
            throw KernelError(message: "one of the hinge's two parts is missing")
        }
        let s = try HingeBuilder.Sizes(f, r.parameters)
        let a = try HingeBuilder.Side(r.bodies[i].body, f.face.face), b = try HingeBuilder.Side(r.bodies[j].body, f.other.face)
        let pair: Set = [f.face.body, f.other.body]
        // Read from the hole round the pin, which has gone along if the parts were moved since.
        let others = r.hinges.filter { [$0.value.first, $0.value.second] as Set == pair }.compactMap { id, info -> HingeInfo? in
            guard let body = r.body(info.second), let bore = body.faceNames.first(where: { $0.hasPrefix("\(id).bore") }),
                  let c = try? body.faceCylinder(bore) else { return nil }
            return HingeInfo(first: info.first, second: info.second, origin: c.start, axis: simd_normalize(c.direction))
        }
        let p = try HingeBuilder.place(a, b, s, others: others)
        let made = try HingeBuilder.build(a, b, p, s, id: feature.id)
        // Neither half may run into the other part, as it stands or on its way over.
        for angle in [0, 0.5, 1.0] {
            let swung = angle == 0 ? made.second : try made.second.rotated(about: p.origin, axis: p.x, angle: angle * .pi)
            guard try a.body.boolean(swung, SK_COMMON).volume < 0.01, try angle > 0 || b.body.boolean(made.first, SK_COMMON).volume < 0.01 else {
                throw KernelError(message: "something on one of the parts sticks out where the hinge has to turn")
            }
        }
        for body in r.bodies where !pair.contains(body.id) && !r.boltBodies.contains(body.id) && !r.referenceBodies.contains(rootBody(body.id)) {
            for half in [made.first, made.second] {
                guard let x = body.body.bounds, let y = half.bounds, overlaps(x, y) else { continue }
                guard try body.body.boolean(half, SK_COMMON).volume < 0.01 else { throw KernelError(message: "\(body.name) is in the way of the hinge") }
            }
        }
        let first = try a.body.boolean(made.first, SK_FUSE), second = try b.body.boolean(made.second, SK_FUSE)
        guard first.isValid, second.isValid else { throw KernelError(message: "the hinge could not be made at these sizes") }
        r.featureInputs[feature.id] = [f.face.body: a.body, f.other.body: b.body]
        r.bodies[i].body = first
        r.bodies[j].body = second
        r.affectedBodies[feature.id] = [f.face.body, f.other.body]
        r.hinges[feature.id] = HingeInfo(first: f.face.body, second: f.other.body, origin: p.origin, axis: p.x)
    }

    /// Where a hinge can go between a part and one beside it.
    public struct HingeSpot: Sendable {
        public var face: FaceRef
        public var other: FaceRef
        /// How far apart the two sides are, and for how long they run along each other, mm.
        public var apart: Double
        public var length: Double
    }

    /// The place for a hinge on a part: between the sides nearest each other that face each other, on the way the clicked face looks if there is
    /// a part that way, else on any side of it. Nil when no other part is beside it.
    public static func hingeSpot(on clicked: FaceRef, in r: RegenResult, leaving out: Set<FeatureID> = []) -> HingeSpot? {
        guard let body = r.body(clicked.body) else { return nil }
        let own = body.faceNames.compactMap { name in (try? HingeBuilder.Side(body, name)).map { (name, $0) } }
        let others = r.bodies.filter { $0.id != clicked.body && !out.contains($0.id) }.map { b in
            (b.id, b.body.faceNames.compactMap { name in (try? HingeBuilder.Side(b.body, name)).map { (name, $0) } })
        }
        func nearest(_ sides: [(String, HingeBuilder.Side)]) -> HingeSpot? {
            var best: HingeSpot?
            for (name, a) in sides {
                for (id, faces) in others {
                    for (across, b) in faces {
                        guard let (apart, length) = HingeBuilder.shared(a, b), apart > -0.001, apart <= HingeBuilder.reach, length > 1 else { continue }
                        if let best, apart > best.apart + 0.001 || (apart > best.apart - 0.001 && length <= best.length) { continue }
                        best = HingeSpot(face: FaceRef(body: clicked.body, face: name), other: FaceRef(body: id, face: across), apart: apart, length: length)
                    }
                }
            }
            return best
        }
        let way = own.first { $0.0 == clicked.face }.map { simd_normalize($0.1.frame.normal) }
        return way.flatMap { n in nearest(own.filter { simd_dot(simd_normalize($0.1.frame.normal), n) > 0.9999 }) } ?? nearest(own)
    }

    /// How far from the middle of the stretch two sides share a point is, along it: a hinge's position.
    public static func hingePosition(of p: SIMD3<Double>, at spot: HingeSpot, in r: RegenResult) -> Double? {
        guard let a = r.body(spot.face.body).flatMap({ try? HingeBuilder.Side($0, spot.face.face) }),
              let b = r.body(spot.other.body).flatMap({ try? HingeBuilder.Side($0, spot.other.face) }) else { return nil }
        let x = simd_normalize(simd_cross(simd_normalize(a.frame.normal), SIMD3(0, 0, 1))), s = a.span(x), t = b.span(x)
        return simd_dot(p, x) - (max(s.lo, t.lo) + min(s.hi, t.hi)) / 2
    }
}

extension RegenResult {
    /// The bodies in groups that print as they stand to each other: parts a hinge joins are one group, any other body one by itself.
    public func printGroups(of ids: [FeatureID]) -> [[Int]] {
        var group = Array(ids.indices)
        for h in hinges.values {
            guard let a = ids.firstIndex(of: h.first), let b = ids.firstIndex(of: h.second), group[a] != group[b] else { continue }
            let from = max(group[a], group[b]), to = min(group[a], group[b])
            for i in group.indices where group[i] == from { group[i] = to }
        }
        return Dictionary(grouping: ids.indices, by: { group[$0] }).sorted { $0.key < $1.key }.map { $0.value.sorted() }
    }
}
