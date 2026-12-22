// The track check (Test ▸ Motion): a round pin pushed through a groove and let back, as in a push-push latch or a cam. The pin
// is driven one way (`u`) and free to slide sideways (`v`); a sloped wall steers it, a wall too square to the push stops it.
// Says where every press and release ends, and where the pin jams and why. Flat, in the groove's own plane.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

/// A groove's walls in its plane: `u` along the way the pin is pressed, `v` across.
struct TrackGroove: Sendable, Equatable {
    struct Wall: Sendable, Equatable { var a: SIMD2<Double>, b: SIMD2<Double> }
    var walls: [Wall]
    /// The plane: a point of it and its two directions, to put a spot back into the part.
    var origin = SIMD3<Double>.zero, along = SIMD3<Double>(1, 0, 0), across = SIMD3<Double>(0, 1, 0)

    func point(_ p: SIMD2<Double>) -> SIMD3<Double> { origin + p.x * along + p.y * across }

    /// From outlines given as corners (the groove's edge, and any island in it).
    init(outlines: [[SIMD2<Double>]]) {
        walls = outlines.flatMap { line in line.indices.map { Wall(a: line[$0], b: line[($0 + 1) % line.count]) } }
    }

    /// The outline of some flat triangles (a face, or a sketch's profile), islands and all: the sides only one triangle has.
    init?(_ mesh: Mesh, triangles: [Int], normal: SIMD3<Double>, direction: SIMD3<Double>) {
        let flat = direction - simd_dot(direction, normal) * normal
        guard simd_length(flat) > 0.5 else { return nil }  // pressed into the plane, not along it
        along = simd_normalize(flat)
        across = simd_normalize(simd_cross(normal, along))
        func p(_ i: UInt32) -> SIMD3<Double> {
            SIMD3(Double(mesh.positions[Int(i) * 3]), Double(mesh.positions[Int(i) * 3 + 1]), Double(mesh.positions[Int(i) * 3 + 2]))
        }
        guard let first = triangles.first else { return nil }
        origin = p(mesh.indices[first * 3])
        // Corners by place, not by number: the mesh may list one spot more than once.
        struct Side: Hashable { var a: SIMD3<Int64>, b: SIMD3<Int64> }
        func key(_ q: SIMD3<Double>) -> SIMD3<Int64> { SIMD3<Int64>((q * 1e4).rounded(.toNearestOrAwayFromZero)) }
        var count: [Side: (times: Int, a: SIMD3<Double>, b: SIMD3<Double>)] = [:]
        for t in triangles {
            let c = (0..<3).map { p(mesh.indices[t * 3 + $0]) }
            for k in 0..<3 {
                let (a, b) = (c[k], c[(k + 1) % 3]), (ka, kb) = (key(a), key(b))
                if ka == kb { continue }
                let forward = (ka.x, ka.y, ka.z) < (kb.x, kb.y, kb.z)
                count[forward ? Side(a: ka, b: kb) : Side(a: kb, b: ka), default: (0, a, b)].times += 1
            }
        }
        walls = []
        for side in count.values where side.times == 1 {
            let (a, b) = (side.a - origin, side.b - origin)
            walls.append(Wall(a: SIMD2(simd_dot(a, along), simd_dot(a, across)), b: SIMD2(simd_dot(b, along), simd_dot(b, across))))
        }
        guard walls.count >= 3 else { return nil }
        // The same groove gives the same answer every time, whatever order the sides came out in.
        walls.sort { ($0.a.x, $0.a.y, $0.b.x, $0.b.y) < ($1.a.x, $1.a.y, $1.b.x, $1.b.y) }
    }
}

struct TrackOutcome: Sendable, Equatable {
    enum End: Sendable, Equatable {
        /// A press that went as far as the travel lets it.
        case travelEnd
        /// A release caught on the way back: the latch holds here.
        case locks
        /// A release that came all the way back.
        case released
        /// A press that met the far end of the groove before the travel was done.
        case grooveEnd
        /// Stuck where it should have gone on, and why.
        case jam(Reason)
    }
    enum Reason: Sendable, Equatable {
        /// The wall stands this many degrees off the way the pin moves (90: square across it).
        case tooSteep(degrees: Double)
        /// Two walls closer together than the pin is thick.
        case tooNarrow
    }
    struct Stroke: Sendable, Equatable {
        /// 1 for the first press and the first release, 2 for the second…
        var number: Int
        var press: Bool
        /// How far from the start it ended, mm.
        var at: Double
        var end: End
        /// Where that is on the part.
        var point: SIMD3<Double>
    }
    var strokes: [Stroke]
    /// The steepest wall the pin did slide along, degrees off the way it moves.
    var steepest: Double
    var travel: Double

    var jammed: Bool { strokes.contains { if case .jam = $0.end { true } else { false } } }
    var locks: Bool { strokes.contains { $0.end == .locks } }
}

enum TrackCheck {
    /// A pin slides off a wall up to this many degrees off its way: steeper, friction holds it. Plastic and steel on printed
    /// plastic rub at about 0.3, which holds from some 73°; 63° keeps a margin for layer lines.
    static let stopsAt = 63.0
    /// From here on a wall is passed, but said: a rough print may stick.
    static let riskyFrom = 50.0

    enum Failure: Error, Equatable { case doesNotFit, badNumbers }

    /// The nearest wall to `p`: how far, and the way from it to `p`.
    private static func nearest(_ p: SIMD2<Double>, _ walls: [TrackGroove.Wall]) -> (distance: Double, normal: SIMD2<Double>) {
        var best = (Double.infinity, SIMD2<Double>.zero)
        for w in walls {
            let d = w.b - w.a, l = simd_length_squared(d)
            let t = l > 0 ? min(max(simd_dot(p - w.a, d) / l, 0), 1) : 0
            let away = p - (w.a + t * d), distance = simd_length(away)
            if distance < best.0 { best = (distance, distance > 1e-9 ? away / distance : .zero) }
        }
        return best
    }

    private static func inside(_ p: SIMD2<Double>, _ walls: [TrackGroove.Wall]) -> Bool {
        var odd = false
        for w in walls where (w.a.y > p.y) != (w.b.y > p.y) {
            if p.x < (w.b.x - w.a.x) * (p.y - w.a.y) / (w.b.y - w.a.y) + w.a.x { odd.toggle() }
        }
        return odd
    }

    /// Presses the pin `travel` mm into the groove and lets it back, `cycles` times, from as far back as it fits.
    static func run(_ groove: TrackGroove, pinDiameter: Double, travel: Double, cycles: Int, stopsAt: Double = stopsAt) throws -> TrackOutcome {
        guard pinDiameter > 0.01, travel > 0.01, travel < 10_000, (1...50).contains(cycles), (5...85).contains(stopsAt),
              groove.walls.count >= 3 else { throw Failure.badNumbers }
        let walls = groove.walls, r = pinDiameter / 2
        // The start: the furthest back the pin's middle fits, in the middle of the room it has there.
        let us = walls.flatMap { [$0.a.x, $0.b.x] }, vs = walls.flatMap { [$0.a.y, $0.b.y] }
        let (u0, u1, v0, v1) = (us.min()!, us.max()!, vs.min()!, vs.max()!)
        let fine = max(min(r / 20, 0.05), max(u1 - u0, v1 - v0) / 4000)
        var start: SIMD2<Double>?
        var u = u0 + r
        while u <= u1, start == nil {
            var room: (from: Double, to: Double)?, v = v0
            while v <= v1 {
                let p = SIMD2(u, v)
                if inside(p, walls), nearest(p, walls).distance >= r - 1e-6 { room = (room?.from ?? v, v) } else if room != nil { break }
                v += fine
            }
            if let room { start = SIMD2(u, (room.from + room.to) / 2) }
            u += fine
        }
        guard let start else { throw Failure.doesNotFit }

        var steepest = 0.0
        /// Moves the pin `du` along; nil when done, or what stops it (`p` stays put).
        func step(_ p: inout SIMD2<Double>, _ du: Double) -> TrackOutcome.Reason? {
            var q = SIMD2(p.x + du, p.y), sideways: Double?, steep = 0.0
            for _ in 0..<200 {
                let (d, n) = nearest(q, walls)
                if d >= r - 1e-6 {
                    // A shove sideways far beyond the step is a jump over something, not a slide.
                    guard abs(q.y - p.y) <= max(20 * abs(du), 0.05) else { return .tooNarrow }
                    p = q
                    steepest = max(steepest, steep)
                    return nil
                }
                // Only a wall ahead steers it: how far that wall is turned from the way it moves.
                let angle = asin(min(abs(n.x), 1)) * 180 / .pi
                if n.x * du < 0 {
                    if angle > stopsAt { return .tooSteep(degrees: angle) }
                    steep = max(steep, angle)
                }
                guard abs(n.y) > 1e-6 else { return .tooSteep(degrees: 90) }
                // Pushed one way by this wall and the other way by the last: there is no room between them.
                if let sideways, sideways * n.y < 0 { return .tooNarrow }
                sideways = n.y
                q.y += (r - d) / n.y * 1.01
            }
            return .tooNarrow
        }

        let du = min(0.002, travel / 200), near = max(0.1, 10 * du)
        var p = start, strokes: [TrackOutcome.Stroke] = [], lock: Double?
        for cycle in 1...cycles {
            for press in [true, false] {
                var stopped: TrackOutcome.Reason?
                while stopped == nil {
                    let next = p.x - start.x + (press ? du : -du)
                    if press ? next > travel + 1e-9 : next < -1e-9 { break }
                    stopped = step(&p, press ? du : -du)
                }
                let at = p.x - start.x
                let end: TrackOutcome.End
                if press {
                    // Where it is tells, not the wall's angle: a round end steers the pin until, close before the end, it is too steep.
                    if case .tooSteep? = stopped, p.x + r >= u1 - max(near, 0.055 * (v1 - v0)), travel - at > near {
                        end = .grooveEnd
                    } else {
                        end = travel - at <= near ? .travelEnd : .jam(stopped ?? .tooNarrow)
                    }
                } else if at <= near {
                    end = .released
                } else if case .tooSteep(let degrees)? = stopped, degrees < 80 {
                    end = .jam(.tooSteep(degrees: degrees))  // hung on a slope that was meant to lead it on, not in a notch
                } else if lock == nil || abs(lock! - at) <= near {
                    end = .locks  // in a notch: across its way, or between two walls
                    lock = at
                } else {
                    end = .jam(stopped ?? .tooNarrow)
                }
                strokes.append(.init(number: cycle, press: press, at: max(0, at), end: end, point: groove.point(p)))
            }
        }
        return TrackOutcome(strokes: strokes, steepest: steepest, travel: travel)
    }

    /// A latch: it catches at one press and lets go at a later one, without jamming.
    static func works(_ o: TrackOutcome) -> Bool {
        guard !o.jammed, let lock = o.strokes.firstIndex(where: { $0.end == .locks }) else { return false }
        return o.strokes[lock...].contains { $0.end == .released }
    }

    /// How far off a groove prints (mm across it), and how much of a press may go missing.
    static let printsOff = 0.15, pressShort = 0.2

    /// For a latch that works as drawn: whether it still does printed a little tighter or looser, or not pressed quite home;
    /// what goes wrong when it doesn't.
    static func onlyJust(_ g: TrackGroove, _ o: TrackOutcome, pinDiameter: Double, travel: Double, cycles: Int,
                         stopsAt: Double = stopsAt) -> String? {
        guard works(o) else { return nil }
        let off = MotionCheck.number(printsOff)
        for (pin, way, what) in [(pinDiameter + printsOff, travel, "with the groove \(off) mm tighter, as prints often come out"),
                                 (pinDiameter - printsOff, travel, "with the groove \(off) mm wider, as prints may come out"),
                                 (pinDiameter, travel - pressShort, "pressed \(MotionCheck.number(pressShort)) mm less far")] {
            guard pin > 0.05, way > 0.05 else { continue }
            guard let other = try? run(g, pinDiameter: pin, travel: way, cycles: max(cycles, 3), stopsAt: stopsAt) else {
                return "But only just: \(what), the pin no longer fits."
            }
            if !works(other) {
                let why = verdict(other)
                return "But only just: \(what), it fails. \(why)."
            }
        }
        return nil
    }

    // MARK: in words

    static func mm(_ x: Double) -> String { "\(MotionCheck.number(x)) mm" }

    static func why(_ r: TrackOutcome.Reason) -> String {
        switch r {
        case .tooSteep(let d) where d >= 80: "it runs straight into a wall"
        case .tooSteep(let d): "the wall there is too steep (\(Int(d.rounded()))° off the way the pin moves; it slides up to about \(Int(stopsAt))°)"
        case .tooNarrow: "the gap there is narrower than the pin"
        }
    }

    static func line(_ s: TrackOutcome.Stroke) -> String {
        let name = "\(s.press ? "Press" : "Release") \(s.number)"
        return switch s.end {
        case .travelEnd: "\(name) goes all the way, to \(mm(s.at))"
        case .locks: "\(name) locks at \(mm(s.at))"
        case .released: "\(name) comes back to 0 mm"
        case .grooveEnd: "\(name) reaches the end of the groove at \(mm(s.at))"
        case .jam(let r): "\(name) jams at \(mm(s.at)): \(why(r))"
        }
    }

    /// The one line that matters: "Works as a latch: press 1 locks at 10.9 mm, press 2 lets go".
    static func verdict(_ o: TrackOutcome) -> String {
        if let jam = o.strokes.first(where: { if case .jam = $0.end { true } else { false } }) { return line(jam) }
        let releases = o.strokes.filter { !$0.press }
        // The groove shorter than the press: the pin takes the push there, and may snap.
        let short = o.strokes.first { $0.end == .grooveEnd }.map {
            "The pin reaches the end of the groove at \(mm($0.at)), before the press of \(mm(o.travel)) is done. "
        } ?? ""
        guard let lock = releases.first(where: { $0.end == .locks }) else {
            return short + "It never catches: every release comes all the way back"
        }
        if let free = releases.first(where: { $0.end == .released && $0.number > lock.number }) {
            return short + "Works as a latch: press \(lock.number) locks at \(mm(lock.at)), press \(free.number) lets go"
        }
        if lock.number == releases.count {
            return short + "Press \(lock.number) locks at \(mm(lock.at)). Whether it lets go again needs at least \(lock.number + 1) presses"
        }
        return short + "Locks at \(mm(lock.at)) but never lets go, not in \(releases.count) presses"
    }

    /// Said when the pin got over a wall that a rough print may hold it on.
    static func riskyLine(_ o: TrackOutcome) -> String? {
        guard !o.jammed, o.steepest > riskyFrom else { return nil }
        return "The steepest wall it slides along is \(Int(o.steepest.rounded()))° off its way: over \(Int(riskyFrom))° a rough print may stick."
    }
}
