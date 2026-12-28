// Sliced beads as triangles: each run of joined extrusion moves becomes one squashed tube with rounded ends.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import simd

/// The beads of a sliced body as a triangle mesh the renderer draws like a body's faces. A bead is a stadium in cross-section
/// (as wide as its line, as tall as its layer, flat where it rests on the layer below and rounded at its sides, the way a
/// squashed FDM bead is), swept along its moves. Moves that follow on from one another in a layer are one tube, mitred at
/// gentle bends and turned round at sharp corners, so a wall is one smooth bead; where a run stops (the seam, where a loop
/// starts and ends, or the end of a top surface line) the tube is closed by a rounded end, which leaves the small notch a
/// real seam has.
struct BeadMesh: Sendable {
    /// Positions and normals; the ids are 0 and filled in when the mesh is uploaded for a body.
    var vertices: [FaceVertex] = []
    /// For each vertex, the way across its bead to the next line beside it (xyz, a unit vector as signed bytes) and what the bead
    /// is (w: 1 a wall, whose beads lie stacked a layer apart; 2 a line of a flat surface, whose lines lie side by side). From it
    /// the shader works out how many pixels apart the beads are on screen: far away, where they are a pixel or two apart, their
    /// ridges would shimmer as moiré, so there it shows the body's smooth face instead.
    var beside: [SIMD4<Int8>] = []
    static let wall: Int8 = 1
    static let surfaceLine: Int8 = 2
    var indices: [UInt32] = []
    /// The first indices are the beads seen from outside the part; the rest (from here) the beads inside it.
    var outerIndexCount = 0
    var outerSegments = 0
    var innerSegments = 0

    /// Corners round each rounded side of the stadium, from its bottom to its top: 5 puts one at the bead's widest point and
    /// gives 10 round the bead.
    static let halfSides = 5
    static var ringSize: Int { 2 * halfSides }

    /// The mesh of the outside beads and, when given, the inside ones after them (drawn only where they show through a
    /// translucent filament).
    /// `painted`: the body, when it has faces of their own colour; its outside beads are cut where they pass from one face to the
    /// next, so a colour ends at its face's edge.
    static func make(_ outer: GCodeToolpaths, inner: GCodeToolpaths? = nil, painted: Mesh? = nil) -> BeadMesh {
        var b = Builder()
        b.reserve(segments: outer.count + (inner?.count ?? 0))
        b.add(painted.map { outer.divided(at: faceCuts(outer, on: $0)) } ?? outer)
        var m = BeadMesh()
        m.outerIndexCount = b.indices.count
        m.outerSegments = outer.count
        if let inner {
            b.add(inner)
            m.innerSegments = inner.count
        }
        m.vertices = b.vertices
        m.beside = b.beside
        m.indices = b.indices
        return m
    }

    /// The lines that fill a flat surface lie side by side; everything else is a wall, stacked layer on layer.
    static func isWall(_ f: GCodeToolpaths.Feature) -> Bool {
        switch f {
        case .topSurface, .bottomSurface, .ironing, .bridge, .internalSolidInfill, .sparseInfill: false
        default: true
        }
    }

    /// One corner of the bead's cross-section: where it is (across, up from the bead's middle) and its normal there.
    private struct Corner { var s, t, ns, nt: Float }

    private struct Builder {
        var vertices: [FaceVertex] = []
        var beside: [SIMD4<Int8>] = []
        var indices: [UInt32] = []
        /// What the bead being swept is (BeadMesh.wall or .surfaceLine).
        private var kind: Int8 = BeadMesh.wall
        /// The cross-section of the beads being swept, made again only when the line width or layer height changes.
        private var profile: [Corner] = []
        private var profileSize = SIMD2<Float>(-1, -1)

        /// A bend gentler than this is mitred (one ring, widened to keep the bead's width); a sharper one is turned round in
        /// steps of `roundStep`, like the nozzle going round a corner.
        static let mitreLimit: Float = cos(35 * .pi / 180)
        static let roundStep: Float = 45 * .pi / 180
        /// The rings of a rounded end, from the full bead at the path's end point to its tip: how far round the end each is.
        /// Few, as a part has thousands of ends (every top surface line has two) and an end is only half a line long.
        static let capAngles: [Float] = [0, 55, 90].map { $0 * .pi / 180 }
        /// The top and bottom of a bead are a touch domed rather than flat (the plastic swells a little between the nozzle and
        /// the layer below), which is what makes each line of a top surface catch the light on its own.
        static let dome: Float = 12 * .pi / 180
        /// The cross-section is a hair taller than its layer, so beads stacked one on the other overlap rather than meeting
        /// along one line, which could let a pixel through between them.
        static let overlap: Float = 1.03
        /// How long a piece of a move at 45° to the axes may be, in line widths, before it is cut (see `sweep`).
        static let slantedReach: Float = 6

        mutating func reserve(segments: Int) {
            // About a ring and a half of corners and two rings of triangles per move, with the ends and corners.
            let rings = segments * 3 / 2
            vertices.reserveCapacity(rings * BeadMesh.ringSize)
            beside.reserveCapacity(rings * BeadMesh.ringSize)
            indices.reserveCapacity(rings * BeadMesh.ringSize * 6)
        }

        private mutating func setProfile(width w: Float, height h: Float) {
            guard SIMD2(w, h) != profileSize else { return }
            profileSize = SIMD2(w, h)
            let r = h / 2, rUp = r * Self.overlap
            let c = max(w / 2 - r, 0)  // the half width of the flat top and bottom
            var corners: [Corner] = []
            let k = BeadMesh.halfSides
            for side in [Float(1), -1] {  // the right rounded side from bottom to top, then the left one from top to bottom
                for i in 0..<k {
                    let a = -Float.pi / 2 + Float.pi * Float(i) / Float(k - 1)
                    let ca = side > 0 ? cos(a) : -cos(a), sa = side > 0 ? sin(a) : -sin(a)
                    var n = SIMD2(ca, sa)
                    if i == 0 || i == k - 1 { n = SIMD2(side * sin(Self.dome), (sa > 0 ? 1 : -1) * cos(Self.dome)) }
                    corners.append(Corner(s: side * c + r * ca, t: rUp * sa, ns: n.x, nt: n.y))
                }
            }
            profile = corners
        }

        /// Whether segment b carries on the bead of segment a: the next move of the same feature and line, from where a ended.
        private static func follows(_ t: GCodeToolpaths, _ a: Int, _ b: Int) -> Bool {
            guard t.layers[a] == t.layers[b], t.features[a] == t.features[b],
                  abs(t.widths[a] - t.widths[b]) < 0.005, abs(t.heights[a] - t.heights[b]) < 0.005 else { return false }
            let p = t.points
            return abs(p[6 * a + 3] - p[6 * b]) < 1e-4 && abs(p[6 * a + 4] - p[6 * b + 1]) < 1e-4 && abs(p[6 * a + 5] - p[6 * b + 2]) < 1e-4
        }

        mutating func add(_ t: GCodeToolpaths) {
            let p = t.points
            var i = 0
            var path: [SIMD3<Float>] = []
            while i < t.count {
                var j = i
                while j + 1 < t.count, Self.follows(t, j, j + 1) { j += 1 }
                path.removeAll(keepingCapacity: true)
                path.append(SIMD3(p[6 * i], p[6 * i + 1], p[6 * i + 2]))
                for k in i...j {
                    let e = SIMD3(p[6 * k + 3], p[6 * k + 4], p[6 * k + 5])
                    if simd_distance(e, path[path.count - 1]) > 1e-4 { path.append(e) }  // a move that goes nowhere adds nothing
                }
                // A layer height or line width the slicer did not say (0) falls back to the usual 0.2 mm layer and 0.4 mm nozzle.
                let w = t.widths[i] > 0.01 ? t.widths[i] : 0.4, h = t.heights[i] > 0.01 ? t.heights[i] : 0.2
                kind = BeadMesh.isWall(t.features[i]) ? BeadMesh.wall : BeadMesh.surfaceLine
                if path.count >= 2 { sweep(path, width: w, height: h) }
                i = j + 1
            }
        }

        /// One bead along a run of points (the nozzle's path, at the top of the bead), closed by rounded ends.
        private mutating func sweep(_ path: [SIMD3<Float>], width w: Float, height h: Float) {
            setProfile(width: w, height: h)
            var directions: [SIMD3<Float>] = []
            directions.reserveCapacity(path.count - 1)
            for k in 0..<(path.count - 1) { directions.append(simd_normalize(path[k + 1] - path[k])) }
            var last: UInt32?
            func link(_ ring: UInt32) {
                if let last { connect(last, ring) }
                last = ring
            }
            // A long move at a slant to the axes (a top skin's lines run at 45°) is cut into shorter lengths. Drawn, it looks the
            // same; but the path tracer finds triangles by their boxes, which stand square to the axes, and the box of a long
            // slanted sliver holds hundreds of its neighbours: every ray near it would have to try them all.
            func cut(_ k: Int) {
                let d = path[k + 1] - path[k], length = simd_length(d)
                let slant = abs(directions[k].x * directions[k].y)
                let pieces = min(Int((length * slant / (Self.slantedReach * w)).rounded(.up)), 64)
                guard pieces > 1 else { return }
                for s in 1..<pieces { link(ring(path[k] + d * (Float(s) / Float(pieces)), directions[k], h: h)) }
            }
            for a in Self.capAngles.reversed() { link(ring(path[0], directions[0], h: h, cap: -a)) }
            cut(0)
            for k in 1..<(path.count - 1) {
                defer { cut(k) }
                let a = directions[k - 1], b = directions[k]
                let c = simd_dot(a, b)
                if c > Self.mitreLimit {
                    // One ring along the bend's bisector, widened so the bead keeps its width through the bend.
                    link(ring(path[k], simd_normalize(a + b), h: h, widen: 1 / ((1 + c) / 2).squareRoot()))
                } else {
                    // Round the corner: rings turning from one move's direction to the next about the corner point.
                    let from = atan2(a.y, a.x)
                    var turn = atan2(b.y, b.x) - from
                    if turn > .pi { turn -= 2 * .pi } else if turn <= -.pi { turn += 2 * .pi }
                    let steps = max(Int((abs(turn) / Self.roundStep).rounded(.up)), 1)
                    for s in 0...steps {
                        let f = Float(s) / Float(steps)
                        let angle = from + turn * f
                        let d = SIMD3(cos(angle), sin(angle), a.z + (b.z - a.z) * f)
                        link(ring(path[k], simd_normalize(d), h: h))
                    }
                }
            }
            for a in Self.capAngles { link(ring(path[path.count - 1], directions[directions.count - 1], h: h, cap: a)) }
        }

        /// A ring of the bead's corners round `point` (on the nozzle's path), facing along `tangent`. `widen` stretches it
        /// across (a mitre); `cap` (radians, minus at the start) puts it on a rounded end, that far round toward its tip.
        /// Returns the index of its first vertex.
        private mutating func ring(_ point: SIMD3<Float>, _ tangent: SIMD3<Float>, h: Float, widen: Float = 1, cap: Float = 0) -> UInt32 {
            var side = simd_cross(tangent, SIMD3(0, 0, 1))
            side = simd_length(side) > 1e-6 ? simd_normalize(side) : SIMD3(1, 0, 0)
            let up = simd_normalize(simd_cross(side, tangent))
            let shrink = cos(cap), along = sin(cap)
            // The nozzle's path is the top of the bead; its middle is half a layer lower. A rounded end reaches half a line on.
            let centre = point - up * (h / 2) + tangent * (along * profileSize.x / 2)
            let first = UInt32(vertices.count)
            let across = SIMD4(Int8((side.x * 127).rounded()), Int8((side.y * 127).rounded()), Int8((side.z * 127).rounded()), kind)
            for corner in profile {
                let p = centre + side * (corner.s * widen * shrink) + up * (corner.t * shrink)
                let n = simd_normalize((side * corner.ns + up * corner.nt) * shrink + tangent * along)
                vertices.append(FaceVertex(px: p.x, py: p.y, pz: p.z, nx: n.x, ny: n.y, nz: n.z, id: 0))
                beside.append(across)
            }
            return first
        }

        /// The band of triangles between two rings.
        private mutating func connect(_ a: UInt32, _ b: UInt32) {
            let n = UInt32(BeadMesh.ringSize)
            for j in 0..<n {
                let a0 = a + j, a1 = a + (j + 1) % n, b0 = b + j, b1 = b + (j + 1) % n
                indices.append(contentsOf: [a0, b0, a1, a1, b0, b1])
            }
        }
    }
}
