// The bolt check: whether every bolt in the finished design goes through its hole, reaches what holds it, sits as deep as it should, and
// has nothing in its way, its tool included. It measures the bodies as they stand at the end of the timeline, so a part moved or filled
// after the bolt went in is found too. How tight a bolt is in the real print can't be told from the design.
//
// As in BoltBuilder, everything is a depth along the bolt's axis: 0 where its length starts (under the head; its top, for a flat one).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

/// Which bolt a bought body belongs to, and what it is of it.
struct BoltPiece: Sendable {
    enum Role: Sendable { case bolt, washer, nut }
    /// The Bolt step it comes from.
    var step: FeatureID
    var role: Role
}

/// How one bolt, or one copy of it, fits.
public struct BoltFit: Sendable, Equatable {
    public enum Code: String, Sendable {
        /// Something fills its hole; the hole is narrower than the bolt or beside it; the tip hits the bottom.
        case blocked, tightHole, bottoms
        /// Too short for what holds it; no nut on it, though it was made with one.
        case short, noNut
        /// The head rests on nothing; it stands out of the recess made for it.
        case headLoose, standsOut
        /// Something is where the head, the nut or a washer is.
        case inTheWay
        /// A part it holds stands over the head or the nut: no straight way in for it and its tool.
        case noTool
        /// Cut, joined or resized after it was added, so what it was made as no longer says anything.
        case unchecked
    }

    public struct Issue: Sendable, Equatable {
        public var code: Code
        public var message: String
        public var advice: String
        /// What it is about, the bolt first.
        public var bodies: [FeatureID]
    }

    /// The Bolt step.
    public var step: FeatureID
    /// The bolt's own body: the step's, or a copy's.
    public var body: FeatureID
    public var name: String
    /// How far the head stands out of the surface round it, mm; below 0: how far it is under it. Nil when it could not be measured.
    public var stands: Double?
    public var issues: [Issue] = []

    public init(step: FeatureID, body: FeatureID, name: String, stands: Double? = nil, issues: [Issue] = []) {
        self.step = step; self.body = body; self.name = name; self.stands = stands; self.issues = issues
    }
}

extension RegenResult {
    /// The way each bolt, washer and nut comes off, for pulling the parts apart: the bolt and what is under its head towards the head,
    /// the nut and its washer the other way. Without the ones that were changed after they were added.
    public var fastenerWays: [FeatureID: SIMD3<Double>] {
        var out: [FeatureID: SIMD3<Double>] = [:]
        var axes: [(step: FeatureID, axis: BoltBuilder.Axis, size: BoltSize)] = []
        for b in bodies {
            guard let piece = boltPieces[b.id], piece.role == .bolt, let info = bolts[piece.step], let size = info.made.boltSize,
                  let axis = BoltCheck.axis(of: b.body, size, length: info.length) else { continue }
            axes.append((piece.step, axis, size))
            out[b.id] = axis.n
        }
        for b in bodies {
            guard let piece = boltPieces[b.id], piece.role != .bolt, let box = b.body.bounds else { continue }
            let c = (box.min + box.max) / 2
            func off(_ a: BoltBuilder.Axis) -> Double { simd_length(c - a.o - a.n * simd_dot(c - a.o, a.n)) }
            guard let near = axes.filter({ $0.step == piece.step }).min(by: { off($0.axis) < off($1.axis) }) else { continue }
            let underHead = piece.role == .washer && -simd_dot(c - near.axis.o, near.axis.n) < near.size.washerHeight
            out[b.id] = underHead ? near.axis.n : -near.axis.n
        }
        return out
    }
}

public enum BoltCheck {
    /// Overlaps smaller than this (mm³) are two faces that touch.
    private static let touching = 0.2
    /// How far out of the head there has to be room, mm: about a screwdriver's shaft.
    private static let toolLength = 100.0

    /// A bolt, washer or nut as it stands in the design. A mirrored bolt and nut are one body, so `body` need not be its own.
    private struct Part {
        var body: FeatureID
        var piece: BoltPiece
        var shape: KBody
    }

    public static func run(_ r: RegenResult) -> [BoltFit] {
        var bought: [Part] = [], out: [BoltFit] = [], lost: [BodyResult] = []
        for b in r.bodies where r.boltBodies.contains(b.id) {
            if let piece = r.boltPieces[b.id] {
                bought.append(Part(body: b.id, piece: piece, shape: b.body))
            } else if let fused = r.fusedBolts[b.id], fused.whole === b.body {
                bought += fused.parts.map { Part(body: b.id, piece: $0.piece, shape: $0.shape) }
            } else {
                lost.append(b)
            }
        }
        for bolt in bought where bolt.piece.role == .bolt {
            var fit = BoltFit(step: bolt.piece.step, body: bolt.body, name: r.bodies.first { $0.id == bolt.body }?.name ?? "Bolt")
            do {
                try check(bolt, among: bought, r, &fit)
            } catch {
                fit.issues.append(unchecked(fit.name, bolt.body))
            }
            out.append(fit)
        }
        for b in lost { out.append(BoltFit(step: b.id, body: b.id, name: b.name, issues: [unchecked(b.name, b.id)])) }
        return out
    }

    private static func unchecked(_ name: String, _ body: FeatureID) -> BoltFit.Issue {
        BoltFit.Issue(code: .unchecked, message: "\(name) was changed after it was added, so its fit can't be checked.",
                      advice: "Look at it yourself, or change the bolt in its own step instead.", bodies: [body])
    }

    private static func mm(_ v: Double) -> String { String(format: "%g", (v * 10).rounded() / 10) }

    private static func check(_ bolt: Part, among bought: [Part], _ r: RegenResult, _ fit: inout BoltFit) throws {
        guard let info = r.bolts[bolt.piece.step], let size = info.made.boltSize, let head = size.heads[info.made.head],
              abs(bolt.shape.volume - info.volume) < 0.005 * info.volume, let axis = axis(of: bolt.shape, size, length: info.length) else {
            fit.issues.append(unchecked(fit.name, bolt.body))
            return
        }
        let flat = info.made.head == .flat, tip = info.length, r0 = size.diameter / 2
        let parts = r.bodies.filter { !r.boltBodies.contains($0.id) }
        func name(_ id: FeatureID) -> String { r.bodies.first { $0.id == id }?.name ?? "the part" }
        func say(_ code: BoltFit.Code, _ message: String, _ advice: String, _ others: [FeatureID] = []) {
            fit.issues.append(.init(code: code, message: message, advice: advice, bodies: [bolt.body] + others))
        }

        // Its own nut and washers: those of the same step that are on its axis.
        func depth(_ p: Part) -> Double? {
            guard p.piece.step == bolt.piece.step, p.piece.role != .bolt, let b = p.shape.bounds else { return nil }
            let c = (b.min + b.max) / 2 - axis.o, d = -simd_dot(c, axis.n)
            return simd_length(c + axis.n * d) < 0.1 && d > -0.1 && d < tip + 5 * size.diameter ? d : nil
        }
        let nut = bought.filter { $0.piece.role == .nut }.compactMap { p in depth(p).map { (part: p, depth: $0) } }.min { $0.depth < $1.depth }
        let washers = bought.filter { $0.piece.role == .washer }.compactMap { p in depth(p).map { (part: p, depth: $0) } }
        let underHead = washers.contains { $0.depth < size.washerHeight }
        let nutHeight = info.made.nut == .squareSlot ? size.squareNutHeight : size.nutHeight
        /// Where the head, or the washer under it, lies on the part.
        let seat = flat ? (head.width - size.diameter) / 2 : underHead ? size.washerHeight : 0
        let top = flat ? 0 : -head.height

        // The hole: free along the middle, and as wide as the bolt where the bolt has to slip through.
        let core = try axis.cylinder(0.6 * size.diameter, seat + 0.05, max(tip - 0.02, seat + 0.1), "check.core")
        var blocked = false
        for p in parts {
            let found = try pieces(p.body, core, axis).filter { $0.volume > 0.05 }
            guard let first = found.map(\.lo).min(), let last = found.map(\.hi).max() else { continue }
            blocked = true
            if found.count == 1, last > tip - 0.05, first > seat + size.diameter {
                say(.bottoms, "\(fit.name) is \(mm(tip - first)) mm longer than its hole in \(name(p.id)) is deep.",
                    "Pick a shorter bolt, or make the hole deeper.", [p.id])
            } else {
                say(.blocked, "\(name(p.id)) fills the hole \(fit.name) goes through.", "Move the bolt after the step that fills it, or cut the hole again.", [p.id])
            }
        }
        let grip = blocked ? nil : try grip(axis, size, info, seat: seat, tip: tip, nut: nut != nil, parts)

        // What the bolt and what goes with it run into.
        for p in parts {
            for o in try pieces(p.body, bolt.shape, axis) where o.volume > touching {
                if o.radius > r0 + 0.15 {
                    say(.inTheWay, "\(name(p.id)) is in the way of the head of \(fit.name).", "Move the bolt, or cut room for its head.", [p.id])
                } else if !blocked, grip?.cutsInto != p.id {
                    say(.tightHole, "\(fit.name) doesn't slip through \(name(p.id)): the hole there is too narrow for it, or out of line.",
                        "It needs \(mm(size.clearance)) mm, in line with the bolt.", [p.id])
                }
            }
            for (part, what) in [nut.map { ($0.part, "nut") }].compactMap({ $0 }) + washers.map({ ($0.part, "washer") })
            where try pieces(p.body, part.shape, axis).contains(where: { $0.volume > touching }) {
                say(.inTheWay, "\(name(p.id)) is in the way of the \(what) on \(fit.name).", "Move the bolt, or cut room for the \(what).", [p.id])
            }
        }
        let own = [bolt] + [nut?.part].compactMap { $0 } + washers.map(\.part)
        var met: Set<FeatureID> = []
        for other in bought where !own.contains(where: { $0.shape === other.shape }) {
            guard !met.contains(other.body), try own.contains(where: { mine in try pieces(other.shape, mine.shape, axis).contains { $0.volume > touching } }) else { continue }
            met.insert(other.body)
            let same = name(other.body) == fit.name ? "Another \(fit.name)" : name(other.body)
            say(.inTheWay, "\(same) is in the way of \(fit.name).", "Move them further apart.", [other.body])
        }

        // A straight way in for the bolt and its tool, and for the nut. Only the parts it holds count: any other can be put on afterwards.
        let holds = try parts.filter { p in try !pieces(p.body, axis.cylinder(size.clearance + 1.2, seat, max(tip, seat + 0.1), "check.held"), axis).isEmpty }
        func wayIn(_ width: Double, _ from: Double, _ to: Double, _ what: String, _ tool: String) throws {
            let way = try axis.cylinder(width - 0.4, min(from, to), max(from, to), "check.way")
            for p in holds where !fit.issues.contains(where: { $0.bodies.contains(p.id) && ($0.code == .inTheWay || $0.code == .headLoose || $0.code == .blocked) }) {
                let met = try pieces(p.body, way, axis).filter { $0.volume > touching }
                guard let room = met.map({ from > to ? from - $0.hi : $0.lo - from }).min() else { continue }
                say(.noTool, room < 0.1 ? "\(name(p.id)) closes off \(what)." : "\(name(p.id)) leaves only \(mm(room)) mm over \(what).",
                    "\(tool) can't come in straight. Move the bolt, or make a hole in line with it.", [p.id])
            }
        }
        try wayIn(head.width, top - 0.05, top - 0.05 - toolLength, "the head of \(fit.name)", "The bolt and its key or screwdriver")
        if let nut, info.made.nut != .squareSlot {
            let from = nut.depth + nutHeight / 2 + 0.05
            // It is held with the fingers or a spanner from the side: room to slip it on is enough.
            try wayIn(size.nutWidth, from, from + nutHeight + 5, "the nut on \(fit.name)", "The nut")
        }

        // How the head sits. What it lies on is a thin slice of the parts just under it.
        let wide = (flat ? head.width : underHead ? size.washerDiameter : head.width) / 2
        func filled(_ slice: KBody) throws -> Double { try parts.reduce(0) { try $0 + pieces($1.body, slice, axis).reduce(0) { $0 + $1.volume } } }
        let under = try filled(flat ? axis.cylinder(2 * wide + 1.5, 0.05, seat, "check.seat") : axis.cylinder(2 * wide, seat + 0.02, seat + 0.22, "check.seat"))
        // A quarter of the ring round the hole; for a flat head anything beside its cone.
        let ring = Double.pi * (wide * wide - size.clearance * size.clearance / 4), enough = flat ? 0.5 : 0.25 * 0.2 * ring
        // Its rim may rest on the cone at the bottom of a drilled recess, which is thin right under it and gets thicker further down.
        let onCone = try !flat && under < enough && under > enough / 4 && filled(axis.cylinder(2 * wide, seat + 0.02, seat + 0.72, "check.cone")) >= 0.25 * 0.7 * ring
        if under < enough, !onCone {
            say(.headLoose, "The head of \(fit.name) doesn't rest on anything.", "Put it on a face of the part, or in a hole that is narrower than its head.")
        } else {
            let surface = try surface(axis, radius: max(head.across(info.made.head) / 2, underHead ? size.washerDiameter / 2 : 0) + 1.2, seat: seat, top: top, parts)
            fit.stands = (surface ?? seat) - top
            let meant = flat || info.made.sunk || (surface.map { $0 < seat - 0.3 } ?? false)
            if let stands = fit.stands, meant, stands > 0.1 {
                say(.standsOut, "The head of \(fit.name) stands \(mm(max(stands, 0.1))) mm out of the surface instead of sinking in.",
                    flat ? "Give the hole a wider countersink, or pick another head." : "Make the recess deeper, or pick a lower head.")
            }
        }

        // Long enough for what holds it.
        if info.made.nut != nil, nut == nil {
            say(.noNut, "There is no nut on \(fit.name), though it is made for one.", "Copy or move the nut together with the bolt.")
        } else if let nut {
            let far = nut.depth + nutHeight / 2
            if tip < far - 0.02 {
                say(.short, "\(fit.name) is \(mm(max(far - tip, 0.1))) mm too short to go all the way through its nut.", "Pick a longer bolt, or sink the head.", [nut.part.body])
            }
        } else if let grip {
            let into = min(tip, grip.end) - grip.entry
            func shortfall(_ least: Double, _ what: String) {
                guard into < least - 0.02 else { return }
                say(.short, into > 0.05 ? "\(fit.name) goes only \(mm(into)) mm into \(what), too little to hold: it needs \(mm(least)) mm."
                    : "\(fit.name) is too short to reach \(what).", "Pick a longer bolt.", [grip.body])
            }
            switch grip.hold {
            case .plastic: shortfall(size.diameter, name(grip.body))
            case .insert: shortfall(0.6 * (size.insert?.length ?? 0), "the insert in \(name(grip.body))")
            case .passes where tip < grip.end - 0.02:
                say(.short, "\(fit.name) ends inside \(name(grip.body)), so no nut can go on it.", "Pick a longer bolt, or let it cut into the plastic.", [grip.body])
            case .passes: break
            }
        }
    }

    /// The bolt's axis, read off its body, wherever that was moved, turned or mirrored to.
    fileprivate static func axis(of body: KBody, _ size: BoltSize, length: Double) -> BoltBuilder.Axis? {
        let r = size.diameter / 2
        for face in body.faceNames {
            guard let c = try? body.faceCylinder(face), !c.isHole, abs(c.radius - r) < 0.001, let mesh = try? body.tessellate() else { continue }
            var n = simd_normalize(c.direction), side = 0.0, far = -Double.infinity
            let points = stride(from: 0, to: mesh.positions.count - 2, by: 3).map {
                SIMD3(Double(mesh.positions[$0]), Double(mesh.positions[$0 + 1]), Double(mesh.positions[$0 + 2])) - c.start
            }
            for p in points {
                let along = simd_dot(p, n)
                if simd_length(p - n * along) > r + 0.2 { side += along - c.length / 2 }
            }
            guard side != 0 else { return nil }
            if side < 0 { n = -n }  // towards the head
            for p in points { far = max(far, -simd_dot(p, n)) }
            return BoltBuilder.Axis(o: c.start - n * (far - length), n: n, x: MoldBuilder.perpendicular(to: n))
        }
        return nil
    }

    private struct Piece {
        var volume: Double
        var lo: Double, hi: Double
        /// How far it reaches from the axis.
        var radius: Double
    }

    /// What two bodies share, piece by piece.
    private static func pieces(_ a: KBody, _ b: KBody, _ axis: BoltBuilder.Axis) throws -> [Piece] {
        guard let x = a.bounds, let y = b.bounds, (0..<3).allSatisfy({ x.min[$0] < y.max[$0] && y.min[$0] < x.max[$0] }) else { return [] }
        let common = try a.boolean(b, SK_COMMON)
        guard !common.isEmpty else { return [] }
        return try ((try? common.splitIntoParts(featureID: "check")) ?? [common]).map { piece in
            var out = Piece(volume: abs(piece.volume), lo: .infinity, hi: -.infinity, radius: 0)
            let mesh = try piece.tessellate()
            for i in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
                let p = SIMD3(Double(mesh.positions[i]), Double(mesh.positions[i + 1]), Double(mesh.positions[i + 2])) - axis.o, d = -simd_dot(p, axis.n)
                out.lo = min(out.lo, d); out.hi = max(out.hi, d)
                out.radius = max(out.radius, simd_length(p + axis.n * d))
            }
            return out
        }
    }

    /// What holds a bolt without a nut: the last part it goes into, from `entry` to `end`.
    private struct Grip {
        var hold: BoltHold
        var body: FeatureID
        var entry: Double, end: Double
        /// The part it cuts its thread in, where it is as wide as the hole on purpose.
        var cutsInto: FeatureID? { hold == .plastic ? body : nil }
    }

    private static func grip(_ axis: BoltBuilder.Axis, _ size: BoltSize, _ info: BoltInfo, seat: Double, tip: Double, nut: Bool, _ parts: [BodyResult]) throws -> Grip? {
        guard !nut, info.made.nut == nil else { return nil }
        // Wide enough to see round an insert's hole.
        let around = max(size.clearance, size.insert?.diameter ?? 0) / 2 + 0.6
        /// A hole that was there says itself what it is for: how wide it is where the bolt goes in.
        func hold(in span: BoltBuilder.Span) -> BoltHold {
            let entry = max(span.lo, seat)
            let hole = 2 * (span.points.filter { $0.depth > entry - 0.1 && $0.depth < entry + size.diameter }.map(\.radius).min() ?? size.clearance / 2)
            // A hole of the Bolt Fit Test is up to 0.2 mm off the standard one, and the bolt need not know of it.
            let forInsert = size.insert.map { abs($0.diameter - hole) < 0.25 && abs($0.diameter - hole) < abs(size.clearance - hole) } ?? false
            return hole < size.diameter - 0.05 ? .plastic : forInsert ? .insert : .passes
        }
        var last: BoltBuilder.Span?, end = seat
        for s in try BoltBuilder.spans(axis, radius: around, parts) where s.hi > seat + 0.05 {
            guard s.lo <= end + BoltBuilder.stackGap || s.lo < tip else { break }
            // What stands beyond the tip has no part in it, where the bolt is held before that already.
            if s.lo >= tip - 0.01, let last, hold(in: last) != .passes { break }
            if s.hi > end || last == nil { last = s }
            end = max(end, s.hi)
        }
        guard let last else { return nil }
        let entry = max(last.lo, seat)
        return Grip(hold: info.made.inHole ? hold(in: last) : info.made.hold, body: last.body, entry: entry, end: last.hi)
    }

    /// The surface round the head: how deep the parts' top is on a ring just outside it, in the middle of what is found all round. Nil when
    /// there is nothing there.
    private static func surface(_ axis: BoltBuilder.Axis, radius: Double, seat: Double, top: Double, _ parts: [BodyResult]) throws -> Double? {
        // From beyond everything there is: a screw may sit deep in the part.
        let highest = parts.compactMap(\.body.bounds).flatMap { b in
            (0..<8).map { k in
                -simd_dot(SIMD3(k & 1 == 0 ? b.min.x : b.max.x, k & 2 == 0 ? b.min.y : b.max.y, k & 4 == 0 ? b.min.z : b.max.z) - axis.o, axis.n)
            }
        }.min() ?? top
        let below = seat + 0.2, probe = try axis.cylinder(2 * radius + 0.8, min(highest, top) - 1, below, "check.surface")
        guard let pb = probe.bounds else { return nil }
        let y = simd_cross(axis.n, axis.x)
        // Off the round numbers, so no line runs along an edge.
        let spots = (0..<16).map { k in let a = (Double(k) + 0.37) * .pi / 8; return SIMD2(radius * cos(a), radius * sin(a)) }
        // Where there is solid at each spot, as stretches of depth.
        var solid = [[(lo: Double, hi: Double)]](repeating: [], count: spots.count)
        for part in parts {
            guard let b = part.body.bounds, (0..<3).allSatisfy({ b.min[$0] < pb.max[$0] && pb.min[$0] < b.max[$0] }) else { continue }
            let common = try part.body.boolean(probe, SK_COMMON)
            guard !common.isEmpty else { continue }
            let mesh = try common.tessellate()
            func corner(_ i: Int) -> SIMD3<Double> {
                let k = 3 * Int(mesh.indices[i])
                let p = SIMD3(Double(mesh.positions[k]), Double(mesh.positions[k + 1]), Double(mesh.positions[k + 2])) - axis.o
                return SIMD3(simd_dot(p, axis.x), simd_dot(p, y), -simd_dot(p, axis.n))
            }
            var hits = [[Double]](repeating: [], count: spots.count)
            for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                let a = corner(t), u = corner(t + 1) - a, v = corner(t + 2) - a, det = u.x * v.y - u.y * v.x
                guard abs(det) > 1e-9 else { continue }
                for (i, s) in spots.enumerated() {
                    let q = s - SIMD2(a.x, a.y), f = (q.x * v.y - q.y * v.x) / det, g = (u.x * q.y - u.y * q.x) / det
                    if f >= 0, g >= 0, f + g <= 1 { hits[i].append(a.z + f * u.z + g * v.z) }
                }
            }
            for i in spots.indices {
                let up = hits[i].sorted(by: >)
                for k in stride(from: 0, to: up.count - 1, by: 2) { solid[i].append((up[k + 1], up[k])) }
            }
        }
        // The solid that comes up from below the seat, not a roof over it, and on through the pieces that lie on it: the recess for a head
        // may go through several.
        let found = solid.compactMap { stretches -> Double? in
            guard var level = stretches.filter({ $0.hi > below - 0.05 }).map(\.lo).min() else { return nil }
            for s in stretches.sorted(by: { $0.hi > $1.hi }) where s.lo < level && s.hi >= level - 0.05 { level = s.lo }
            return level
        }.sorted()
        // The deeper of the two in the middle: a wall beside the head is not the surface it stands on.
        return found.count >= 4 ? found[found.count / 2] : nil
    }
}
