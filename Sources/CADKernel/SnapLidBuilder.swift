// Builds a Snap Lid on a box's rim, with the construction and sizes of the assistant's tested recipe (AIRecipes.snapFitBoxPhaseOne): the
// lid sits closed on the box, its ring a clearance away from the inside wall, its ridge in a groove that is cut in that wall.
//
// The recipe draws rounded rectangles. Here every outline is the box's own opening, moved in or out, so any shape of box gets its lid.
// Heights are measured from the rim: up out of the box, down (negative) into it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

enum SnapLidBuilder {
    /// The ridge: how high it is, and how far above the ring's end it starts.
    static let ridge = 1.5, ridgeUp = 1.0
    /// What the groove is deeper than the ridge reaches into it, on top of the clearance.
    static let grooveRoom = 0.1
    /// What has to be left of the wall behind the groove: two lines of a 0.4 mm nozzle.
    static let leastWall = 0.8
    /// The rounding of the lid's top edge.
    static let round = 1.5

    struct Sizes {
        var clearance: Double, thickness: Double, depth: Double, wall: Double, snap: Double

        /// How deep the groove is cut into the wall.
        var groove: Double { snap + clearance + grooveRoom }
        /// The ridge and the groove slope at 45° to both sides, so the lid clicks in and comes off again, and both print without support.
        var slope: Double { snap + 0.1 }
        /// Where the ridge starts.
        var low: Double { ridgeUp - depth }

        init(_ f: SnapLidFeature, _ p: ParameterValues) throws {
            func mm(_ s: String) throws -> Double { try p.value(of: s, kind: .length) }
            clearance = try mm(f.clearance); thickness = try mm(f.thickness); depth = try mm(f.depth); wall = try mm(f.wall); snap = try mm(f.snap)
            guard clearance >= 0, clearance <= 1 else { throw KernelError(message: "the gap round the lid's ring has to be between 0 and 1 mm") }
            guard thickness >= 0.6 else { throw KernelError(message: "the lid has to be at least 0.6 mm thick") }
            guard wall >= 0.8 else { throw KernelError(message: "the wall of the lid's ring has to be at least 0.8 mm thick") }
            guard snap >= 0, snap <= 0.6 else { throw KernelError(message: "the lid's ridge can reach 0 to 0.6 mm into the wall: with more, it would not go in") }
            guard depth >= (snap > 0 ? 3 : 1) else { throw KernelError(message: "the lid's ring has to reach at least \(snap > 0 ? 3 : 1) mm into the box") }
        }
    }

    /// The box and the outlines of its rim.
    struct Rim {
        var body: KBody
        var face: String
        var up: SIMD3<Double>

        /// Everything inside the opening (or, `whole`, inside the rim's outer edge), moved `offset` into the wall, between two heights.
        func plug(_ offset: Double, _ from: Double, _ to: Double, whole: Bool = false, _ id: String) throws -> KBody {
            try KBody.extrude([body.faceOutline(face, opening: !whole, offset: offset)], direction: up, distance: to - from, startOffset: from, featureID: id)
        }

        /// What is between two such outlines.
        func ring(_ inner: Double, _ outer: Double, _ from: Double, _ to: Double, sloped: Double = 0, _ id: String) throws -> KBody {
            var solid = try plug(outer, from, to, id)
            if sloped > 0 {
                let edges = try solid.faceEdges("\(id).start") + solid.faceEdges("\(id).end")
                solid = try solid.chamfer(edges: edges, distance: sloped, featureID: "\(id).slope")
            }
            return try solid.boolean(plug(inner, from - 1, to + 1, "\(id).in"), SK_CUT)
        }
    }

    /// The share of a shape that is inside the box.
    private static func filled(_ shape: KBody, in body: KBody) throws -> Double {
        let whole = shape.volume
        guard whole > 0 else { return 0 }
        return try body.boolean(shape, SK_COMMON).volume / whole
    }

    static func build(_ rim: Rim, _ s: Sizes, id: String) throws -> (lid: KBody, groove: KBody?) {
        // The walls: there, and straight, as far down as the ring goes.
        let deep = s.depth + 0.2
        guard let skin = try? rim.ring(0.02, 0.3, -deep, -0.05, "\(id).skin") else {
            throw KernelError(message: "the opening has a shape a lid's ring can't follow")
        }
        let straight = try filled(skin, in: rim.body)
        guard straight > 0.6 else {
            throw KernelError(message: "the inside walls have to go straight down for \(mm(deep)) mm below the rim, and they don't here")
        }
        guard let ring = try? rim.ring(-s.clearance - s.wall, -s.clearance, -s.depth, min(0.5, s.thickness / 2), "\(id).ring") else {
            throw KernelError(message: "the opening is too narrow for a lid's ring, which has walls \(mm(s.wall)) mm thick")
        }
        if s.snap > 0 {
            guard let back = try? rim.ring(0.02, s.groove + leastWall, s.low - 0.3, s.low + ridge + 0.3, "\(id).back"),
                  try filled(back, in: rim.body) > straight - 0.03 else {
                throw KernelError(message: "the box's wall is too thin for the groove the lid snaps into: it has to be at least \(mm(s.groove + leastWall)) mm thick")
            }
        }
        // The rim's outline is the plate's. Its top edge is rounded where the shape allows.
        var lid = try rim.plug(0, 0, s.thickness, whole: true, "\(id).plate")
        let top = try lid.faceEdges("\(id).plate.end")
        for r in [min(round, s.thickness / 2), 0.5] where r <= s.thickness / 2 {
            if let rounded = try? lid.fillet(edges: top, radius: r, featureID: "\(id).round"), rounded.isValid { lid = rounded; break }
        }
        lid = try lid.boolean(ring, SK_FUSE)
        var groove: KBody?
        if s.snap > 0 {
            do {
                lid = try lid.boolean(rim.ring(-s.clearance - 0.4, s.snap, s.low, s.low + ridge, sloped: s.slope, "\(id).ridge"), SK_FUSE)
                groove = try rim.ring(-s.clearance, s.groove, s.low, s.low + ridge, sloped: s.slope, "\(id).groove")
            } catch {
                throw KernelError(message: "the opening's corners are too tightly rounded for the ridge that snaps in. Make them sharp, or round them by 0.5 mm or more")
            }
        }
        guard lid.isValid, !lid.isEmpty else { throw KernelError(message: "the lid could not be made at these sizes") }
        return (lid, groove)
    }

    /// A length as one reads it: "1.4".
    static func mm(_ v: Double) -> String { String(format: "%g", (v * 100).rounded() / 100) }
}

extension Regenerator {
    static func snapLid(_ f: SnapLidFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard let i = r.bodies.firstIndex(where: { $0.id == f.rim.body }) else { throw KernelError(message: "the box the lid goes on is missing") }
        let box = r.bodies[i].body
        let frame = try box.faceFrame(f.rim.face)
        guard box.faceOpening(f.rim.face) > 0 else { throw KernelError(message: "the rim the lid goes on has no opening in it any more") }
        let sizes = try SnapLidBuilder.Sizes(f, r.parameters)
        let made = try SnapLidBuilder.build(.init(body: box, face: f.rim.face, up: simd_normalize(frame.normal)), sizes, id: feature.id)
        var open = box
        if let groove = made.groove { open = try box.boolean(groove, SK_CUT) }
        // Closed, the two only touch: anything more is a post, a rib or a bulge where the ring goes.
        guard try open.boolean(made.lid, SK_COMMON).volume < 0.01 else {
            throw KernelError(message: "something in the box is in the way of the lid's ring, like a post against the wall, a floor that is too high or walls that lean in. "
                              + "Keep the first \(SnapLidBuilder.mm(sizes.depth)) mm below the rim free along the walls, or make the ring shorter")
        }
        for other in r.bodies where other.id != f.rim.body && !r.boltBodies.contains(other.id) && !r.referenceBodies.contains(rootBody(other.id)) {
            guard let a = other.body.bounds, let b = made.lid.bounds, overlaps(a, b) else { continue }
            guard try other.body.boolean(made.lid, SK_COMMON).volume < 0.01 else { throw KernelError(message: "\(other.name) is where the lid would go") }
        }
        r.featureInputs[feature.id] = [f.rim.body: box]
        r.bodies[i].body = open
        r.affectedBodies[feature.id] = [f.rim.body]
        var name = "Lid", n = 2
        while r.bodies.contains(where: { $0.name == name }) { name = "Lid \(n)"; n += 1 }
        r.bodies.append(BodyResult(id: feature.id, name: r.bodyNames[feature.id] ?? name, body: made.lid))
    }

    /// The rim of a box: the flat face with the largest opening in it, and of two alike the one that faces up. Nil for a body that is not
    /// open anywhere.
    public static func rim(of body: KBody) -> String? {
        body.faceNames.compactMap { name -> (name: String, area: Double, up: Double)? in
            let area = body.faceOpening(name)
            guard area > 0, let up = (try? body.faceFrame(name))?.normal.z else { return nil }
            return (name, area, up)
        }.max { a, b in abs(a.area - b.area) > 0.01 * max(a.area, b.area) ? a.area < b.area : a.up < b.up }?.name
    }
}
