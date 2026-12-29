// Print ▸ Test Piece: cuts the spot that has to fit out of the bodies, as a small print. Both sides of the fit are cut by the same box,
// so they go together as they do in the part, and each stands on the bed the way the whole body is printed: a hole printed lying down
// comes out another size than one printed upright. The bodies themselves are not changed.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

public enum FitPiece {
    /// The material left round the fit, mm: three or four printed lines, so the walls are as stiff as in the part.
    public static let wall = 3.0
    /// How much of a long fit is taken, mm: up from the bed, where every millimetre costs time, and along it.
    public static let tall = 12.0, long = 24.0

    /// A body to cut from: as drawn, and how it is moved to where it prints.
    public struct Side: Sendable {
        public var body: KBody
        public var pose: PrintLayout.Pose

        public init(body: KBody, pose: PrintLayout.Pose = .init()) { self.body = body; self.pose = pose }
    }

    /// Cuts the spot `at` (a share of the face's box) out. `other`: what goes with it, and whether that is printed too; a body that stands
    /// for a real thing is not. Gives the clicked body's piece and then the other's, on the bed beside each other.
    public static func cut(_ own: Side, face: String, at: SIMD3<Double>, gap: FitGap?, other: Side?, printsOther: Bool, bed: SIMD3<Double>) throws -> [KBody] {
        // Everything is worked out where the clicked body prints: up is up there.
        let body = try moved(own.body, own.pose)
        let mate = try other.map { try moved($0.body, own.pose) }
        guard let spot = bounds(body, face) else { throw KernelError(message: "The spot is gone from the design. Pick it again") }
        var across = gap?.across?.own
        if gap == nil || (gap?.isRound == false && across == nil) { across = oppositeWall(face, of: body) }

        var lo = spot.min, hi = spot.max
        func take(_ b: (min: SIMD3<Double>, max: SIMD3<Double>)?) { if let b { lo = simd_min(lo, b.min); hi = simd_max(hi, b.max) } }
        if let across { take(bounds(body, across)) }
        if let gap, let mate {
            // Only as far as the two are together: a long rod in a short hole, or a wide lid's flat face.
            for name in [gap.otherFace, gap.across?.other].compactMap({ $0 }) {
                guard let b = bounds(mate, name) else { continue }
                let near = (min: simd_max(b.min, lo - FitFinder.reach), max: simd_min(b.max, hi + FitFinder.reach))
                if near.min.x <= near.max.x, near.min.y <= near.max.y, near.min.z <= near.max.z { take(near) }
            }
        }
        let point = spot.min + at * (spot.max - spot.min)

        // The smallest box that still has the whole fit in it: shortened every way it can be, then fewer.
        let most = [long, long, tall]
        let ways = (0..<3).filter { hi[$0] - lo[$0] > most[$0] + wall }
        let tries = (0..<(1 << ways.count)).map { bits in ways.indices.filter { bits & (1 << $0) != 0 }.map { ways[$0] } }.sorted { $0.count > $1.count }
        for short in tries {
            var from = lo - wall, to = hi + wall
            for i in short {
                let middle = min(max(point[i], lo[i] + most[i] / 2), hi[i] - most[i] / 2)
                if middle - most[i] / 2 > lo[i] + 1e-6 { from[i] = middle - most[i] / 2 }
                if middle + most[i] / 2 < hi[i] - 1e-6 { to[i] = middle + most[i] / 2 }
            }
            guard let a = try piece(of: body, from, to, face, across) else { continue }
            var out = [a]
            if printsOther, let mate, let gap {
                guard let b = try piece(of: mate, from, to, gap.otherFace, gap.across?.other) else { continue }
                out.append(b)
            }
            return try stood(out, turns: [own.pose.turn, other?.pose.turn], bed: bed)
        }
        throw KernelError(message: "This spot can't be cut out in one piece. Click another face of the fit, or print the whole part")
    }

    private static func moved(_ body: KBody, _ pose: PrintLayout.Pose) throws -> KBody {
        var out = body
        if abs(pose.turn.real) < 1 - 1e-12 { out = try out.rotated(about: .zero, axis: pose.turn.axis, angle: pose.turn.angle) }
        if simd_length(pose.shift) > 1e-9 { out = try out.translated(pose.shift) }
        return out
    }

    private static func bounds(_ body: KBody, _ face: String) -> (min: SIMD3<Double>, max: SIMD3<Double>)? { try? body.measure(.face(face)).bounds }

    /// The flat side across from a flat side, where the design doesn't show what goes in: the other wall of the pocket, or else the
    /// other side of the wall or peg that was clicked.
    private static func oppositeWall(_ face: String, of body: KBody) -> String? {
        let all = FitFinder.flats(of: body)
        guard let own = all.first(where: { $0.name == face }) else { return nil }
        var ahead: (d: Double, name: String)?, behind: (d: Double, name: String)?
        for f in all where simd_dot(f.normal, own.normal) < -0.99999 {
            let d = f.along(own.normal, from: own.point)
            guard abs(d) > 0.4, abs(d) < 60, abs(d) < abs((d > 0 ? ahead : behind)?.d ?? .infinity),
                  let apart = try? body.distance(.face(face), to: body, .face(f.name)).distance, abs(apart - abs(d)) < 1e-3 else { continue }
            if d > 0 { ahead = (d, f.name) } else { behind = (d, f.name) }
        }
        return (ahead ?? behind)?.name
    }

    /// The part of a body in the box: the one solid that has the clicked face, and the face across from it. Nil when a side is lost or,
    /// for a round face, some of the way round.
    private static func piece(of body: KBody, _ from: SIMD3<Double>, _ to: SIMD3<Double>, _ face: String, _ across: String?) throws -> KBody? {
        let size = to - from
        let box = try KBody.primitive(.box(width: size.x, length: size.y, height: size.z),
                                      on: Frame(origin: SIMD3((from.x + to.x) / 2, (from.y + to.y) / 2, from.z), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)),
                                      featureID: "fitpiece")
        let cut = try body.boolean(box, SK_COMMON)
        guard !cut.isEmpty else { return nil }
        for part in try cut.splitIntoParts(featureID: "fitpiece") {
            guard has(part, face), across.map({ has(part, $0) }) ?? true, part.isValid else { continue }
            if let c = try? body.faceCylinder(face), let whole = try? body.measure(.face(face)), whole.geometry == .cylinder {
                guard let d = try? part.faceCylinder(face), FitFinder.share(part, face, d) > 0.9 * FitFinder.share(body, face, c) else { continue }
            }
            return part
        }
        return nil
    }

    private static func has(_ body: KBody, _ face: String) -> Bool { body.hasFace(face) }

    // MARK: on the bed

    /// The face a piece stands on.
    public static func bottom(of body: KBody) -> String? {
        guard let floor = PrintLayout.tightBounds(body)?.min.z else { return nil }
        var best: (name: String, size: Double)?
        for name in body.faceNames {
            guard let m = try? body.measure(.face(name)), m.geometry == .plane, let n = m.direction, n.z < -0.999,
                  m.bounds.max.z < floor + 0.01, m.size > best?.size ?? 0 else { continue }
            best = (name, m.size)
        }
        return best?.name
    }

    /// Whether a piece stands on that side: flat, and enough of it.
    private static func stands(_ side: PrintLayout.Side, size: SIMD3<Double>) -> Bool {
        guard simd_reduce_max(abs(side.down)) > 0.999 else { return side.contact >= 30 }
        let i = abs(side.down.x) > 0.5 ? 0 : abs(side.down.y) > 0.5 ? 1 : 2
        let foot = [0, 1, 2].filter { $0 != i }.map { size[$0] }
        return side.contact >= 1 && (side.contact >= 30 || side.contact >= 0.15 * foot[0] * foot[1])
    }

    /// The pieces beside each other on the bed, each standing the way its body prints, or, where the cut left it nothing to stand on
    /// there, on the best of its other sides.
    private static func stood(_ pieces: [KBody], turns: [simd_quatd?], bed: SIMD3<Double>) throws -> [KBody] {
        var out: [KBody] = [], x = 0.0
        for (i, piece) in pieces.enumerated() {
            guard let b = PrintLayout.tightBounds(piece) else { throw KernelError(message: "The test piece is empty") }
            var down = SIMD3<Double>(0, 0, -1)
            if i > 0, let own = turns[0], let turn = turns[i] { down = own.act(turn.inverse.act(down)) }
            let sides = PrintLayout.sides(of: piece, bed: bed)
            let size = b.max - b.min
            // A body that prints aslant has no side of the box to stand on: the sides are looked at instead.
            if !(sides.first { simd_dot($0.down, down) > 0.9999 }.map { stands($0, size: size) } ?? false) {
                let good = sides.filter { stands($0, size: size) }
                guard !good.isEmpty else {
                    throw KernelError(message: "The spot has nothing flat to stand on when it is cut out. Print the whole part to try it")
                }
                down = PrintLayout.best(good).down
            }
            let laid = try PrintLayout.laid(piece, bed: bed, down: down).body
            guard let l = PrintLayout.tightBounds(laid) else { throw KernelError(message: "The test piece is empty") }
            let left = i == 0 ? -(l.max.x - l.min.x) / 2 : x + 8
            out.append(try laid.translated(SIMD3(left - l.min.x, -(l.min.y + l.max.y) / 2, 0)))
            x = left + l.max.x - l.min.x
        }
        return out
    }
}
