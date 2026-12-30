// Puts a bolt, with its nut and washers, in the design, and cuts the hole and the nut pocket it needs.
//
// Everything is measured along the bolt's axis as a depth: 0 at the point clicked, growing into the part. What the bolt goes through is
// found by asking the bodies what lies along that axis, so a lid and the box under it are drilled in one go.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

/// What a bolt came to, for the Inspector.
public struct BoltInfo: Sendable {
    /// The length it is sold as, mm.
    public var length: Double
    /// Something the user should know about it ("no M3 bolt is long enough").
    public var note: String?
    /// The bodies drawn for it: the bolt, then its washers and nut.
    public var bodies: [FeatureID]
    /// Whether it cut anything (in a hole there already it need not).
    public var cuts: Bool
    /// The parts it goes through or into.
    public var holds: Set<FeatureID>
    /// The step as it was built, and the bolt's own volume then, mm³: for the bolt check.
    var made: BoltFeature
    var volume: Double
}

extension RegenResult {
    /// Whether one of these is a bolt (or its nut) and the other a part it is screwed into: they may well be in each other, since a bolt
    /// cuts its thread into the plastic.
    public func fastened(_ a: FeatureID, _ b: FeatureID) -> Bool {
        func holds(_ bolt: FeatureID, _ part: FeatureID) -> Bool {
            if copiedInto[bolt] == part { return true }
            return boltBodies.contains(bolt) && bolt.split(separator: "~").contains { bolts[String($0)]?.holds.contains(part) == true }
        }
        return holds(a, b) || holds(b, a)
    }
}

enum BoltBuilder {
    /// The gap each side of a nut that is pressed in, where no Bolt Fit Test said otherwise.
    static let pressGap = 0.05
    /// Parts this close together are bolted together as one stack.
    static let stackGap = 1.0
    /// A lid this many bolt widths or less above a closed hole is what the bolt holds: a post may stop well below the rim.
    static let coverGap = 2.0
    /// What has to be left of a part under a sunk head or round a nut.
    static let leastWall = 1.0

    /// The bolt's axis: `n` points out of the part, at the head.
    struct Axis {
        var o: SIMD3<Double>
        var n: SIMD3<Double>
        var x: SIMD3<Double>

        func at(_ depth: Double) -> SIMD3<Double> { o - n * depth }

        func cylinder(_ diameter: Double, _ from: Double, _ to: Double, _ id: String) throws -> KBody {
            try KBody.primitive(.cylinder(diameter: diameter, height: to - from), on: Frame(origin: at(from), normal: -n, xAxis: x), featureID: id)
        }

        /// A bar with this outline (x along the axis's x, y square to it), between two depths.
        func prism(_ outline: [SIMD2<Double>], _ from: Double, _ to: Double, along x: SIMD3<Double>? = nil, _ id: String) throws -> KBody {
            let s = try KSketch(frame: Frame(origin: at(from), normal: n, xAxis: x ?? self.x))
            for i in outline.indices { try s.addLine("l\(i)", outline[i], outline[(i + 1) % outline.count]) }
            guard let region = try s.buildRegions().first else { throw KernelError(message: "the nut could not be drawn") }
            return try KBody.extrude([s.profile(region.index)], direction: -n, distance: to - from, featureID: id)
        }

        /// A six-sided bar, `width` across its flats.
        func hexagon(_ width: Double, _ from: Double, _ to: Double, _ id: String) throws -> KBody {
            let r = width / 3.0.squareRoot()
            return try prism((0..<6).map { SIMD2(r * cos(Double($0) * .pi / 3), r * sin(Double($0) * .pi / 3)) }, from, to, id)
        }
    }

    /// A stretch of a body along the axis.
    struct Span {
        var body: FeatureID
        var lo: Double
        var hi: Double
        /// Its corners: how deep, and how far from the axis.
        var points: [(depth: Double, radius: Double)]
        /// It is bought, like a bearing: the bolt goes through the hole it has, and nothing is cut in it.
        var bought = false
    }

    /// The bought parts this bolt fits through: those round the axis with a hole there already. What it would run into is only there to look at.
    static func bearings(_ axis: Axis, _ size: BoltSize, _ bought: [BodyResult]) throws -> [Span] {
        guard !bought.isEmpty else { return [] }
        let solid = Set(try spans(axis, radius: 0.49 * size.diameter, bought).map(\.body))
        return try spans(axis, radius: size.clearance / 2, bought.filter { !solid.contains($0.id) }).map { var s = $0; s.bought = true; return s }
    }

    /// Where the bodies are within `radius` of the axis.
    static func spans(_ axis: Axis, radius: Double, _ bodies: [BodyResult]) throws -> [Span] {
        var lo = Double.infinity, hi = -Double.infinity
        for b in bodies {
            guard let bb = b.body.bounds else { continue }
            for k in 0..<8 {
                let p = SIMD3(k & 1 == 0 ? bb.min.x : bb.max.x, k & 2 == 0 ? bb.min.y : bb.max.y, k & 4 == 0 ? bb.min.z : bb.max.z)
                let d = simd_dot(axis.o - p, axis.n)
                lo = min(lo, d); hi = max(hi, d)
            }
        }
        guard lo < hi else { return [] }
        let probe = try axis.cylinder(2 * radius, lo - 1, hi + 1, "probe")
        guard let pb = probe.bounds else { return [] }
        var out: [Span] = []
        for b in bodies {
            guard let bb = b.body.bounds, overlaps(bb, pb) else { continue }
            // Remembered with the body: while another part of the design moves, this one is asked the same again and again.
            let found = try b.body.memoized("spans \(axis.o) \(axis.n) \(radius)") { () throws -> [Span] in
                let common = try b.body.boolean(probe, SK_COMMON)
                guard !common.isEmpty else { return [] }
                return try ((try? common.splitIntoParts(featureID: "probe")) ?? [common]).compactMap { piece in
                    let mesh = try piece.tessellate()
                    var span = Span(body: b.id, lo: .infinity, hi: -.infinity, points: [])
                    for i in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
                        let p = SIMD3(Double(mesh.positions[i]), Double(mesh.positions[i + 1]), Double(mesh.positions[i + 2])) - axis.o
                        let d = -simd_dot(p, axis.n)
                        span.lo = min(span.lo, d); span.hi = max(span.hi, d)
                        span.points.append((d, simd_length(p + axis.n * d)))
                    }
                    return span.hi - span.lo > 0.05 ? span : nil
                }
            }
            out += found.map { Span(body: b.id, lo: $0.lo, hi: $0.hi, points: $0.points) }
        }
        return out.sorted { $0.lo < $1.lo }
    }

    /// What the bolt goes through and where it can go.
    struct Site {
        var axis: Axis
        /// The parts it holds together, from the head on.
        var stack: [Span]
        /// Where a hole there already is closed at the far end; nil: open, or nothing drilled yet.
        var floor: Double?
        /// The radius of the hole there already; nil on a plain face.
        var hole: Double?

        var top: Double { stack.first!.lo }
        var end: Double { stack.map(\.hi).max()! }
        /// The part furthest from the head.
        var last: Span { stack.max { $0.hi < $1.hi }! }
    }

    /// The parts from `start` on that lie against each other, those within `gap`; a bolt known to reach `reach` goes through all to there,
    /// and leaves what starts past its tip alone unless that touches what it holds.
    private static func stack(_ spans: [Span], from start: Double, gap: Double, reach: Double) -> [Span] {
        var out: [Span] = [], end = start
        for s in spans where s.hi > start + 0.05 {
            guard s.lo <= end + (reach > start && s.lo >= reach ? 0.05 : gap) || s.lo < reach else { break }
            var s = s
            s.lo = max(s.lo, start)
            out.append(s); end = max(end, s.hi)
        }
        return out
    }

    /// For a screw that holds in the last part: leaves out the parts beyond the one it ends in, as what stands against the far end of a long
    /// bar, and gives the first of them. Only where it gets a good hold before them: one that ends in a thin lid is meant for the box, and too
    /// short. `tip`: how deep it gets, nil for the longest there is, `most`, as no length was asked for.
    static func leaveOut(beyond tip: Double?, most: Double, hold: BoltHold, _ size: BoltSize, seat: Double, _ site: inout Site) -> FeatureID? {
        let good = hold == .insert ? size.insert?.length ?? 2 * size.diameter : 2 * size.diameter
        var out: FeatureID?
        while site.stack.count > 1, let last = site.stack.last {
            let before = site.stack[site.stack.count - 2]
            guard !before.bought, tip.map({ last.lo >= $0 - 0.01 }) ?? (last.lo + size.diameter > most),
                  min(tip ?? most, before.hi) - max(before.lo, seat) >= good - 0.01 else { break }
            out = last.body
            site.stack.removeLast()
        }
        return out
    }

    static func faceSite(_ f: BoltFeature, _ size: BoltSize, reach: Double, _ bodies: [BodyResult], bought: [BodyResult], _ r: RegenResult) throws -> Site {
        guard let body = r.body(f.face.body) else { throw KernelError(message: "the body with the bolt's face is missing") }
        let at = try Regenerator.place(of: f, on: body, r.parameters)
        let frame = try body.holeFrame(f.face.face, u: at.x, v: at.y, reach: 0).frame
        let axis = Axis(o: frame.origin, n: simd_normalize(frame.normal), x: simd_normalize(frame.xAxis))
        let all = (try spans(axis, radius: size.clearance / 2, bodies) + bearings(axis, size, bought)).sorted { $0.lo < $1.lo }
        var found = stack(all, from: 0, gap: stackGap, reach: reach)
        // Only a bolt that comes out at the far side holds a bearing there: a thread, an insert or a pocket is in a printed part.
        if !(f.nut == .surface || f.nut == nil && f.hold == .passes) { while found.last?.bought == true { found.removeLast() } }
        guard let first = found.first, first.lo < 0.05 else { throw KernelError(message: "the bolt's middle is off the face, so there is nothing for it to go into") }
        return Site(axis: axis, stack: found)
    }

    static func holeSite(_ f: BoltFeature, _ size: BoltSize, _ bodies: [BodyResult], _ r: RegenResult, turned: Bool = false) throws -> Site {
        guard let body = r.body(f.face.body) else { throw KernelError(message: "the body with the bolt's hole is missing") }
        let c = try body.faceCylinder(f.face.face, flipped: f.flipped)
        guard c.isHole else { throw KernelError(message: "the bolt's hole is gone: pick a hole again") }
        let n = -simd_normalize(c.direction) * (turned ? -1 : 1)
        let axis = Axis(o: turned ? c.start + simd_normalize(c.direction) * c.length : c.start, n: n, x: MoldBuilder.perpendicular(to: n))
        let middle = c.length / 2
        // What stands in the way along the middle closes the hole; what is round it is what the bolt holds.
        let blocks = try spans(axis, radius: 0.9 * min(c.radius, size.pilot / 2), bodies)
        guard !blocks.contains(where: { $0.lo < middle && $0.hi > middle }) else { throw KernelError(message: "something fills the bolt's hole") }
        let above = blocks.filter { $0.hi <= middle }.map(\.hi).max(), below = blocks.filter { $0.lo >= middle }.map(\.lo).min()
        let round = try spans(axis, radius: max(c.radius, size.clearance / 2) + 0.3, bodies).compactMap { s -> Span? in
            var s = s
            s.lo = max(s.lo, above ?? s.lo); s.hi = min(s.hi, below ?? s.hi)
            return s.hi - s.lo > 0.05 ? s : nil
        }
        guard let host = round.first(where: { $0.lo <= middle && $0.hi >= middle }) else { throw KernelError(message: "the bolt's hole is gone: pick a hole again") }
        let gap = 10 * size.diameter
        var top = host.lo
        for s in round.sorted(by: { $0.hi > $1.hi }) where s.lo < top && s.hi >= top - gap { top = s.lo }
        let found = stack(round, from: top, gap: gap, reach: -.infinity)
        var site = Site(axis: axis, stack: found, floor: nil, hole: c.radius)
        if let below, below < site.end + 0.5 { site.floor = below }
        if let above, above > site.top - 0.5 {
            guard !turned, site.floor == nil else { throw KernelError(message: "the hole is closed at both ends, so a bolt can't get in") }
            return try holeSite(f, size, bodies, r, turned: true)
        }
        return site
    }

    /// A hole closed at the bottom with something lying over its mouth, like a lid over a screw post: the bolt goes through that, from its
    /// outside, into the hole. Nil when the hole is another kind, or nothing lies over it.
    static func coveredSite(_ f: BoltFeature, _ size: BoltSize, _ bodies: [BodyResult], _ r: RegenResult) throws -> Site? {
        guard let host = bodies.first(where: { $0.id == f.face.body }), let c = try? host.body.faceCylinder(f.face.face), c.isHole else { return nil }
        let direction = simd_normalize(c.direction)
        for (mouth, n) in [(c.start, -direction), (c.start + direction * c.length, direction)] {
            var axis = Axis(o: mouth, n: n, x: MoldBuilder.perpendicular(to: n))
            let inside = try spans(axis, radius: 0.9 * min(c.radius, size.pilot / 2), [host])
            // Closed below, and nothing of the part itself above.
            guard let floor = inside.map(\.lo).filter({ $0 >= c.length / 2 }).min(), !inside.contains(where: { $0.lo < c.length / 2 }) else { continue }
            var covers: [Span] = [], top = 0.0
            for s in try spans(axis, radius: size.clearance / 2, bodies.filter { $0.id != host.id }).sorted(by: { $0.hi > $1.hi }) where s.hi <= 0.05 {
                guard s.hi >= top - (covers.isEmpty ? coverGap * size.diameter : stackGap) else { break }
                covers.insert(s, at: 0); top = min(top, s.lo)
            }
            guard !covers.isEmpty else { return nil }
            axis.o = axis.at(top)
            for i in covers.indices { covers[i].lo -= top; covers[i].hi -= top; covers[i].points = covers[i].points.map { ($0.depth - top, $0.radius) } }
            let middle = c.length / 2 - top
            guard let round = try spans(axis, radius: max(c.radius, size.clearance / 2) + 0.3, [host]).first(where: { $0.lo <= middle && $0.hi >= middle }) else { return nil }
            return Site(axis: axis, stack: covers + [round], floor: floor - top)
        }
        return nil
    }

    /// The bolt's body: its head from `top`, `length` of shank after it (over all, for a flat head).
    static func boltBody(_ axis: Axis, _ size: BoltSize, _ head: BoltHead, _ h: BoltHeadSize, under: Double, length: Double, id: String) throws -> KBody {
        let r = size.diameter / 2, R = h.width / 2, chamfer = min(size.pitch / 2, r / 3)
        let top = head == .flat ? under : under - h.height
        let end = under + length - top
        let s = try KSketch(frame: Frame(origin: axis.at(top), normal: simd_cross(axis.x, -axis.n), xAxis: axis.x))
        var p: [SIMD2<Double>] = [SIMD2(0, 0)]
        switch head {
        case .socket:
            let c = h.height / 12
            p += [SIMD2(R - c, 0), SIMD2(R, c), SIMD2(R, h.height), SIMD2(r, h.height)]
        case .button: p += [SIMD2(R * 0.55, 0), SIMD2(R, h.height), SIMD2(r, h.height)]
        case .flat: p += [SIMD2(R, 0), SIMD2(r, R - r)]
        case .hex: p += [SIMD2(r, 0)]  // the head is put on after
        }
        p += [SIMD2(r, end - chamfer), SIMD2(r - chamfer, end), SIMD2(0, end)]
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            if head == .button, i == 1 { try s.addBezier("dome", [a, SIMD2(R * 0.95, h.height * 0.1), b]) } else { try s.addLine("l\(i)", a, b) }
        }
        guard let region = try s.buildRegions().first else { throw KernelError(message: "the bolt could not be drawn") }
        var body = try KBody.revolve([s.profile(region.index)], axisOrigin: axis.o, axisDirection: -axis.n, angle: 2 * .pi, featureID: id + ".bolt")
        if head == .hex { body = try body.boolean(axis.hexagon(h.width, top, under, id + ".head"), SK_FUSE) }
        if h.key > 0 { body = try body.boolean(axis.hexagon(h.key, top - 0.5, top + h.keyDepth, id + ".key"), SK_CUT) }
        return body
    }
}

extension Regenerator {
    static func bolt(_ f: BoltFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard let size = f.boltSize else { throw KernelError(message: "there is no \(f.size) bolt here: pick another size") }
        guard let head = size.heads[f.head] else { throw KernelError(message: "\(size.name) bolts don't come with a \(f.head.title.lowercased()) head: pick another head or size") }
        let custom = try f.length.map { try r.parameters.value(of: $0, kind: .length) }
        if let custom, custom < size.diameter { throw KernelError(message: "the bolt is too short: give it at least \(mm(size.diameter)) mm") }
        let parts = r.bodies.filter { !r.boltBodies.contains($0.id) && !r.referenceBodies.contains(rootBody($0.id)) }
        let bought = r.bodies.filter { !r.boltBodies.contains($0.id) && r.referenceBodies.contains(rootBody($0.id)) }
        guard parts.contains(where: { $0.id == f.face.body }) else { throw KernelError(message: "the body the bolt goes in is missing, or is there for reference only") }

        // Where the head sits, measured from the point clicked: `seat` is what the head (or its washer) lies on, `under` where the length starts.
        let flat = f.head == .flat, washer = f.washer && !flat ? size.washerHeight : 0
        // A lid over the hole is drilled; without one any more it is a bolt in a hole like any other.
        let covered = f.inHole && f.throughCover == true ? try BoltBuilder.coveredSite(f, size, parts, r) : nil
        let drills = !f.inHole || covered != nil
        let recess = !drills || !f.sunk ? nil : size.recess(f.head, washer: f.washer)
        let sink = flat ? ((size.countersink ?? head.width) - head.width) / 2 : (recess?.depth ?? 0)
        var site = try covered ?? (f.inHole ? BoltBuilder.holeSite(f, size, parts, r)
            : BoltBuilder.faceSite(f, size, reach: custom.map { $0 + sink - washer } ?? -.infinity, parts, bought: bought, r))
        let beyond = f.inHole || f.nut != nil || f.hold == .passes ? nil
            : BoltBuilder.leaveOut(beyond: custom.map { $0 + sink - washer }, most: (size.lengths.last ?? 0) + sink - washer, hold: f.hold, size, seat: sink, &site)
        let axis = site.axis, d = size.diameter, end = site.end
        var under: Double, seat: Double
        if let hole = site.hole, flat {
            // The cone comes to rest on the rim or in the countersink there: the highest of what is round the hole says how high.
            let R = head.width / 2
            under = site.stack[0].points.filter { $0.depth >= site.top - 0.01 && $0.depth <= site.top + R && $0.radius > 0.9 * hole }
                .map { $0.depth - R + $0.radius }.min() ?? site.top
            seat = under + R - d / 2
        } else if flat {
            under = sink
            seat = sink + (head.width - d) / 2
        } else {
            seat = site.top + sink
            // Where a drill's point left a cone at the bottom of the recess, or its rim is bevelled, the head rests higher, where that gets
            // too narrow for it. Anything steeper than 45 degrees is a wall beside the head.
            let wide = (washer > 0 ? size.washerDiameter : head.across(f.head)) / 2
            if let hole = site.hole, !drills, wide > hole {
                let first = site.stack[0]
                let rest = try BoltBuilder.spans(axis, radius: wide, parts.filter { $0.id == first.body }).first { $0.lo <= seat + 0.01 && $0.hi > seat + 0.01 }?.lo
                if let rest, rest < seat - 0.01, seat - rest <= wide - hole + 0.01 { seat = rest }
            }
            under = seat - washer
        }
        if drills, flat || recess != nil {
            let first = site.stack[0]
            guard first.hi - seat >= BoltBuilder.leastWall || (flat && first.hi - seat > 0.2) else {
                throw KernelError(message: "the part is \(mm(first.hi - first.lo)) mm thick here, too thin to sink the head into: it needs "
                                  + "\(mm(seat + BoltBuilder.leastWall)) mm. Leave the head on top, or pick a smaller size")
            }
        }

        // The nut.
        let gap = f.fit == .press ? f.tuned?.pressGap ?? BoltBuilder.pressGap : try r.parameters.value(of: f.slipGap, kind: .length)
        guard gap >= 0, gap < size.nutWidth / 2 else { throw KernelError(message: "the gap round the nut has to be between 0 and \(mm(size.nutWidth / 2)) mm") }
        let last = site.last, entry = max(last.lo, seat)
        var pockets: [KBody] = [], pocketBody: FeatureID?
        var nut: (from: Double, to: Double)?, nutAlong: SIMD3<Double>?
        switch f.nut {
        case nil: break
        case .surface?, .hexPocket?:
            guard site.floor == nil else {
                throw KernelError(message: "the hole is closed at the far end, so the nut can't go on there. Use a square nut in a side slot")
            }
            if f.nut == .surface {
                let from = end + (f.washer ? size.washerHeight : 0)
                nut = (from, from + size.nutHeight)
            } else {
                let deep = size.nutHeight + 0.3
                guard end - entry - deep >= BoltBuilder.leastWall else {
                    throw KernelError(message: "the part is too thin here for a pocket for the nut: it needs \(mm(deep + BoltBuilder.leastWall)) mm under the head, "
                                      + "and has \(mm(max(0, end - entry)))")
                }
                pockets.append(try axis.hexagon(size.nutWidth + 2 * gap, end - deep, end + 0.5, "\(feature.id).pocket"))
                pocketBody = last.body
                nut = (end - deep, end - deep + size.nutHeight)
            }
        case .squareSlot?:
            // The test finds how tight a nut sits by its flats; over and under it, it needs some room whatever that says.
            let above = f.fit == .press ? max(gap, BoltBuilder.pressGap) : gap
            let high = size.squareNutHeight + 2 * above
            let room = end - entry - high
            guard room >= 2 * BoltBuilder.leastWall else {
                throw KernelError(message: "the part is too thin here for a slot for the nut: it needs \(mm(high + 2 * BoltBuilder.leastWall)) mm under the head, "
                                  + "and has \(mm(max(0, end - entry)))")
            }
            var from = entry + min(3, room / 2)
            if let floor = site.floor, from + high + size.pitch > floor {
                from = floor - high - size.pitch
                guard from - entry >= BoltBuilder.leastWall else { throw KernelError(message: "the hole isn't deep enough for a nut in a side slot") }
            }
            let half = size.nutWidth / 2 + gap
            guard let host = parts.first(where: { $0.id == last.body }) else { throw KernelError(message: "the body for the nut is missing") }
            // How far it is to the outside each way, at the height of the slot.
            var best: (out: Double, along: SIMD3<Double>)?
            for k in f.slotSide.map({ [(($0 % 4) + 4) % 4] }) ?? [0, 1, 2, 3] {
                let along = simd_normalize(simd_quatd(angle: Double(k) * .pi / 2, axis: axis.n).act(axis.x))
                let out = try slotLength(axis, along: along, half: half, from: from, to: from + high, in: host.body)
                if best == nil || out < best!.out - 0.01 { best = (out, along) }
            }
            guard let best else { return }
            pockets.append(try axis.prism([SIMD2(-half, -half), SIMD2(best.out, -half), SIMD2(best.out, half), SIMD2(-half, half)], from, from + high,
                                          along: best.along, "\(feature.id).slot"))
            pocketBody = last.body
            nut = (from + above, from + above + size.squareNutHeight)
            nutAlong = best.along
        }

        // How long the bolt is.
        var note: String?
        let lengths = size.lengths
        /// The shortest that gets to `reach`.
        func standard(reaching reach: Double) -> Double {
            if let l = lengths.first(where: { $0 >= reach - under - 0.01 }) { return l }
            note = "The longest \(size.name) bolt here is \(mm(lengths.last!)) mm, too short for this. Pick a bigger size, or sink the head."
            return lengths.last!
        }
        /// As above, but one that stops inside the part when there is one that still holds.
        func standard(reaching reach: Double, atLeast least: Double) -> Double {
            let l = standard(reaching: reach)
            guard under + l + 1 > end - 0.6 else { return l }
            return lengths.last { under + $0 + 1 <= end - 0.6 && under + $0 >= least } ?? l
        }
        let length: Double
        if let custom {
            length = custom
            if let nut, under + custom < nut.to - 0.01 { note = "The bolt is too short to reach through its nut." }
        } else if let nut {
            length = standard(reaching: nut.to + (f.nut == .hexPocket ? 0 : size.pitch))
        } else if f.inHole {
            if let floor = site.floor {
                length = lengths.last { under + $0 <= floor - 0.5 } ?? lengths[0]
            } else {
                length = standard(reaching: end + d)
            }
        } else {
            switch f.hold {
            case .passes: length = standard(reaching: end + d)
            case .plastic: length = standard(reaching: entry + 2.5 * d, atLeast: entry + d)
            case .insert: length = standard(reaching: entry + (size.insert?.length ?? 0), atLeast: entry + (size.insert?.length ?? 0) * 0.6)
            }
        }
        let tip = under + length
        if let floor = site.floor, tip > floor + 0.01 { note = "The bolt is longer than the hole is deep." }
        if let beyond, Set(site.stack.map(\.body)).count == 1, note == nil {
            func called(_ id: FeatureID) -> String { r.bodies.first { $0.id == id }?.name ?? "the part" }
            note = "The bolt ends in \(called(site.last.body)) and doesn't reach \(called(beyond))."
        }

        // The hole.
        var cutters: [KBody] = []
        if drills {
            func closed(_ depth: Double) -> Double { depth > end - 0.6 ? end + 0.5 : depth }
            let frame = Frame(origin: axis.o, normal: axis.n, xAxis: axis.x)
            let kind: KHole = flat ? .countersink(diameter: size.countersink ?? head.width, angle: .pi / 2)
                : recess.map { .counterbore(diameter: $0.diameter, depth: $0.depth) } ?? .simple
            let tight = covered == nil && f.nut == nil && f.hold != .passes
            // The hole the bolt slips through: all the way, or to the part that holds it.
            let wide = covered != nil ? site.stack.dropLast().map(\.hi).max()! + 0.3 : tight ? max(entry, seat + 0.01) : f.nut == .squareSlot ? closed(tip + 1) : end + 0.5
            if !tight || wide > seat + 0.02 {
                cutters.append(try KBody.hole(at: frame, kind, diameter: size.clearance, depth: wide, tipAngle: 0, featureID: feature.id))
            } else if flat {
                cutters.append(try KBody.hole(at: frame, kind, diameter: f.hold == .plastic ? size.pilot : size.clearance, depth: seat + 0.5, tipAngle: 0,
                                              featureID: feature.id))
            } else if let recess {
                cutters.append(try KBody.hole(at: frame, .simple, diameter: recess.diameter, depth: recess.depth, tipAngle: 0, featureID: feature.id + ".sink"))
            }
            if tight {
                // From just above the part, so nothing is left between this and the hole over it.
                let start = entry > 0.05 ? entry - 0.2 : -0.2
                if f.hold == .plastic {
                    cutters.append(try axis.cylinder(size.pilot, start, closed(max(tip, entry + d) + 1), "\(feature.id).pilot"))
                } else {
                    guard let insert = size.insert else { throw KernelError(message: "there is no usual heat-set insert for \(size.name): pick a smaller size or another way to hold it") }
                    let deep = closed(entry + insert.length + 1)
                    cutters.append(try axis.cylinder(insert.diameter, start, deep, "\(feature.id).insert"))
                    if tip + 1 > deep { cutters.append(try axis.cylinder(size.clearance, start, closed(tip + 1), "\(feature.id).tip")) }
                }
            }
        }
        cutters += pockets
        r.featureInputs[feature.id] = r.body(f.face.body).map { [f.face.body: $0] }
        if var tool = cutters.first {
            for c in cutters.dropFirst() { tool = try tool.boolean(c, SK_FUSE) }
            // The hole under a cover stays as it is.
            var targets = !drills ? [] : (covered == nil ? site.stack : site.stack.dropLast()).filter { !$0.bought }.map(\.body)
            if let pocketBody { targets.append(pocketBody) }
            try combine(tool, .cut, targets: Array(Set(targets)), feature, &r)
        }

        // The bought parts.
        var made: [FeatureID] = []
        func add(_ id: FeatureID, _ role: BoltPiece.Role, _ name: String, _ body: KBody) {
            r.bodies.append(BodyResult(id: id, name: r.bodyNames[id] ?? name, body: body))
            r.boltBodies.insert(id)
            r.boltPieces[id] = BoltPiece(step: feature.id, role: role)
            made.append(id)
        }
        let shape = try BoltBuilder.boltBody(axis, size, f.head, head, under: under, length: length, id: feature.id)
        add(feature.id, .bolt, "\(size.name) × \(mm(length)) bolt", shape)
        func ring(_ from: Double, _ n: Int) throws {
            let id = "\(feature.id)~washer~\(n)"
            let disc = try axis.cylinder(size.washerDiameter, from, from + size.washerHeight, "\(feature.id).washer\(n)")
            add(id, .washer, "\(size.name) washer", try disc.boolean(axis.cylinder(size.washerHole, from - 1, from + size.washerHeight + 1, "\(feature.id).washer\(n).hole"), SK_CUT))
        }
        if washer > 0 { try ring(under, 1) }
        if f.washer, f.nut == .surface { try ring(end, 2) }
        if let nut {
            let whole: KBody
            if let nutAlong {
                let h = size.nutWidth / 2
                whole = try axis.prism([SIMD2(-h, -h), SIMD2(h, -h), SIMD2(h, h), SIMD2(-h, h)], nut.from, nut.to, along: nutAlong, "\(feature.id).nut")
            } else {
                whole = try axis.hexagon(size.nutWidth, nut.from, nut.to, "\(feature.id).nut")
            }
            add("\(feature.id)~nut~1", .nut, "\(size.name) \(nutAlong == nil ? "nut" : "square nut")",
                try whole.boolean(axis.cylinder(d, nut.from - 1, nut.to + 1, "\(feature.id).nut.hole"), SK_CUT))
        }
        r.bolts[feature.id] = BoltInfo(length: length, note: note, bodies: made, cuts: !cutters.isEmpty, holds: Set(site.stack.map(\.body)),
                                       made: f, volume: shape.volume)
    }

    /// Whether a bolt of this size is long enough to come out at the far side where it is put.
    public static func boltGoesThrough(_ f: BoltFeature, _ r: RegenResult, skipping references: Set<FeatureID>) -> Bool {
        guard let size = f.boltSize, let longest = size.lengths.last else { return true }
        let parts = r.bodies.filter { !r.boltBodies.contains($0.id) && !references.contains(rootBody($0.id)) }
        let bought = r.bodies.filter { !r.boltBodies.contains($0.id) && references.contains(rootBody($0.id)) }
        guard let site = try? BoltBuilder.faceSite(f, size, reach: -.infinity, parts, bought: bought, r) else { return true }
        return site.end + size.diameter <= longest
    }

    /// The parts lying over the closed hole a bolt is put in, like the lid over a screw post. Empty: there are none.
    public static func boltCovers(_ f: BoltFeature, _ r: RegenResult, skipping references: Set<FeatureID>) -> Set<FeatureID> {
        guard f.inHole, let size = f.boltSize else { return [] }
        let parts = r.bodies.filter { !r.boltBodies.contains($0.id) && !references.contains(rootBody($0.id)) }
        guard let site = (try? BoltBuilder.coveredSite(f, size, parts, r)) ?? nil else { return [] }
        return Set(site.stack.dropLast().map(\.body))
    }

    /// How far a slot has to run from the axis to come out of the body at that side.
    private static func slotLength(_ axis: BoltBuilder.Axis, along: SIMD3<Double>, half: Double, from: Double, to: Double, in body: KBody) throws -> Double {
        guard let b = body.bounds else { return half }
        let far = simd_length(b.max - b.min) + simd_length(axis.o - (b.min + b.max) / 2) + half
        let bar = try axis.prism([SIMD2(half, -half), SIMD2(far, -half), SIMD2(far, half), SIMD2(half, half)], from, to, along: along, "probe")
        let common = try body.boolean(bar, SK_COMMON)
        guard !common.isEmpty else { return half + 0.02 }
        // The solid next to the nut: the bar may go on to meet other walls of the part, which stay whole.
        var out = half
        var runs: [(lo: Double, hi: Double)] = []
        for piece in (try? common.splitIntoParts(featureID: "probe")) ?? [common] {
            let mesh = try piece.tessellate()
            var run = (lo: Double.infinity, hi: -Double.infinity)
            for i in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
                let d = simd_dot(SIMD3(Double(mesh.positions[i]), Double(mesh.positions[i + 1]), Double(mesh.positions[i + 2])) - axis.o, along)
                run.lo = min(run.lo, d); run.hi = max(run.hi, d)
            }
            runs.append(run)
        }
        for run in runs.sorted(by: { $0.lo < $1.lo }) where run.lo <= out + 0.5 { out = max(out, run.hi) }
        return out + 0.02
    }

    /// A size as one reads it: "12", "2.5".
    private static func mm(_ v: Double) -> String { String(format: "%g", (v * 10).rounded() / 10) }
}
