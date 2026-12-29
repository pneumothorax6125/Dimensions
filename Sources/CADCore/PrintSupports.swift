// The supports Bambu Studio puts under a part, out of the same slice the printing time and the weight come from: whose they are and where
// that object stood on the slicer's plate, so they can be drawn under the body where the app has it. And their shape, light enough to turn.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The supports of one object on a plate.
public struct PrintSupports: Equatable, Sendable {
    /// The object's name in the file.
    public var object: String
    /// The lowest corner of the object's box where the slicer had it, in the bed coordinates of `paths` (mm).
    public var corner: SIMD3<Float>
    public var paths: GCodeToolpaths

    public init(object: String, corner: SIMD3<Float>, paths: GCodeToolpaths) {
        self.object = object; self.corner = corner; self.paths = paths
    }
}

/// An object as the slicer's result lists it: its name and its box on the plate.
public struct SlicedObject: Equatable, Sendable {
    public var name: String
    public var corner: SIMD3<Float>
    /// Across and deep.
    public var size: SIMD2<Float>

    public init(name: String, corner: SIMD3<Float>, size: SIMD2<Float>) { self.name = name; self.corner = corner; self.size = size }

    /// From an entry of "objects" in Bambu Studio's result.json.
    init?(_ json: [String: Any]) {
        guard let name = json["name"] as? String, let box = json["bbox"] as? [String: Any] else { return nil }
        func mm(_ key: String) -> Float? { (box[key] as? Double).map(Float.init) }
        guard let x = mm("x"), let y = mm("y"), let w = mm("width"), let d = mm("depth") else { return nil }
        self.init(name: name, corner: SIMD3(x, y, mm("z") ?? 0), size: SIMD2(w, d))
    }
}

extension GCodeToolpaths {
    /// The supports, by the object they hold up. The G-code numbers the objects in its own way, so each number is given to the object whose
    /// box its walls lie in. Supports of an object that can't be told are left out: better none than under the wrong body.
    public func supports(of listed: [SlicedObject]) -> [PrintSupports] {
        guard !listed.isEmpty, features.contains(where: \.isSupport) else { return [] }
        var boxes: [Int32: (lo: SIMD2<Float>, hi: SIMD2<Float>)] = [:]
        for i in 0..<count where layers[i] >= 0 && Self.isPart(features[i]) {
            let a = SIMD2(points[6 * i], points[6 * i + 1]), b = SIMD2(points[6 * i + 3], points[6 * i + 4])
            let old = boxes[objects[i]] ?? (a, a)
            boxes[objects[i]] = (pointwiseMin(old.lo, pointwiseMin(a, b)), pointwiseMax(old.hi, pointwiseMax(a, b)))
        }
        var out: [PrintSupports] = []
        for number in Set(zip(objects, features).lazy.filter { $1.isSupport }.map(\.0)).sorted() {
            guard let box = boxes[number] else { continue }
            func off(_ o: SlicedObject) -> Float {
                let lo = SIMD2(o.corner.x, o.corner.y)
                let d = pointwiseMax(box.lo - lo, lo - box.lo) + pointwiseMax(box.hi - (lo + o.size), lo + o.size - box.hi)
                return max(d.x, d.y)
            }
            // A wall's middle lies half a line inside the box, on both sides.
            guard let object = listed.min(by: { off($0) < off($1) }), off(object) < 3 else { continue }
            out.append(PrintSupports(object: object.name, corner: object.corner, paths: only(number)))
        }
        return out
    }

    /// The supports of one object.
    private func only(_ number: Int32) -> GCodeToolpaths {
        var out = GCodeToolpaths()
        out.take(from: self) { features[$0].isSupport && objects[$0] == number }
        return out
    }
}

/// The supports of one slice as they are drawn. Two are the same only when they are the same one, so comparing them costs nothing.
public final class SupportMesh: Equatable, Sendable {
    public let shell: SupportShell

    /// `boxes`: the lowest corner of each body's room on the app's plates, in the order the file names them ("Body 1", "Body 2" …). Nil
    /// when there is nothing to draw.
    public init?(_ supports: [PrintSupports], boxes: [SIMD3<Float>]) {
        let placed = supports.compactMap { s -> (PrintSupports, SIMD3<Float>)? in
            guard let n = s.object.split(separator: " ").last.flatMap({ Int($0) }), boxes.indices.contains(n - 1) else { return nil }
            return (s, boxes[n - 1] - s.corner)
        }
        shell = SupportShell(placed.map { (supports: $0.0, move: $0.1) })
        if shell.isEmpty { return nil }
    }

    public static func == (a: SupportMesh, b: SupportMesh) -> Bool { a === b }
}

/// Supports as triangles: every line the printer lays as a bar as wide and as high as it is laid, without the ones that would only show
/// from below. A tree has hundreds of thousands of short lines, so they are straightened where that can't be seen (`tolerance`), and a
/// very big one takes several layers as one.
public struct SupportShell: Equatable, Sendable {
    /// Three floats for each corner, mm.
    public private(set) var positions: [Float] = []
    public private(set) var normals: [Float] = []
    public private(set) var indices: [UInt32] = []

    public var isEmpty: Bool { indices.isEmpty }

    /// How far a straightened line may stray from the one that is printed (mm): far less than its width.
    static let tolerance: Float = 0.06
    /// About how many corners of lines are drawn at the most, all supports together.
    public static let budget = 120_000

    /// `move`: how far each one goes from where the slicer had it.
    public init(_ all: [(supports: PrintSupports, move: SIMD3<Float>)], budget: Int = SupportShell.budget) {
        let lines = all.map { Self.lines(of: $0.supports.paths) }
        let corners = lines.reduce(0) { $0 + $1.reduce(0) { $0 + $1.points.count } }
        let every = Int32(max(1, (Double(corners) / Double(max(1, budget))).rounded(.up)))
        for (one, runs) in zip(all, lines) {
            for run in runs where run.isSheet || run.layer % every == every - 1 || run.layer == 0 {
                // One that stands for the layers under it reaches down over them, but not into the bed.
                let z = run.points[0].z, height = min(run.isSheet || run.layer == 0 ? run.height : run.height * Float(every), z)
                add(run.points.map { $0 + one.move }, width: run.width, height: height)
            }
        }
    }

    /// `isSheet`: part of the thin closed sheet the body lies on, which has every layer drawn.
    private struct Line { var points: [SIMD3<Float>]; var width: Float; var height: Float; var layer: Int32; var isSheet: Bool }

    /// The moves that follow on from one another as one line each, straightened.
    private static func lines(of p: GCodeToolpaths) -> [Line] {
        var out: [Line] = [], i = 0
        while i < p.count {
            var points = [p[i].start, p[i].end], k = i + 1
            while k < p.count, p.layers[k] == p.layers[i], p.widths[k] == p.widths[i], p.features[k] == p.features[i], p[k].start == points[points.count - 1] {
                points.append(p[k].end)
                k += 1
            }
            if p.layers[i] >= 0, p.widths[i] > 0, p.heights[i] > 0 {
                out.append(Line(points: straightened(points), width: p.widths[i], height: p.heights[i], layer: p.layers[i],
                                isSheet: p.features[i] == .supportInterface))
            }
            i = k
        }
        return out
    }

    /// Leaves out the points that lie on the straight line between their neighbours, to within the tolerance.
    static func straightened(_ p: [SIMD3<Float>]) -> [SIMD3<Float>] {
        guard p.count > 2 else { return p }
        var out = [p[0]], from = 0, to = 1
        while to < p.count - 1 {
            // As long as everything skipped stays near the line to the next point, that one is tried.
            let a = p[from], b = p[to + 1], d = b - a, length = (d * d).sum()
            let fits = to - from < 40 && (from + 1...to).allSatisfy { n in
                let v = p[n] - a, t = length > 0 ? min(max((v * d).sum() / length, 0), 1) : 0, off = v - d * t
                return (off * off).sum() <= tolerance * tolerance
            }
            if !fits { out.append(p[to]); from = to }
            to += 1
        }
        out.append(p[p.count - 1])
        return out
    }

    private mutating func add(_ p: [SIMD3<Float>], width: Float, height: Float) {
        let n = p.count, base = UInt32(positions.count / 3)
        guard n > 1 else { return }
        let closed = n > 3 && p[0].x == p[n - 1].x && p[0].y == p[n - 1].y
        /// To the left of the way from one point to the next.
        func left(_ i: Int) -> SIMD2<Float>? {
            let d = SIMD2(p[i + 1].x - p[i].x, p[i + 1].y - p[i].y), l = (d * d).sum().squareRoot()
            return l > 1e-6 ? SIMD2(-d.y, d.x) / l : nil
        }
        for i in 0..<n {
            let before = i > 0 ? left(i - 1) : closed ? left(n - 2) : nil, after = i < n - 1 ? left(i) : closed ? left(0) : nil
            let one = before ?? after ?? SIMD2(1, 0), other = after ?? before ?? SIMD2(1, 0)
            var side = one + other
            let l = (side * side).sum().squareRoot()
            side = l > 1e-3 ? side / l : one
            // At a bend the edge lies further out, so the bar keeps its width; not without end at a sharp one.
            let out = side * (width / 2 / max((side * one).sum(), 0.5))
            for (sign, up) in [(Float(1), false), (1, true), (-1, false), (-1, true)] {
                corner(p[i], out * sign, up ? 0 : -height, SIMD3(side.x * sign, side.y * sign, 0))
            }
            corner(p[i], out, 0, SIMD3(0, 0, 1))
            corner(p[i], -out, 0, SIMD3(0, 0, 1))
        }
        for i in 0..<UInt32(n - 1) {
            let a = base + 6 * i, b = a + 6
            quad(a, a + 1, b + 1, b)          // the left side
            quad(a + 3, a + 2, b + 2, b + 3)  // the right one
            quad(a + 4, a + 5, b + 5, b + 4)  // the top
        }
        if !closed {
            quad(base, base + 2, base + 3, base + 1)
            let e = base + 6 * UInt32(n - 1)
            quad(e, e + 1, e + 3, e + 2)
        }
    }

    private mutating func corner(_ p: SIMD3<Float>, _ across: SIMD2<Float>, _ up: Float, _ n: SIMD3<Float>) {
        positions.append(p.x + across.x); positions.append(p.y + across.y); positions.append(p.z + up)
        normals.append(n.x); normals.append(n.y); normals.append(n.z)
    }

    private mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) {
        indices.append(a); indices.append(b); indices.append(c)
        indices.append(a); indices.append(c); indices.append(d)
    }
}
