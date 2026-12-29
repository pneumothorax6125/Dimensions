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

    private func isThread(_ name: String) -> Bool { StressRun.isFlank(name, of: threads) }

    /// The joints that hold two bodies together whatever the load: glue, a pin in its hole, a thread.
    func joints(_ a: FeatureID, _ b: FeatureID) throws -> [StressJoint] {
        let key: Set = [a, b]
        if let known = strong[key] { return known }
        guard let ea = entries[a], let eb = entries[b], near(ea, eb, Self.play) else { strong[key] = []; return [] }
        if quick, ea.surface.surface.triangles.count + eb.surface.surface.triangles.count > 40_000 {
            // Looking closer takes seconds, and the run itself looks.
            let made = near(ea, eb, 0) ? [StressJoint(body: b, face: 0, onto: a, ontoFace: 0)] : []
            strong[key] = made
            return made
        }
        var out: [StressJoint] = []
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
                if threaded {
                    out.append(StressJoint(body: b, face: fb, onto: a, ontoFace: fa, gap: space + off + 0.05))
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
        strong[key] = out
        return out
    }

    /// Flat faces of two bodies with a little play between them, which press on each other once it is used up.
    func stops(_ a: FeatureID, _ b: FeatureID) throws -> [StressJoint] {
        let key: Set = [a, b]
        if let known = loose[key] { return known }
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
        }
        loose[key] = out
        return out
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
                    let found = try stops(a, b)
                    guard !found.isEmpty else { continue }
                    made += found
                    if !bodies.contains(b) { bodies.append(b) }
                }
            }
            if bodies.count > before { try grow(from: before) }
        }
        // The stops between bodies that are in anyway.
        for (i, a) in bodies.enumerated() {
            for b in bodies.dropFirst(i + 1) where !made.contains(where: { $0.joins(a, b) && $0.contact == nil }) {
                for stop in try stops(a, b) where !made.contains(where: { $0.body == stop.body && $0.face == stop.face && $0.onto == stop.onto && $0.ontoFace == stop.ontoFace }) {
                    made.append(stop)
                }
            }
        }
        let free = turning(made)
        let squeezes = bodies.compactMap { squeeze(of: $0, made) }
        return (bodies, made.map { joint in
            var j = clamped(joint, made) ?? (free.isDisjoint(with: [joint.body, joint.onto]) ? joint : pressing(joint))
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
        guard entries[id]?.bought == true else { return nil }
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

    /// A bolt with its head or nut against something: done up tight.
    private func isTight(_ id: FeatureID, _ made: [StressJoint]) -> Bool {
        entries[id]?.bought == true && made.contains { $0.contact == nil && $0.other(than: id) != nil }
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
    /// goes through still.
    private func turning(_ made: [StressJoint]) -> Set<FeatureID> {
        var out: Set<FeatureID> = []
        for j in made {
            guard case .round = j.contact else { continue }
            if !isTight(j.body, made), !isTight(j.onto, made) { out.formUnion([j.body, j.onto].filter { entries[$0]?.bought == false }) }
        }
        return out
    }

    /// A part that turns doesn't stick to what it touches: it presses on it, or slides.
    private func pressing(_ joint: StressJoint) -> StressJoint {
        guard joint.resting, entries[joint.body]?.bought == false, let onto = entries[joint.onto], !onto.bought,
              let n = flatNormal(onto, joint.ontoFace) else { return joint }
        var j = joint
        j.contact = .flat(normal: n)
        j.resting = false
        return j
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
