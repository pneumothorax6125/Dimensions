// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import Testing
import simd
@testable import CADKernel

/// Pull-direction analysis, the casting rules built on it, and where vents are suggested.
@Suite struct MoldAnalysisTests {
    private func regen(_ features: [Feature]) -> RegenResult {
        var d = CADDocument()
        d.features = features
        return Regenerator.regenerate(d)
    }

    private func cyl(_ id: String, d: Double, h: Double, u: Double = 0, v: Double = 0, join: String? = nil) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "\(u) mm", v: "\(v) mm", height: "\(h) mm", diameter: "\(d) mm",
                                                               operation: join == nil ? .newBody : .join, target: join)))
    }

    /// A disc (z 0 to 5, Ø 40) with a stem (Ø 10, up to z 20): parted at z = 10 the disc's top faces up inside the half that is pulled down.
    private func discAndStem() throws -> (KBody, RegenResult) {
        let r = regen([cyl("disc", d: 40, h: 5), cyl("stem", d: 10, h: 20, join: "disc")])
        return (try #require(r.body("disc")), r)
    }

    @Test func aBoxHasNoUndercutsAndItsSidesHaveNoDraft() throws {
        let r = regen([Feature(id: "b", name: "B", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "30 mm", length: "20 mm", height: "20 mm")))])
        let body = try #require(r.body("b"))
        let a = MoldAnalysis.analyse(try body.tessellate(), partingPoint: SIMD3(0, 0, 10), normal: SIMD3(0, 0, 1))
        #expect(!a.hasUndercuts && a.undercutArea == 0)
        #expect(a.faces.values.filter { $0 == .free }.count == 2, "top and bottom: \(a.faces)")
        #expect(a.faces.values.filter { $0 == .noDraft }.count == 4, "the four sides are parallel to the pull")
        #expect(abs(a.totalArea - 2 * (30 * 20 + 30 * 20 + 20 * 20)) < 1e-3, "\(a.totalArea)")
    }

    @Test func aDiscUnderAStemIsAnUndercutWhenPartedAbovIt() throws {
        let (body, _) = try discAndStem()
        let mesh = try body.tessellate()
        let above = MoldAnalysis.analyse(mesh, partingPoint: SIMD3(0, 0, 10), normal: SIMD3(0, 0, 1))
        #expect(above.hasUndercuts && above.undercutFaces.count == 1, "\(above.undercutFaces) \(above.faces)")
        #expect(abs(above.undercutArea - (Double.pi * 20 * 20 - Double.pi * 5 * 5)) < 5, "the disc's top: \(above.undercutArea)")
        // Parted through the disc, everything above the plane is pulled up and nothing hangs back.
        let through = MoldAnalysis.analyse(mesh, partingPoint: SIMD3(0, 0, 2.5), normal: SIMD3(0, 0, 1))
        #expect(!through.hasUndercuts, "\(through.undercutFaces)")
    }

    @Test func aRoundBodyHasNoUndercutsWhereItMeetsThePlane() throws {
        let sphere = try KBody.primitive(.sphere(diameter: 40), on: .xy, featureID: "s")
        for normal in [SIMD3<Double>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)] {
            let a = MoldAnalysis.analyse(try sphere.tessellate(), partingPoint: .zero, normal: normal)
            #expect(!a.hasUndercuts && a.faces.values.allSatisfy { $0 == .free }, "\(normal): \(a.undercutArea) \(a.noDraftShare)")
        }
    }

    /// A dome (leaning sides, so nothing lets go but upwards), hollow and open at the bottom: 40 at the foot, 30 at the top, 3 mm walls.
    private func shell(ledge: Bool = false, closed: Bool = false) throws -> KBody {
        func cone(_ z: Double, _ r0: Double, _ r1: Double, _ h: Double, _ id: String) throws -> KBody {
            try MoldBuilder.cone(base: SIMD3(0, 0, z), dir: SIMD3(0, 0, 1), r0: r0, r1: r1, h: h, id: id)
        }
        var inside = try cone(closed ? 3 : 0, 17, 12, 17, "in")
        // A groove round the inside, which holds the core.
        if ledge { inside = try inside.boolean(try MoldBuilder.rod(from: SIMD3(0, 0, 8), dir: SIMD3(0, 0, 1), diameter: 33, length: 4, id: "groove"), SK_FUSE) }
        return try cone(0, 20, 15, 20 + (closed ? 3 : 0), "out").boolean(inside, SK_CUT)
    }

    /// The mold's inside of a hollow shell belongs to the lower half: the shell was refused, as caught over a third of its surface.
    @Test func aHollowShellIsCastRoundACore() throws {
        let part = try shell()
        for (offset, seam) in [("-10 mm", 0.0), ("-6 mm", 4.0)] {
            let m = MoldBuilder.build(MoldSetup(id: "m", name: "M", body: "out", parting: .middle(.z), partingOffset: offset, casting: .resin), part: part, in: RegenResult())
            if seam > 0 {  // the leaning outside below the seam catches now, and only that
                #expect(!m.isBuilt && m.analysis?.undercutFaces.count == 1, "\(m.analysis?.undercutFaces ?? [])")
                continue
            }
            #expect(m.isBuilt, "\(m.error ?? "")")
            #expect(m.analysis?.undercutArea ?? 1 < 1, "\(m.analysis?.undercutFaces ?? [])")
            let low = try #require(m.behind), high = try #require(m.front)
            #expect(!low.hasLooseParts && !high.hasLooseParts, "each half is one piece")
            // The core stands up to the shell's ceiling, 17 mm above the seam.
            #expect(abs((low.exactBounds?.max.z ?? 0) - 17) < 1e-3, "\(String(describing: low.exactBounds))")
            // The cavity holds the shell, the pour hole aside.
            #expect(m.cavityVolume > part.volume && m.cavityVolume < part.volume * 1.25, "\(m.cavityVolume) \(part.volume)")
        }
    }

    /// A mouse: a hollow top with a slot through its roof and a notch for the cable in its rim. The inside hangs on the upper half through
    /// the slot, and still has to come from below.
    @Test func aShellWithOpeningsIsCastRoundACoreToo() throws {
        func box(_ x: Double, _ z: Double, _ size: SIMD3<Double>) throws -> KBody {
            try KBody.primitive(.box(width: size.x, length: size.y, height: size.z), on: Frame(origin: SIMD3(x, 0, z), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "slot")
        }
        let part = try shell().boolean(try box(0, 10, SIMD3(12, 5, 20)), SK_CUT).boolean(try box(18, -1, SIMD3(10, 5, 4)), SK_CUT)
        let m = MoldBuilder.build(MoldSetup(id: "m", name: "M", body: "out", parting: .middle(.z), partingOffset: "-10 mm", casting: .resin), part: part, in: RegenResult())
        #expect(m.isBuilt, "\(m.error ?? "")")
        #expect(m.analysis?.undercutArea ?? 100 < 1, "\(m.analysis?.undercutFaces ?? [])")
        let low = try #require(m.behind), high = try #require(m.front)
        #expect(low.isValid && high.isValid && !low.hasLooseParts && !high.hasLooseParts, "each half is one sound piece")
        #expect(abs((low.exactBounds?.max.z ?? 0) - 17) < 1e-3, "the core stands up to the ceiling: \(String(describing: low.exactBounds))")
        #expect(m.cavityVolume > part.volume && m.cavityVolume < part.volume * 1.25, "\(m.cavityVolume) \(part.volume)")
        #expect((try low.boolean(high, SK_COMMON)).volume < 1e-3, "the halves are not in each other's way")
        #expect(m.warnings.contains { $0.contains("openings") }, "\(m.warnings)")
    }

    @Test func aGrooveInsideAShellStillCatches() throws {
        let m = MoldBuilder.build(MoldSetup(id: "m", name: "M", body: "out", parting: .middle(.z), partingOffset: "-10 mm", casting: .resin), part: try shell(ledge: true), in: RegenResult())
        #expect(!m.isBuilt && m.analysis?.hasUndercuts == true, "\(m.error ?? "built")")
    }

    @Test func aClosedHollowIsSaidToFillUp() throws {
        let part = try shell(closed: true)
        let m = MoldBuilder.build(MoldSetup(id: "m", name: "M", body: "out", parting: .middle(.z)), part: part, in: RegenResult())
        #expect(m.isBuilt, "\(m.error ?? "")")
        #expect(m.warnings.contains { $0.contains("closed hollow") }, "\(m.warnings)")
        #expect(m.pieces.allSatisfy { !$0.body.hasLooseParts }, "no loose lump in the middle")
    }

    /// A face that lies in the seam lets go of the half it looks at.
    @Test func aFaceInTheSeamDoesNotCatch() throws {
        let (body, _) = try discAndStem()
        let a = MoldAnalysis.analyse(try body.tessellate(), partingPoint: SIMD3(0, 0, 5), normal: SIMD3(0, 0, 1))
        #expect(!a.hasUndercuts, "\(a.undercutFaces)")
        let turned = MoldAnalysis.analyse(try body.tessellate(), partingPoint: SIMD3(0, 0, 5), normal: SIMD3(0, 0, -1))
        #expect(!turned.hasUndercuts, "\(turned.undercutFaces)")
    }

    @Test func siliconeOnlyWarnsAboutAnUndercut() throws {
        let (body, r) = try discAndStem()
        let m = MoldBuilder.build(MoldSetup(id: "m", name: "M", body: "disc", parting: .middle(.z)), part: body, in: r)
        #expect(m.isBuilt, "\(m.error ?? "")")
        #expect(m.warnings.contains { $0.contains("undercut") }, "\(m.warnings)")
        #expect(m.analysis?.hasUndercuts == true)
    }

    @Test func aRigidCastRefusesAnUndercutButKeepsTheAnalysis() throws {
        let (body, r) = try discAndStem()
        let m = MoldBuilder.build(MoldSetup(id: "m", name: "M", body: "disc", parting: .middle(.z), casting: .resin), part: body, in: r)
        #expect(!m.isBuilt && m.error?.contains("can not be released") == true, "\(m.error ?? "")")
        #expect(m.analysis?.undercutFaces.count == 1, "the Check view still shows where")
        // Parted through the disc the same body is fine in resin.
        let ok = MoldBuilder.build(MoldSetup(id: "m", name: "M", body: "disc", parting: .middle(.z), partingOffset: "-7.5 mm", casting: .resin), part: body, in: r)
        #expect(ok.isBuilt, "\(ok.error ?? "")")
    }

    @Test func resinWarnsWhenMostOfTheSurfaceHasNoDraft() throws {
        let r = regen([Feature(id: "b", name: "B", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "60 mm")))])
        let m = MoldBuilder.build(MoldSetup(id: "m", name: "M", body: "b", parting: .middle(.z), casting: .resin), part: try #require(r.body("b")), in: r)
        #expect(m.isBuilt)
        #expect(m.warnings.contains { $0.contains("no draft") }, "\(m.warnings)")
    }

    // MARK: vents

    @Test func theLowerOfTwoPegsGetsTheVent() throws {
        let r = regen([Feature(id: "b", name: "B", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "50 mm", length: "20 mm", height: "10 mm"))),
                       cyl("p1", d: 6, h: 25, u: -12, join: "b"), cyl("p2", d: 6, h: 21, u: 12, join: "b")])
        let body = try #require(r.body("b"))
        let mesh = try body.tessellate()
        let vents = MoldVents.suggest(mesh, up: SIMD3(0, 0, 1), gate: SIMD3(-12, 0, 25), gateRadius: 4)
        #expect(vents.count == 1, "\(vents)")
        let v = try #require(vents.first)
        #expect(abs(v.x - 12) < 0.5 && abs(v.y) < 0.5 && abs(v.z - 21) < 0.1, "in the middle of the lower peg's flat top: \(v)")
        // With the gate put on the lower peg, the tall one is the vent.
        let other = MoldVents.suggest(mesh, up: SIMD3(0, 0, 1), gate: SIMD3(12, 0, 21), gateRadius: 4)
        #expect(other.count == 1 && abs((other.first?.z ?? 0) - 25) < 0.1, "\(other)")
    }

    @Test func aBodyWithOnePeakNeedsNoVents() throws {
        let sphere = try KBody.primitive(.sphere(diameter: 40), on: .xy, featureID: "s")
        #expect(MoldVents.suggest(try sphere.tessellate(), up: SIMD3(0, 0, 1), gate: SIMD3(0, 0, 20), gateRadius: 4).isEmpty)
        let box = try KBody.primitive(.box(width: 30, length: 20, height: 20), on: .xy, featureID: "b")
        #expect(MoldVents.suggest(try box.tessellate(), up: SIMD3(0, 0, 1), gate: SIMD3(0, 0, 20), gateRadius: 4).isEmpty, "a flat top is one peak")
    }

    /// Halfway up, the top of a foot with a post on it catches, so the app opened such a part sideways, or up and down through the post. It
    /// lets go of all of it with the seam at the foot.
    @Test func theSeamGoesWhereNothingCatches() throws {
        let (body, _) = try discAndStem()
        let mesh = try body.tessellate(), bounds = try #require(body.exactBounds)
        let middle = (bounds.min + bounds.max) / 2
        let up = MoldAnalysis.bestOffset(mesh, across: .z, bounds: bounds)
        #expect(MoldAnalysis.analyse(mesh, partingPoint: middle, normal: SIMD3(0, 0, 1)).hasUndercuts, "through the middle the disc's top catches")
        #expect(!MoldAnalysis.analyse(mesh, partingPoint: middle + SIMD3(0, 0, up.offset), normal: SIMD3(0, 0, 1)).hasUndercuts, "\(up)")
        #expect(up.offset < 0 && middle.z + up.offset > bounds.min.z + 0.5, "in the disc: \(up)")
        let best = MoldAnalysis.bestSeam(mesh, bounds: bounds)
        #expect(!MoldAnalysis.analyse(mesh, partingPoint: middle + best.axis.vector * best.offset, normal: best.axis.vector).hasUndercuts, "\(best)")
        // A plain box takes its shortest side, through the middle.
        let box = try KBody.primitive(.box(width: 30, length: 20, height: 10), on: .xy, featureID: "b")
        let plain = MoldAnalysis.bestSeam(try box.tessellate(), bounds: try #require(box.exactBounds))
        #expect(plain.axis == .z && plain.offset == 0, "\(plain)")
        // So does a ball, whichever way it opens.
        let ball = try KBody.primitive(.sphere(diameter: 40), on: .xy, featureID: "s")
        #expect(abs(MoldAnalysis.bestSeam(try ball.tessellate(), bounds: try #require(ball.exactBounds)).offset) < 0.5)
    }

    /// The quick box of a body with rounded edges is bigger than the body: a mold with 10 mm walls got 12.5 mm ones, and said so.
    @Test func theMoldIsTheBodyAndItsWalls() throws {
        let plate = try KBody.primitive(.box(width: 60, length: 40, height: 20), on: .xy, featureID: "b")
        let edges = plate.edgeNames.filter { $0.contains("side") || $0.contains("|") }
        let round = try plate.fillet(edges: Array(edges.prefix(12)), radius: 5, featureID: "f")
        let box = try #require(round.exactBounds)
        #expect(simd_distance(box.max - box.min, SIMD3(60, 40, 20)) < 0.01, "\(box)")
        let result = MoldBuilder.build(MoldSetup(name: "M", body: "b", parting: .middle(.z)), part: round, in: RegenResult())
        #expect(result.error == nil, "\(result.error ?? "")")
        #expect(simd_distance(result.blockSize, SIMD3(80, 60, 40)) < 0.01, "\(result.blockSize)")
    }
}
