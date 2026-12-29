// The part of the print check that looks at round shapes: which of a dome, a rounded edge or a hole on its side hangs in the air. It reads
// the triangles the view draws, so nothing has to be measured again, and cuts each one where the slope passes 45°, so the coarse
// triangles of a small round don't matter.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADKernel
import Foundation
import simd

/// A face that is not one big flat, as the printer meets it.
struct Underside: Equatable {
    /// One triangle: how high its corners are, how far the surface there looks up (1) or down (−1), and its area.
    struct Piece: Equatable {
        var z: SIMD3<Double>
        var up: SIMD3<Double>
        var area: Double
    }

    /// "face:<body>/<name>".
    var id: String
    var pieces: [Piece]
    /// The longest side of the box round it.
    var length: Double

    /// Looking down more steeply than this needs support: just past 45°, so a 45° slope itself is fine (as for flat faces).
    static let steep = 0.72

    /// What of the face hangs: its area, and how high it runs. `flipped`: with the part upside down. `clear`: how far from the bed it has
    /// to be to count, since the first layers of a small round are held by the bed.
    func hanging(bed: Double, clear: Double, flipped: Bool) -> (area: Double, height: Double) {
        var area = 0.0, low = Double.infinity, high = -Double.infinity
        let s = flipped ? -1.0 : 1.0
        for p in pieces {
            // Each corner: two shares of the triangle, how steeply it looks down, how far it is over the bed.
            var corners: [SIMD4<Double>] = (0..<3).map {
                SIMD4($0 == 1 ? 1 : 0, $0 == 2 ? 1 : 0, -s * p.up[$0] - Self.steep, s * (p.z[$0] - bed) - clear)
            }
            for k in [2, 3] { corners = Self.kept(corners, k) }
            guard corners.count > 2 else { continue }
            var twice = 0.0
            for i in corners.indices {
                let a = corners[i], b = corners[(i + 1) % corners.count]
                twice += a.x * b.y - b.x * a.y
            }
            guard abs(twice) > 1e-9 else { continue }
            area += abs(twice) * p.area
            for c in corners { low = min(low, c.w); high = max(high, c.w) }
        }
        return (area, area > 0 ? high - low : 0)
    }

    /// The flank of a screw thread that stands upright: 60° from vertical and under a millimetre or two deep, so each layer steps out by less
    /// than a line and it prints clean. On a thread lying down the undersides look straight down somewhere, and those hang like any other.
    func isUprightThread(flipped: Bool) -> Bool {
        guard id.contains(".thread") else { return false }
        let s = flipped ? -1.0 : 1.0
        return pieces.allSatisfy { -s * $0.up.min() < 0.9 && -s * $0.up.max() < 0.9 }
    }

    /// The part of a shape where its `k`th number is above 0.
    private static func kept(_ shape: [SIMD4<Double>], _ k: Int) -> [SIMD4<Double>] {
        var out: [SIMD4<Double>] = []
        for i in shape.indices {
            let a = shape[i], b = shape[(i + 1) % shape.count]
            if a[k] > 0 { out.append(a) }
            if (a[k] > 0) != (b[k] > 0) { out.append(a + (b - a) * (a[k] / (a[k] - b[k]))) }
        }
        return out
    }

    /// The faces of a body's mesh, turned as the body prints, without `flats`: the big flat faces, which are checked on their own.
    static func read(_ mesh: Mesh, body: String, pose: PrintLayout.Pose = .init(), flats: Set<String>) -> [Underside] {
        let skip = mesh.faceNames.map { flats.contains(AIEntityRef.face(.init(body: body, face: $0)).string) }
        var pieces: [Int: [Piece]] = [:], lo: [Int: SIMD3<Double>] = [:], hi: [Int: SIMD3<Double>] = [:]
        func at(_ a: [Float], _ i: Int) -> SIMD3<Double> { SIMD3(Double(a[3 * i]), Double(a[3 * i + 1]), Double(a[3 * i + 2])) }
        for t in mesh.triangleFace.indices {
            let face = Int(mesh.triangleFace[t])
            guard face < skip.count, !skip[face], 3 * t + 2 < mesh.indices.count else { continue }
            let i = (0..<3).map { Int(mesh.indices[3 * t + $0]) }
            let p = i.map { pose.point(at(mesh.positions, $0)) }, n = i.map { pose.turn.act(at(mesh.normals, $0)) }
            let area = simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) / 2
            guard area > 1e-9 else { continue }
            pieces[face, default: []].append(Piece(z: SIMD3(p[0].z, p[1].z, p[2].z), up: SIMD3(n[0].z, n[1].z, n[2].z), area: area))
            for q in p {
                lo[face] = lo[face].map { simd_min($0, q) } ?? q
                hi[face] = hi[face].map { simd_max($0, q) } ?? q
            }
        }
        return pieces.keys.sorted().map { f in
            Underside(id: AIEntityRef.face(.init(body: body, face: mesh.faceNames[f])).string, pieces: pieces[f]!, length: (hi[f]! - lo[f]!).max())
        }
    }

    /// How much of the way round its axis each round face goes, in twelfths (a bit for each): a hole goes all the way, a rounded inner
    /// corner a quarter of it. By the face's name.
    static func twelfths(_ mesh: Mesh, face name: String, axis: SIMD3<Double>, pose: PrintLayout.Pose = .init()) -> UInt16 {
        guard let face = mesh.faceNames.firstIndex(of: name) else { return 0 }
        // The same two directions for every face on the axis, whichever way each one's axis was read.
        var a = simd_normalize(axis)
        if let first = [a.x, a.y, a.z].first(where: { abs($0) > 1e-6 }), first < 0 { a = -a }
        let side = simd_normalize(simd_cross(a, abs(a.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0))), other = simd_cross(a, side)
        var angles: [Double] = []
        var bits: UInt16 = 0
        for t in mesh.triangleFace.indices where Int(mesh.triangleFace[t]) == face {
            angles.removeAll(keepingCapacity: true)
            for k in 0..<3 {
                let i = 3 * Int(mesh.indices[3 * t + k])
                let n = pose.turn.act(SIMD3(Double(mesh.normals[i]), Double(mesh.normals[i + 1]), Double(mesh.normals[i + 2])))
                angles.append(atan2(simd_dot(n, other), simd_dot(n, side)))
            }
            // Everything between the triangle's corners, the short way round.
            for k in 0..<3 {
                let from = angles[k]
                var by = angles[(k + 1) % 3] - from
                if by > .pi { by -= 2 * .pi } else if by < -.pi { by += 2 * .pi }
                for step in 0...8 {
                    let turn = (from + by * Double(step) / 8) / (2 * .pi)
                    bits |= 1 << UInt16(min(11, Int((turn - turn.rounded(.down)) * 12)))
                }
            }
        }
        return bits
    }
}

/// How plastics behave on the bed, told by the filament line's name.
enum BedGrip: Equatable {
    /// Hardly shrinks (PLA, TPU), shrinks a little (PETG), or pulls its corners up as it cools (ABS, ASA, PC, nylon).
    case holds, some, lifts

    init(filament: String?) {
        self = .holds
        for word in (filament ?? "PLA").uppercased().split(whereSeparator: { !$0.isLetter }) {
            if word.hasPrefix("PLA") || word.hasPrefix("TPU") { return }
            if word.hasPrefix("PET") { self = .some; return }
            if ["ABS", "ASA", "PC", "PA", "HIPS"].contains(where: { word.hasPrefix($0) }) { self = .lifts; return }
        }
    }

    /// The longest a foot can be before its corners may lift (mm), with sharp corners and with rounded ones; nil: any length.
    func limit(sharp: Bool) -> Double? {
        switch self {
        case .holds: sharp ? 150 : nil
        case .some: sharp ? 130 : 200
        case .lifts: sharp ? 80 : 120
        }
    }
}
