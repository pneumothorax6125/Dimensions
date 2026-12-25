// The outlines of the objects lying on a photographed sheet: found in the map of how unlike paper each spot is, made smaller for a thick
// object, and larger by the clearance. The last two are done on a map of distances to the outline and not on the outline itself, so
// whatever its shape it never crosses itself. OutlineCurves.swift turns the result into lines and curves for a sketch.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum PhotoOutline {
    /// A closed outline, mm on the sheet. The last point is joined to the first.
    public struct Loop: Sendable, Equatable {
        public var points: [SIMD2<Double>]
        public var isHole: Bool

        public init(points: [SIMD2<Double>], isHole: Bool) { self.points = points; self.isHole = isHole }

        /// What it encloses, mm², whichever way it runs.
        public var area: Double { abs(signedArea) }
        /// Its length and width as a ruler finds them, whichever way it lies: the sides of the smallest box round it, mm.
        public var extent: SIMD2<Double> {
            var best = SIMD2(Double.infinity, .infinity)
            for half in 0..<180 {
                let turn = Double(half) * .pi / 360, x = SIMD2(cos(turn), sin(turn)), y = SIMD2(-x.y, x.x)
                var lo = SIMD2(Double.infinity, .infinity), hi = -lo
                for k in stride(from: 0, to: points.count, by: 2) {
                    let u = vdot(points[k], x), v = vdot(points[k], y)
                    lo = SIMD2(min(lo.x, u), min(lo.y, v)); hi = SIMD2(max(hi.x, u), max(hi.y, v))
                }
                let size = hi - lo
                if size.x * size.y < best.x * best.y { best = size }
            }
            return SIMD2(max(best.x, best.y), min(best.x, best.y))
        }
        var signedArea: Double {
            var sum = 0.0
            for i in points.indices { sum += vcross(points[i], points[i + 1 == points.count ? 0 : i + 1]) }
            return sum / 2
        }
    }

    /// One thing on the sheet: its outline and the holes in it.
    public struct Object: Sendable, Equatable {
        public var outer: Loop
        public var holes: [Loop]

        public func contains(_ p: SIMD2<Double>) -> Bool { PhotoOutline.inside(p, outer.points) }
    }

    public struct Found: Sendable, Equatable {
        /// Largest first.
        public var objects: [Object] = []
        /// How many things reach the edge of the sheet: their outline isn't all there.
        public var overEdge = 0
    }

    /// Smaller things than this are dirt or print on the paper, mm².
    static let smallest = 20.0
    /// Smaller holes than this are a glint or a letter on the object, mm².
    static let smallestHole = 12.0
    /// The strip along the edge that isn't looked at, mm: corners a little off, or a curled edge, let the table show there.
    static let edgeStrip = 1.0
    /// How far in something has to reach from there to be an object rather than a sliver of table, mm.
    static let sliver = 4.0

    // MARK: finding

    /// The step from paper to object, 0 to 1, at which the outline is taken: the one at which it follows sharp edges, as an object's are,
    /// rather than the soft edge of its shadow.
    public static func level(in map: SheetGrid) -> Double {
        let half = halved(map)
        let levels = [0.08, 0.11, 0.15, 0.2, 0.26, 0.33, 0.41, 0.5, 0.6]
        let seen = levels.map { sharpness(half, level: $0) }
        guard let best = seen.map(\.sharp).max(), best > 0 else { return 0.2 }
        // Several levels give the same outline: the lowest of them has the pale parts of the object in it. A step or two up from there it
        // is safer from the shadow, as long as nothing is lost.
        guard var k = seen.firstIndex(where: { $0.sharp >= best - 0.03 }) else { return 0.2 }
        let whole = seen[k].area
        for _ in 0..<2 where k + 1 < levels.count && seen[k + 1].sharp >= best - 0.03 && seen[k + 1].area > whole * 0.98 { k += 1 }
        return levels[k]
    }

    /// How much of the outline at this level lies on a sharp edge, 0 to 1. The rest is likely a shadow's.
    public static func sharpness(in map: SheetGrid, level: Double) -> Double { sharpness(halved(map), level: level).sharp }

    /// Every other spot: enough to tell a sharp edge from a soft one.
    private static func halved(_ map: SheetGrid) -> SheetGrid {
        var half = SheetGrid(width: (map.width + 1) / 2, height: (map.height + 1) / 2, step: map.step * 2, origin: map.origin)
        for j in 0..<half.height { for i in 0..<half.width { half.values[j * half.width + i] = map.values[2 * j * map.width + 2 * i] } }
        return half
    }

    /// The same, and what the outline encloses.
    private static func sharpness(_ map: SheetGrid, level: Double) -> (sharp: Double, area: Double) {
        // Most of the step from an object to the paper comes within a millimetre; a shadow fades over several.
        let near = 0.5, wide = 2.5
        let size = SIMD2(Double(map.width - 1), Double(map.height - 1)) * map.step
        var sharp = 0, all = 0, area = 0.0
        for part in parts(map, level: level) {
            for loop in part.loops where !loop.isHole && loop.area >= smallest {
                area += loop.area
                for k in stride(from: 0, to: loop.points.count, by: 3) {
                    let p = loop.points[k]
                    if min(p.x, p.y, size.x - p.x, size.y - p.y) < 2 { continue }
                    let ahead = loop.points[(k + 2) % loop.points.count] - loop.points[(k + loop.points.count - 2) % loop.points.count]
                    let l = vlen(ahead)
                    guard l > 1e-9 else { continue }
                    let out = SIMD2(ahead.y, -ahead.x) / l
                    all += 1
                    let step = map.at(p - out * near) - map.at(p + out * near)
                    if step > 0.04, step > 0.5 * (map.at(p - out * wide) - map.at(p + out * wide)) { sharp += 1 }
                }
            }
        }
        return (all < 10 ? 0 : Double(sharp) / Double(all), area)
    }

    /// The things on the sheet, taken at `level` (0 to 1: how unlike the paper a spot has to be).
    public static func find(in map: SheetGrid, level: Double) -> Found {
        var found = Found()
        for part in parts(map, level: level) {
            guard let outer = part.loops.filter({ !$0.isHole }).max(by: { $0.area < $1.area }), outer.area >= smallest else { continue }
            if part.atEdge { found.overEdge += 1; continue }
            let holes = part.loops.filter { $0.isHole && $0.area >= smallestHole }.map { settled($0, map) }
            found.objects.append(Object(outer: settled(outer, map), holes: holes))
        }
        found.objects.sort { $0.outer.area > $1.outer.area }
        return found
    }

    private struct Part { var loops: [Loop]; var atEdge: Bool }

    /// The connected parts of the map above `level`, without the slivers along the edge.
    private static func parts(_ map: SheetGrid, level: Double) -> [Part] {
        let w = map.width, h = map.height, limit = Float(level)
        let strip = Int((edgeStrip / map.step).rounded(.up)), deep = strip + Int(sliver / map.step)
        guard w > 2 * deep + 2, h > 2 * deep + 2 else { return [] }
        var label = [Int32](repeating: 0, count: w * h)
        var out: [Part] = []
        var stack: [Int] = []
        let enough = Int(smallest / 2 / (map.step * map.step))
        map.values.withUnsafeBufferPointer { v in
            label.withUnsafeMutableBufferPointer { label in
                var next: Int32 = 0
                for j in strip..<(h - strip) {
                    for i in strip..<(w - strip) where v[j * w + i] > limit && label[j * w + i] == 0 {
                        next += 1
                        label[j * w + i] = next
                        stack.append(j * w + i)
                        var count = 0, lo = (i, j), hi = (i, j), touches = false, reaches = false
                        while let k = stack.popLast() {
                            let x = k % w, y = k / w
                            count += 1
                            if x < lo.0 { lo.0 = x }; if x > hi.0 { hi.0 = x }
                            if y < lo.1 { lo.1 = y }; if y > hi.1 { hi.1 = y }
                            let inward = min(min(x, w - 1 - x), min(y, h - 1 - y))
                            if inward == strip { touches = true }
                            if inward > deep { reaches = true }
                            if x > strip, label[k - 1] == 0, v[k - 1] > limit { label[k - 1] = next; stack.append(k - 1) }
                            if x < w - 1 - strip, label[k + 1] == 0, v[k + 1] > limit { label[k + 1] = next; stack.append(k + 1) }
                            if y > strip, label[k - w] == 0, v[k - w] > limit { label[k - w] = next; stack.append(k - w) }
                            if y < h - 1 - strip, label[k + w] == 0, v[k + w] > limit { label[k + w] = next; stack.append(k + w) }
                        }
                        guard count >= enough, !touches || reaches else { continue }
                        // Its own piece of the map, with everything that isn't it below the level.
                        let nx = hi.0 - lo.0 + 3, ny = hi.1 - lo.1 + 3
                        var piece = SheetGrid(width: nx, height: ny, step: map.step,
                                              origin: map.origin + SIMD2(Double(lo.0 - 1), Double(lo.1 - 1)) * map.step)
                        for y in 0..<ny {
                            for x in 0..<nx {
                                let k = (lo.1 - 1 + y) * w + lo.0 - 1 + x
                                piece.values[y * nx + x] = label[k] == next ? v[k] : min(v[k], limit - 0.01)
                            }
                        }
                        out.append(Part(loops: loops(in: piece, above: level), atEdge: touches))
                    }
                }
            }
        }
        return out
    }

    /// Each point moved to the middle of its own step from paper (or shadow) to object: the photo's edges are a little soft, and at one
    /// level for all a dark object would come out larger than a pale one.
    private static func settled(_ loop: Loop, _ map: SheetGrid) -> Loop {
        let p = loop.points, n = p.count, reach = 0.9, tick = 0.15
        var out = loop
        for i in 0..<n {
            let ahead = p[(i + 3) % n] - p[(i + n - 3) % n], l = vlen(ahead)
            guard l > 1e-9 else { continue }
            let away = SIMD2(ahead.y, -ahead.x) / l  // from the object to the paper
            let middle = (map.at(p[i] - away * reach) + map.at(p[i] + away * reach)) / 2
            // The nearest place where the step crosses its middle.
            var best: Double?
            var last = map.at(p[i] - away * reach)
            for t in stride(from: -reach + tick, through: reach, by: tick) {
                let v = map.at(p[i] + away * t)
                if last > middle, v <= middle {
                    let at = t - tick * (middle - v) / max(last - v, 1e-9)
                    if best.map({ abs(at) < abs($0) }) ?? true { best = at }
                }
                last = v
            }
            if let best { out.points[i] = p[i] + away * best }
        }
        return out
    }

    // MARK: thickness and clearance

    /// The object's own outline, when the camera at `foot` (over the sheet) and `height` saw its top edge, `thickness` above the paper. Nearer to
    /// the camera, that edge covers paper further out; on the side turned to the camera its foot is seen, where it really is. For straight
    /// sides this is exact: a spot belongs to the object when all it would hide, from its foot to its top, is hidden in the photo.
    public static func corrected(_ loops: [Loop], thickness: Double, foot: SIMD2<Double>, height: Double) -> [Loop] {
        guard thickness > 0, height > thickness * 1.5, !loops.isEmpty else { return loops }
        let stretch = height / (height - thickness) - 1
        let seen = distances(to: loops, reach: 1.5, pad: 1)
        var own = seen
        let step = seen.step
        own.values.withUnsafeMutableBufferPointer { out in
            for j in 0..<seen.height {
                for i in 0..<seen.width where seen.values[j * seen.width + i] < 0 {
                    let p = seen.origin + SIMD2(Double(i), Double(j)) * step
                    let shift = (p - foot) * stretch
                    let looks = max(1, Int((vlen(shift) / (2 * step)).rounded(.up)))
                    var worst = Double(seen.values[j * seen.width + i])
                    for k in 1...looks {
                        let q = p + shift * (Double(k) / Double(looks))
                        // Past the map there is only paper.
                        let e = q - seen.origin
                        if e.x < 0 || e.y < 0 || e.x > Double(seen.width - 1) * step || e.y > Double(seen.height - 1) * step { worst = 1; break }
                        worst = max(worst, seen.at(q))
                        if worst > 1 { break }
                    }
                    out[j * seen.width + i] = Float(worst)
                }
            }
        }
        return contours(own, at: 0)
    }

    /// The outlines moved out by `clearance` all round (holes get smaller). What runs into each other becomes one. At 0 they come back
    /// as they were, but for places where they crossed themselves.
    public static func grown(_ loops: [Loop], by clearance: Double) -> [Loop] {
        guard !loops.isEmpty else { return [] }
        return contours(distances(to: loops, reach: abs(clearance) + 1, pad: max(clearance, 0) + 1), at: clearance)
    }

    /// Where the distance map is `value`, as outlines; specks left over are dropped.
    private static func contours(_ map: SheetGrid, at value: Double) -> [Loop] {
        var turned = map
        for k in turned.values.indices { turned.values[k] = -turned.values[k] }
        return loops(in: turned, above: -value).filter { $0.area >= ($0.isHole ? 1 : smallest / 2) }
    }

    /// How far each spot is from the outlines, mm: negative inside, and no more than `reach` either way.
    private static func distances(to loops: [Loop], reach: Double, pad: Double) -> SheetGrid {
        var lo = SIMD2(Double.infinity, .infinity), hi = -lo
        for p in loops.flatMap(\.points) { lo = SIMD2(min(lo.x, p.x), min(lo.y, p.y)); hi = SIMD2(max(hi.x, p.x), max(hi.y, p.y)) }
        lo -= SIMD2(pad, pad); hi += SIMD2(pad, pad)
        // As fine as the photo's own map; a sheet at most, so never large.
        let step = SheetView.gridStep
        let nx = Int(((hi.x - lo.x) / step).rounded(.up)) + 2, ny = Int(((hi.y - lo.y) / step).rounded(.up)) + 2
        var map = SheetGrid(width: nx, height: ny, step: step, origin: lo, values: [Float](repeating: Float(reach * reach), count: nx * ny))
        var crossings = [[Double]](repeating: [], count: ny)
        map.values.withUnsafeMutableBufferPointer { v in
            for loop in loops {
                let p = loop.points
                for i in p.indices {
                    let a = p[i] - lo, b = p[i + 1 == p.count ? 0 : i + 1] - lo
                    let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                    // The squares of the distances first: one root each at the end.
                    let i0 = max(0, Int((min(a.x, b.x) - reach) / step)), i1 = min(nx - 1, Int((max(a.x, b.x) + reach) / step) + 1)
                    let j0 = max(0, Int((min(a.y, b.y) - reach) / step)), j1 = min(ny - 1, Int((max(a.y, b.y) + reach) / step) + 1)
                    if i0 <= i1, j0 <= j1 {
                        for j in j0...j1 {
                            let ey = Double(j) * step - a.y
                            for i in i0...i1 {
                                let ex = Double(i) * step - a.x
                                let t = l2 > 0 ? min(max((ex * dx + ey * dy) / l2, 0), 1) : 0
                                let ux = ex - t * dx, uy = ey - t * dy
                                let d = Float(ux * ux + uy * uy)
                                if d < v[j * nx + i] { v[j * nx + i] = d }
                            }
                        }
                    }
                    // Where the rows cross the outline, for telling inside from outside.
                    if a.y != b.y {
                        let first = Int((min(a.y, b.y) / step).rounded(.up)), last = max(a.y, b.y)
                        var j = max(first, 0)
                        while j < ny, Double(j) * step < last {
                            crossings[j].append(a.x + dx * (Double(j) * step - a.y) / dy)
                            j += 1
                        }
                    }
                }
            }
            for j in 0..<ny {
                let xs = crossings[j].sorted()
                var k = 0
                for i in 0..<nx {
                    while k < xs.count, xs[k] <= Double(i) * step { k += 1 }
                    let d = v[j * nx + i].squareRoot()
                    v[j * nx + i] = k % 2 == 1 ? -d : d
                }
            }
        }
        return map
    }

    // MARK: outlines of a map

    /// The outlines round everything above `level`, each point set between two spots of the map. An outline round something runs clockwise as
    /// seen on the sheet (y down), one round a hole the other way. What touches the edge of the map is closed along it.
    static func loops(in map: SheetGrid, above level: Double) -> [Loop] {
        let w = map.width, h = map.height, limit = Float(level)
        /// The way out of each point: the points sit on the map's edges, numbered 2 × spot (to the right) and + 1 (down).
        var next: [Int: Int] = [:]
        var place: [Int: SIMD2<Double>] = [:]
        map.values.withUnsafeBufferPointer { v in
            func value(_ i: Int, _ j: Int) -> Float { i <= 0 || j <= 0 || i >= w - 1 || j >= h - 1 ? min(v[j * w + i], limit - 1e-4) : v[j * w + i] }
            func point(_ i: Int, _ j: Int, _ a: Float, _ b: Float, down: Bool) -> Int {
                let key = 2 * (j * w + i) + (down ? 1 : 0)
                if place[key] == nil {
                    let t = Double((limit - a) / (b - a))
                    place[key] = map.origin + SIMD2(Double(i) + (down ? 0 : t), Double(j) + (down ? t : 0)) * map.step
                }
                return key
            }
            for j in 0..<(h - 1) {
                for i in 0..<(w - 1) {
                    let a = value(i, j), b = value(i + 1, j), c = value(i + 1, j + 1), d = value(i, j + 1)
                    let inside = (a > limit, b > limit, c > limit, d > limit)
                    if inside == (true, true, true, true) || inside == (false, false, false, false) { continue }
                    // Going round the cell a, b, c, d: a step out of the object on one side is joined to the last step into it before that. Of two
                    // opposite corners inside each gets its own piece.
                    let v = [a, b, c, d]
                    func edge(_ k: Int) -> Int {
                        switch k {
                        case 0: return point(i, j, a, b, down: false)
                        case 1: return point(i + 1, j, b, c, down: true)
                        case 2: return point(i, j + 1, d, c, down: false)
                        default: return point(i, j, a, d, down: true)
                        }
                    }
                    for k in 0..<4 where v[k] > limit && v[(k + 1) % 4] <= limit {
                        var back = (k + 3) % 4
                        while !(v[back] <= limit && v[(back + 1) % 4] > limit) { back = (back + 3) % 4 }
                        next[edge(k)] = edge(back)
                    }
                }
            }
        }
        var out: [Loop] = []
        for start in next.keys.sorted() where next[start] != nil {
            var points: [SIMD2<Double>] = []
            var at = start
            while let to = next.removeValue(forKey: at) {
                if let p = place[at], points.last.map({ vlen($0 - p) > 1e-6 }) ?? true { points.append(p) }
                at = to
            }
            guard points.count > 2 else { continue }
            var loop = Loop(points: points, isHole: false)
            loop.isHole = loop.signedArea < 0
            out.append(loop)
        }
        return out
    }

    /// Whether the outline goes round the point.
    static func inside(_ p: SIMD2<Double>, _ outline: [SIMD2<Double>]) -> Bool {
        var odd = false
        var a = outline[outline.count - 1]
        for b in outline {
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) { odd.toggle() }
            a = b
        }
        return odd
    }
}
