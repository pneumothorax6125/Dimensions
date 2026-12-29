// A printed part is not solid: walls and top and bottom layers of full plastic round a sparse infill. This says how thick that
// skin is and how stiff the inside, and works out for each element of the mesh how much of it is skin and where in it.
//
// The skin is under a millimetre and an element several, so the mesh is not made fine enough to follow it. Instead each
// element's stiffness is added up over what is really at each spot of it: a quadratic element's strain runs straight across it,
// so all that counts is the stiffness's zeroth to second moments (∫ s λi λj, see Tet10Element.stiffness). A hollow beam one
// element deep then bends as the beam formula says.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Dispatch
import simd

/// The skin and inside of a print.
public struct PrintFill: Sendable, Equatable {
    /// mm of solid plastic from an upright side in (walls × line width).
    public var walls: Double
    /// mm of solid plastic under a top face and over a bottom face (layers × layer height).
    public var top: Double, bottom: Double
    /// How full the inside is, 0 to 1.
    public var infill: Double
    /// How many walls, for the panel's words.
    public var wallLoops: Int
    /// The spots printed solid. The walls the slicer lays round them inside the part are not counted, which is on the careful side.
    public var solidSpots: [SolidSpot] = []

    public init(wallLoops: Int, lineWidth: Double, top: Double, bottom: Double, infill: Double) {
        self.wallLoops = wallLoops
        walls = Double(wallLoops) * lineWidth
        self.top = top; self.bottom = bottom
        self.infill = min(max(infill, 0), 1)
    }

    /// Printed full: nothing to work out.
    public var isSolid: Bool { infill >= 0.995 }

    /// The infill's stiffness and strength as a share of the solid plastic's: infill².
    ///
    /// A DESIGN VALUE, NOT MEASURED. Gibson and Ashby's cellular solids lie between density² (a foam whose cell walls bend)
    /// and about a third of the density (a truss whose bars only stretch); printed infill sits in between, by pattern and
    /// direction. The square is on the careful side for stiffness: it leaves the walls to carry the load. Strength is cut by
    /// the same share, so a spot of infill gives way at the same strain as the walls, and the stress the solver reports is
    /// everywhere the plastic's own, to set against the filament's strength. Not modelled: a wall buckling between the
    /// infill's lines, and a point load pressing a thin top through.
    public var core: Double { isSolid ? 1 : max(infill * infill, 1e-4) }

    /// The infill's lines lie over each other in every layer (a grid, triangles, a honeycomb) and grow into upright walls. Pulled the
    /// way the print is built up those walls only stretch, so they carry with all of the density, not its square, and slid along that
    /// way with half of it: Gibson and Ashby's honeycomb along its cells (E = density · Es exactly, G at most density / 2 · Gs for a
    /// square one). Patterns that wander or cross from layer to layer (gyroid, cubic, lines) keep the square.
    public var uprightInfill = false

    /// The ways straight infill walls run on the bed, in degrees from the bed's X: Bambu Studio's grid at 45° and across. Pulled along one of
    /// them that family of walls only stretches too, and carries with its own share of the density (half, for a grid's two). Between them the
    /// walls fold, which `core` stands for. Empty for a pattern with no walls running straight through (a honeycomb).
    public var infillLines: [Double] = [45, 135]

    /// What upright infill walls add to the inside's stiffness over `core`; nil when they add nothing.
    public struct Ribs: Sendable {
        /// The way the print is built up.
        var up: SIMD3<Double>
        /// Shares of solid plastic's stiffness, over `core`: pulled along `up`, and slid along it.
        var pull: Double, slide: Double
        /// The ways the walls run, and each family's share over `core`, pulled along itself.
        var lines: [SIMD3<Double>], along: Double
        /// `core`, to tell the skin's part of an element's moments from the inside's.
        var core: Double
    }

    /// `up`: the way the print is built up. The part lies on the bed as the shortest turn brings it there, which is how Print lays it.
    public func ribs(up: SIMD3<Double>) -> Ribs? {
        guard uprightInfill, !isSolid, infill > core else { return nil }
        let up = simd_normalize(up), z = SIMD3<Double>(0, 0, 1)
        let back = up.z < -0.999_999 ? simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0)) : simd_quatd(from: z, to: up)
        let lines = infillLines.map { back.act(SIMD3(cos($0 * .pi / 180), sin($0 * .pi / 180), 0)) }
        return Ribs(up: up, pull: infill - core, slide: max(infill / 2 - core, 0), lines: lines,
                    along: max(infill / Double(max(lines.count, 1)) - core, 0), core: core)
    }

    /// How deep the skin is, mm, square to a face with this normal, printed with `up` up.
    func skin(_ normal: SIMD3<Double>, up: SIMD3<Double>) -> Double {
        let rise = simd_dot(normal, up)
        return max(walls * max(0, 1 - rise * rise).squareRoot(), (rise > 0 ? top : bottom) * abs(rise))
    }

    /// ∫ λi λj over a tetrahedron, per volume.
    static let solidMoments = simd_double4x4(rows: (0..<4).map { i in SIMD4((0..<4).map { $0 == i ? 0.1 : 0.05 }) })

    /// For each element of a body's mesh that isn't all skin: ∫ s λi λj over it, per volume, with s the stiffness at a spot as a
    /// share of solid plastic's and λ the volume coordinates. `up`: the way the print is built up.
    /// `body`: whose mesh it is, for its solid spots. An element counts as in one when its middle is.
    public func moments(_ mesh: TetMesh, up: SIMD3<Double>, body: FeatureID) -> [Int: simd_double4x4] {
        let spots = solidSpots.filter { $0.body == body }, all = moments(mesh, up: up)
        guard !spots.isEmpty else { return all }
        return all.filter { e, _ in
            let n = mesh.elements[e].n
            let middle = (0..<4).reduce(SIMD3<Double>.zero) { $0 + mesh.nodes[Int(n[$1])] } / 4
            return !spots.contains { simd_distance($0.at, middle) < $0.radius }
        }
    }

    public func moments(_ mesh: TetMesh, up: SIMD3<Double>) -> [Int: simd_double4x4] {
        guard !isSolid, !mesh.elements.isEmpty else { return [:] }
        let up = simd_normalize(up)
        struct Skin { var a, b, c, lo, hi: SIMD3<Double>; var depth: Double }
        let deepest = max(walls, top, bottom)
        var edges = 0.0
        let skins = mesh.boundary.compactMap { t -> Skin? in
            let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
            let n = simd_cross(b - a, c - a)
            edges += simd_distance(a, b)
            guard simd_length(n) > 0 else { return nil }
            let depth = skin(simd_normalize(n), up: up)
            return Skin(a: a, b: b, c: c, lo: simd_min(a, simd_min(b, c)) - depth, hi: simd_max(a, simd_max(b, c)) + depth, depth: depth)
        }
        // The skin's triangles in a grid of cells, to look only at those near an element.
        let cell = max(2 * deepest, edges / Double(max(mesh.boundary.count, 1)), 1e-3)
        @Sendable func key(_ p: SIMD3<Double>) -> SIMD3<Int32> { SIMD3<Int32>((p / cell).rounded(.down)) }
        var grid: [SIMD3<Int32>: [Int32]] = [:]
        for (i, s) in skins.enumerated() {
            let lo = key(s.lo), hi = key(s.hi)
            for x in lo.x...hi.x { for y in lo.y...hi.y { for z in lo.z...hi.z { grid[SIMD3(x, y, z), default: []].append(Int32(i)) } } }
        }
        let near = grid
        let core = self.core, thinnest = max([walls, top, bottom].filter { $0 > 0 }.min() ?? deepest, 1e-3)

        var out = [simd_double4x4?](repeating: nil, count: mesh.elements.count)
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let made = buffer
            let chunk = 256
            DispatchQueue.concurrentPerform(iterations: (mesh.elements.count + chunk - 1) / chunk) { block in
                for e in block * chunk..<min((block + 1) * chunk, mesh.elements.count) {
                    let p = (0..<4).map { mesh.nodes[Int(mesh.elements[e].n[$0])] }
                    let lo = simd_min(simd_min(p[0], p[1]), simd_min(p[2], p[3])), hi = simd_max(simd_max(p[0], p[1]), simd_max(p[2], p[3]))
                    var close: [Skin] = [], seen = Set<Int32>()
                    let from = key(lo), to = key(hi)
                    for x in from.x...to.x { for y in from.y...to.y { for z in from.z...to.z {
                        for i in near[SIMD3(x, y, z)] ?? [] where seen.insert(i).inserted {
                            let s = skins[Int(i)]
                            if simd_reduce_min(simd_min(s.hi, hi) - simd_max(s.lo, lo)) >= 0 { close.append(s) }
                        }
                    } } }
                    if close.isEmpty { made[e] = Self.solidMoments * core; continue }
                    var skinPart = simd_double4x4(), inside = 0.0
                    let place = simd_double4x3(p[0], p[1], p[2], p[3])
                    /// Adds the skin in a piece of the element (its corners in volume coordinates, `share` of the volume): whole
                    /// where it is all skin, not at all where it is all inside, else cut in eight, and at the smallest by
                    /// how much of it is skin. So the work goes where the edge runs, however big the element is.
                    func add(_ l: simd_double4x4, _ skins: [Skin], _ share: Double, _ level: Int) {
                        let sum = l[0] + l[1] + l[2] + l[3], q = place * (sum / 4), at = place * l
                        let reach = max(simd_distance(at[0], q), simd_distance(at[1], q), simd_distance(at[2], q), simd_distance(at[3], q))
                        var depth = Double.infinity, here: [Skin] = []  // how far outside the skin the middle is
                        for s in skins {
                            let d = FaceFinder.distance(q, s.a, s.b, s.c) - s.depth
                            depth = min(depth, d)
                            if d < reach { here.append(s) }
                        }
                        if depth >= reach { return }
                        guard depth <= -reach || reach < 0.7 * thinnest || level == Self.deepest else {
                            let a = (l[0] + l[1]) / 2, b = (l[0] + l[2]) / 2, c = (l[0] + l[3]) / 2
                            let d = (l[1] + l[2]) / 2, e = (l[1] + l[3]) / 2, f = (l[2] + l[3]) / 2
                            func piece(_ i: SIMD4<Double>, _ j: SIMD4<Double>, _ k: SIMD4<Double>, _ m: SIMD4<Double>) {
                                add(simd_double4x4(i, j, k, m), here, share / 8, level + 1)
                            }
                            piece(l[0], a, b, c); piece(a, l[1], d, e); piece(b, d, l[2], f); piece(c, e, f, l[3])
                            piece(a, b, c, e); piece(a, b, d, e); piece(b, c, e, f); piece(b, d, e, f)
                            return
                        }
                        var skin = 1.0
                        if depth > -reach {
                            // Four spots of it, each in some skin or in none: two skins that meet in the middle leave no gap.
                            skin = 0.25 * Double((0..<4).filter { k in
                                let s = (at[k] + q) / 2
                                return here.contains { FaceFinder.distance(s, $0.a, $0.b, $0.c) <= $0.depth + 1e-9 }
                            }.count)
                        }
                        let part = share * skin
                        inside += part
                        // Σ v vᵀ over the corners and their sum: ∫ λi λj over the piece, by its volume.
                        skinPart += (l * l.transpose + simd_double4x4(sum * sum.x, sum * sum.y, sum * sum.z, sum * sum.w)) * (0.05 * part)
                    }
                    add(matrix_identity_double4x4, close, 1, 0)
                    if inside > 0.999 { continue }  // all skin: solid
                    made[e] = Self.solidMoments * core + skinPart * (1 - core)
                }
            }
        }
        var moments: [Int: simd_double4x4] = [:]
        for (e, m) in out.enumerated() { if let m { moments[e] = m } }
        return moments
    }

    /// How many times over an element is cut in eight at most.
    static let deepest = 8
}

extension Tet10Element {
    /// The stiffness of an element whose plastic is thinner in some spots than others: `moments` is ∫ s λi λj per volume (see
    /// PrintFill). The strain runs straight between the corners (the edges' middles are true middles), B = Σ λi Bi, so
    /// K = V Σij Mij Biᵀ D Bj, exactly.
    static func stiffness(_ x: [SIMD3<Double>], _ m: PrintMaterial, moments: simd_double4x4) -> [Double] {
        stiffness(x, dMatrix(m), moments: moments)
    }

    /// The same with the infill's upright walls: what they add works only in the inside, the part of the element the skin leaves.
    static func stiffness(_ x: [SIMD3<Double>], _ m: PrintMaterial, moments: simd_double4x4, ribs: PrintFill.Ribs) -> [Double] {
        let inside = (PrintFill.solidMoments - moments) * (1 / (1 - ribs.core))
        return zip(stiffness(x, dMatrix(m), moments: moments), stiffness(x, dMatrix(m, ribs: ribs), moments: inside)).map { $0 + $1 }
    }

    /// The elasticity matrix of walls standing along `ribs.up`: they stretch and slide that way, and each family stretches along itself.
    static func dMatrix(_ m: PrintMaterial, ribs: PrintFill.Ribs) -> [Double] {
        let n = ribs.up, side = simd_normalize(simd_cross(n, abs(n.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))), other = simd_cross(n, side)
        let shear = m.youngsModulus / (2 * (1 + m.poisson))
        // Each as (the strain it takes, how stiff): along n, and sliding of n against each side. Order as in bMatrix.
        func slid(_ t: SIMD3<Double>) -> [Double] {
            [2 * n.x * t.x, 2 * n.y * t.y, 2 * n.z * t.z, n.x * t.y + n.y * t.x, n.y * t.z + n.z * t.y, n.z * t.x + n.x * t.z]
        }
        func pulled(_ t: SIMD3<Double>) -> [Double] { [t.x * t.x, t.y * t.y, t.z * t.z, t.x * t.y, t.y * t.z, t.z * t.x] }
        let ways = [(pulled(n), ribs.pull * m.youngsModulus), (slid(side), ribs.slide * shear), (slid(other), ribs.slide * shear)]
            + ribs.lines.map { (pulled($0), ribs.along * m.youngsModulus) }
        return (0..<36).map { k in ways.reduce(0) { $0 + $1.1 * $1.0[k / 6] * $1.0[k % 6] } }
    }

    private static func stiffness(_ x: [SIMD3<Double>], _ d: [Double], moments: simd_double4x4) -> [Double] {
        var b: [[Double]] = [], db: [[Double]] = [], volume = 0.0
        for i in 0..<4 {
            let (grad, detJ) = gradients(x, at: nodeCoordinates[i])
            volume = abs(detJ) / 6
            let bi = bMatrix(grad)
            var dbi = [Double](repeating: 0, count: 180)
            for r in 0..<6 { for t in 0..<6 where d[r * 6 + t] != 0 { for c in 0..<30 { dbi[r * 30 + c] += d[r * 6 + t] * bi[t * 30 + c] } } }
            b.append(bi); db.append(dbi)
        }
        var k = [Double](repeating: 0, count: 900)
        var mixed = [Double](repeating: 0, count: 180)
        for i in 0..<4 {
            for c in 0..<180 { mixed[c] = volume * (0..<4).reduce(0) { $0 + moments[$1][i] * db[$1][c] } }
            for t in 0..<6 {
                for r in 0..<30 {
                    let br = b[i][t * 30 + r]
                    if br == 0 { continue }
                    for c in 0..<30 { k[r * 30 + c] += br * mixed[t * 30 + c] }
                }
            }
        }
        return k
    }
}
