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
public enum Push: Sendable {
    case force(faces: [UInt32], total: SIMD3<Double>, bearing: Bool = false)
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

        /// Which way a node at `p` leaves `onto`.
        func away(at p: SIMD3<Double>) -> SIMD3<Double>? {
            switch self {
            case .flat(let n): return n
            case .round(let at, let axis, let hole):
                let r = (p - at) - simd_dot(p - at, axis) * axis
                guard simd_length(r) > 1e-9 else { return nil }
                return hole ? -simd_normalize(r) : simd_normalize(r)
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
    public var applied: SIMD3<Double>          // N, the total of the loads
    /// N·mm, the loads times how far each moves.
    public var work = 0.0
    public var maxDisplacement: Double
    public var maxVonMises: Double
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
