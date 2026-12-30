// What a mold needs to know about the body, read from its mesh: which faces the halves can let go of when they are pulled apart (the
// pull direction is the parting plane's normal: the half in front goes forwards, the half behind goes backwards), and where air would be
// trapped while pouring (the peaks of the body along "up"). Both are pure functions of a mesh, so they are cheap to test and to run
// again after every change of the part.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd

/// Whether the body's faces can be released from the two halves.
public struct MoldAnalysis: Sendable, Equatable {
    public enum Release: String, Sendable { case free, noDraft, undercut }

    /// Each face of the body (by its persistent name) and how it releases. A face is judged by its share: an undercut part of a face
    /// makes it an undercut only when it is more than a sliver, so a curved face that merely meets the parting plane is not.
    public var faces: [String: Release] = [:]
    public var totalArea = 0.0
    /// The area (mm²) that can not be released (it faces back against the pull), and the area that has no draft (parallel to it).
    public var undercutArea = 0.0
    public var noDraftArea = 0.0
    public var undercutFaces: [String] = []
    public var noDraftFaces: [String] = []

    public init() {}

    public var undercutShare: Double { totalArea > 0 ? undercutArea / totalArea : 0 }
    public var noDraftShare: Double { totalArea > 0 ? noDraftArea / totalArea : 0 }
    /// More than a speck of the surface can not be released.
    public var hasUndercuts: Bool { undercutArea > 1 && undercutShare > 0.005 }

    /// A face has a draft when its normal leans this far (degrees) towards the way the half is pulled.
    public static let draftDegrees = 1.0
    /// A face leaning this far (degrees) the wrong way is an undercut; less is the mesh's own roughness.
    public static let undercutDegrees = 1.0

    /// Where to part a body: the axis, and how far (mm) from the middle of its box, that leave the least undercut. Among axes that are about
    /// as good (within half a per cent of the surface) the one with the shortest extent, so the halves meet over the body's biggest outline.
    public static func bestSeam(_ mesh: Mesh, bounds: (min: SIMD3<Double>, max: SIMD3<Double>)) -> (axis: MoldAxis, offset: Double) {
        let ext = bounds.max - bounds.min
        let scored = MoldAxis.allCases.map { axis in (axis: axis, spot: bestOffset(mesh, across: axis, bounds: bounds)) }
        let least = scored.map(\.spot.undercut).min() ?? 0
        let good = scored.filter { $0.spot.undercut <= least + 0.005 * $0.spot.total }
        return good.min { ext[$0.axis.index] < ext[$1.axis.index] }.map { ($0.axis, $0.spot.offset) } ?? (.z, 0)
    }

    /// How far from the middle a seam across `axis` catches the least, with the area that still catches and the whole one. The middle where
    /// that is about as good. A foot with a post on it opens at the foot, not halfway up, where the foot's own top would catch.
    public static func bestOffset(_ mesh: Mesh, across axis: MoldAxis, bounds: (min: SIMD3<Double>, max: SIMD3<Double>))
        -> (offset: Double, undercut: Double, total: Double) {
        let k = axis.index, middle = (bounds.min[k] + bounds.max[k]) / 2, lean = sin(undercutDegrees * .pi / 180)
        let p = mesh.positions
        func point(_ i: UInt32) -> SIMD3<Double> { SIMD3(Double(p[Int(i) * 3]), Double(p[Int(i) * 3 + 1]), Double(p[Int(i) * 3 + 2])) }
        // What looks up catches once the seam is above its lowest point, what looks down until the seam is above its highest.
        var total = 0.0, catching = 0.0
        var steps: [(at: Double, change: Double)] = []
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let a = point(mesh.indices[t]), b = point(mesh.indices[t + 1]), c = point(mesh.indices[t + 2])
            let outer = simd_cross(b - a, c - a), twice = simd_length(outer)
            guard twice > 1e-12 else { continue }
            total += twice / 2
            if outer[k] > lean * twice {
                steps.append((min(a[k], b[k], c[k]), twice / 2))
            } else if outer[k] < -lean * twice {
                steps.append((max(a[k], b[k], c[k]), -twice / 2)); catching += twice / 2
            }
        }
        steps.sort { $0.at < $1.at }
        // The seam has to cut through the body: 0.5 mm of it on each side at least.
        let low = bounds.min[k] + 0.5, high = bounds.max[k] - 0.5
        guard high > low else { return (0, catching, total) }
        var stretches: [(from: Double, to: Double, catching: Double)] = []
        var from = low
        for s in steps {
            let to = min(max(s.at, low), high)
            if to - from > 1e-3 { stretches.append((from, to, catching)); from = to }
            catching += s.change
        }
        if high - from > 1e-3 { stretches.append((from, high, catching)) }
        let least = stretches.map(\.catching).min() ?? 0, enough = least + 0.005 * total
        let here = stretches.first { middle >= $0.from && middle <= $0.to }?.catching ?? .infinity
        if here <= enough { return (0, here, total) }
        // Stretches as good as each other that touch are one. The nearest to the middle with room on both sides, else the longest.
        var runs: [(from: Double, to: Double)] = []
        for s in stretches where s.catching <= enough {
            if let last = runs.last, s.from - last.to < 1e-6 { runs[runs.count - 1].to = s.to } else { runs.append((s.from, s.to)) }
        }
        func away(_ r: (from: Double, to: Double)) -> Double { max(r.from - middle, middle - r.to, 0) }
        guard let run = runs.filter({ $0.to - $0.from >= 1 }).min(by: { away($0) < away($1) }) ?? runs.max(by: { $0.to - $0.from < $1.to - $1.from })
        else { return (0, here, total) }
        let room = min(1, (run.to - run.from) / 2)
        let at = min(max(middle, run.from + room), run.to - room)
        let rounded = ((at - middle) * 10).rounded() / 10
        let offset = middle + rounded > run.from && middle + rounded < run.to ? rounded : at - middle
        return (offset, least, total)
    }

    /// Reads a body's mesh against a parting plane (a point on it and its normal, along which the half in front is pulled). With a second
    /// plane (`cross`, a four-piece mold) each piece is pulled out away from both planes, in any direction between the two, so a face
    /// that leans back against one pull can still let go sideways. `cores`: bits of the mold inside a hollow body, beyond the plane but part
    /// of the half before it, and the way they are pulled out.
    public static func analyse(_ mesh: Mesh, partingPoint: SIMD3<Double>, normal: SIMD3<Double>,
                               cross: (point: SIMD3<Double>, normal: SIMD3<Double>)? = nil,
                               cores: [(mesh: Mesh, pull: SIMD3<Double>)] = []) -> MoldAnalysis {
        let boxes = cores.map { core -> (lo: SIMD3<Double>, hi: SIMD3<Double>) in
            let q = core.mesh.positions
            return stride(from: 0, to: q.count - 2, by: 3).reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { box, i in
                let c = SIMD3(Double(q[i]), Double(q[i + 1]), Double(q[i + 2]))
                return (simd_min(box.0, c), simd_max(box.1, c))
            }
        }
        /// The way the core that touches the surface here is pulled, if one does.
        func core(at p: SIMD3<Double>, facing n: SIMD3<Double>) -> SIMD3<Double>? {
            let out = p + n * 0.15  // clear of the surface as drawn
            for (c, box) in zip(cores, boxes) where simd_reduce_min(simd_min(out - box.lo, box.hi - out)) >= 0 {
                if MeshGap.turns(c.mesh, around: out) > 0.5 { return c.pull }
            }
            return nil
        }
        var out = MoldAnalysis()
        let drafted = sin(draftDegrees * .pi / 180), wrong = -sin(undercutDegrees * .pi / 180)
        let n = simd_normalize(normal)
        let m = cross.map { simd_normalize($0.normal) }
        let p = mesh.positions, v = mesh.normals
        var area = [Double](repeating: 0, count: mesh.faceNames.count)
        var under = area, flat = area
        let hasNormals = v.count == p.count
        func point(_ i: Int) -> SIMD3<Double> { SIMD3(Double(p[i * 3]), Double(p[i * 3 + 1]), Double(p[i * 3 + 2])) }
        func vertexNormal(_ i: Int) -> SIMD3<Double> { SIMD3(Double(v[i * 3]), Double(v[i * 3 + 1]), Double(v[i * 3 + 2])) }
        for t in 0..<(mesh.indices.count / 3) {
            let i = Int(mesh.indices[t * 3]), j = Int(mesh.indices[t * 3 + 1]), k = Int(mesh.indices[t * 3 + 2])
            let a = point(i), b = point(j), c = point(k)
            let outer = simd_cross(b - a, c - a)
            let twice = simd_length(outer)
            guard twice > 1e-12 else { continue }
            // The surface's own normal where the mesh has them (exact on a curved face), else the triangle's, turned outwards.
            var normalHere = outer / twice
            if hasNormals {
                let average = vertexNormal(i) + vertexNormal(j) + vertexNormal(k)
                if simd_length(average) > 1e-9 { normalHere = simd_normalize(average) }
            }
            let centroid = (a + b + c) / 3
            let above = simd_dot(centroid - partingPoint, n)
            var release = above >= 0 ? n : -n  // the half this bit of surface sits in is pulled this way
            if abs(above) < 2e-3, abs(simd_dot(normalHere, n)) > 0.999 {
                release = simd_dot(normalHere, n) > 0 ? n : -n  // it lies in the plane: the half it looks at lifts straight off it
            } else if !cores.isEmpty, let pull = core(at: centroid, facing: outer / twice) { release = pull }
            var lean = simd_dot(normalHere, release)
            if let cross, let m {
                let release2 = simd_dot(centroid - cross.point, m) >= 0 ? m : -m
                let sideways = simd_dot(normalHere, release2)
                // The best direction between the two pulls: across both when the face looks towards both, else the better one.
                lean = lean > 0 && sideways > 0 ? (lean * lean + sideways * sideways).squareRoot() : max(lean, sideways)
            }
            let f = Int(mesh.triangleFace[t])
            guard f < area.count else { continue }
            let a2 = twice / 2
            area[f] += a2
            if lean < wrong { under[f] += a2 } else if lean < drafted { flat[f] += a2 }
        }
        for (f, name) in mesh.faceNames.enumerated() where area[f] > 0 {
            out.totalArea += area[f]
            out.undercutArea += under[f]
            out.noDraftArea += flat[f]
            if under[f] > max(0.01 * area[f], 0.3) {
                out.faces[name] = .undercut; out.undercutFaces.append(name)
            } else if flat[f] > 0.25 * area[f] {
                out.faces[name] = .noDraft; out.noDraftFaces.append(name)
            } else {
                out.faces[name] = .free
            }
        }
        return out
    }
}

/// Where air gets trapped while the mold is filled: the peaks of the body along "up" (the top of every lobe that rises out of a lower
/// surface). The gate goes in at the highest one; each of the others wants a vent.
public enum MoldVents {
    /// The peaks of `mesh` along `up`, most prominent first, without the one at `gate` (and the ones that lie across `gateRadius + 2` mm of it).
    /// A peak counts when it stands at least `prominence` mm above the lowest saddle that joins it to a higher one (a body's own
    /// tessellation roughness never does), and peaks closer than 5 mm to a higher one are one.
    public static func suggest(_ mesh: Mesh, up: SIMD3<Double>, gate: SIMD3<Double>, gateRadius: Double, maxCount: Int = 4,
                               prominence: Double? = nil) -> [SIMD3<Double>] {
        let u = simd_normalize(up)
        let count = mesh.positions.count / 3
        guard count > 3, !mesh.indices.isEmpty else { return [] }
        func point(_ i: Int) -> SIMD3<Double> { SIMD3(Double(mesh.positions[i * 3]), Double(mesh.positions[i * 3 + 1]), Double(mesh.positions[i * 3 + 2])) }

        // Weld the vertices that lie in the same place (every face has its own), so the surface is one graph.
        var weldedIndex: [SIMD3<Int32>: Int] = [:]
        var welded = [Int](repeating: 0, count: count)
        var positions: [SIMD3<Double>] = []
        for i in 0..<count {
            let q = point(i)
            let key = SIMD3<Int32>(Int32((q.x * 1000).rounded()), Int32((q.y * 1000).rounded()), Int32((q.z * 1000).rounded()))
            if let id = weldedIndex[key] { welded[i] = id } else {
                welded[i] = positions.count; weldedIndex[key] = positions.count; positions.append(q)
            }
        }
        let n = positions.count
        var neighbours = [[Int]](repeating: [], count: n)
        for t in 0..<(mesh.indices.count / 3) {
            let a = welded[Int(mesh.indices[t * 3])], b = welded[Int(mesh.indices[t * 3 + 1])], c = welded[Int(mesh.indices[t * 3 + 2])]
            for (x, y) in [(a, b), (b, c), (c, a)] where x != y { neighbours[x].append(y); neighbours[y].append(x) }
        }
        let height = positions.map { simd_dot($0, u) }
        let range = (height.max() ?? 0) - (height.min() ?? 0)
        let needed = prominence ?? max(1.0, 0.03 * range)

        // Peaks and their prominence: walk down from the top, merging the regions that meet; when two meet, the lower peak has been
        // as prominent as the drop from it to where they met.
        let order = (0..<n).sorted { height[$0] > height[$1] }
        var parent = Array(0..<n)
        let peak = Array(0..<n)  // the highest vertex of a region, kept at its root
        var seen = [Bool](repeating: false, count: n)
        var found: [(vertex: Int, prominence: Double)] = []
        func root(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        for v in order {
            seen[v] = true
            for w in neighbours[v] where seen[w] {
                let a = root(v), b = root(w)
                guard a != b else { continue }
                let (high, low) = height[peak[a]] >= height[peak[b]] ? (a, b) : (b, a)
                found.append((peak[low], height[peak[low]] - height[v]))
                parent[low] = high
            }
        }
        let top = order.first.map { peak[root($0)] } ?? 0
        // The highest peak is a vent too when the gate was put well below it (somewhere else); a gate on a flat top is on the highest.
        if height[top] - simd_dot(gate, u) > max(0.5, needed * 0.5) { found.append((top, .infinity)) }
        var chosen: [SIMD3<Double>] = []
        func across(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { simd_length((a - b) - simd_dot(a - b, u) * u) }
        for candidate in found.sorted(by: { $0.prominence > $1.prominence }) where candidate.prominence >= needed {
            // A flat top is one peak whose "highest vertex" is any corner of it: the vent goes in the middle of the flat.
            var at = positions[candidate.vertex]
            let level = height[candidate.vertex] - 0.05
            var sum = SIMD3<Double>.zero, flat = 0.0
            for (i, q) in positions.enumerated() where height[i] >= level && simd_length(q - at) < 12 { sum += q; flat += 1 }
            if flat > 1 { at = sum / flat }
            if across(at, gate) < gateRadius + 2 { continue }
            if chosen.contains(where: { simd_length($0 - at) < 5 }) { continue }
            chosen.append(at)
            if chosen.count == maxCount { break }
        }
        if chosen.count < maxCount, let far = acrossRing(positions, neighbours, height, up: u, gate: gate),
           across(far, gate) >= gateRadius + 2, !chosen.contains(where: { simd_length($0 - far) < 12 }) { chosen.append(far) }
        return chosen
    }

    /// Where the casting meets again in a ring: poured in at one place of a level top that runs round a wide hole, it goes both ways and shuts
    /// the air in on the far side. Nil when the top is no such ring. (A plate with a screw hole isn't one.)
    private static func acrossRing(_ positions: [SIMD3<Double>], _ neighbours: [[Int]], _ height: [Double], up u: SIMD3<Double>,
                                   gate: SIMD3<Double>) -> SIMD3<Double>? {
        guard let most = height.max() else { return nil }
        let level = Set(height.indices.filter { height[$0] >= most - 0.05 })
        // The top as points along its edges: a straight side has corners only at its ends.
        var points: [SIMD3<Double>] = []
        for i in level {
            for j in neighbours[i] where j > i && level.contains(j) {
                let steps = max(1, min(200, Int(simd_distance(positions[i], positions[j]))))
                for k in 0...steps { points.append(positions[i] + (positions[j] - positions[i]) * Double(k) / Double(steps)) }
            }
        }
        guard let first = points.first else { return nil }
        let lo = points.reduce(first, simd_min), hi = points.reduce(first, simd_max), middle = (lo + hi) / 2
        let x = simd_normalize(simd_cross(u, abs(u.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))), y = simd_cross(u, x)
        var sectors = [Bool](repeating: false, count: 24), near = Double.infinity, far = 0.0
        for p in points {
            let a = simd_dot(p - middle, x), b = simd_dot(p - middle, y), r = (a * a + b * b).squareRoot()
            near = min(near, r); far = max(far, r)
            sectors[min(23, Int((atan2(b, a) + .pi) / (2 * .pi) * 24))] = true
        }
        guard far > 15, near > 0.5 * far, !sectors.contains(false) else { return nil }
        // Straight across from the pour hole, in the middle of the ring there.
        let way = middle - gate, flat = way - simd_dot(way, u) * u
        guard simd_length(flat) > 1 else { return nil }
        let out = simd_normalize(flat), side = simd_cross(u, out)
        let there = points.filter { simd_dot($0 - middle, out) > 0 && abs(simd_dot($0 - middle, side)) < 0.15 * far }.map { simd_dot($0 - middle, out) }
        guard let a = there.min(), let b = there.max() else { return nil }
        return middle + out * (a + b) / 2
    }
}
