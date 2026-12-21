// Tape check (Strength): a part stuck on with double-sided foam tape (3M VHB) instead of held fast. The test still holds the
// taped faces fixed; afterwards what they carry (the hold's force and its turning moment) is spread over the tape as foam
// under a stiff part spreads it, in a straight line across the area, and the hardest-pulled edge is judged against what the
// tape holds. The straight-line spread keeps the answer free of the spike a perfectly fixed face has at its edge.
//
// Ratings, from 3M's design guidelines for VHB tapes (architectural panel and structural glazing tapes, technical data):
// 1.7 kPa (0.25 psi, 60 cm² of tape per kg) for a static load left on (a dead weight), 85 kPa (12 psi) for a short dynamic
// load, both for tension and for shear, with a safety factor of 5 or more. 3M warns against peel, which these ratings don't
// cover: the edge pulled hardest is what's judged, so a bracket that leans out shows up.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

enum TapeCheck {
    /// MPa: what VHB holds for a weight left on, and for a short push.
    static let staticRating = 0.0017
    static let dynamicRating = 0.085

    struct Load: Equatable {
        /// MPa: the pull spread evenly over the tape, and at the edge pulled hardest.
        var averagePull: Double
        var peakPull: Double
        /// MPa: the sideways load spread evenly.
        var shear: Double
        /// mm²: the tape's area.
        var area: Double

        /// How many times over the tape holds what it carries (below 1: it lets go).
        func margin(longTerm: Bool) -> Double {
            let rating = longTerm ? TapeCheck.staticRating : TapeCheck.dynamicRating
            let worst = max(peakPull, shear)
            return worst > 1e-12 ? rating / worst : .infinity
        }
    }

    /// The load on tape covering `triangles` (corners in mm, wound so that their normal points out of the part, into the
    /// wall), given the force (N) and moment (N·mm, about `about`) the hold pushes back on the part with. Nil when the
    /// faces don't lie flat, facing one way: a tape check for tape on a bend isn't meaningful.
    static func load(force r: SIMD3<Double>, moment m: SIMD3<Double>, about a: SIMD3<Double>,
                     triangles: [[SIMD3<Double>]]) -> Load? {
        var area = 0.0, sum = SIMD3<Double>.zero, centre = SIMD3<Double>.zero
        var tris: [(c: [SIMD3<Double>], n: SIMD3<Double>, area: Double)] = []
        for t in triangles where t.count == 3 {
            let cross = simd_cross(t[1] - t[0], t[2] - t[0])
            let ta = simd_length(cross) / 2
            guard ta > 1e-12 else { continue }
            tris.append((t, cross / (2 * ta), ta))
            area += ta; sum += cross / 2; centre += ta * (t[0] + t[1] + t[2]) / 3
        }
        guard area > 1e-9 else { return nil }
        let n = simd_normalize(sum)
        guard tris.allSatisfy({ simd_dot($0.n, n) > 0.95 }) else { return nil }
        let c = centre / area
        // Two directions in the tape's plane, (e1, e2, n) right-handed.
        let seed = abs(n.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3(0, 1, 0)
        let e1 = simd_normalize(seed - simd_dot(seed, n) * n), e2 = simd_cross(n, e1)
        // Second moments of the area about its middle: exact for a triangle from its three edge midpoints.
        var iuu = 0.0, ivv = 0.0, iuv = 0.0
        for t in tris {
            for (p, q) in [(0, 1), (1, 2), (2, 0)] {
                let d = (t.c[p] + t.c[q]) / 2 - c
                let u = simd_dot(d, e1), v = simd_dot(d, e2)
                iuu += t.area / 3 * u * u; ivv += t.area / 3 * v * v; iuv += t.area / 3 * u * v
            }
        }
        // The pull (along n) as a + b u + c v over the area: it adds up to the force along n, and turns the part as the moment
        // does: ∫ q v = M·e1 and ∫ q u = −M·e2.
        let mc = m + simd_cross(a - c, r)
        let pull = simd_dot(r, n)
        let m1 = simd_dot(mc, e1), m2 = -simd_dot(mc, e2)
        let det = iuu * ivv - iuv * iuv
        let (b, cv) = det > 1e-12 ? ((ivv * m2 - iuv * m1) / det, (iuu * m1 - iuv * m2) / det) : (0.0, 0.0)
        var peak = -Double.infinity
        for t in tris {
            for p in t.c {
                let d = p - c
                peak = max(peak, pull / area + b * simd_dot(d, e1) + cv * simd_dot(d, e2))
            }
        }
        let side = simd_length(r - pull * n)
        return Load(averagePull: max(0, pull / area), peakPull: max(0, peak), shear: side / area, area: area)
    }

    /// The panel's line for the tape.
    static func verdict(_ t: Load, longTerm: Bool) -> String {
        func kPa(_ mpa: Double) -> String { String(format: "%.1f kPa", mpa * 1000) }
        let rating = longTerm ? staticRating : dynamicRating
        let worst = max(t.peakPull, t.shear)
        let what = t.peakPull >= t.shear ? "pulled \(kPa(t.peakPull)) at its hardest-pulled edge" : "loaded \(kPa(t.shear)) sideways"
        let kind = longTerm ? "for a weight left on" : "for a short push"
        if worst > rating {
            return "The tape may let go: it is \(what), more than VHB tape holds \(kind) (\(kPa(rating))). Use more tape or a screw."
        }
        return "The tape holds \(String(format: "%.1f", rating / worst))× what it carries: \(what), VHB holds \(kPa(rating)) \(kind)."
    }
}
