// What a drawing of the part shows, worked out from its bodies: the lines of the front, top and right side views, the holes, the overall
// size, and the points and edges a size can be measured from. All in the part's own millimetres; the page is laid out elsewhere
// (Dimensions/DrawingLayout.swift).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

extension DrawingView {
    /// The view's plane: x to the right on the page, y up it, the normal towards the reader. As the app's own Front, Top and Right.
    public var frame: Frame {
        switch self {
        case .front: .xz
        case .top: .xy
        case .right: .yz
        }
    }

    public func project(_ p: SIMD3<Double>) -> SIMD2<Double> {
        let f = frame
        return SIMD2(simd_dot(p, f.xAxis), simd_dot(p, f.yAxis))
    }
}

/// One line of a view.
public struct DrawingLine: Sendable, Equatable {
    public var points: [SIMD2<Double>]
    /// Behind the part.
    public var hidden: Bool

    public init(points: [SIMD2<Double>], hidden: Bool) { self.points = points; self.hidden = hidden }
}

/// Round holes that are alike: one size on the page, with their count.
public struct DrawingHoles: Sendable, Equatable {
    /// One width of the hole, and how deep that goes; nil where it goes right through.
    public struct Bore: Sendable, Equatable {
        public var diameter: Double
        public var depth: Double?
        /// A threaded hole: the thread step that cut it, with ".2", ".3"... for the further faces of that step. The diameter is then the
        /// width left between the threads.
        public var thread: String?
    }
    /// The view they are seen round in; nil for holes at an angle to all three.
    public var view: DrawingView?
    /// The narrowest first; more than one for a screw hole with room for the head.
    public var bores: [Bore]
    /// Where they are in that view (the middle of each). Holes behind each other are one: they are drawn as one.
    public var centers: [SIMD2<Double>]
    /// "<body>/<face>" of every hole wall in the size.
    public var faces: [String]
}

/// An edge of the part as the drawing knows it.
public struct DrawingEdge: Sendable, Equatable {
    public enum Kind: Sendable { case line, circle, arc, other }
    public var ref: EdgeRef
    public var kind: Kind
    public var start: SIMD3<Double>
    public var end: SIMD3<Double>
    /// The circle's or arc's own; an arc runs counter-clockwise about the axis.
    public var center: SIMD3<Double> = .zero
    public var axis: SIMD3<Double> = .zero
    public var radius: Double = 0

    /// The places a size can be measured from.
    public var places: [DrawingSpot.Place] {
        switch kind {
        case .line, .other: [.start, .end]
        case .arc: [.start, .end, .center]
        case .circle: [.center, .left, .right, .top, .bottom]
        }
    }

    /// Where a place is; nil when the edge has no such place (it was round once).
    public func point(_ place: DrawingSpot.Place, in view: DrawingView) -> SIMD3<Double>? {
        guard places.contains(place) else { return nil }
        let f = view.frame
        func outermost(_ d: SIMD3<Double>) -> SIMD3<Double>? {
            let flat = d - simd_dot(d, axis) * axis
            guard simd_length(flat) > 1e-9 else { return nil }  // seen edge-on that way: the circle has no such point
            return center + radius * simd_normalize(flat)
        }
        switch place {
        case .start: return start
        case .end: return end
        case .center: return center
        case .left: return outermost(-f.xAxis)
        case .right: return outermost(f.xAxis)
        case .top: return outermost(f.yAxis)
        case .bottom: return outermost(-f.yAxis)
        }
    }

    /// Seen round, not from the side.
    public func isRound(in view: DrawingView) -> Bool {
        (kind == .circle || kind == .arc) && abs(simd_dot(axis, view.frame.normal)) > 1 - 1e-9
    }

    /// The edge as the view shows it, for picking and highlighting. An edge of another kind is only known by its ends.
    public func outline(in view: DrawingView) -> [SIMD2<Double>] {
        switch kind {
        case .line: return [view.project(start), view.project(end)]
        case .other: return []
        case .circle, .arc:
            let x = simd_normalize(start - center), y = simd_cross(axis, x)
            var sweep = 2 * Double.pi
            if kind == .arc {
                let e = end - center
                sweep = atan2(simd_dot(e, y), simd_dot(e, x))
                if sweep <= 0 { sweep += 2 * .pi }
            }
            let n = max(4, Int(sweep / (2 * .pi) * 64))
            return (0...n).map { i in
                let a = sweep * Double(i) / Double(n)
                return view.project(center + radius * (cos(a) * x + sin(a) * y))
            }
        }
    }
}

public struct PartDrawing: Sendable {
    public private(set) var lines: [DrawingView: [DrawingLine]] = [:]
    /// The box round everything drawn.
    public private(set) var lo = SIMD3<Double>.zero
    public private(set) var hi = SIMD3<Double>.zero
    public private(set) var holes: [DrawingHoles] = []
    public private(set) var edges: [DrawingEdge] = []
    /// The part is one round piece about this axis (0 x, 1 y, 2 z): its two sizes across are a diameter.
    public private(set) var roundAbout: Int?
    private var edgeIndex: [EdgeRef: Int] = [:]
    /// The bodies on the page.
    public private(set) var bodies: Set<FeatureID> = []

    public var extent: SIMD3<Double> { hi - lo }

    /// The drawing of some bodies as they stand. Takes a while for a part with many faces: run it off the main thread. Throws
    /// `CancellationError` when its task is cancelled, between one view and the next. `quick`: lines from a fine mesh instead of the
    /// exact shapes; by itself where the exact way would take too long.
    public init(_ shown: [BodyResult], quick: Bool? = nil) throws {
        guard !shown.isEmpty else { throw KernelError(message: "There is nothing to draw") }
        lo = SIMD3(repeating: .infinity)
        hi = SIMD3(repeating: -.infinity)
        var walls: [Wall] = []
        for b in shown {
            try Task.checkCancellation()
            guard let box = b.body.exactBounds else { throw KernelError.last("size") }
            lo = simd_min(lo, box.min)
            hi = simd_max(hi, box.max)
            bodies.insert(b.id)
            for e in b.body.drawingEdges(of: b.id) {
                edgeIndex[e.ref] = edges.count
                edges.append(e)
            }
            walls += b.body.walls(of: b.id)
        }
        holes = Self.holes(walls.filter(\.isHole))
        let size = hi - lo
        roundAbout = (0..<3).first { axis in
            let a = (axis + 1) % 3, c = (axis + 2) % 3
            return Self.whole(walls.filter { !$0.isHole }).contains { w in
                abs(w.axis[axis]) > 1 - 1e-9 && abs(2 * w.radius - size[a]) < 1e-5 && abs(2 * w.radius - size[c]) < 1e-5
            }
        }
        // As fine as a printed line can show on A4, whatever the part's size.
        let fine = max(size.max() / 20000, 1e-4)
        let quick = quick ?? shown.contains { sk_body_is_intricate($0.body.handle) }
        for view in DrawingView.allCases {
            try Task.checkCancellation()
            let raw = try KBody.drawing(of: shown.map(\.body), view: view.frame, quick: quick, deflection: quick ? fine * 5 : fine)
            lines[view] = DrawingLines.cleaned(raw, tolerance: fine * 10)
        }
    }

    public func edge(_ ref: EdgeRef) -> DrawingEdge? { edgeIndex[ref].map { edges[$0] } }

    /// A size measured on the part as it is now.
    public enum Measured: Sendable, Equatable {
        /// Between two points of the view.
        case between(SIMD2<Double>, SIMD2<Double>, value: Double)
        case circle(center: SIMD2<Double>, radius: Double)
        /// `at`: the middle of the arc.
        case arc(center: SIMD2<Double>, radius: Double, at: SIMD2<Double>)
    }

    /// Nil when what it was measured on is no longer there, or no longer has that size (its two points have come together, say).
    public func measure(_ size: DrawingSize) -> Measured? {
        guard let from = edge(size.from.edge) else { return nil }
        if size.kind == .round {
            guard from.isRound(in: size.view) else { return nil }
            let c = size.view.project(from.center)
            if from.kind == .circle { return .circle(center: c, radius: from.radius) }
            let line = from.outline(in: size.view)
            return .arc(center: c, radius: from.radius, at: line[line.count / 2])
        }
        guard let to = size.to, let other = edge(to.edge), let p = from.point(size.from.place, in: size.view),
              let q = other.point(to.place, in: size.view) else { return nil }
        let a = size.view.project(p), b = size.view.project(q)
        let value = switch size.kind {
        case .across: abs(b.x - a.x)
        case .up: abs(b.y - a.y)
        default: simd_length(b - a)
        }
        return value > 1e-6 ? .between(a, b, value: value) : nil
    }
}

// MARK: - holes

/// One cylindrical face, or several that go on from each other round the same axis.
struct Wall {
    var faces: [String]
    /// The axis' point nearest the world's origin.
    var foot: SIMD3<Double>
    var axis: SIMD3<Double>
    var radius: Double
    var from: Double
    var to: Double
    var isHole: Bool
    var floorFrom: Bool
    var floorTo: Bool
    var angles: [ClosedRange<Double>]

    func shares(axisOf o: Wall) -> Bool { simd_length(axis - o.axis) < 1e-6 && simd_length(foot - o.foot) < 1e-4 }
    func touches(_ o: Wall) -> Bool { from < o.to + 1e-3 && o.from < to + 1e-3 }

    /// Whether its faces go all the way round.
    var isWhole: Bool {
        // Unrolled onto one turn, then walked through.
        var arcs: [ClosedRange<Double>] = []
        for r in angles {
            if r.upperBound - r.lowerBound > 2 * .pi - 1e-3 { return true }
            let start = r.lowerBound - (r.lowerBound / (2 * .pi)).rounded(.down) * 2 * .pi
            let end = start + r.upperBound - r.lowerBound
            arcs.append(start...min(end, 2 * .pi))
            if end > 2 * .pi { arcs.append(0...(end - 2 * .pi)) }
        }
        var reached = 0.0
        for r in arcs.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard r.lowerBound < reached + 1e-3 else { return false }
            reached = max(reached, r.upperBound)
        }
        return reached > 2 * .pi - 1e-3
    }
}

extension PartDrawing {
    /// The faces put together that go on from each other, those kept that go all the way round. A rounded corner and the end of a slot
    /// are not round holes.
    static func whole(_ walls: [Wall]) -> [Wall] {
        var joined: [Wall] = []
        for w in walls.sorted(by: { $0.from < $1.from }) {
            if let i = joined.firstIndex(where: { abs($0.radius - w.radius) < 1e-5 && $0.shares(axisOf: w) && $0.touches(w) }) {
                joined[i].faces += w.faces
                joined[i].angles += w.angles
                if abs(w.to - joined[i].to) < 1e-4 { joined[i].floorTo = joined[i].floorTo || w.floorTo } else if w.to > joined[i].to { joined[i].floorTo = w.floorTo }
                joined[i].to = max(joined[i].to, w.to)
            } else {
                joined.append(w)
            }
        }
        return joined.filter(\.isWhole)
    }

    static func holes(_ walls: [Wall]) -> [DrawingHoles] {
        // The walls that make up one hole: on one axis, one going on from the other.
        var stacks: [[Wall]] = []
        for w in whole(walls) {
            if let i = stacks.firstIndex(where: { s in s.contains { $0.shares(axisOf: w) && $0.touches(w) } }) { stacks[i].append(w) } else { stacks.append([w]) }
        }
        var groups: [DrawingHoles] = []
        for stack in stacks {
            let axis = stack[0].axis, foot = stack[0].foot
            let view = DrawingView.allCases.first { abs(simd_dot($0.frame.normal, axis)) > 1 - 1e-9 }
            let bores = Self.bores(stack)
            let faces = stack.flatMap(\.faces)
            let center = view?.project(foot) ?? .zero
            if let i = groups.firstIndex(where: { $0.view == view && Self.alike($0.bores, bores) }) {
                groups[i].faces += faces
                if view == nil || !groups[i].centers.contains(where: { simd_length($0 - center) < 1e-3 }) { groups[i].centers.append(center) }
            } else {
                groups.append(DrawingHoles(view: view, bores: bores, centers: [center], faces: faces))
            }
        }
        let order = { (v: DrawingView?) in v.flatMap(DrawingView.allCases.firstIndex) ?? 9 }
        return groups.sorted { (order($0.view), $0.bores[0].diameter, $0.faces[0]) < (order($1.view), $1.bores[0].diameter, $1.faces[0]) }
    }

    private static func alike(_ a: [DrawingHoles.Bore], _ b: [DrawingHoles.Bore]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy {
            abs($0.diameter - $1.diameter) < 1e-4 && ($0.thread == nil) == ($1.thread == nil) && ($0.depth == nil) == ($1.depth == nil) && abs(($0.depth ?? 0) - ($1.depth ?? 0)) < 1e-4
        }
    }

    /// The widths of one hole, narrowest first. Depths are from the hole's mouth.
    private static func bores(_ stack: [Wall]) -> [DrawingHoles.Bore] {
        let lo = stack.map(\.from).min()!, hi = stack.map(\.to).max()!
        let closedLo = stack.contains { $0.from < lo + 1e-3 && $0.floorFrom }, closedHi = stack.contains { $0.to > hi - 1e-3 && $0.floorTo }
        var out: [DrawingHoles.Bore] = []
        let walls = stack.sorted { $0.radius < $1.radius }
        for (i, w) in walls.enumerated() {
            var depth: Double?
            if i == 0 || abs(w.radius - walls[0].radius) < 1e-5 {
                if closedHi != closedLo { depth = closedHi ? w.to - lo : hi - w.from }
            } else if w.from < lo + 1e-3, !closedLo {
                depth = w.to - lo
            } else if w.to > hi - 1e-3, !closedHi {
                depth = hi - w.from
            }
            // "<step>.thread.crest", as the kernel names a thread's faces.
            let thread = w.faces[0].range(of: ".thread").map { String(w.faces[0][..<$0.lowerBound].drop { $0 != "/" }.dropFirst()) }
            let bore = DrawingHoles.Bore(diameter: 2 * w.radius, depth: depth, thread: thread)
            if !out.contains(where: { alike([$0], [bore]) }) { out.append(bore) }
        }
        return out
    }
}

// MARK: - lines

/// Puts the lines of a view in order. The far side of a box lies exactly behind its near side: a dashed line there would show through the
/// solid one, and two dashed ones over each other fill each other's gaps.
enum DrawingLines {
    static func cleaned(_ raw: [DrawingLine], tolerance: Double) -> [DrawingLine] {
        guard !raw.isEmpty else { return [] }
        var straight = Straight(tolerance: tolerance)
        var curves: [DrawingLine] = []
        for l in raw {
            if l.points.count == 2 { straight.add(l) } else if l.points.count > 2 { curves.append(l) }
        }
        var kept = straight.lines()
        // Curves: a piece is dropped where one already kept runs along it. The solid ones first.
        var near = Near(cell: tolerance * 50)
        for l in curves.filter({ !$0.hidden }) + curves.filter(\.hidden) {
            var run: [SIMD2<Double>] = []
            func finish() {
                if run.count > 1 { kept.append(DrawingLine(points: run, hidden: l.hidden)) }
                run = []
            }
            var fresh: [(SIMD2<Double>, SIMD2<Double>)] = []
            for (a, b) in zip(l.points, l.points.dropFirst()) {
                if [a, (a + b) / 2, b].allSatisfy({ near.has($0, within: tolerance) }) {
                    finish()
                } else {
                    if run.isEmpty { run = [a] }
                    run.append(b)
                    fresh.append((a, b))
                }
            }
            finish()
            for (a, b) in fresh { near.add(a, b) }
        }
        return chained(kept.filter { !$0.hidden }, tolerance) + chained(kept.filter(\.hidden), tolerance)
    }

    /// Lines that meet end to end (two of them, no more) become one, so that dashes run on round a curve and corners are drawn whole.
    private static func chained(_ lines: [DrawingLine], _ tolerance: Double) -> [DrawingLine] {
        struct Key: Hashable { var x: Int, y: Int }
        func key(_ p: SIMD2<Double>) -> Key { Key(x: Int((p.x / tolerance).rounded()), y: Int((p.y / tolerance).rounded())) }
        var at: [Key: [Int]] = [:]
        for (i, l) in lines.enumerated() {
            at[key(l.points[0]), default: []].append(i)
            at[key(l.points[l.points.count - 1]), default: []].append(i)
        }
        var used = [Bool](repeating: false, count: lines.count)
        func next(_ k: Key) -> Int? {
            guard let here = at[k], here.count == 2, let i = here.first(where: { !used[$0] }) else { return nil }
            return i
        }
        var out: [DrawingLine] = []
        for i in lines.indices where !used[i] {
            used[i] = true
            var line = lines[i]
            for _ in 0..<2 {  // on from its end, then, turned round, from its start
                while let n = next(key(line.points[line.points.count - 1])) {
                    used[n] = true
                    let more = lines[n].points
                    line.points += key(more[0]) == key(line.points[line.points.count - 1]) ? more.dropFirst() : more.reversed().dropFirst()
                }
                line.points.reverse()
            }
            out.append(line)
        }
        return out
    }

    /// Straight pieces, gathered by the endless line each lies on.
    private struct Straight {
        struct Cell: Hashable { var angle: Int, offset: Int }
        struct Track { var origin: SIMD2<Double>, along: SIMD2<Double>, solid: [ClosedRange<Double>] = [], hidden: [ClosedRange<Double>] = [] }
        let tolerance: Double
        private var tracks: [Track] = []
        private var cells: [Cell: [Int]] = [:]
        private static let turn = 1e-3

        init(tolerance: Double) { self.tolerance = tolerance }

        mutating func add(_ l: DrawingLine) {
            let a = l.points[0], b = l.points[1]
            guard simd_length(b - a) > 1e-9 else { return }
            var d = simd_normalize(b - a)
            if d.x < -1e-3 || (abs(d.x) <= 1e-3 && d.y < 0) { d = -d }  // one way for each line; upright ones upwards
            let angle = Int((atan2(d.y, d.x) / Self.turn).rounded()), offset = Int((simd_dot(a, SIMD2(-d.y, d.x)) / tolerance).rounded())
            var found: Int?
            search: for i in -1...1 {
                for j in -1...1 {
                    for t in cells[Cell(angle: angle + i, offset: offset + j)] ?? [] {
                        let across = SIMD2(-tracks[t].along.y, tracks[t].along.x)
                        if abs(simd_dot(a - tracks[t].origin, across)) < tolerance, abs(simd_dot(b - tracks[t].origin, across)) < tolerance { found = t; break search }
                    }
                }
            }
            let t = found ?? tracks.count
            if found == nil {
                tracks.append(Track(origin: a, along: d))
                cells[Cell(angle: angle, offset: offset), default: []].append(t)
            }
            let p = simd_dot(a - tracks[t].origin, tracks[t].along), q = simd_dot(b - tracks[t].origin, tracks[t].along)
            if l.hidden { tracks[t].hidden.append(min(p, q)...max(p, q)) } else { tracks[t].solid.append(min(p, q)...max(p, q)) }
        }

        func lines() -> [DrawingLine] {
            tracks.flatMap { t in
                let solid = union(t.solid)
                var hidden: [ClosedRange<Double>] = []
                for h in union(t.hidden) {
                    var at = h.lowerBound
                    for s in solid where s.upperBound > at && s.lowerBound < h.upperBound {
                        if s.lowerBound > at + tolerance { hidden.append(at...s.lowerBound) }
                        at = max(at, s.upperBound)
                    }
                    if h.upperBound > at + tolerance { hidden.append(at...h.upperBound) }
                }
                func line(_ r: ClosedRange<Double>, _ hidden: Bool) -> DrawingLine {
                    DrawingLine(points: [t.origin + r.lowerBound * t.along, t.origin + r.upperBound * t.along], hidden: hidden)
                }
                return solid.map { line($0, false) } + hidden.map { line($0, true) }
            }
        }

        private func union(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
            var out: [ClosedRange<Double>] = []
            for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = out.last, r.lowerBound <= last.upperBound + tolerance {
                    out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
                } else {
                    out.append(r)
                }
            }
            return out
        }
    }

    /// Finds the pieces of line near a point.
    private struct Near {
        struct Cell: Hashable { var x: Int, y: Int }
        let cell: Double
        private var held: [Cell: [(SIMD2<Double>, SIMD2<Double>)]] = [:]

        init(cell: Double) { self.cell = cell }

        private func index(_ v: Double) -> Int { Int((v / cell).rounded(.down)) }

        mutating func add(_ a: SIMD2<Double>, _ b: SIMD2<Double>) {
            // Every cell the piece passes, and those beside it, by steps of half a cell.
            let steps = max(1, Int((simd_length(b - a) / (cell / 2)).rounded(.up)))
            var seen: Set<Cell> = []
            for i in 0...steps {
                let p = a + (b - a) * (Double(i) / Double(steps))
                seen.insert(Cell(x: index(p.x), y: index(p.y)))
            }
            for c in seen { held[c, default: []].append((a, b)) }
        }

        func has(_ p: SIMD2<Double>, within tolerance: Double) -> Bool {
            let x = index(p.x), y = index(p.y)
            for i in -1...1 {
                for j in -1...1 {
                    for (a, b) in held[Cell(x: x + i, y: y + j)] ?? [] {
                        let d = b - a, t = min(max(simd_dot(p - a, d) / max(simd_dot(d, d), 1e-18), 0), 1)
                        if simd_length(p - (a + t * d)) < tolerance { return true }
                    }
                }
            }
            return false
        }
    }
}

// MARK: - the kernel

extension KBody {
    var faceCount: Int { Int(max(sk_body_face_count(handle), 0)) }

    /// The body's box, to the size itself. `bounds` is quicker, but on a body with rounded edges it can be millimetres too big: enough to
    /// see what is near, not for a size that is shown, printed or placed.
    public var exactBounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        try? memoized("exactBounds") { () throws -> (min: SIMD3<Double>, max: SIMD3<Double>) in
            var b = [Double](repeating: 0, count: 6)
            guard sk_body_exact_bounds(handle, &b) else { throw KernelError(message: "no bounds") }
            return (SIMD3(b[0], b[1], b[2]), SIMD3(b[3], b[4], b[5]))
        }
    }

    static func drawing(of bodies: [KBody], view: Frame, quick: Bool, deflection: Double) throws -> [DrawingLine] {
        let hs = bodies.map(\.handle)
        guard let d = sk_drawing(hs, Int32(hs.count), view.c, quick, deflection) else { throw KernelError.last("drawing") }
        defer { sk_drawing_free(d) }
        let m = d.pointee
        return (0..<Int(m.lineCount)).map { i in
            DrawingLine(points: (Int(m.lineStart[i])..<Int(m.lineStart[i + 1])).map { SIMD2(m.points[2 * $0], m.points[2 * $0 + 1]) },
                        hidden: m.hidden[i])
        }
    }

    func drawingEdges(of id: FeatureID) -> [DrawingEdge] {
        let n = Int(sk_body_edge_count(handle))
        guard n > 0 else { return [] }
        let names = edgeNames
        let facts = [SKEdgeFact](unsafeUninitializedCapacity: n) { buffer, count in
            count = Int(max(sk_body_edge_facts(handle, buffer.baseAddress!, Int32(n)), 0))
        }
        func v(_ a: (Double, Double, Double)) -> SIMD3<Double> { SIMD3(a.0, a.1, a.2) }
        return facts.map { f in
            let kind: DrawingEdge.Kind = switch UInt32(f.geom) {
            case SK_GEOM_LINE.rawValue: .line
            case SK_GEOM_CIRCLE.rawValue: .circle
            case SK_GEOM_ARC.rawValue: .arc
            default: .other
            }
            return DrawingEdge(ref: EdgeRef(body: id, edge: names[Int(f.edge)]), kind: kind, start: v(f.start), end: v(f.end),
                               center: v(f.center), axis: v(f.axis), radius: f.radius)
        }
    }

    func walls(of id: FeatureID) -> [Wall] {
        let n = faceCount
        guard n > 0 else { return [] }
        let names = faceNames
        let facts = [SKRoundFact](unsafeUninitializedCapacity: n) { buffer, count in
            count = Int(max(sk_body_round_facts(handle, buffer.baseAddress!, Int32(n)), 0))
        }
        return facts.map { f in
            let axis = SIMD3(f.axis.0, f.axis.1, f.axis.2)
            return Wall(faces: ["\(id)/\(names[Int(f.face)])"], foot: SIMD3(f.point.0, f.point.1, f.point.2) - f.from * axis, axis: axis,
                        radius: f.radius, from: f.from, to: f.to, isHole: f.hole, floorFrom: f.floorFrom, floorTo: f.floorTo,
                        angles: [f.angleFrom...max(f.angleTo, f.angleFrom)])
        }
    }
}
