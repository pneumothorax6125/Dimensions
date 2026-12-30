// How the bodies of a strength test hang together: glued where they touch, a pin that turns in its hole, a screw in its thread, and
// faces a little play apart that press on each other once the load has taken the play up.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import simd

/// Two faces that pass a load between two bodies. The faces are indices into each body's own surface.
struct StressJoint {
    /// The body whose nodes follow, and the one they lie on.
    var body: FeatureID, face: UInt32
    var onto: FeatureID, ontoFace: UInt32
    /// How far apart the faces are at most, mm, besides what the mesh leaves.
    var gap = 0.0
    /// Nil: glued (or screwed) fast.
    var contact: Tie.Contact?
    /// Glued only because they touch, so worth saying when the load pulls them apart.
    var resting = false
    /// Where a ball touches, which is a single point.
    var point: SIMD3<Double>?

    func joins(_ a: FeatureID, _ b: FeatureID) -> Bool { (body == a && onto == b) || (body == b && onto == a) }
    func other(than id: FeatureID) -> FeatureID? { body == id ? onto : onto == id ? body : nil }
}

/// Finds the joints between bodies, each pair looked at once.
final class StressJointFinder {
    struct Entry {
        var body: KBody
        var surface: StressRun.Surface
        /// A bolt, a nut, a bearing: bought, not printed.
        var bought: Bool
        /// One of the bought that is a bearing: what sits in its bore turns, though it is one solid body here.
        var bearing = false
        /// The bolt set to turn that this is, or is the nut or a washer of: what is on it turns, and isn't clamped.
        var pivot: FeatureID?
    }

    /// The most play a pin has in its hole, or a face to the one it stops at, and still counts as working on it, mm.
    static let play = 0.6

    let entries: [FeatureID: Entry]
    let order: [FeatureID]
    let threads: Set<FeatureID>
    let ticket: MeshTicket?
    /// Set for a quick look while a test is set up: very detailed pairs that are near count as joined without a closer look.
    var quick = false
    private var strong: [Set<FeatureID>: [StressJoint]] = [:]
    private var loose: [Set<FeatureID>: [StressJoint]] = [:]
    private var rounds: [FeatureID: [(face: UInt32, cylinder: KCylinder)]] = [:]
    private var levels: [FeatureID: [(face: UInt32, normal: SIMD3<Double>)]] = [:]
    private var balls: [FeatureID: LooseBall?] = [:]

    init(_ entries: [(id: FeatureID, entry: Entry)], threads: Set<FeatureID>, ticket: MeshTicket? = nil) {
        self.entries = Dictionary(entries.map { ($0.id, $0.entry) }, uniquingKeysWith: { a, _ in a })
        order = entries.map(\.id)
        self.threads = threads
        self.ticket = ticket
    }

    private func near(_ a: Entry, _ b: Entry, _ gap: Double) -> Bool {
        simd_reduce_min(simd_min(a.surface.hi, b.surface.hi) - simd_max(a.surface.lo, b.surface.lo)) > -gap
    }

    /// The round faces of a body, shafts and holes.
    private func cylinders(_ id: FeatureID) -> [(face: UInt32, cylinder: KCylinder)] {
        if let known = rounds[id] { return known }
        guard let e = entries[id] else { return [] }
        let found = e.surface.names.enumerated().compactMap { i, name -> (face: UInt32, cylinder: KCylinder)? in
            guard (try? e.body.measure(.face(name)))?.geometry == .cylinder, let c = try? e.body.faceCylinder(name, anyEnd: true) else { return nil }
            return (UInt32(i), c)
        }
        rounds[id] = found
        return found
    }

    /// The ball a body is, when it is nothing else.
    func ball(_ id: FeatureID) -> LooseBall? {
        if let known = balls[id] { return known }
        let found = entries[id].flatMap { LooseBall($0.body, faces: $0.surface.names) }
        balls[id] = .some(found)
        return found
    }

    /// Where a ball and another body press on each other, nil when neither is one. `apart`: also where there is still play between them.
    private func ballJoints(_ a: FeatureID, _ b: FeatureID, apart: Bool) -> [StressJoint]? {
        guard let (id, onto, ball) = ball(b).map({ (b, a, $0) }) ?? ball(a).map({ (a, b, $0) }), let other = entries[onto] else { return nil }
        let all = ball.meetings(other.body, other.surface, play: Self.play)
        // A ball in a cup of its very own size is a tight fit, and holds.
        if all.contains(where: { if case .groove(_, _, 0) = $0.contact { $0.reach < 0.071 } else { false } }) { return nil }
        // What lies in a groove works there, whatever its play, as a pin does in its hole; what stops at a flat has to reach it. A cage alone
        // neither carries a ball nor hangs on one.
        let touching = all.filter { m in if case .flat = m.contact { m.gap < 0.05 } else { !m.guides } }
        return (apart || !touching.isEmpty ? all.filter { m in apart || m.guides || touching.contains { $0.face == m.face } } : [])
            .flatMap { m in
                entries[id]!.surface.names.indices.map {
                    StressJoint(body: id, face: UInt32($0), onto: onto, ontoFace: m.face, gap: m.reach, contact: m.contact, point: m.at)
                }
            }
    }

    private func isThread(_ name: String) -> Bool { StressRun.isFlank(name, of: threads) }

    /// A bearing with a bore through it: a ball or a plate that is only called so holds like any other bought part.
    private func isBearing(_ id: FeatureID) -> Bool {
        guard entries[id]?.bearing == true else { return false }
        let all = cylinders(id).map(\.cylinder)
        return all.contains { bore in bore.isHole && all.contains { !$0.isHole && $0.radius > bore.radius && abs(simd_dot($0.direction, bore.direction)) > 0.9999 } }
    }

    /// One of the two is a bolt set to turn, or its nut or washer, and the other is not of the same bolt.
    private func isPivoted(_ a: FeatureID, _ b: FeatureID) -> Bool { entries[a]?.pivot != entries[b]?.pivot }

    /// Whether the face of `id` in a joint is a hole's wall (true), a round outside (false) or neither.
    private func isHole(_ joint: StressJoint, at id: FeatureID) -> Bool? {
        cylinders(id).first { $0.face == (joint.body == id ? joint.face : joint.ontoFace) }?.cylinder.isHole
    }

    /// The joints that hold two bodies together whatever the load: glue, a pin in its hole, a thread.
    func joints(_ a: FeatureID, _ b: FeatureID) throws -> [StressJoint] {
        let key: Set = [a, b]
        if let known = strong[key] { return known }
        guard let ea = entries[a], let eb = entries[b], near(ea, eb, Self.play) else { strong[key] = []; return [] }
        if let made = ballJoints(a, b, apart: false) { strong[key] = made; return made }
        if quick, ea.surface.surface.triangles.count + eb.surface.surface.triangles.count > 40_000 {
            // Looking closer takes seconds, and the run itself looks.
            let made = near(ea, eb, 0) ? [StressJoint(body: b, face: 0, onto: a, ontoFace: 0)] : []
            strong[key] = made
            return made
        }
        var out: [StressJoint] = []
        let bearing = isBearing(a) == isBearing(b) ? nil : isBearing(a) ? a : b
        // Pins and threads: round faces round one axis, one inside the other.
        for (fa, ca) in cylinders(a) {
            for (fb, cb) in cylinders(b) where ca.isHole != cb.isHole {
                guard abs(simd_dot(ca.direction, cb.direction)) > 0.9999 else { continue }
                let axis = ca.direction, apart = cb.start - ca.start
                let off = simd_length(apart - simd_dot(apart, axis) * axis)
                let threaded = isThread(ea.surface.names[Int(fa)]) && isThread(eb.surface.names[Int(fb)])
                let hole = ca.isHole ? ca : cb, pin = ca.isHole ? cb : ca, space = hole.radius - pin.radius
                // Threads tested as plain rods lie as far apart as they are deep.
                // A bought screw may bite into a hole drawn smaller than it.
                let bites = ea.bought != eb.bought && space <= 0.02
                guard off < max(space, 0) + 0.05, space > (bites ? -0.3 * hole.radius : -0.05), space < (threaded ? 0.35 * hole.radius + Self.play : Self.play) else { continue }
                let (from, to) = (simd_dot(apart, axis), simd_dot(cb.start + cb.direction * cb.length - ca.start, axis))
                guard min(max(from, to), ca.length) - max(min(from, to), 0) > 0.5 else { continue }
                if let bearing, (bearing == a) == ca.isHole {
                    // However tight it sits, it turns with the inner ring.
                    out.append(StressJoint(body: b, face: fb, onto: a, ontoFace: fa, gap: abs(space) + off + 0.05,
                                           contact: .round(at: ca.start, axis: axis, hole: ca.isHole)))
                } else if threaded {
                    out.append(StressJoint(body: b, face: fb, onto: a, ontoFace: fa, gap: space + off + 0.05))
                } else if isPivoted(a, b), space > -0.02 {
                    // What a bolt set to turn goes through turns on it, however close the hole. One that bites is fast in that part.
                    out.append(StressJoint(body: b, face: fb, onto: a, ontoFace: fa, gap: abs(space) + off + 0.05,
                                           contact: .round(at: ca.start, axis: axis, hole: ca.isHole)))
                } else if bites || (ea.bought && eb.bought) {  // or a nut on its bolt
                    out.append(StressJoint(body: b, face: fb, onto: a, ontoFace: fa, gap: abs(space) + off + 0.05))
                } else if space > 0.02 {
                    out.append(StressJoint(body: b, face: fb, onto: a, ontoFace: fa, gap: space + off + 0.05,
                                           contact: .round(at: ca.start, axis: axis, hole: ca.isHole)))
                }
            }
        }
        let touching = try StressRun.touching(ea.surface, eb.surface, ticket: ticket)
        for (fa, fb) in touching where !out.contains(where: { $0.face == fb && $0.ontoFace == fa }) {
            out.append(StressJoint(body: b, face: fb, onto: a, ontoFace: fa, resting: true))
        }
        // The small face on the big one is found only by looking the other way round.
        for (fb, fa) in try StressRun.touching(eb.surface, ea.surface, ticket: ticket)
        where !out.contains(where: { $0.face == fb && $0.ontoFace == fa }) {
            out.append(StressJoint(body: a, face: fa, onto: b, ontoFace: fb, resting: true))
        }
        for (fa, fb) in try StressRun.threaded(ea.surface, eb.surface, threads: threads, touching: touching, ticket: ticket)
        where !out.contains(where: { $0.face == fb && $0.ontoFace == fa }) {
            out.append(StressJoint(body: b, face: fb, onto: a, ontoFace: fa, gap: StressRun.threadGap))
        }
        // What lies against a bearing's side and isn't round its outside turns with the shaft, as a spacer or a gear's hub.
        if let bearing, !out.contains(where: { isHole($0, at: bearing) == false && isHole($0, at: $0.other(than: bearing)!) == true }) {
            out = out.map { $0.resting ? freed($0) : $0 }
        }
        strong[key] = out
        return out
    }

    /// Flat faces of two bodies with a little play between them, which press on each other once it is used up.
    func stops(_ a: FeatureID, _ b: FeatureID) throws -> [StressJoint] {
        let key: Set = [a, b]
        if let known = loose[key] { return known }
        if entries[a] != nil, entries[b] != nil, let made = ballJoints(a, b, apart: true) { loose[key] = made; return made }
        guard let ea = entries[a], let eb = entries[b], near(ea, eb, Self.play),
              ea.surface.surface.triangles.count + eb.surface.surface.triangles.count < 60_000 else { loose[key] = []; return [] }
        let known = try joints(a, b)
        var out: [StressJoint] = []
        for (first, second, x, y) in [(ea, eb, a, b), (eb, ea, b, a)] {
            for (onto, face) in try StressRun.touching(first.surface, second.surface, gap: Self.play, ticket: ticket) {
                guard let n = flatNormal(first, onto), flatNormal(second, face) != nil,
                      !(known + out).contains(where: { ($0.body == y && $0.face == face && $0.ontoFace == onto)
                              || ($0.body == x && $0.face == onto && $0.ontoFace == face) }) else { continue }
                out.append(StressJoint(body: y, face: face, onto: x, ontoFace: onto, gap: Self.play, contact: .flat(normal: n)))
            }
            // A round side lying along a flat face, as a sleeve in its slot: they meet along a line, too little of either to be found above.
            for (face, c) in cylinders(y) where !c.isHole {
                for (onto, n) in flats(x) {
                    guard abs(simd_dot(n, c.direction)) < 0.01, let gap = lineGap(first, onto, n, c),
                          !out.contains(where: { $0.body == y && $0.face == face && $0.ontoFace == onto }) else { continue }
                    out.append(StressJoint(body: y, face: face, onto: x, ontoFace: onto, gap: gap + Self.lineReach, contact: .flat(normal: n)))
                }
            }
        }
        loose[key] = out
        return out
    }

    /// How far a round side's nodes may lie off the flat face it rests on, besides the play: the mesh has none on the line itself.
    private static let lineReach = 0.25

    /// The flat faces of a body and which way they point.
    private func flats(_ id: FeatureID) -> [(face: UInt32, normal: SIMD3<Double>)] {
        if let known = levels[id] { return known }
        guard let e = entries[id] else { return [] }
        let found = e.surface.names.indices.compactMap { i in flatNormal(e, UInt32(i)).map { (face: UInt32(i), normal: $0) } }
        levels[id] = found
        return found
    }

    /// The play between a round side and a flat face it lies along, looked at in a few places of its nearest line; nil when they are further
    /// apart than play, or the face ends before it gets there.
    private func lineGap(_ e: Entry, _ face: UInt32, _ n: SIMD3<Double>, _ c: KCylinder) -> Double? {
        let s = e.surface.surface
        let tris = s.triangles.indices.filter { s.triangleFace[$0] == face }.map { s.triangles[$0] }
        guard let one = tris.first else { return nil }
        let line = c.start - c.radius * n, height = simd_dot(line - s.positions[Int(one.x)], n)
        guard height > -0.05, height < Self.play else { return nil }
        let under = (0...8).filter { k in
            let p = line + c.direction * c.length * (0.5 + Double(k)) / 9 - height * n
            return tris.contains { t in
                let (u, v, w) = (s.positions[Int(t.x)], s.positions[Int(t.y)], s.positions[Int(t.z)])
                let l = StressSolver.closest(p, u, v, w)
                return simd_distance(p, l.x * u + l.y * v + l.z * w) < 0.05
            }
        }
        return under.isEmpty ? nil : max(height, 0)
    }

    /// A round face that goes no more than half way round, as the end of a slot or a saddle: what lies in it can come out again.
    static func isOpen(_ s: SurfaceMesh, _ face: UInt32) -> Bool {
        let normals = s.triangles.indices.filter { s.triangleFace[$0] == face }.compactMap { i -> SIMD3<Double>? in
            let t = s.triangles[i], n = simd_cross(s.positions[Int(t.y)] - s.positions[Int(t.x)], s.positions[Int(t.z)] - s.positions[Int(t.x)])
            return simd_length(n) > 1e-12 ? n : nil
        }
        let middle = normals.reduce(.zero, +)
        guard simd_length(middle) > 1e-9 else { return false }
        return normals.allSatisfy { simd_dot(simd_normalize($0), simd_normalize(middle)) > -0.01 }
    }

    /// Which way a face points when it is flat.
    private func flatNormal(_ e: Entry, _ face: UInt32) -> SIMD3<Double>? {
        let s = e.surface.surface
        var normal: SIMD3<Double>?
        for (i, t) in s.triangles.enumerated() where s.triangleFace[i] == face {
            let n = simd_cross(s.positions[Int(t.y)] - s.positions[Int(t.x)], s.positions[Int(t.z)] - s.positions[Int(t.x)])
            guard simd_length(n) > 1e-12 else { continue }
            if let normal { if simd_dot(normal, simd_normalize(n)) < 0.9995 { return nil } } else { normal = simd_normalize(n) }
        }
        return normal
    }

    /// The bodies a test takes in and the joints between them: those it names, all that hold on to them one after another, and,
    /// for one that nothing holds yet, those it would come to rest against. `anchored`: whether a group of bodies is held.
    func gather(_ named: [FeatureID], anchored: (Set<FeatureID>) -> Bool) throws -> (bodies: [FeatureID], joints: [StressJoint]) {
        var bodies = named.filter { entries[$0] != nil }
        var made: [StressJoint] = []
        func grow(from start: Int) throws {
            var k = start
            while k < bodies.count {
                let a = bodies[k]
                for b in order where b != a && !made.contains(where: { $0.joins(a, b) }) {
                    let found = try joints(a, b)
                    guard !found.isEmpty else { continue }
                    made += found
                    if !bodies.contains(b) { bodies.append(b) }
                }
                k += 1
            }
        }
        try grow(from: 0)
        // A group nothing holds: what it would press on, and what that holds on to.
        var looked = Set<Set<FeatureID>>()
        while let group = groups(bodies, made).first(where: { !anchored($0) && !looked.contains($0) }) {
            looked.insert(group)
            let before = bodies.count
            for a in group.sorted() {
                for b in order where !group.contains(b) {
                    let found = try stops(a, b).filter { !isClampedRound($0, made) }
                    guard !found.isEmpty else { continue }
                    made += found
                    if !bodies.contains(b) { bodies.append(b) }
                }
            }
            if bodies.count > before { try grow(from: before) }
        }
        let free = turning(made, onBolts: false), onBolts = turning(made, onBolts: true), sides = bearingSides(bodies, made)
        let tight = onBolts.isEmpty ? [] : bodies.compactMap { squeeze(of: $0, made) }
        /// A joint of a part that turns, on a pin or in a bearing, against what it turns on.
        func loosened(_ j: StressJoint) -> StressJoint {
            // The head, washers and nut of a bolt set to turn only lie against the parts.
            if j.resting, isPivoted(j.body, j.onto) { return freed(j) }
            // Parts on such a bolt turn, unless another bolt that is tight holds them together.
            if !onBolts.isDisjoint(with: [j.body, j.onto]), !tight.contains(where: { holds($0, j, made) }) { return pressing(j) }
            let turns = !free.isDisjoint(with: [j.body, j.onto])
                || sides.contains { ($0.contains(j.body) && $1.contains(j.onto)) || ($0.contains(j.onto) && $1.contains(j.body)) }
            return turns ? pressing(j) : j
        }
        // The stops between bodies that are in anyway, and are not stuck to each other: a turning part only presses on what it touches.
        func stuck(_ j: StressJoint) -> Bool { loosened(j).contact == nil }
        for (i, a) in bodies.enumerated() {
            for b in bodies.dropFirst(i + 1) where !made.contains(where: { $0.joins(a, b) && stuck($0) }) {
                for stop in try stops(a, b) where !isClampedRound(stop, made) && !made.contains(where: { m in
                    (m.body == stop.body && m.face == stop.face && m.onto == stop.onto && m.ontoFace == stop.ontoFace)
                        || (m.body == stop.onto && m.face == stop.ontoFace && m.onto == stop.body && m.ontoFace == stop.face)
                }) {
                    made.append(stop)
                }
            }
        }
        let squeezes = bodies.compactMap { squeeze(of: $0, made) }
        return (bodies, made.map { joint in
            var j = clamped(joint, made) ?? loosened(joint)
            if j.resting, squeezes.contains(where: { holds($0, joint, made) }) { j.resting = false }
            return j
        })
    }

    /// What a screw done up tight squeezes: all that lies between its two ends.
    private struct Squeeze {
        /// The screw, and the nuts and washers on it.
        var members: Set<FeatureID>
        var axis: SIMD3<Double>
        /// Where along the axis its ends press, or bite.
        var ends: ClosedRange<Double>
    }

    /// The squeeze of the bought screw `id`: it needs a hold at both ends, its head on one side and a nut, or a thread that bites, on the
    /// other. With one end alone nothing keeps it down, and what it touches may well come off.
    private func squeeze(of id: FeatureID, _ made: [StressJoint]) -> Squeeze? {
        guard entries[id]?.bought == true, entries[id]?.pivot == nil, !isBearing(id) else { return nil }
        let screwed = made.filter { $0.contact == nil && !$0.resting && $0.other(than: id) != nil }
        let rounds = cylinders(id)
        guard let first = screwed.first, let axis = (rounds.first { $0.face == (first.body == id ? first.face : first.ontoFace) }
                                                      ?? rounds.max { $0.cylinder.length < $1.cylinder.length })?.cylinder.direction else { return nil }
        var out = Squeeze(members: [id], axis: axis, ends: 0...0)
        for j in screwed { if let b = j.other(than: id), entries[b]?.bought == true { out.members.insert(b) } }
        var ends: [Double] = []
        for j in made where j.contact == nil && out.members.contains(j.body) != out.members.contains(j.onto) {
            let (part, face) = out.members.contains(j.body) ? (j.onto, j.ontoFace) : (j.body, j.face)
            guard let e = entries[part], !e.bought else { continue }
            // A head or nut presses with a flat face square to the screw, or a cone; the wall round its shank and the sides of a nut's
            // pocket don't.
            if j.resting {
                if cylinders(part).contains(where: { $0.face == face }) { continue }
                if let n = flatNormal(e, face), abs(simd_dot(n, axis)) < 0.999 { continue }
            }
            if let h = height(e, face, along: axis) { ends.append(h) }
        }
        guard let lo = ends.min(), let hi = ends.max(), hi - lo > 0.1 else { return nil }
        out.ends = lo...hi
        return out
    }

    /// Whether a tight screw holds the two faces of `joint` together: its own on the parts, or those of two parts it goes through, between
    /// its ends.
    private func holds(_ s: Squeeze, _ joint: StressJoint, _ made: [StressJoint]) -> Bool {
        let own = [joint.body, joint.onto].filter(s.members.contains)
        if own.isEmpty {
            func isOn(_ id: FeatureID) -> Bool { made.contains { j in j.other(than: id).map(s.members.contains) ?? false } }
            guard isOn(joint.body), isOn(joint.onto), let e = entries[joint.onto], let n = flatNormal(e, joint.ontoFace),
                  abs(simd_dot(n, s.axis)) > 0.999 else { return false }
        } else if own.count == 2 { return true }
        let (part, face) = s.members.contains(joint.onto) ? (joint.body, joint.face) : (joint.onto, joint.ontoFace)
        guard let e = entries[part], let h = height(e, face, along: s.axis) else { return false }
        return h > s.ends.lowerBound - 0.05 && h < s.ends.upperBound + 0.05
    }

    /// How far along `axis` the middle of a face lies.
    private func height(_ e: Entry, _ face: UInt32, along axis: SIMD3<Double>) -> Double? {
        let s = e.surface.surface
        var sum = 0.0, area = 0.0
        for (i, t) in s.triangles.enumerated() where s.triangleFace[i] == face {
            let (a, b, c) = (s.positions[Int(t.x)], s.positions[Int(t.y)], s.positions[Int(t.z)])
            let size = simd_length(simd_cross(b - a, c - a))
            sum += size * simd_dot((a + b + c) / 3, axis)
            area += size
        }
        return area > 0 ? sum / area : nil
    }

    /// A bolt with its head or nut against something: done up tight. (A bearing in its seat is not.)
    private func isTight(_ id: FeatureID, _ made: [StressJoint]) -> Bool {
        entries[id]?.bought == true && entries[id]?.pivot == nil && !isBearing(id) && made.contains { $0.contact == nil && $0.other(than: id) != nil }
    }

    /// Two faces square to a tight bolt that goes through both their parts, as a fork's on its tongue: it squeezes them onto each other
    /// across their play, and they hold.
    private func clamped(_ joint: StressJoint, _ made: [StressJoint]) -> StressJoint? {
        guard case .flat(let normal) = joint.contact, entries[joint.body]?.bought == false, entries[joint.onto]?.bought == false else { return nil }
        func bolts(_ id: FeatureID) -> Set<FeatureID> {
            Set(made.compactMap { j in
                guard case .round(_, let axis, _) = j.contact, abs(simd_dot(axis, normal)) > 0.999, let b = j.other(than: id) else { return nil }
                return isTight(b, made) ? b : nil
            })
        }
        guard !bolts(joint.body).isDisjoint(with: bolts(joint.onto)) else { return nil }
        var j = joint
        j.contact = nil
        return j
    }

    /// The bodies that turn on a pin: a printed one, or a bought one with no head or nut against anything. A bolt done up tight holds what it
    /// goes through still. `onBolts`: those on a bolt set to turn, instead of the others.
    private func turning(_ made: [StressJoint], onBolts: Bool) -> Set<FeatureID> {
        var out: Set<FeatureID> = []
        for j in made where isPivoted(j.body, j.onto) == onBolts {
            guard case .round = j.contact, !isBearing(j.body), !isBearing(j.onto) else { continue }  // (see bearingSides)
            if !isTight(j.body, made), !isTight(j.onto, made) { out.formUnion([j.body, j.onto].filter { entries[$0]?.bought == false }) }
        }
        return out
    }

    /// For each bearing, the bodies that go round with what is in its bore, and those that stay with what is round its outside. A bearing
    /// whose two sides are joined some other way can't turn, and is left out.
    private func bearingSides(_ bodies: [FeatureID], _ made: [StressJoint]) -> [(Set<FeatureID>, Set<FeatureID>)] {
        let bearings = bodies.filter(isBearing)
        guard !bearings.isEmpty else { return [] }
        let squeezes = bodies.compactMap { squeeze(of: $0, made) }
        // What holds whichever way the bearing turns: not parts that only lie against each other.
        let fast = made.filter { j in
            j.contact == nil && (!j.resting || (!isPivoted(j.body, j.onto) && pressing(j).contact == nil) || squeezes.contains { holds($0, j, made) })
        }
        return bearings.compactMap { id in
            func side(inside: Bool) -> Set<FeatureID> {
                var out = Set(made.compactMap { j in isHole(j, at: id) == inside ? j.other(than: id) : nil }), queue = Array(out)
                while let a = queue.popLast() {
                    for j in fast { if let b = j.other(than: a), b != id, out.insert(b).inserted { queue.append(b) } }
                }
                return out
            }
            let (inner, outer) = (side(inside: true), side(inside: false))
            return inner.isDisjoint(with: outer) ? (inner, outer) : nil
        }
    }

    /// A part that turns doesn't stick to what it touches: it presses on it, or slides.
    private func pressing(_ joint: StressJoint) -> StressJoint {
        guard joint.resting, entries[joint.body]?.bought == false, entries[joint.onto]?.bought == false else { return joint }
        return freed(joint)
    }

    /// Two faces that lie on each other as ones that press and slide, whatever the parts are; as it was where their shape doesn't let them.
    private func freed(_ joint: StressJoint) -> StressJoint {
        guard let body = entries[joint.body], let onto = entries[joint.onto] else { return joint }
        var j = joint
        j.resting = false
        if let n = flatNormal(onto, joint.ontoFace) {
            j.contact = .flat(normal: n)
            return j
        }
        // The flat one is the other: the round one's nodes follow it.
        if let n = flatNormal(body, joint.face) {
            j = StressJoint(body: joint.onto, face: joint.ontoFace, onto: joint.body, ontoFace: joint.face, gap: joint.gap + Self.lineReach, contact: .flat(normal: n))
            return j
        }
        // A round one in the end of its slot, or in a saddle. (In a hole all the way round it is a tight fit, and holds.)
        // The kernel gives only the round one's axis: a face that goes part of the way round is no hole to it.
        func shaft(_ id: FeatureID, _ face: UInt32) -> KCylinder? { cylinders(id).first { $0.face == face && !$0.cylinder.isHole }?.cylinder }
        let (pin, saddle, face, pinIsOnto) = if let c = shaft(joint.onto, joint.ontoFace) { (Optional(c), body, joint.face, true) }
                                             else { (shaft(joint.body, joint.face), onto, joint.ontoFace, false) }
        guard let pin, Self.isOpen(saddle.surface.surface, face),let away = wrapGap(saddle, face, pin) else { return joint }
        j.gap = max(joint.gap, away) + 0.05
        j.contact = .round(at: pin.start, axis: pin.direction, hole: !pinIsOnto)
        return j
    }

    /// The most play between a shaft and a face that lies round it; nil when the face is no part of a round about the shaft's own axis.
    private func wrapGap(_ e: Entry, _ face: UInt32, _ pin: KCylinder) -> Double? {
        let s = e.surface.surface
        var most = 0.0
        for (i, t) in s.triangles.enumerated() where s.triangleFace[i] == face {
            for k in 0..<3 {
                let p = s.positions[Int(t[k])] - pin.start
                let off = simd_length(p - simd_dot(p, pin.direction) * pin.direction) - pin.radius
                guard off > -0.05, off < Self.play else { return nil }
                most = max(most, off)
            }
        }
        return most
    }

    /// A bolt done up tight sits still in its slot: its shank beside the slot's walls carries nothing.
    private func isClampedRound(_ stop: StressJoint, _ made: [StressJoint]) -> Bool {
        isTight(stop.body, made) && cylinders(stop.body).contains { $0.face == stop.face }
    }

    /// The bodies in groups that hang together.
    func groups(_ bodies: [FeatureID], _ joints: [StressJoint]) -> [Set<FeatureID>] {
        var out: [Set<FeatureID>] = []
        for id in bodies where !out.contains(where: { $0.contains(id) }) {
            var group: Set = [id], queue = [id]
            while let a = queue.popLast() {
                for j in joints { if let b = j.other(than: a), !group.contains(b) { group.insert(b); queue.append(b) } }
            }
            out.append(group)
        }
        return out
    }
}
