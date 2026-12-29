// Builds a Screw Post, with the construction of the assistant's tested recipe (AIRecipes.screwPosts): a round post sunk a little into the
// face it stands on, so that they are one, with a hole that stops above that face. It goes in as one solid, so a pattern can repeat it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

enum ScrewPostBuilder {
    /// How far the post goes into the face: one that only touches it would not become part of it.
    static let sunk = 0.4
    /// What is left under the hole, and the least plastic round it.
    static let floor = 0.5, leastWall = 0.8
}

extension Regenerator {
    /// The rim above a point of a flat face, when the point is inside an open box: how far up it is.
    static func rimHeight(over p: SIMD3<Double>, up n: SIMD3<Double>, in body: KBody) throws -> Double? {
        var best: Double?
        for name in body.faceNames where body.faceOpening(name) > 0 {
            guard let frame = try? body.faceFrame(name), simd_dot(simd_normalize(frame.normal), n) > 0.9999 else { continue }
            let up = simd_dot(frame.origin - p, n)
            guard up > 0.1, best.map({ up > $0 }) ?? true else { continue }
            let opening = try KBody.extrude([body.faceOutline(name, opening: true)], direction: n, distance: 1, featureID: "opening")
            let probe = try KBody.primitive(.cylinder(diameter: 0.2, height: 1), on: Frame(origin: p + n * up, normal: n, xAxis: frame.xAxis), featureID: "probe")
            if try opening.boolean(probe, SK_COMMON).volume > 0.5 * probe.volume { best = up }
        }
        return best
    }

    /// The same for a point (u, v) of a face, in mm; nil when it is not inside a box.
    public static func rimHeight(over face: FaceRef, u: Double, v: Double, in r: RegenResult) -> Double? {
        guard let body = r.body(face.body), let frame = try? body.faceFrame(face.face) else { return nil }
        return (try? rimHeight(over: frame.point(u, v), up: simd_normalize(frame.normal), in: body)) ?? nil
    }

    static func screwPost(_ f: ScrewPostFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        func mm(_ s: String) throws -> Double { try r.parameters.value(of: s, kind: .length) }
        func text(_ v: Double) -> String { SnapLidBuilder.mm(v) }
        guard let i = r.bodies.firstIndex(where: { $0.id == f.face.body }) else { throw KernelError(message: "the part the post stands on is missing") }
        let body = r.bodies[i].body
        guard let frame = try? body.faceFrame(f.face.face) else { throw KernelError(message: "a post needs a flat face to stand on") }
        let uv = try place(of: f, on: body, r.parameters)
        let n = simd_normalize(frame.normal), at = frame.point(uv.x, uv.y)
        let width = try mm(f.diameter), hole = try mm(f.hole), wanted = try mm(f.depth)
        guard hole >= 0.5 else { throw KernelError(message: "the hole for the screw has to be at least 0.5 mm across") }
        guard width - hole >= 2 * ScrewPostBuilder.leastWall - 1e-6 else {
            throw KernelError(message: "the post is too thin for its hole: make it at least \(text(hole + 2 * ScrewPostBuilder.leastWall)) mm across")
        }
        let height: Double
        if let own = f.height {
            height = try mm(own)
        } else {
            guard let rim = try rimHeight(over: at, up: n, in: body) else { throw KernelError(message: "there is no rim above the post to reach up to any more: give the post a height of its own") }
            height = rim - (try mm(f.below))
        }
        guard height >= 3 else { throw KernelError(message: "the post would be only \(text(max(height, 0))) mm high, too little for a screw to hold in: it needs at least 3 mm") }
        guard wanted >= 1 else { throw KernelError(message: "the hole for the screw has to be at least 1 mm deep") }
        // On a post lower than that, the hole stops above the face, so it never comes out at the bottom.
        let depth = min(wanted, height - ScrewPostBuilder.floor)
        func rod(_ d: Double, _ from: Double, _ to: Double, _ id: String) throws -> KBody {
            try KBody.primitive(.cylinder(diameter: d, height: to - from), on: Frame(origin: at + n * from, normal: n, xAxis: frame.xAxis), featureID: id)
        }
        let foot = try rod(width, -ScrewPostBuilder.sunk, 0, "\(feature.id).foot")
        guard try body.boolean(foot, SK_COMMON).volume > 0.98 * foot.volume else {
            throw KernelError(message: "the post would hang over the edge or over a hole. Put it at least \(text(width / 2)) mm from the edge, on solid plastic")
        }
        // It may grow together with a wall, but the screw needs its hole free, with some plastic of the post's own round it.
        let free = try rod(hole + 2 * ScrewPostBuilder.leastWall, 0.01, height, "\(feature.id).free")
        guard try body.boolean(free, SK_COMMON).volume < 0.01 else {
            throw KernelError(message: "something is there already, like a wall or another post, so the screw's hole would not be free. Put the post a little further away from it")
        }
        let bored = try rod(width, -ScrewPostBuilder.sunk, height, feature.id).boolean(rod(hole, height - depth, height + 1, "\(feature.id).hole"), SK_CUT)
        for other in r.bodies where other.id != f.face.body && !r.boltBodies.contains(other.id) && !r.referenceBodies.contains(rootBody(other.id)) {
            guard let a = other.body.bounds, let b = bored.bounds, overlaps(a, b) else { continue }
            guard try other.body.boolean(bored, SK_COMMON).volume < 0.01 else { throw KernelError(message: "\(other.name) is where the post would stand") }
        }
        r.featureInputs[feature.id] = [f.face.body: body]
        try combine(bored, .join, target: f.face.body, feature, &r)
    }
}
