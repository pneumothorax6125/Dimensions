// What a stress test asks: the mesh, the material, what is held and what pushes on it; and what it answers.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import simd

public struct Axes: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let x = Axes(rawValue: 1), y = Axes(rawValue: 2), z = Axes(rawValue: 4)
    public static let all: Axes = [.x, .y, .z]
}

/// Which nodes: those on some faces of the part, some by number, or those whose position passes a test.
public enum NodeSet: @unchecked Sendable {
    case faces([UInt32])
    case nodes([UInt32])
    case points((SIMD3<Double>) -> Bool)
}

/// Nodes kept from moving along some axes (screwed, glued, clamped, or a plane of symmetry).
public struct Hold: Sendable {
    public var nodes: NodeSet
    public var axes: Axes
    public init(nodes: NodeSet, axes: Axes) { self.nodes = nodes; self.axes = axes }
}

/// A load on some faces: a total force spread evenly over their area (N), a pressure along their inward normal (MPa;
/// negative pulls outward), or a total force through a stiff object resting on the faces (a laptop on its brackets).
///
/// `stiff`: the faces move together as one rigid plate does, and the force acts on that plate at `at`; how much each face
/// (and each body) takes is the solver's answer, by where the force sits and how stiff each is under it.
///
/// `bearing`: the faces are a hole (or a peg) and the load comes through a pin or screw in it, which presses only on the
/// side it is pushed toward. `force` then goes on that half, the most where the face looks straight back at the load and
/// none where it turns away (∝ max(0, cos θ)), the same total; `stiff` ties only the nodes that face the load.
///
/// `spot`: the force goes on the part of the faces inside that round place only.
public enum Push: Sendable {
    /// A round place on a part's faces.
    public struct Spot: Sendable, Equatable {
        public var at: SIMD3<Double>, radius: Double
        public init(at: SIMD3<Double>, radius: Double) { self.at = at; self.radius = radius }
    }

    case force(faces: [UInt32], total: SIMD3<Double>, bearing: Bool = false, spot: Spot? = nil)
    case pressure(faces: [UInt32], mpa: Double)
    case stiff(faces: [UInt32], total: SIMD3<Double>, at: SIMD3<Double>, bearing: Bool = false)
    /// A weight in every element, N per mm³ (the part's own weight), one for each element in order.
    case weight(perVolume: [SIMD3<Double>])
    /// A turning force about an axis, N·mm (right-handed), carried by the faces the more the further out they lie.
    case torque(faces: [UInt32], moment: Double, axis: SIMD3<Double>)
}

/// Two faces glued together (tape, glue, a tight screw): each node of `faces` moves with the point it touches on `onto`.
/// The faces may be meshed apart, their nodes need not meet.
public struct Tie: Sendable {
    public var faces: [UInt32]
    public var onto: [UInt32]
    /// How far apart two faces may be and still count as touching, mm.
    public var gap: Double
    /// Nil: glued. Otherwise the faces only press on each other, never pull, and slide freely: two flat faces, or a pin in its
    /// hole, which presses straight out from `axis` and can turn. Any play between them is taken as used up.
    public var contact: Contact?
    /// Nodes of `faces` that a contact has let go of, as the solver found.
    var apart: Set<UInt32> = []
    /// The trace of hold a contact keeps the ways it is free (see `StressSolver.slideHold`), or as much as a little friction gives.
    var hold = StressSolver.slideHold
    public init(faces: [UInt32], onto: [UInt32], gap: Double = 0.05, contact: Contact? = nil) {
        self.faces = faces; self.onto = onto; self.gap = gap; self.contact = contact
    }

    /// A pin in its hole.
    public var isRound: Bool { if case .round = contact { true } else { false } }

    public enum Contact: Sendable, Equatable {
        /// `normal`: out of `onto`, toward `faces`.
        case flat(normal: SIMD3<Double>)
        /// A pin and its hole round one axis; `hole`: `onto` is the hole, `faces` the pin.
        case round(at: SIMD3<Double>, axis: SIMD3<Double>, hole: Bool)
        /// A ball in a groove that is round in section, whose middle runs `radius` from the axis (0: a cup). `faces` are the ball's.
        case groove(at: SIMD3<Double>, axis: SIMD3<Double>, radius: Double)

        /// Which way a node at `p` leaves `onto`.
        func away(at p: SIMD3<Double>) -> SIMD3<Double>? {
            switch self {
            case .flat(let n): return n
            case .round(let at, let axis, let hole):
                let r = (p - at) - simd_dot(p - at, axis) * axis
                guard simd_length(r) > 1e-9 else { return nil }
                return hole ? -simd_normalize(r) : simd_normalize(r)
            case .groove(let at, let axis, let radius):
                let out = (p - at) - simd_dot(p - at, axis) * axis
                let middle = radius > 0 && simd_length(out) > 1e-9 ? at + radius * simd_normalize(out) : at
                return simd_distance(middle, p) > 1e-9 ? simd_normalize(middle - p) : nil
            }
        }
    }
}

public struct StressModel: Sendable {
    public var mesh: TetMesh
    /// The materials, and which each element is made of (an index into them; empty: all the first).
    public var materials: [PrintMaterial]
    public var elementMaterial: [Int]
    public var holds: [Hold]
    public var pushes: [Push]
    public var ties: [Tie]
    /// Elements that are not all solid plastic: how full they are and where (PrintFill.moments), by element. The stress of the
    /// result stays the plastic's own.
    public var fill: [Int: simd_double4x4] = [:]
    /// What the infill's upright walls add in those elements (PrintFill.ribs), by body as `elementMaterial` numbers them.
    public var ribs: [Int: PrintFill.Ribs] = [:]
    /// Set when the held nodes are feet standing on a desk that way down (one of the axes): it pushes back and never pulls
    /// (see `StressSolver.solveStanding`). Nil: held fast.
    public var desk: SIMD3<Double>?
    /// Nothing holds the part, because its loads cancel out (a clamp squeezing, a wrench turned at both ends).
    public var balanced = false
    public var material: PrintMaterial { materials[0] }

    public init(mesh: TetMesh, material: PrintMaterial, holds: [Hold], pushes: [Push]) {
        self.init(mesh: mesh, materials: [material], elementMaterial: [], holds: holds, pushes: pushes, ties: [])
    }

    public init(mesh: TetMesh, materials: [PrintMaterial], elementMaterial: [Int], holds: [Hold], pushes: [Push], ties: [Tie]) {
        self.mesh = mesh; self.materials = materials; self.elementMaterial = elementMaterial
        self.holds = holds; self.pushes = pushes; self.ties = ties
    }

    /// The material of element `e`.
    public func material(of e: Int) -> PrintMaterial { materials[elementMaterial.isEmpty ? 0 : elementMaterial[e]] }

    /// The stiffness of element `e`, whose nodes are at `x`.
    func stiffness(of e: Int, _ x: [SIMD3<Double>]) -> [Double] {
        if let moments = fill[e], let ribs = ribs[elementMaterial.isEmpty ? 0 : elementMaterial[e]] {
            return Tet10Element.stiffness(x, material(of: e), moments: moments, ribs: ribs)
        }
        if let moments = fill[e] { return Tet10Element.stiffness(x, material(of: e), moments: moments) }
        return Tet10Element.stiffness(x, material(of: e))
    }
}

public struct StressResult: Sendable {
    public var displacement: [SIMD3<Double>]   // mm, per node
    public var nodeStress: [StressTensor]      // MPa, per node, averaged over the elements that share it
    public var gaussVonMises: [Double]         // MPa, 4 per element, in element order
    public var reaction: SIMD3<Double>         // N, the total the holds push back with
    /// N, what each hold (in the model's order) pushes back with: with several bodies, which carries how much.
    public var holdReactions: [SIMD3<Double>]
    /// N·mm, the turning moment each hold pushes back with, about the origin (for the tape check).
    public var holdMoments: [SIMD3<Double>] = []
    /// N, what each held node is pushed with.
    public var nodeReactions: [UInt32: SIMD3<Double>] = [:]
    /// N, what each tie (in the model's order) pulls each node of its `faces` with.
    public var tieForces: [[UInt32: SIMD3<Double>]] = []
    /// N, what each stiff object (in the order of the model's pushes) pushes each node it holds with.
    var stiffForces: [[UInt32: SIMD3<Double>]] = []
    public var applied: SIMD3<Double>          // N, the total of the loads
    /// N·mm, the loads times how far each moves.
    public var work = 0.0
    public var maxDisplacement: Double
    public var maxVonMises: Double
    /// The model as it was solved in the end: which contacts and feet still press, and what kept a balanced part from drifting.
    var asSolved: StressModel?
    /// How slippery the parts may be, as a coefficient of friction, before they slide: set when only friction holds them (`solveWithFriction`).
    public var needsFriction: Double?
}

extension StressModel {
    /// The nodes where the stress can't be trusted: those on a face held fast (along all three axes) and every node of the
    /// elements that touch one. A real clamp gives a little; a held face here gives nothing, so the stress along its edges
    /// grows without limit as the mesh gets finer. One element further on it settles (a cantilever's root reads the beam's
    /// stress within 5 % from 5 mm elements down to 1.25 mm). Faces held along one or two axes (a plane of symmetry, a
    /// part sliding on a surface) are left in: they don't make that spike.
    public func heldZone() -> Set<Int> {
        var held = Set<Int>()
        for hold in holds where hold.axes == .all { held.formUnion(StressSolver.nodes(of: hold, mesh).map(Int.init)) }
        guard !held.isEmpty else { return [] }
        var zone = held
        for e in mesh.elements where e.n.contains(where: { held.contains(Int($0)) }) { zone.formUnion(e.n.map(Int.init)) }
        return zone
    }

    /// The rim of the end of every pin that turns in a hole, and the elements that touch it. Tilted in its hole, a pin presses there with
    /// its sharp edge on a node or two, and a load on a single node reads the higher the finer the mesh. Nothing lies beyond the end of
    /// a pin, so its rim carries no bending. (A shoulder, where a thicker part goes on, is no end and stays in.)
    public func pinEndZone() -> Set<Int> {
        var rim = Set<Int>()
        for tie in ties {
            guard case .round(let at, let axis, let hole)? = tie.contact else { continue }
            let pin = Set(hole ? tie.faces : tie.onto)
            var round = Set<Int>()
            for t in mesh.boundary where pin.contains(t.face) { round.formUnion(t.n.map(Int.init)) }
            func out(_ p: SIMD3<Double>) -> Double { simd_length(p - at - simd_dot(p - at, axis) * axis) }
            for t in mesh.boundary where !pin.contains(t.face) {
                let on = t.n.map(Int.init).filter(round.contains)
                guard !on.isEmpty else { continue }
                let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
                let normal = simd_cross(b - a, c - a), size = simd_length(normal)
                // Square to the pin, and inside its round face.
                guard size > 0, abs(simd_dot(normal, axis)) > 0.99 * size else { continue }
                let middle = out((a + b + c) / 3)
                rim.formUnion(on.filter { out(mesh.nodes[$0]) > middle })
            }
        }
        guard !rim.isEmpty else { return [] }
        var zone = rim
        for e in mesh.elements where e.n.contains(where: { rim.contains(Int($0)) }) { zone.formUnion(e.n.map(Int.init)) }
        return zone
    }
}

extension StressModel {
    /// The sharp edges with which parts press on each other: the edge of a hook in its window, the rim of a hole on its pin. Where such an edge
    /// ends the contact the stress has no limit on either side, as in a sharp corner: the finer the mesh, the higher it reads. Each piece as it lies
    /// on the tie's `faces`, and on what is under it on `onto`. Only where they really press.
    public func pressingEdges(_ result: StressResult, over angle: Double = 30) -> [(face: UInt32, onto: UInt32, own: (SIMD3<Double>, SIMD3<Double>), other: (SIMD3<Double>, SIMD3<Double>))] {
        let pressed = ties.enumerated().filter { k, tie in
            if case .groove? = tie.contact { return false }  // balls: see StressBalls
            return tie.contact != nil && k < result.tieForces.count
        }
        guard !pressed.isEmpty else { return [] }
        // The edges where two faces of a part meet at more than `angle`.
        let wanted = Set(pressed.flatMap { $0.element.faces + $0.element.onto }), limit = cos(angle * .pi / 180)
        var sides: [UInt64: [(face: UInt32, normal: SIMD3<Double>)]] = [:]
        var touched = Set<UInt64>()
        func edges(_ t: BoundaryTriangle) -> [UInt64] { (0..<3).map { let a = t.n[$0], b = t.n[($0 + 1) % 3]; return UInt64(min(a, b)) << 32 | UInt64(max(a, b)) } }
        for t in mesh.boundary where wanted.contains(t.face) { touched.formUnion(edges(t)) }
        for t in mesh.boundary {
            for e in edges(t) where touched.contains(e) { sides[e, default: []].append((t.face, StressSolver.geometry(mesh, t).normal)) }
        }
        var sharp: [UInt32: [(SIMD3<Double>, SIMD3<Double>)]] = [:]
        for (e, s) in sides.sorted(by: { $0.key < $1.key }) where s.count == 2 && s[0].face != s[1].face && simd_dot(s[0].normal, s[1].normal) < limit {
            for side in s where wanted.contains(side.face) { sharp[side.face, default: []].append((mesh.nodes[Int(e >> 32)], mesh.nodes[Int(e & 0xffff_ffff)])) }
        }
        var out: [(face: UInt32, onto: UInt32, own: (SIMD3<Double>, SIMD3<Double>), other: (SIMD3<Double>, SIMD3<Double>))] = []
        for (k, tie) in pressed {
            let on = tie.onto.first ?? 0, tris = mesh.boundary.filter { tie.onto.contains($0.face) }
            // Each node that presses, the way it leaves the other face, and how far off that it stands.
            let push = result.tieForces[k].compactMap { node, f -> (at: SIMD3<Double>, away: SIMD3<Double>, force: Double)? in
                let p = mesh.nodes[Int(node)]
                guard let away = tie.contact?.away(at: p), simd_dot(f, away) > 0 else { return nil }
                return (p, away, simd_dot(f, away))
            }
            let still = 1e-3 * (push.map(\.force).max() ?? 0)
            let nodes = push.filter { $0.force > still }.map { p -> (at: SIMD3<Double>, off: SIMD3<Double>, away: SIMD3<Double>) in
                var best = Double.infinity, off = SIMD3<Double>.zero
                for t in tris {
                    let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
                    let l = StressSolver.closest(p.at, a, b, c), d: SIMD3<Double> = p.at - (l.x * a + l.y * b + l.z * c)
                    if simd_length(d) < best { best = simd_length(d); off = simd_dot(d, p.away) * p.away }
                }
                return (p.at, off, p.away)
            }
            guard !nodes.isEmpty else { continue }
            for (face, onto) in tie.faces.map({ ($0, false) }) + tie.onto.map({ ($0, true) }) {
                for (a, b) in sharp[face] ?? [] {
                    let d = b - a, length = simd_length(d)
                    // The nearest node that presses, seen straight onto the face; it must be about as near as the mesh is fine.
                    var near: (d: Double, off: SIMD3<Double>)?
                    for n in nodes {
                        let t = min(max(simd_dot(n.at - a, d) / max(length * length, 1e-18), 0), 1), r = n.at - (a + t * d)
                        let across = simd_length(r - simd_dot(r, n.away) * n.away)
                        if abs(simd_dot(r, n.away)) <= tie.gap + 0.05, across < near?.d ?? max(length, 0.5) { near = (across, n.off) }
                    }
                    guard let off = near?.off else { continue }
                    out.append((tie.faces.first ?? 0, on, onto ? (a + off, b + off) : (a, b), onto ? (a, b) : (a - off, b - off)))
                }
            }
        }
        return out
    }
}

extension StressModel {
    /// Where a sharp edge of either part runs along a joint, glued or pressed: the rim of a washer on plastic, a nut's corner in its hexagon, the
    /// mouth of a hole on the pin in it. Each piece as it lies on `body`'s own surface, with the way out of that surface and a point just
    /// inside the body under it. Known before anything is worked out: a joint that turns out to carry nothing there does no harm.
    public func jointEdges(on body: Range<UInt32>, over angle: Double = 30) -> [(a: SIMD3<Double>, b: SIMD3<Double>, out: SIMD3<Double>, inside: SIMD3<Double>)] {
        typealias Triangle = (a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>, normal: SIMD3<Double>, lo: SIMD3<Double>, hi: SIMD3<Double>)
        let joined = ties.filter { tie in
            if case .groove? = tie.contact { return false }  // balls: see StressBalls
            return tie.faces.contains(where: body.contains) != tie.onto.contains(where: body.contains)
        }
        guard !joined.isEmpty else { return [] }
        let wanted = Set(joined.flatMap { $0.faces + $0.onto }), limit = cos(angle * .pi / 180)
        var triangles: [UInt32: [Triangle]] = [:]
        var sides: [UInt64: [(face: UInt32, normal: SIMD3<Double>)]] = [:]
        func edges(_ t: BoundaryTriangle) -> [UInt64] { (0..<3).map { let a = t.n[$0], b = t.n[($0 + 1) % 3]; return UInt64(min(a, b)) << 32 | UInt64(max(a, b)) } }
        var touched = Set<UInt64>()
        for t in mesh.boundary where wanted.contains(t.face) {
            let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
            triangles[t.face, default: []].append((a, b, c, StressSolver.geometry(mesh, t).normal, simd_min(a, simd_min(b, c)), simd_max(a, simd_max(b, c))))
            touched.formUnion(edges(t))
        }
        for t in mesh.boundary {
            for e in edges(t) where touched.contains(e) { sides[e, default: []].append((t.face, StressSolver.geometry(mesh, t).normal)) }
        }
        var sharp: [UInt32: [(a: SIMD3<Double>, b: SIMD3<Double>, own: SIMD3<Double>, beside: SIMD3<Double>)]] = [:]
        for (e, s) in sides.sorted(by: { $0.key < $1.key }) where s.count == 2 && s[0].face != s[1].face && simd_dot(s[0].normal, s[1].normal) < limit {
            for i in 0..<2 where wanted.contains(s[i].face) {
                sharp[s[i].face, default: []].append((mesh.nodes[Int(e >> 32)], mesh.nodes[Int(e & 0xffff_ffff)], s[i].normal, s[1 - i].normal))
            }
        }
        /// The way from `p` to the nearest place of `faces`, if it is within the joint's reach, and which way that face looks.
        func way(from p: SIMD3<Double>, to faces: [UInt32], within: Double) -> (d: SIMD3<Double>, normal: SIMD3<Double>)? {
            var best = within, found: (SIMD3<Double>, SIMD3<Double>)?
            for f in faces {
                for t in triangles[f] ?? [] where all(p .>= t.lo - best) && all(p .<= t.hi + best) {
                    let l = StressSolver.closest(p, t.a, t.b, t.c), d = l.x * t.a + l.y * t.b + l.z * t.c - p
                    if simd_length(d) <= best { best = simd_length(d); found = (d, t.normal) }
                }
            }
            return found
        }
        let nudge = 0.05
        var out: [(a: SIMD3<Double>, b: SIMD3<Double>, out: SIMD3<Double>, inside: SIMD3<Double>)] = []
        for tie in joined {
            let mineFirst = tie.faces.contains(where: body.contains)
            let mine = mineFirst ? tie.faces : tie.onto, other = mineFirst ? tie.onto : tie.faces
            for f in mine {
                for e in sharp[f] ?? [] where way(from: (e.a + e.b) / 2, to: other, within: tie.gap + nudge) != nil {
                    out.append((e.a, e.b, e.own, (e.a + e.b) / 2 - nudge * (e.own + e.beside)))
                }
            }
            for f in other {
                for e in sharp[f] ?? [] {
                    guard let to = way(from: (e.a + e.b) / 2, to: mine, within: tie.gap + nudge) else { continue }
                    out.append((e.a + to.d, e.b + to.d, to.normal, (e.a + e.b) / 2 + to.d - nudge * to.normal))
                }
            }
        }
        return out
    }
}

extension StressResult {
    /// The same answer for loads `s` times as big: everything goes up alike.
    public func scaled(by s: Double) -> StressResult {
        var r = self
        for i in r.displacement.indices { r.displacement[i] *= s }
        for i in r.nodeStress.indices { r.nodeStress[i] = r.nodeStress[i] * s }
        for i in r.gaussVonMises.indices { r.gaussVonMises[i] *= s }
        r.reaction *= s
        for i in r.holdReactions.indices { r.holdReactions[i] *= s }
        for i in r.holdMoments.indices { r.holdMoments[i] *= s }
        r.nodeReactions = r.nodeReactions.mapValues { $0 * s }
        r.tieForces = r.tieForces.map { $0.mapValues { $0 * s } }
        r.stiffForces = r.stiffForces.map { $0.mapValues { $0 * s } }
        r.applied *= s
        r.work *= s * s
        r.maxDisplacement *= s
        r.maxVonMises *= s
        return r
    }

    /// The largest of `measure` over `nodes` outside `zone` (`away`), and inside it (`held`, 0 when the zone has none of
    /// them). When the zone takes in every node, `away` is the largest over all of them.
    public func peak(_ measure: (StressTensor) -> Double, nodes: Range<Int>, outside zone: Set<Int>) -> (away: Double, held: Double) {
        var away = -Double.infinity, held = -Double.infinity
        for k in nodes {
            let v = measure(nodeStress[k])
            if zone.contains(k) { held = max(held, v) } else { away = max(away, v) }
        }
        if away == -.infinity { away = held }
        return (away == -.infinity ? 0 : away, held == -.infinity ? 0 : held)
    }
}
