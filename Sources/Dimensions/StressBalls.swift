// Balls in a strength test: a loose ball touches what it lies on at a point, in a groove, a cup or on a flat, so it shares no axis and no
// flat face with it. It presses there, never pulls, and rolls.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import simd

/// A whole ball: a body made of nothing else.
struct LooseBall {
    var center = SIMD3<Double>.zero, radius = 0.0

    init?(_ body: KBody, faces: [String]) {
        for name in faces {
            guard let m = try? body.measure(.face(name)), m.geometry == .sphere, let c = m.center else { return nil }
            if radius == 0 { (center, radius) = (c, m.radius) }
            guard simd_distance(c, center) < 1e-3, abs(m.radius - radius) < 1e-3 else { return nil }
        }
        guard radius > 0 else { return nil }
    }

    /// Where a ball and another body meet.
    struct Meeting {
        var face: UInt32
        /// The point of the ball that is nearest.
        var at: SIMD3<Double>
        var contact: Tie.Contact
        /// How far the ball is from the face where it is nearest, and how far at most where it presses on it, mm.
        var gap: Double, reach: Double
        /// The hole of a cage: the ball goes through it, and nothing in it carries the ball or is carried by it.
        var guides = false
    }

    /// How far off a flat a ball's nodes may lie and still press on it: the mesh has none on the very point.
    static let pointReach = 0.1

    /// The faces of a body this ball lies on or is no more than `play` away from.
    func meetings(_ body: KBody, _ surface: StressRun.Surface, play: Double) -> [Meeting] {
        let s = surface.surface, reach = radius + play + 0.15
        guard simd_reduce_min(simd_min(surface.hi, center + radius) - simd_max(surface.lo, center - radius)) > -play else { return [] }
        // The nearest point of each face, as drawn, and the way that spot faces.
        var nearest: [UInt32: (d: Double, p: SIMD3<Double>, n: SIMD3<Double>)] = [:]
        for (i, t) in s.triangles.enumerated() {
            let (a, b, c) = (s.positions[Int(t.x)], s.positions[Int(t.y)], s.positions[Int(t.z)])
            guard simd_reduce_max(simd_min(a, simd_min(b, c)) - center) < reach, simd_reduce_max(center - simd_max(a, simd_max(b, c))) < reach else { continue }
            let l = StressSolver.closest(center, a, b, c), p = l.x * a + l.y * b + l.z * c, d = simd_distance(p, center)
            let n = simd_cross(b - a, c - a)
            guard d < reach, simd_length(n) > 1e-12, d < nearest[s.triangleFace[i]]?.d ?? .infinity else { continue }
            nearest[s.triangleFace[i]] = (d, p, simd_normalize(n))
        }
        return nearest.sorted { $0.key < $1.key }.compactMap { face, near in
            // Lying on the face itself: not just near its edge, nor behind it.
            guard near.d > 1e-6, simd_dot(near.n, (center - near.p) / near.d) > 0.95, let m = try? body.measure(.face(surface.names[Int(face)])) else { return nil }
            var way = (center - near.p) / near.d, gap = near.d - radius
            /// In a round of `tube` whose middle is `off` away: the play all round it.
            func inside(_ tube: Double, off: Double, _ contact: Tie.Contact, guides: Bool = false) -> Meeting? {
                let room = tube - radius
                guard room > -0.05, room < play, off < max(room, 0) + 0.05 else { return nil }
                return Meeting(face: face, at: center - radius * way, contact: contact, gap: room - off, reach: max(room, 0) + off + 0.05, guides: guides)
            }
            switch m.geometry {
            case .plane:
                way = near.n
                gap = simd_dot(center - near.p, way) - radius
            case .torus:
                guard let c = m.center, let axis = m.direction.map(simd_normalize) else { break }
                let out = center - c - simd_dot(center - c, axis) * axis
                guard simd_length(out) > 1e-6 else { break }
                let middle = c + m.radius * simd_normalize(out), off = simd_distance(middle, center)
                guard off < m.radius2, simd_dot(near.n, middle - near.p) > 0 else { break }
                gap = m.radius2 - off - radius
                if let groove = inside(m.radius2, off: off, .groove(at: c, axis: axis, radius: m.radius)) { return groove }
            case .sphere:
                guard let c = m.center, simd_dot(near.n, c - near.p) > 0 else { break }
                let off = simd_distance(c, center)
                gap = m.radius - off - radius
                if let cup = inside(m.radius, off: off, .groove(at: c, axis: SIMD3(0, 0, 1), radius: 0)) { return cup }
            case .cylinder:
                guard let c = m.center, let axis = m.direction.map(simd_normalize), simd_dot(near.n, c - near.p - simd_dot(c - near.p, axis) * axis) > 0 else { break }
                let off = simd_length(center - c - simd_dot(center - c, axis) * axis)
                gap = m.radius - off - radius
                // Open to one side it is a straight groove; all the way round, a cage or a bore.
                if let round = inside(m.radius, off: off, .round(at: c, axis: axis, hole: true), guides: !StressJointFinder.isOpen(s, face)) { return round }
            default: break
            }
            // (The drawing of a curved face runs a little off it.)
            guard gap > -0.15, gap < play else { return nil }
            return Meeting(face: face, at: center - radius * way, contact: .flat(normal: way), gap: gap, reach: max(gap, 0) + Self.pointReach)
        }
    }
}
