// Snap Lid, Hinge and Screw Post as the kernel builds them: sound solids that go together, measured in the built bodies.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import Testing
import simd
@testable import CADKernel

/// Parts for these tests.
private enum Parts {
    static func box(_ id: FeatureID, x: Double = 0, y: Double = 0, _ w: Double, _ l: Double, _ h: Double, z: Double = 0, _ op: BodyOperation = .newBody, target: FeatureID? = nil) -> [Feature] {
        let plane = Feature(id: "\(id)P", name: "\(id)P", .plane(PlaneFeature(base: .xy, offset: "\(z) mm")))
        return [plane, Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .plane("\(id)P"), u: "\(x) mm", v: "\(y) mm", width: "\(w) mm", length: "\(l) mm",
                                                                             height: "\(h) mm", operation: op, target: target)))]
    }

    /// An open box standing at the middle of the floor, its upright edges rounded on the outside and hollowed out to walls this thick.
    static func openBox(_ w: Double = 80, _ l: Double = 50, _ h: Double = 30, wall: Double = 2, round: Double = 4) -> [Feature] {
        var out = box("b", w, l, h)
        if round > 0 {
            let edges = [("left", "front"), ("left", "back"), ("right", "front"), ("right", "back")]
            let solid = Regenerator.regenerate(document(out)).body("b")!
            let upright = solid.edgeNames.filter { e in edges.contains { e.contains($0.0) && e.contains($0.1) } }
            out.append(Feature(id: "round", name: "round", .fillet(EdgeFeature(edges: upright.map { EdgeRef(body: "b", edge: $0) }, size: "\(round) mm"))))
        }
        out.append(Feature(id: "shell", name: "shell", .shell(ShellFeature(body: "b", faces: [FaceRef(body: "b", face: "b.top")], thickness: "\(wall) mm"))))
        return out
    }

    static func document(_ features: [Feature], _ parameters: [Parameter] = []) -> CADDocument {
        var d = CADDocument(parameters: parameters)
        d.features = features
        return d
    }

    static func build(_ features: [Feature], _ parameters: [Parameter] = []) throws -> RegenResult {
        let r = Regenerator.regenerate(document(features, parameters))
        #expect(r.errors.isEmpty, "\(r.errors)")
        return r
    }

    static func common(_ a: KBody, _ b: KBody) throws -> Double { try a.boolean(b, SK_COMMON).volume }

    /// One solid, and a valid one.
    static func sound(_ body: KBody) throws -> Bool { try body.isValid && !body.isEmpty && body.splitIntoParts(featureID: "x").count <= 1 }
}

@Suite struct SnapLidTests {
    private func lid(_ change: (inout SnapLidFeature) -> Void = { _ in }) -> Feature {
        var f = SnapLidFeature(rim: FaceRef(body: "b", face: "b.top"))
        change(&f)
        return Feature(id: "lid", name: "Lid", .snapLid(f))
    }

    private func bodies(_ features: [Feature]) throws -> (box: KBody, lid: KBody) {
        let r = try Parts.build(features)
        return (try #require(r.body("b")), try #require(r.body("lid")))
    }

    /// Closed, the lid lies on the rim, its ring a clearance from the walls and its ridge in the groove with room all round. Pulled up, the
    /// ridge meets the wall, and further up it is free again.
    @Test(arguments: [0.1, 0.2, 0.35]) func theLidSeatsAndItsRidgeCatches(clearance: Double) throws {
        let (box, lid) = try bodies(Parts.openBox() + [lid { $0.clearance = "\(clearance) mm" }])
        #expect(try Parts.sound(box) && Parts.sound(lid))
        #expect(try Parts.common(box, lid) < 1e-6, "closed, they don't run into each other")
        let b = try #require(lid.measure(.body).bounds)
        #expect(abs(b.min.z - 24) < 1e-3 && abs(b.max.z - 33) < 1e-3, "6 mm into the box, 3 mm over it: \(b)")
        #expect(abs(b.max.x - b.min.x - 80) < 1e-3 && abs(b.max.y - b.min.y - 50) < 1e-3, "the plate is as big as the box")
        // Without the plate, which lies on the rim, the gap is what was asked for: nowhere less, or the lid would not go in.
        let cut = try KBody.primitive(.box(width: 200, length: 200, height: 50), on: Frame(origin: SIMD3(0, 0, 29.9), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "cut")
        let ring = try lid.boolean(cut, SK_CUT)
        let gap = try ring.distance(.body, to: box, .body)
        #expect(gap.distance > 0.07 && gap.distance < clearance + 1e-3, "\(gap) at the closest")
        // The ridge is held by the groove: up 0.5 mm it is in the wall all the way round.
        let raised = try lid.translated(SIMD3(0, 0, 0.8))
        #expect(try Parts.common(box, raised) > 10, "it catches")
        #expect(try Parts.common(box, lid.translated(SIMD3(0, 0, 10))) < 1e-6, "off the box it is free")
    }

    /// The gap at the ring itself, straight across from the inside wall.
    @Test func theRingIsAClearanceFromTheWall() throws {
        let (box, lid) = try bodies(Parts.openBox() + [lid { $0.clearance = "0.3 mm"; $0.snap = "0 mm" }])
        let below = try KBody.primitive(.box(width: 200, length: 200, height: 5), on: Frame(origin: SIMD3(0, 0, 24.5), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "cut")
        let ring = try lid.boolean(below, SK_COMMON)
        #expect(abs(try ring.distance(.body, to: box, .body).distance - 0.3) < 1e-3)
        #expect(box.faceNames.allSatisfy { !$0.contains("groove") }, "with no click there is no groove")
    }

    @Test func theLidFollowsAnyShapeOfBox() throws {
        // Round.
        let round = [Feature(id: "b", name: "b", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "30 mm", diameter: "60 mm"))),
                     Feature(id: "shell", name: "shell", .shell(ShellFeature(body: "b", faces: [FaceRef(body: "b", face: "b.top")], thickness: "2 mm")))]
        // L-shaped, with an inside corner.
        let ell = Parts.box("b", 80, 60, 30) + Parts.box("c", x: 25, y: 20, 50, 40, 40, z: -5, .cut, target: "b")
            + [Feature(id: "shell", name: "shell", .shell(ShellFeature(body: "b", faces: [FaceRef(body: "b", face: "b.top")], thickness: "2 mm")))]
        for (name, features) in [("round", round), ("L", ell), ("sharp", Parts.openBox(round: 0)), ("wide corners", Parts.openBox(round: 12)), ("tight corners", Parts.openBox(round: 2.5))] {
            let (box, lid) = try bodies(features + [lid()])
            #expect(try Parts.sound(box) && Parts.sound(lid), "\(name)")
            #expect(try Parts.common(box, lid) < 1e-6, "\(name)")
            #expect(try Parts.common(box, lid.translated(SIMD3(0, 0, 0.8))) > 5, "\(name) catches")
        }
    }

    @Test func theLidFollowsTheSizeOfTheBoxAndItsOwn() throws {
        for (w, h, wall) in [(30.0, 12.0, 1.6), (80, 30, 2), (170, 100, 4)] {
            for (depth, thickness, snap) in [("6 mm", "3 mm", "0.3 mm"), ("9 mm", "1 mm", "0.15 mm"), ("4 mm", "8 mm", "0.5 mm")] {
                let (box, lid) = try bodies(Parts.openBox(w, w, h, wall: wall, round: wall + 2) + [lid { $0.depth = depth; $0.thickness = thickness; $0.snap = snap }])
                #expect(try Parts.sound(box) && Parts.sound(lid), "\(w) \(depth)")
                #expect(try Parts.common(box, lid) < 1e-6, "\(w) \(depth)")
                #expect(abs(try #require(lid.measure(.body).bounds).max.x - w / 2) < 2.01 + w / 2)
            }
        }
    }

    /// The box may lie on its side: up is out of the opening.
    @Test func aBoxOpenAtTheSideGetsItsLidThere() throws {
        let side = Parts.box("b", 40, 40, 40) + [Feature(id: "shell", name: "shell", .shell(ShellFeature(body: "b", faces: [FaceRef(body: "b", face: "b.right")], thickness: "2 mm")))]
        let r = try Parts.build(side + [lid { $0.rim = FaceRef(body: "b", face: "b.right") }])
        let box = try #require(r.body("b")), made = try #require(r.body("lid"))
        #expect(try Parts.common(box, made) < 1e-6)
        let b = try #require(box.measure(.body).bounds), l = try #require(made.measure(.body).bounds)
        #expect(abs(l.max.x - b.max.x - 3) < 1e-3)
    }

    @Test func theRimIsFound() throws {
        let r = try Parts.build(Parts.openBox())
        #expect(Regenerator.rim(of: try #require(r.body("b"))) == "b.top")
        let solid = try Parts.build(Parts.box("b", 20, 20, 20))
        #expect(Regenerator.rim(of: try #require(solid.body("b"))) == nil)
    }

    @Test func whatCantTakeALidSaysWhy() throws {
        func reason(_ features: [Feature], _ change: (inout SnapLidFeature) -> Void = { _ in }) -> String {
            let r = Regenerator.regenerate(Parts.document(features + [lid(change)]))
            #expect(r.body("lid") == nil)
            return r.errors["lid"] ?? "it was made"
        }
        #expect(reason(Parts.openBox(wall: 1)).contains("too thin"), "\(reason(Parts.openBox(wall: 1)))")
        #expect(reason(Parts.openBox(80, 50, 6)).contains("floor that is too high"), "\(reason(Parts.openBox(80, 50, 6)))")
        #expect(reason(Parts.openBox(7, 7, 30, round: 0)).contains("too narrow"), "\(reason(Parts.openBox(7, 7, 30, round: 0)))")
        // A bowl: its inside goes in from the rim at once.
        let bowl = Parts.box("b", 60, 60, 30) + [Feature(id: "c", name: "c", .primitive(PrimitiveFeature(kind: .sphere, plane: .face(FaceRef(body: "b", face: "b.top")), u: "30 mm", v: "30 mm",
                                                                                                         diameter: "50 mm", operation: .cut, target: "b")))]
        #expect(reason(bowl).contains("lean in"), "\(reason(bowl))")
        // A lip only 3 mm high, with a wider room under it: nothing for the ring to go along.
        let lip = Parts.box("b", 80, 50, 30) + Parts.box("c", 76, 46, 25, z: 2, .cut, target: "b") + Parts.box("d", 60, 30, 20, z: 20, .cut, target: "b")
        #expect(reason(lip).contains("straight down"), "\(reason(lip))")
        #expect(reason(Parts.box("b", 20, 20, 20)).contains("no opening"))
        #expect(reason(Parts.openBox()) { $0.snap = "2 mm" }.contains("0.6 mm"))
        // A block against the wall, to just under the rim.
        #expect(reason(block(28)).contains("in the way"), "\(reason(block(28)))")
    }

    private func block(_ height: Double) -> [Feature] { Parts.openBox() + Parts.box("c", x: 34, y: 0, 9, 6, height - 1, z: 1, .join, target: "b") }

    /// The same block right up to the rim is part of the opening's outline: the lid goes round it.
    @Test func theLidGoesRoundWhatIsPartOfTheRim() throws {
        let (box, lid) = try bodies(block(30) + [lid()])
        #expect(try Parts.sound(box) && Parts.sound(lid) && Parts.common(box, lid) < 1e-6)
    }
}

@Suite struct HingeTests {
    /// Two parts side by side, `apart` from each other along x.
    private func pair(_ h1: Double = 15, _ h2: Double = 15, apart: Double = 8.8, length: Double = 50, z2: Double = 0) -> [Feature] {
        Parts.box("a", x: -20 - apart / 2, 40, length, h1) + Parts.box("b", x: 20 + apart / 2, 40, length, h2, z: z2)
    }

    private func hinge(_ change: (inout HingeFeature) -> Void = { _ in }) -> Feature {
        var f = HingeFeature(face: FaceRef(body: "a", face: "a.right"), other: FaceRef(body: "b", face: "b.left"))
        change(&f)
        return Feature(id: "h", name: "Hinge", .hinge(f))
    }

    /// Turned about the pin from flat to shut, the parts never touch each other's hinge.
    private func turns(_ r: RegenResult, gap: Double, _ what: String) throws {
        let a = try #require(r.body("a")), b = try #require(r.body("b")), info = try #require(r.hinges["h"])
        #expect(try Parts.sound(a) && Parts.sound(b), "\(what)")
        for degrees in stride(from: 0.0, through: 175, by: 25) {
            let turned = try b.rotated(about: info.origin, axis: info.axis, angle: degrees * .pi / 180)
            let apart = try a.distance(.body, to: turned, .body).distance
            // Nearly shut, the parts themselves come together.
            #expect(degrees > 150 || apart > 0.95 * min(gap, 0.3), "\(what): \(apart) mm at \(degrees)°")
            #expect(try Parts.common(a, turned) < 1e-6, "\(what) at \(degrees)°")
        }
        #expect(try Parts.common(a, b.rotated(about: info.origin, axis: info.axis, angle: .pi)) < 0.01, "\(what) shut")
        // They can't come apart: pulled any way, the pin holds.
        for way in [SIMD3(1.0, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)] {
            #expect(try Parts.common(a, b.translated(way * (gap + 0.6))) > 0.1, "\(what): held along \(way)")
        }
    }

    @Test func thePartsPrintApartAndTurn() throws {
        let r = try Parts.build(pair() + [hinge()])
        try turns(r, gap: 0.4, "as it comes")
        let a = try #require(r.body("a")), b = try #require(r.body("b"))
        let gap = try a.distance(.body, to: b, .body).distance
        #expect(abs(gap - 0.4) < 1e-3, "the gap is what was asked for: \(gap)")
        #expect(r.bodies.count == 2)
    }

    @Test func itWorksOverASensibleRangeOfSizes() throws {
        for (gap, diameter, pin, knuckle) in [("0.3 mm", "6 mm", "2.5 mm", "5 mm"), ("0.5 mm", "10 mm", "5 mm", "12 mm"), ("0.8 mm", "8 mm", "3 mm", "10 mm")] {
            let r = try Parts.build(pair(apart: 12) + [hinge { $0.gap = gap; $0.diameter = diameter; $0.pin = pin; $0.knuckle = knuckle }])
            try turns(r, gap: Double(gap.dropLast(3))!, "\(gap) \(diameter)")
        }
        for (h1, h2, apart) in [(2.0, 2.0, 8.8), (3, 6, 8.8), (15, 15, 25), (60, 60, 8.8), (20, 24, 10)] {
            try turns(Parts.build(pair(h1, h2, apart: apart) + [hinge()]), gap: 0.4, "\(h1) and \(h2) high, \(apart) apart")
        }
    }

    /// Nothing under the hinge hangs in the air more than 45°, apart from the pin's round.
    @Test func theArmsSlopeSoItPrintsWithoutSupport() throws {
        let r = try Parts.build(pair(40, 40) + [hinge()])
        let a = try #require(r.body("a"))
        for flat in PrintLayout.flats(of: a) where flat.normal.z < -0.72 { #expect(flat.lo.z < 0.01, "\(flat)") }
    }

    @Test func aSecondHingeTurnsAboutTheSameLine() throws {
        var second = hinge { $0.position = "25 mm" }
        second.id = "h2"
        for height in [2.0, 15] {
            let r = try Parts.build(pair(height, height, length: 100) + [hinge { $0.position = "-25 mm" }, second])
            try turns(r, gap: 0.4, "two hinges, \(height) high")
        }
    }

    @Test func partsAlongTheOtherWayHingeToo() throws {
        let two = Parts.box("a", y: -24.4, 60, 40, 15) + Parts.box("b", y: 24.4, 50, 40, 15)
        let r = try Parts.build(two + [hinge { $0.face.face = "a.back"; $0.other.face = "b.front" }])
        try turns(r, gap: 0.4, "along y")
    }

    @Test func whatCantTakeAHingeSaysWhy() throws {
        func reason(_ features: [Feature], _ change: (inout HingeFeature) -> Void = { _ in }) -> String {
            let whole = Regenerator.regenerate(Parts.document(features)), r = Regenerator.regenerate(Parts.document(features + [hinge(change)]))
            #expect(r.body("a")?.volume == whole.body("a")?.volume, "the parts stay as they were")
            return r.errors["h"] ?? "it was made"
        }
        let near = reason(pair(apart: 5))
        #expect(near.contains("only 5 mm") && near.contains("3.8 mm further"), "\(near)")
        #expect(reason(pair(length: 25)).contains("31 mm") || reason(pair(length: 25)).contains("30.8 mm"), "\(reason(pair(length: 25)))")
        #expect(reason(pair(40, 5)).contains("different in height"), "\(reason(pair(40, 5)))")
        #expect(reason(pair()) { $0.face.face = "a.top" }.contains("upright"))
        #expect(reason(pair()) { $0.pin = "7 mm" }.contains("too thin"))
        #expect(reason(pair() + Parts.box("c", 4, 4, 30)).contains("in the way"))
    }

    @Test func thePlaceIsFoundFromAnySideOfAPart() throws {
        let r = try Parts.build(pair())
        for face in ["a.right", "a.top", "a.left"] {
            let spot = try #require(Regenerator.hingeSpot(on: FaceRef(body: "a", face: face), in: r))
            #expect(spot.face.face == "a.right" && spot.other == FaceRef(body: "b", face: "b.left"))
            #expect(abs(spot.apart - 8.8) < 1e-6 && abs(spot.length - 50) < 1e-6)
        }
        #expect(Regenerator.hingeSpot(on: FaceRef(body: "a", face: "a.right"), in: r, leaving: ["b"]) == nil)
    }

    /// In Print and in the file the two stay as they stand to each other, and other bodies keep away.
    @Test func hingedPartsStayTogetherOnTheBed() throws {
        let r = try Parts.build(pair() + [hinge()] + Parts.box("c", x: 100, 20, 20, 20))
        let groups = r.printGroups(of: r.bodies.map(\.id))
        #expect(groups == [[0, 1], [2]])
        let bed = SIMD3<Double>(180, 180, 180)
        for (turn, downs) in [(0.0, []), (30, []), (0, [nil, SIMD3(0, -1, 0), nil])] as [(Double, [SIMD3<Double>?])] {
            let laid = try PrintLayout.arranged(r.bodies.map(\.body), bed: bed, turn: turn, downs: downs, groups: groups)
            #expect(abs(try laid[0].distance(.body, to: laid[1], .body).distance - 0.4) < 1e-3)
            #expect(try Parts.common(laid[0], laid[1]) < 1e-6)
            let boxes = try laid.map { try #require($0.measure(.body).bounds) }
            #expect(abs(min(boxes[0].min.z, boxes[1].min.z)) < 0.01 && abs(boxes[2].min.z) < 0.01)
            #expect(try laid[2].distance(.body, to: laid[0], .body).distance > 5 && laid[2].distance(.body, to: laid[1], .body).distance > 5)
        }
        let apart = try PrintLayout.arranged(r.bodies.map(\.body), bed: bed)
        #expect(try apart[0].distance(.body, to: apart[1], .body).distance > 5, "without the groups they would be pulled apart")
    }
}

@Suite struct ScrewPostTests {
    /// The floor inside `Parts.openBox`.
    private func floor(_ r: RegenResult) throws -> FaceRef {
        let body = try #require(r.body("b"))
        let name = try #require(body.faceNames.first { n in
            guard let f = try? body.faceFrame(n) else { return false }
            return f.normal.z > 0.99 && abs(f.origin.z - 2) < 0.01
        })
        return FaceRef(body: "b", face: name)
    }

    private func post(_ face: FaceRef, _ change: (inout ScrewPostFeature) -> Void = { _ in }) -> Feature {
        var f = ScrewPostFeature(face: face)
        change(&f)
        return Feature(id: "p", name: "Post", .screwPost(f))
    }

    /// (u, v) of a point on the floor.
    private func uv(_ r: RegenResult, _ face: FaceRef, _ x: Double, _ y: Double) throws -> (u: String, v: String) {
        let f = try #require(r.body("b")).faceFrame(face.face), d = SIMD3(x, y, f.origin.z) - f.origin
        return ("\(simd_dot(d, f.xAxis)) mm", "\(simd_dot(d, f.yAxis)) mm")
    }

    @Test func inABoxItReachesToJustUnderTheRimHoweverHighThatIs() throws {
        for height in [15.0, 30, 60] {
            let before = try Parts.build(Parts.openBox(80, 50, height)), face = try floor(before), at = try uv(before, face, 20, 10)
            let r = try Parts.build(Parts.openBox(80, 50, height) + [post(face) { $0.u = at.u; $0.v = at.v; $0.height = nil }])
            let whole = try #require(before.body("b")), box = try #require(r.body("b"))
            #expect(try Parts.sound(box))
            let probe = try KBody.primitive(.cylinder(diameter: 3, height: 200), on: Frame(origin: SIMD3(20, 10, 0), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "probe")
            let ring = try KBody.primitive(.cylinder(diameter: 6, height: 200), on: Frame(origin: SIMD3(20, 10, 0), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "ring")
            let top = try #require(box.boolean(ring, SK_COMMON).measure(.body).bounds).max.z
            #expect(abs(top - (height - 0.5)) < 1e-3, "\(top)")
            // As much more plastic as the post is, less its hole.
            let post = .pi * 3.5 * 3.5 * (height - 2.5), hole = .pi * 1.3 * 1.3 * min(10, height - 3)
            #expect(abs(box.volume - whole.volume - (post - hole)) < 0.5, "\(box.volume - whole.volume) for \(post - hole)")
            #expect(try box.boolean(probe, SK_COMMON).volume > 1, "the floor under it is whole")
        }
    }

    @Test func theHoleSuitsTheScrewAndNeverComesOutBelow() throws {
        let slab = Parts.box("b", 40, 40, 3)
        for (own, deep) in [("4 mm", 3.5), ("10 mm", 9.5), ("25 mm", 10.0)] {
            let r = try Parts.build(slab + [post(FaceRef(body: "b", face: "b.top")) { $0.u = "20 mm"; $0.v = "20 mm"; $0.height = own }])
            let body = try #require(r.body("b"))
            #expect(try Parts.sound(body))
            let wall = try #require(body.faceNames.first { (try? body.faceCylinder($0))?.isHole == true })
            let hole = try body.faceCylinder(wall)
            #expect(abs(2 * hole.radius - 2.6) < 1e-6 && abs(hole.length - deep) < 1e-3, "\(own): \(hole.length)")
        }
    }

    @Test func aPatternRepeatsIt() throws {
        let slab = Parts.box("b", 60, 60, 3)
        let r = try Parts.build(slab + [post(FaceRef(body: "b", face: "b.top")) { $0.u = "10 mm"; $0.v = "10 mm" },
                                        Feature(id: "row", name: "row", .pattern(PatternFeature(kind: .linear, bodies: [], axis: .x, count: "3", spacing: "15 mm", features: ["p"])))])
        let body = try #require(r.body("b"))
        #expect(body.faceNames.filter { (try? body.faceCylinder($0))?.isHole == true }.count == 3)
    }

    @Test func whatCantTakeAPostSaysWhy() throws {
        let before = try Parts.build(Parts.openBox()), face = try floor(before)
        func reason(_ features: [Feature], _ x: Double, _ y: Double, _ change: (inout ScrewPostFeature) -> Void = { _ in }) throws -> String {
            let at = try uv(before, face, x, y)
            return Regenerator.regenerate(Parts.document(features + [post(face) { $0.u = at.u; $0.v = at.v; change(&$0) }])).errors["p"] ?? "it was made"
        }
        let atWall = try reason(Parts.openBox(), 36.2, 0)
        #expect(atWall.contains("something is there already"), "\(atWall)")
        #expect(try reason(Parts.openBox(), 60, 0).contains("over the edge"))
        #expect(try reason(Parts.openBox(), 0, 0) { $0.height = "1 mm" }.contains("at least 3 mm"))
        #expect(try reason(Parts.openBox(), 0, 0) { $0.diameter = "3 mm" }.contains("too thin"))
        let slab = Parts.box("b", 40, 40, 3)
        let open = Regenerator.regenerate(Parts.document(slab + [post(FaceRef(body: "b", face: "b.top")) { $0.u = "20 mm"; $0.v = "20 mm"; $0.height = nil }]))
        #expect(open.errors["p"]?.contains("no rim") == true)
        #expect(abs(try #require(open.body("b")).volume - 4800) < 1e-6)
    }
}
