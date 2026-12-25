// An outline of thousands of points as a handful of lines and curves that a person can edit: straight where the object is straight, a sharp
// corner where it has one, and smooth curves between, close to the points all along (`error` says how close; it is largest at corners made sharp).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct OutlineCurves: Sendable, Equatable {
    public enum Piece: Sendable, Equatable {
        case line(SIMD2<Double>, SIMD2<Double>)
        /// The four points of a cubic Bézier.
        case curve([SIMD2<Double>])
        case circle(center: SIMD2<Double>, radius: Double)

        var start: SIMD2<Double> {
            switch self {
            case .line(let a, _): return a
            case .curve(let p): return p[0]
            case .circle(let c, let r): return c + SIMD2(r, 0)
            }
        }

        /// Points along it, the last one left out.
        func points(_ steps: Int) -> [SIMD2<Double>] {
            switch self {
            case .line(let a, _): return [a]
            case .curve(let p): return (0..<steps).map { Bezier.point(p, Double($0) / Double(steps)) }
            case .circle(let c, let r): return (0..<72).map { c + r * SIMD2(cos(Double($0) * .pi / 36), sin(Double($0) * .pi / 36)) }
            }
        }
    }

    /// One closed run for each outline, each piece starting where the one before it ends.
    public var runs: [[Piece]]
    /// The furthest any point of the outlines is from the curves, mm.
    public var error: Double

    public var count: Int { runs.reduce(0) { $0 + $1.count } }

    /// How far the curves may stray from the outline, mm: a quarter of what a photo is off by anyway, and enough to pass over its unevenness.
    public static let tolerance = 0.25

    /// The curves for these outlines. They never cross themselves or each other: where they would, they are drawn closer to the points.
    public init(_ loops: [PhotoOutline.Loop], tolerance: Double = tolerance) {
        let points = loops.map { Self.even($0.points) }.filter { $0.count >= 12 }
        for (k, allowed) in [tolerance, tolerance / 2, tolerance / 4].enumerated() {
            let made = points.map { Self.fit($0, tolerance: allowed, plain: k == 2) }
            guard Self.isClean(made) else { continue }
            self.init(runs: made, points: points)
            return
        }
        // The points themselves, thinned: those come from a map, where nothing crosses.
        self.init(runs: points.map { Self.polygon($0, tolerance: 0.05) }, points: points)
    }

    private init(runs: [[Piece]], points: [[SIMD2<Double>]]) {
        self.runs = runs
        error = zip(runs, points).map { run, p in
            let line = run.flatMap { $0.points(24) }
            return stride(from: 0, to: p.count, by: 3).map { Self.distance(p[$0], line) }.max() ?? 0
        }.max() ?? 0
    }

    /// The size across and up, mm.
    public var bounds: (lo: SIMD2<Double>, hi: SIMD2<Double>)? {
        let all = runs.flatMap { $0.flatMap { $0.points(48) } }
        guard let first = all.first else { return nil }
        return all.reduce((first, first)) { b, p in (SIMD2(min(b.0.x, p.x), min(b.0.y, p.y)), SIMD2(max(b.1.x, p.x), max(b.1.y, p.y))) }
    }

    /// The runs as polylines, for drawing them.
    public func polylines() -> [[SIMD2<Double>]] { runs.map { $0.flatMap { $0.points(24) } } }

    /// The curves as a sketch, up as in the photo, with their middle on the origin.
    public func sketch() -> SVGImport.Result {
        var sketch = Sketch()
        guard let b = bounds else { return SVGImport.Result(sketch: sketch, width: 0, height: 0, curveCount: 0, skipped: []) }
        let mid = (b.lo + b.hi) / 2
        var used: Set<EntityID> = ["origin"]
        func fresh() -> EntityID {
            var id = IDs.make()
            while !used.insert(id).inserted { id = IDs.make() }
            return id
        }
        // The photo's y runs down, a sketch's up.
        func point(_ p: SIMD2<Double>) -> EntityID { sketch.addPoint(p.x - mid.x, mid.y - p.y, id: fresh()) }
        for run in runs {
            if case .circle(let c, let r)? = run.first {
                sketch.addCircle(center: point(c), radius: r, id: fresh())
                continue
            }
            let joints = run.map { point($0.start) }
            for (k, piece) in run.enumerated() {
                let from = joints[k], to = joints[(k + 1) % run.count]
                switch piece {
                case .line: sketch.addLine(from, to, id: fresh())
                case .curve(let p): sketch.addBezier(start: from, control1: point(p[1]), control2: point(p[2]), end: to, id: fresh())
                case .circle: break
                }
            }
        }
        return SVGImport.Result(sketch: sketch, width: b.hi.x - b.lo.x, height: b.hi.y - b.lo.y, curveCount: sketch.curves.count, skipped: [])
    }

    // MARK: preparing the points

    /// About this far apart, mm.
    private static let spacing = 0.25

    /// The outline with its points evenly spaced and the photo's grain smoothed away.
    private static func even(_ p: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let n = p.count
        guard n > 2 else { return [] }
        var along = [0.0]
        for i in 0..<n { along.append(along[i] + vlen(p[(i + 1) % n] - p[i])) }
        let count = Int((along[n] / spacing).rounded())
        guard count >= 12 else { return [] }
        var out: [SIMD2<Double>] = []
        var i = 0
        for k in 0..<count {
            let s = along[n] * Double(k) / Double(count)
            while i < n - 1, along[i + 1] < s { i += 1 }
            let gap = along[i + 1] - along[i]
            out.append(p[i] + (p[(i + 1) % n] - p[i]) * (gap > 0 ? (s - along[i]) / gap : 0))
        }
        let weights = (-4...4).map { exp(-Double($0 * $0) / 4) }, sum = weights.reduce(0, +)
        return out.indices.map { i in
            var q = SIMD2<Double>.zero
            for d in -4...4 { q += out[(i + d + count) % count] * weights[d + 4] }
            return q / sum
        }
    }

    // MARK: fitting

    private static func unit(_ v: SIMD2<Double>) -> SIMD2<Double> { let l = vlen(v); return l > 1e-12 ? v / l : SIMD2(1, 0) }

    /// How sharply the outline has to turn within a millimetre or so to be a corner: 40°.
    private static let cornerTurn = 40 * Double.pi / 180

    /// A stretch of the outline between two joints, as positions in it (`to` may run past the end, round again).
    private struct Span { var from: Int; var to: Int; var length: Int { to - from } }

    /// One closed outline. `plain`: without looking for straight stretches, which can only bring the curves further from the points.
    private static func fit(_ p: [SIMD2<Double>], tolerance: Double, plain: Bool) -> [Piece] {
        let n = p.count
        func at(_ i: Int) -> SIMD2<Double> { p[((i % n) + n) % n] }
        if let c = circle(p, tolerance: tolerance * 0.8) { return [c] }

        // The corners: where the turn between the stretch before and the one after is sharp, and sharpest near there.
        let arm = 5
        let turns = (0..<n).map { i -> Double in
            let a = at(i) - at(i - arm), b = at(i + arm) - at(i)
            return abs(atan2(vcross(a, b), vdot(a, b)))
        }
        let corners = (0..<n).filter { i in
            turns[i] > cornerTurn && (1...7).allSatisfy { d in turns[(i + d) % n] <= turns[i] && turns[(i + n - d) % n] < turns[i] }
        }

        // Straight stretches in each piece between corners. An outline without corners is opened at its first one, or anywhere.
        var spans: [Span] = corners.indices.map { k in
            Span(from: corners[k], to: k + 1 < corners.count ? corners[k + 1] : corners[0] + n)
        }
        let open = spans.isEmpty
        if open { spans = [Span(from: 0, to: n)] }
        var straight: [Span] = []
        if !plain {
            if open, let first = longestLine(Span(from: 0, to: 2 * n), at, tolerance, most: n - 1) {
                // Everything else lies between its end and its start, once round.
                straight = [first]
                spans = [Span(from: first.to, to: first.from + n)]
            }
            for span in spans { straight += lines(in: span, at, tolerance) }
        }
        let isCorner = Set(corners)

        // The line through each of them, along its middle part: its ends may already lean into the bend.
        struct Line { var span: Span; var through: SIMD2<Double>; var along: SIMD2<Double> }
        var made: [Line] = straight.map { s in
            var s = s
            let trim = min(4, s.length / 8)
            if !isCorner.contains(s.from % n) { s.from += trim }
            if !isCorner.contains(s.to % n) { s.to -= trim }
            let inner = Span(from: s.from + min(3, s.length / 6), to: s.to - min(3, s.length / 6))
            let l = regression((inner.from...inner.to).map(at))
            return Line(span: s, through: l.through, along: vdot(l.along, at(s.to) - at(s.from)) < 0 ? -l.along : l.along)
        }
        made.sort { $0.span.from % n < $1.span.from % n }
        func foot(_ l: Line, _ q: SIMD2<Double>) -> SIMD2<Double> { l.through + l.along * vdot(q - l.through, l.along) }

        guard !made.isEmpty else {
            // Curves only: from corner to corner, or once round with a smooth joint.
            var out: [Piece] = []
            if corners.isEmpty {
                let t = unit(at(2) - at(-2))
                out = curves((0...n).map(at), t, t, tolerance)
            } else {
                for s in spans { out += between(s, at, nil, nil, tolerance) }
            }
            return out
        }

        // Round the outline from line to line. Two lines with next to nothing between them meet in a point; else curves join them.
        var ends = made.map { (foot($0, at($0.span.from)), foot($0, at($0.span.to))) }
        var joined = [Bool](repeating: false, count: made.count)
        for k in made.indices {
            let next = (k + 1) % made.count
            guard made.count > 1 else { break }
            let a = made[k], b = made[next]
            var to = b.span.from
            while to < a.span.to { to += n }
            let turn = vcross(a.along, b.along)
            if abs(turn) > 0.17, to - a.span.to < 24 {
                let meet = a.through + a.along * (vcross(b.through - a.through, b.along) / turn)
                // A rounding this small is lost in the photo's own error, and a sharp corner is a point instead of a curve.
                if (a.span.to...to).map({ vlen(at($0) - meet) }).min()! <= max(tolerance * 1.4, 0.1),
                   (a.span.to...to).allSatisfy({ i in min(abs(vcross(at(i) - a.through, a.along)), abs(vcross(at(i) - b.through, b.along))) < tolerance * 1.6 }) {
                    ends[k].1 = meet; ends[next].0 = meet
                    joined[k] = true
                    continue
                }
            }
            if to - a.span.to <= 2 {  // no room for a curve
                let meet = at(a.span.to)
                ends[k].1 = meet; ends[next].0 = meet
                joined[k] = true
            }
        }
        var out: [Piece] = []
        for k in made.indices {
            out.append(.line(ends[k].0, ends[k].1))
            guard !joined[k] else { continue }
            let next = (k + 1) % made.count
            var to = made[next].span.from
            while to <= made[k].span.to { to += n }
            // The corners in between split it.
            let inner = corners.flatMap { [$0, $0 + n, $0 + 2 * n] }.filter { $0 > made[k].span.to + 2 && $0 < to - 2 }.sorted()
            let stops = [made[k].span.to] + inner + [to]
            for j in 0..<(stops.count - 1) {
                let first = j == 0, last = j == stops.count - 2
                out += between(Span(from: stops[j], to: stops[j + 1]), at,
                               first ? (ends[k].1, isCorner.contains(made[k].span.to % n) ? nil : made[k].along) : nil,
                               last ? (ends[next].0, isCorner.contains(made[next].span.from % n) ? nil : made[next].along) : nil, tolerance)
            }
        }
        return out
    }

    /// Curves along a stretch. `start` and `end`: where the line there ends, and its direction where the curve carries it on smoothly.
    private static func between(_ s: Span, _ at: (Int) -> SIMD2<Double>, _ start: (SIMD2<Double>, SIMD2<Double>?)?,
                                _ end: (SIMD2<Double>, SIMD2<Double>?)?, _ tolerance: Double) -> [Piece] {
        var q = (s.from...s.to).map(at)
        if let start { q[0] = start.0 }
        if let end { q[q.count - 1] = end.0 }
        // At a corner the photo's edge is rounded off a little: the direction is taken from a bit further on.
        let k = min(5, q.count - 1), skip = q.count > 8 ? 1 : 0
        let t0 = start?.1 ?? unit(q[k] - q[skip == 1 && start == nil ? 1 : 0])
        let t1 = end?.1 ?? unit(q[q.count - 1 - (skip == 1 && end == nil ? 1 : 0)] - q[q.count - 1 - k])
        return curves(q, t0, t1, tolerance)
    }

    /// Smooth curves through points (Schneider's method): one curve if it stays near enough, else two that meet where it strays most.
    private static func curves(_ q: [SIMD2<Double>], _ t0: SIMD2<Double>, _ t1: SIMD2<Double>, _ tolerance: Double) -> [Piece] {
        guard vlen(q[0] - q[q.count - 1]) > 1e-6 || q.count > 4 else { return [] }
        if q.count < 4 { return [.line(q[0], q[q.count - 1])] }
        let (curve, worst, where_) = cubic(q, t0, t1)
        if worst <= tolerance || q.count < 8 { return [.curve(curve)] }
        let i = min(max(where_, 3), q.count - 4)
        let a = max(0, i - 4), b = min(q.count - 1, i + 4)
        let t = unit(q[b] - q[a])
        return curves(Array(q[0...i]), t0, t, tolerance) + curves(Array(q[i...]), t, t1, tolerance)
    }

    /// The cubic that leaves along `t0` and arrives along `t1`, its handles as long as fits the points best; how far it strays, and where.
    private static func cubic(_ q: [SIMD2<Double>], _ t0: SIMD2<Double>, _ t1: SIMD2<Double>) -> ([SIMD2<Double>], Double, Int) {
        let n = q.count, a = q[0], b = q[n - 1]
        var u = [0.0]
        for i in 1..<n { u.append(u[i - 1] + vlen(q[i] - q[i - 1])) }
        let total = u[n - 1]
        u = u.map { $0 / total }
        var best = [a, a + t0 * total / 3, b - t1 * total / 3, b], worst = Double.infinity, spot = n / 2
        for _ in 0..<5 {
            var a11 = 0.0, a12 = 0.0, a22 = 0.0, c1 = 0.0, c2 = 0.0
            for i in 1..<(n - 1) {
                let s = u[i], w = 1 - s
                let b0 = w * w * w, b1 = 3 * s * w * w, b2 = 3 * s * s * w, b3 = s * s * s
                let r = q[i] - (a * (b0 + b1) + b * (b2 + b3))
                a11 += b1 * b1; a12 -= b1 * b2 * vdot(t0, t1); a22 += b2 * b2
                c1 += b1 * vdot(t0, r); c2 -= b2 * vdot(t1, r)
            }
            let det = a11 * a22 - a12 * a12
            var l0 = total / 3, l1 = total / 3
            if abs(det) > 1e-12 {
                let x = (c1 * a22 - c2 * a12) / det, y = (a11 * c2 - a12 * c1) / det
                if x > total * 0.02, y > total * 0.02, x < total * 1.2, y < total * 1.2 { (l0, l1) = (x, y) }
            }
            let c = [a, a + t0 * l0, b - t1 * l1, b]
            var far = 0.0, k = n / 2
            for i in 1..<(n - 1) {
                // The place on the curve nearest to the point: one step from where it was thought to be.
                let d = Bezier.point(c, u[i]) - q[i], d1 = Bezier.derivative(c, u[i]), d2 = Bezier.secondDerivative(c, u[i])
                let den = vdot(d1, d1) + vdot(d, d2)
                if abs(den) > 1e-12 { u[i] = min(max(u[i] - vdot(d, d1) / den, 0), 1) }
                let e = vlen(Bezier.point(c, u[i]) - q[i])
                if e > far { far = e; k = i }
            }
            if far < worst { (best, worst, spot) = (c, far, k) }
        }
        return (best, worst, spot)
    }

    // MARK: straight stretches

    /// A stretch counts as straight from this length on, mm.
    private static let shortestLine = 5.0

    private static func lines(in span: Span, _ at: (Int) -> SIMD2<Double>, _ tolerance: Double) -> [Span] {
        guard let s = longestLine(span, at, tolerance, most: span.length) else { return [] }
        return [s] + lines(in: Span(from: span.from, to: s.from), at, tolerance) + lines(in: Span(from: s.to, to: span.to), at, tolerance)
    }

    /// The longest straight stretch; nil when there is none, or when it is only part of a gentle bend, which one curve follows better than a
    /// row of lines.
    private static func longestLine(_ span: Span, _ at: (Int) -> SIMD2<Double>, _ tolerance: Double, most: Int) -> Span? {
        let allowed = tolerance * 0.45, least = Int(shortestLine / spacing)
        guard span.length >= least else { return nil }
        func isStraight(_ i: Int, _ j: Int) -> Bool {
            let a = at(i), d = unit(at(j) - a), every = max(1, (j - i) / 40)
            var lo = 0.0, hi = 0.0
            for k in stride(from: i, through: j, by: every) {
                let e = vcross(d, at(k) - a)
                lo = min(lo, e); hi = max(hi, e)
                if hi - lo > 2 * allowed { return false }
            }
            return true
        }
        var best = Span(from: span.from, to: span.from + least - 1)
        for i in stride(from: span.from, to: span.to - least, by: 3) {
            // Only what would be longer than the longest so far is looked at.
            var j = i + best.length + 3
            guard j <= span.to, j - i <= most, isStraight(i, j) else { continue }
            var step = 32
            while step > 0 {
                if j + step <= span.to, j + step - i <= most, isStraight(i, j + step) { j += step } else { step /= 2 }
            }
            best = Span(from: i, to: j)
        }
        guard best.length >= least else { return nil }
        // To a corner that is this near, the line goes all the way.
        if best.from - span.from < 6 { best.from = span.from }
        if span.to - best.to < 6 { best.to = span.to }
        // A piece of a gentle bend: one curve would follow it far past both ends.
        let more = best.length / 2
        let from = max(span.from, best.from - more), to = min(span.to, best.to + more)
        if to - from > best.length * 5 / 4 {
            let q = stride(from: from, through: to, by: max(1, (to - from) / 60)).map(at)
            if q.count > 8, cubic(q, unit(q[1] - q[0]), unit(q[q.count - 1] - q[q.count - 2])).1 < tolerance * 0.6 { return nil }
        }
        return best
    }

    /// The line that lies best among the points.
    private static func regression(_ q: [SIMD2<Double>]) -> (through: SIMD2<Double>, along: SIMD2<Double>) {
        let mid = q.reduce(.zero, +) / Double(q.count)
        var xx = 0.0, xy = 0.0, yy = 0.0
        for p in q { let d = p - mid; xx += d.x * d.x; xy += d.x * d.y; yy += d.y * d.y }
        let turn = atan2(2 * xy, xx - yy) / 2
        return (mid, SIMD2(cos(turn), sin(turn)))
    }

    /// The circle the whole outline is, if it is one: a coin, a round hole.
    private static func circle(_ p: [SIMD2<Double>], tolerance: Double) -> Piece? {
        // Least squares on x² + y² = 2ax + 2by + c, about the middle so the numbers stay small.
        let mid = p.reduce(.zero, +) / Double(p.count)
        var a = [[Double]](repeating: [0, 0, 0, 0], count: 3)
        for q in p {
            let d = q - mid, t = [2 * d.x, 2 * d.y, 1], s = vdot(d, d)
            for r in 0..<3 { for c in 0..<3 { a[r][c] += t[r] * t[c] }; a[r][3] += t[r] * s }
        }
        guard let f = solveLinear(a), f[2] + f[0] * f[0] + f[1] * f[1] > 0 else { return nil }
        let r = (f[2] + f[0] * f[0] + f[1] * f[1]).squareRoot(), c = mid + SIMD2(f[0], f[1])
        return p.allSatisfy { abs(vlen($0 - c) - r) <= tolerance } ? .circle(center: c, radius: r) : nil
    }

    private static func polygon(_ p: [SIMD2<Double>], tolerance: Double) -> [Piece] {
        /// The points to keep between two (Douglas and Peucker).
        func keep(_ i: Int, _ j: Int) -> [Int] {
            guard j > i + 1 else { return [] }
            let d = unit(p[j % p.count] - p[i])
            let far = ((i + 1)..<j).max { abs(vcross(d, p[$0] - p[i])) < abs(vcross(d, p[$1] - p[i])) }!
            return abs(vcross(d, p[far] - p[i])) > tolerance ? keep(i, far) + [far] + keep(far, j) : []
        }
        let opposite = p.indices.max { vlen(p[$0] - p[0]) < vlen(p[$1] - p[0]) }!
        let kept = [0] + keep(0, opposite) + [opposite] + keep(opposite, p.count)
        return kept.indices.map { .line(p[kept[$0]], p[kept[($0 + 1) % kept.count]]) }
    }

    // MARK: checks

    private static func distance(_ q: SIMD2<Double>, _ line: [SIMD2<Double>]) -> Double {
        var best = Double.infinity
        for i in line.indices {
            let a = line[i], ab = line[(i + 1) % line.count] - a, l2 = vdot(ab, ab)
            let t = l2 > 1e-18 ? min(max(vdot(q - a, ab) / l2, 0), 1) : 0
            best = min(best, vlen(a + ab * t - q))
        }
        return best
    }

    /// Whether no run crosses itself or another one.
    static func isClean(_ runs: [[Piece]]) -> Bool {
        var from: [SIMD2<Double>] = [], to: [SIMD2<Double>] = [], run: [Int] = [], place: [Int] = [], count: [Int] = []
        for (r, pieces) in runs.enumerated() {
            let p = pieces.flatMap { $0.points(16) }
            guard p.count > 2 else { return false }
            count.append(p.count)
            for i in p.indices { from.append(p[i]); to.append(p[(i + 1) % p.count]); run.append(r); place.append(i) }
        }
        // Left to right, each against the ones that begin before it ends.
        let order = from.indices.sorted { min(from[$0].x, to[$0].x) < min(from[$1].x, to[$1].x) }
        for (k, i) in order.enumerated() {
            let right = max(from[i].x, to[i].x), low = min(from[i].y, to[i].y), high = max(from[i].y, to[i].y)
            for j in order[(k + 1)...] {
                if min(from[j].x, to[j].x) > right { break }
                if min(from[j].y, to[j].y) > high || max(from[j].y, to[j].y) < low { continue }
                if run[i] == run[j] {
                    let gap = abs(place[i] - place[j])
                    if gap == 1 || gap == count[run[i]] - 1 { continue }  // neighbours share a point
                }
                let d = to[i] - from[i], e = to[j] - from[j]
                let s1 = vcross(d, from[j] - from[i]), s2 = vcross(d, to[j] - from[i])
                let s3 = vcross(e, from[i] - from[j]), s4 = vcross(e, to[i] - from[j])
                if s1 * s2 <= 0, s3 * s4 <= 0, abs(vcross(d, e)) > 1e-15 { return false }
            }
        }
        return true
    }
}
