// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

/// Spur gear outlines: closed loops of arcs, lines and Béziers on the involute.
@Suite struct GearProfileTests {
    private let specs = [
        GearSpec(teeth: 8, module: 2), GearSpec(teeth: 12, module: 1.5), GearSpec(teeth: 17, module: 1),
        GearSpec(teeth: 20, module: 2), GearSpec(teeth: 40, module: 1, backlash: 0.1), GearSpec(teeth: 100, module: 0.5),
    ]

    @Test func theOutlineIsAClosedLoop() throws {
        for spec in specs {
            let pieces = try GearProfile.outline(spec)
            for (i, p) in pieces.enumerated() {
                let next = pieces[(i + 1) % pieces.count]
                #expect(vlen(p.end - next.start) < 1e-9, "\(spec.teeth) teeth, piece \(i)")
            }
        }
    }

    @Test func tipsAndRootsSitOnTheirCircles() throws {
        let spec = GearSpec(teeth: 20, module: 2)
        let pieces = try GearProfile.outline(spec)
        var arcs = 0
        for case .arc(let a, let b) in pieces {
            arcs += 1
            let r = vlen(a)
            #expect(abs(r - vlen(b)) < 1e-9)
            #expect(abs(r - spec.tipRadius) < 1e-9 || abs(r - spec.rootRadius) < 1e-9)
        }
        #expect(arcs == 40)  // a tip and a root per tooth
    }

    @Test func theFittedFlanksStayCloseToTheTrueInvolute() throws {
        for spec in specs {
            let e = try GearProfile.flankError(spec)
            #expect(e < GearProfile.flankTolerance * 1.5, "\(spec.teeth) teeth: \(e) mm")
        }
    }

    @Test func smallGearsStartTheFlankWithARadialLineToTheRoot() throws {
        // At 20°, 12 teeth: the root circle (1.25 m below pitch) is inside the base circle.
        let spec = GearSpec(teeth: 12, module: 1.5)
        #expect(spec.rootRadius < spec.baseRadius)
        let lines = try GearProfile.outline(spec).filter { if case .line = $0 { return true } else { return false } }
        #expect(lines.count == 24)
        // A big gear has none, and a 40-tooth one only just misses (its root is moved up to the base circle).
        let big = try GearProfile.outline(GearSpec(teeth: 60, module: 1)).filter { if case .line = $0 { return true } else { return false } }
        #expect(big.isEmpty)
        let nearly = try GearProfile.outline(GearSpec(teeth: 40, module: 1)).filter { if case .line = $0 { return true } else { return false } }
        #expect(nearly.isEmpty)
    }

    /// No sharp corner where a tooth meets the root, on any gear: that is where a printed tooth snaps.
    @Test func theRootsAreRounded() throws {
        for spec in specs + [GearSpec(teeth: 15, module: 2), GearSpec(teeth: 45, module: 2, backlash: 0.15)] {
            #expect(try corners(spec) == 0, "\(spec.teeth) teeth")
            var sharp = spec
            sharp.roundRoot = false
            #expect(try corners(sharp) == 2 * spec.teeth, "both sides of every tooth, \(spec.teeth) teeth")
        }
        func corners(_ spec: GearSpec) throws -> Int {
            let pieces = try GearProfile.outline(spec)
            func way(_ p: GearProfile.Piece, atEnd: Bool) -> SIMD2<Double> {
                let v: SIMD2<Double>
                switch p {
                case .line(let a, let b): v = b - a
                case .arc(let a, let b): let q = atEnd ? b : a; v = SIMD2(-q.y, q.x)
                case .bezier(let a, let b, let c, let d): v = atEnd ? (vlen(d - c) > 1e-9 ? d - c : d - b) : (vlen(b - a) > 1e-9 ? b - a : c - a)
                }
                return v / vlen(v)
            }
            return pieces.enumerated().filter { i, p in
                let a = way(p, atEnd: true), b = way(pieces[(i + 1) % pieces.count], atEnd: false)
                return vlen(p.end) < spec.tipRadius - 1e-6 && !(a.x * b.x + a.y * b.y > cos(2 * .pi / 180))
            }.count
        }
    }

    /// The rounds don't get in the way of the other gear's teeth.
    @Test func roundedGearsMeshAsFreelyAsSharpOnes() throws {
        func points(_ s: GearSpec) throws -> [SIMD2<Double>] {
            try GearProfile.outline(s).flatMap { p -> [SIMD2<Double>] in
                switch p {
                case .line(let a, _): return [a]
                case .bezier(let a, let b, let c, let d): return Bezier.flatten([a, b, c, d], steps: 12).dropLast()
                case .arc(let a, let b):
                    let from = atan2(a.y, a.x); var sweep = atan2(b.y, b.x) - from
                    if sweep < 0 { sweep += 2 * .pi }
                    return (0..<6).map { k in let t = from + sweep * Double(k) / 6; return vlen(a) * SIMD2(cos(t), sin(t)) }
                }
            }
        }
        /// How deep the small gear's points go into the big one, at the worst of twelve moments of one tooth's turn.
        func bite(round: Bool) throws -> Double {
            let a = GearSpec(teeth: 20, module: 2, backlash: 0.15, roundRoot: round), b = GearSpec(teeth: 45, module: 2, backlash: 0.15, roundRoot: round)
            let far = a.centerDistance(with: b), pa = try points(a), pb = try points(b)
            var worst = 0.0
            for k in 0..<12 {
                let turn = 2 * .pi / 20 * Double(k) / 12, other = .pi + .pi / 45 - turn * 20 / 45
                let p = pa.map { SIMD2($0.x * cos(turn) - $0.y * sin(turn), $0.x * sin(turn) + $0.y * cos(turn)) }.filter { $0.x > a.rootRadius * 0.8 }
                let q = pb.map { SIMD2($0.x * cos(other) - $0.y * sin(other) + far, $0.x * sin(other) + $0.y * cos(other)) }
                func depth(_ x: SIMD2<Double>, in loop: [SIMD2<Double>]) -> Double {
                    var inside = false, near = Double.infinity
                    for i in loop.indices {
                        let s = loop[i], e = loop[(i + 1) % loop.count], d = e - s
                        if (s.y > x.y) != (e.y > x.y), x.x < d.x * (x.y - s.y) / d.y + s.x { inside.toggle() }
                        let t = max(0, min(1, ((x - s).x * d.x + (x - s).y * d.y) / max(d.x * d.x + d.y * d.y, 1e-12)))
                        near = min(near, vlen(x - s - d * t))
                    }
                    return inside ? near : 0
                }
                worst = max(worst, p.map { depth($0, in: q) }.max() ?? 0)
                let there = q.filter { $0.x < a.tipRadius * 1.1 }
                let whole = pa.map { SIMD2($0.x * cos(turn) - $0.y * sin(turn), $0.x * sin(turn) + $0.y * cos(turn)) }
                worst = max(worst, there.map { depth($0, in: whole) }.max() ?? 0)
            }
            return worst
        }
        let sharp = try bite(round: false), rounded = try bite(round: true)
        #expect(rounded < 0.02 && rounded < sharp + 0.01, "sharp \(sharp), rounded \(rounded)")
    }

    /// A planet of 18 teeth in a ring of 54: inside the ring's hole all the way round, with the play that was asked for, and room at the tips.
    @Test func aRingTakesAPlanetWithoutTouching() throws {
        func points(_ s: GearSpec) throws -> [SIMD2<Double>] {
            try GearProfile.outline(s).flatMap { p -> [SIMD2<Double>] in
                switch p {
                case .line(let a, _): return [a]
                case .bezier(let a, let b, let c, let d): return Bezier.flatten([a, b, c, d], steps: 24).dropLast()
                case .arc(let a, let b):
                    let from = atan2(a.y, a.x); var sweep = atan2(b.y, b.x) - from
                    if sweep < 0 { sweep += 2 * .pi }
                    return (0..<8).map { k in let t = from + sweep * Double(k) / 8; return vlen(a) * SIMD2(cos(t), sin(t)) }
                }
            }
        }
        let planet = GearSpec(teeth: 18, module: 1.5, backlash: 0.1), ring = GearSpec(teeth: 54, module: 1.5, backlash: 0.1, inside: true)
        #expect(ring.tipRadius == 40.5 + 1.875 && ring.rootRadius == 39)
        #expect(ring.centerDistance(with: planet) == 27)
        #expect(try GearProfile.flankError(ring) < 0.0025)
        let hole = try points(ring), body = try points(planet)
        var nearest = Double.infinity
        for k in 0..<10 {
            // The planet rolls: its tooth at 0 goes into the space of the ring that is at 0.
            let turn = 2 * .pi / 18 * Double(k) / 10, about = turn / 3
            for p in body {
                let q = SIMD2(p.x * cos(turn) - p.y * sin(turn) + 27, p.x * sin(turn) + p.y * cos(turn))
                guard vlen(q) > 38 else { continue }
                let x = SIMD2(q.x * cos(about) + q.y * sin(about), -q.x * sin(about) + q.y * cos(about))
                var inside = false, near = Double.infinity
                for i in hole.indices {
                    let s = hole[i], e = hole[(i + 1) % hole.count], d = e - s
                    if (s.y > x.y) != (e.y > x.y), x.x < d.x * (x.y - s.y) / d.y + s.x { inside.toggle() }
                    let v = x - s, along = v.x * d.x + v.y * d.y, long = max(d.x * d.x + d.y * d.y, 1e-12)
                    let t = max(0, min(1, along / long))
                    near = min(near, vlen(v - d * t))
                }
                nearest = min(nearest, inside ? near : -near)
            }
        }
        // 0.1 thinner and 0.1 wider: 0.1 on each side along the pitch circle, 0.094 square to the flank.
        #expect(abs(nearest - 0.094) < 0.01, "\(nearest)")
        #expect(throws: GearError.self) { try GearProfile.outline(GearSpec(teeth: 54, module: 1.5, boreDiameter: 5, inside: true)) }
    }

    /// A gear in a part saved before the rounds keeps the outline it was built with.
    @Test func anOldGearKeepsItsShape() throws {
        let old = try JSONDecoder().decode(SketchGearDef.self, from: Data(#"{"id":"g","center":"origin","ownsCenter":false,"teeth":"20","module":"2 mm","pressureAngle":"20 deg","backlash":"0 mm","bore":"0 mm"}"#.utf8))
        #expect(try old.spec(none).roundRoot == false)
        #expect(try SketchGearDef().spec(none).roundRoot)
    }

    @Test func backlashThinsTheTeeth() throws {
        // The tip arc spans the tooth's angle at the tip: less with backlash.
        func tipSpan(_ s: GearSpec) throws -> Double {
            for case .arc(let a, let b) in try GearProfile.outline(s) where abs(vlen(a) - s.tipRadius) < 1e-9 {
                return atan2(b.y, b.x) - atan2(a.y, a.x)
            }
            return 0
        }
        let plain = try tipSpan(GearSpec(teeth: 20, module: 2))
        let loose = try tipSpan(GearSpec(teeth: 20, module: 2, backlash: 0.2))
        #expect(loose < plain)
    }

    private let none = ParameterValues()

    private func generated(_ s: Sketch) -> (points: [SketchPoint], curves: [SketchCurve]) {
        (s.points.filter { Sketch.isGenerated($0.id) }, s.curves.filter { Sketch.isGenerated($0.id) })
    }

    @Test func aGearIsGeneratedFromItsDefinitionAroundItsCentre() throws {
        var s = Sketch()
        let centre = s.addPoint(10, 5)
        let def = try s.addGear(SketchGearDef(center: centre, teeth: "20", module: "2 mm", bore: "8 mm"))
        #expect(s.gears == [def])
        let g = generated(s)
        #expect(g.points.allSatisfy { $0.fixed }, "no free points: nothing for the solver to move or the user to trip over")
        #expect(g.points.allSatisfy { $0.id.hasPrefix(def.id + "~") })
        #expect(g.curves.filter { if case .circle = $0.geometry { return true } else { return false } }.count == 1)
        // The outline's ends sit on the right circles about the centre.
        let tips = g.curves.compactMap { c -> Double? in
            guard case .arc(let m, let a, _) = c.geometry, m == centre, let p = s.point(a) else { return nil }
            return vlen(p.position - SIMD2(10, 5))
        }
        #expect(tips.count == 40 && tips.allSatisfy { abs($0 - 22) < 1e-9 || abs($0 - 17.5) < 1e-9 })
        // Every curve end refers to a real point.
        for c in g.curves {
            switch c.geometry {
            case .line(let a, let b), .arc(_, let a, let b), .bezier(let a, _, _, let b): #expect(s.point(a) != nil && s.point(b) != nil)
            case .circle, .ellipse: break
            }
        }
    }

    @Test func refreshingMakesTheSameOutlineAgainAndFollowsChanges() throws {
        var s = Sketch()
        let centre = s.addPoint(0, 0)
        try s.addGear(SketchGearDef(id: "g", center: centre, teeth: "20", module: "2 mm"))
        let before = generated(s)
        #expect(s.refreshGenerated(none).isEmpty)
        #expect(generated(s).points == before.points && generated(s).curves == before.curves, "same ids, same places")
        s.gears[0].teeth = "12"
        s.refreshGenerated(none)
        #expect(generated(s).curves.count < before.curves.count)
        s.points[s.points.firstIndex { $0.id == centre }!].x = 30  // the centre is dragged
        s.refreshGenerated(none)
        let xs = generated(s).points.map(\.position.x)
        let right = xs.max() ?? 0
        #expect(right > 30 + 13.5 && right < 30 + 14 + 1e-9, "the outline went with it (tip radius 14)")
    }

    @Test func expressionsAndParametersDriveTheGear() throws {
        var s = Sketch()
        let centre = s.addPoint(0, 0)
        try s.addGear(SketchGearDef(id: "g", center: centre, teeth: "n", module: "mod + 0.5 mm"),
                      ParameterEvaluator.evaluate([Parameter("n", "16", unit: .none), Parameter("mod", "1 mm")]))
        let teethFor = { (p: ParameterValues) -> GearSpec? in try? s.gears[0].spec(p) }
        #expect(teethFor(ParameterEvaluator.evaluate([Parameter("n", "24", unit: .none), Parameter("mod", "2 mm")])) == GearSpec(teeth: 24, module: 2.5))
        let params = ParameterEvaluator.evaluate([Parameter("n", "10", unit: .none), Parameter("mod", "1 mm")])
        s.refreshGenerated(params)
        #expect(generated(s).curves.filter { if case .arc = $0.geometry { return true } else { return false } }.count == 20)
    }

    @Test func aGearThatCantBeMadeMakesNothingAndSaysWhy() throws {
        var s = Sketch()
        let centre = s.addPoint(0, 0)
        #expect(throws: GearError.self) { try s.addGear(SketchGearDef(center: centre, teeth: "12.5")) }
        #expect(s.gears.isEmpty && generated(s).curves.isEmpty)
        try s.addGear(SketchGearDef(id: "g", center: centre))
        s.gears[0].bore = "90 mm"
        let problems = s.refreshGenerated(none)
        #expect(problems["g"]?.contains("hole") == true && generated(s).curves.isEmpty)
    }

    @Test func removingAGearTakesItsOutlineAndItsOwnCentre() throws {
        var s = Sketch()
        let centre = s.addPoint(5, 5)
        try s.addGear(SketchGearDef(id: "g", center: centre, ownsCenter: true))
        s.removeGear("g")
        #expect(s.gears.isEmpty && generated(s).curves.isEmpty && s.point(centre) == nil)
        // A centre that was there first stays.
        let mine = s.addPoint(1, 1)
        try s.addGear(SketchGearDef(id: "h", center: mine))
        s.removeGear("h")
        #expect(s.point(mine) != nil)
    }

    @Test func aGearWhoseCentreIsGoneIsDropped() throws {
        var s = Sketch()
        let centre = s.addPoint(5, 5)
        try s.addGear(SketchGearDef(id: "g", center: centre))
        s.points.removeAll { $0.id == centre }
        s.refreshGenerated(none)
        #expect(s.gears.isEmpty && generated(s).curves.isEmpty)
    }

    /// Chaining a gear's 160 curves into a closed shape took 0.3 s on every mouse move of every drawing tool.
    @Test func shapeCentersLeaveGeneratedCurvesOut() throws {
        var s = Sketch()
        try s.addGear(SketchGearDef(center: s.addPoint(0, 0), teeth: "40"))
        #expect(s.shapeCenters().isEmpty)
        let (_, corners) = s.addRectangle(100, 0, 110, 10)
        #expect(s.shapeCenters().count == 1 && corners.count == 4, "ordinary shapes still have theirs")
    }

    @Test func theSolverLeavesTheGearAlone() throws {
        var s = Sketch()
        let centre = s.addPoint(3, 4)
        try s.addGear(SketchGearDef(id: "g", center: centre))
        let before = generated(s)
        #expect(SketchSolver.solve(&s, dimensionValues: [:]).status == .solved)
        #expect(generated(s).points == before.points)
    }

    @Test func aSavedGearComesBack() throws {
        var s = Sketch()
        let centre = s.addPoint(0, 0)
        try s.addGear(SketchGearDef(id: "g", center: centre, ownsCenter: true, teeth: "18", module: "2 mm", pressureAngle: "25 deg", backlash: "0.1 mm", bore: "5 mm"))
        // Only the definition is stored in a file's worth of data; the outline is made again on load.
        var stored = s
        _ = stored.takeGenerated()
        let back = try JSONDecoder().decode(Sketch.self, from: JSONEncoder().encode(stored))
        #expect(back.gears == s.gears)
        var loaded = back
        loaded.refreshGenerated(none)
        #expect(generated(loaded).points == generated(s).points)
        let old = try JSONDecoder().decode(Sketch.self, from: JSONEncoder().encode(Sketch()))
        #expect(old.gears.isEmpty, "files from before gears")
    }

    @Test func badSpecsAreRefused() {
        #expect(throws: GearError.self) { try GearProfile.outline(GearSpec(teeth: 3, module: 1)) }
        #expect(throws: GearError.self) { try GearProfile.outline(GearSpec(teeth: 20, module: 0)) }
        #expect(throws: GearError.self) { try GearProfile.outline(GearSpec(teeth: 20, module: 2, boreDiameter: 40)) }
        #expect(throws: GearError.self) { try GearProfile.outline(GearSpec(teeth: 20, module: 2, backlash: 3)) }
    }
}
