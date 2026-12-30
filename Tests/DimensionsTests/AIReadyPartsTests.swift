// The ready-made parts an assistant can add (snap lid, hinge, screw post, bolt, print shapes, coil, gear), positions that follow
// parameters, and the small wrong answers the design levels found.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import CKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite @MainActor struct AIReadyPartsTests {
    private typealias Rig = (service: CADService, id: String, model: DocumentModel, rig: AIServiceTests.Rig)

    private func open() async -> Rig {
        let rig = AIServiceTests.Rig()
        let (id, model) = await rig.open(CADDocument())
        return (rig.service, id, model, rig)
    }

    /// What a change is refused with, message and reason; empty when it is made.
    private func refusal(_ t: Rig, _ tool: String, _ args: JSONValue) async -> String {
        do { try await run(t, tool, args) } catch { return (error as? AIError).map { $0.message + " " + ($0.reason ?? "") } ?? "\(error)" }
        return ""
    }

    @discardableResult
    private func run(_ t: Rig, _ tool: String, _ args: JSONValue) async throws -> ChangeResult {
        try await t.service.change(documentID: t.id, expectedRevision: nil, try AIOperationParser.parse(tool: tool, arguments: args))
    }

    private func set(_ t: Rig, _ name: String, _ value: JSONValue) async throws { try await run(t, "set_parameter", ["name": .string(name), "value": value]) }

    private func body(_ t: Rig, _ id: String) throws -> KBody { try #require(t.model.result?.body(id)) }

    /// The flat face of a body that looks along `way`: the farthest one that way, or the nearest (an inside floor).
    private func face(_ t: Rig, _ id: String, _ way: SIMD3<Double>, farthest: Bool = true) throws -> String {
        let b = try body(t, id)
        let found = b.faceNames.compactMap { name -> (String, Double)? in
            guard let f = try? b.faceFrame(name), simd_dot(simd_normalize(f.normal), way) > 0.999 else { return nil }
            return (name, simd_dot(f.origin, way))
        }
        let best = try #require(farthest ? found.max { $0.1 < $1.1 } : found.min { $0.1 < $1.1 })
        return "face:\(id)/\(best.0)"
    }

    private func wall(_ t: Rig, _ id: String) throws -> String {
        let b = try body(t, id)
        return "face:\(id)/\(try #require(b.faceNames.first { (try? b.faceCylinder($0))?.isHole == true }))"
    }

    /// Where the middle of the body's hole is.
    private func holeMiddle(_ t: Rig, _ id: String) throws -> SIMD3<Double> {
        let name = String(try wall(t, id).dropFirst("face:\(id)/".count))
        let b = try body(t, id).measure(.face(name)).bounds
        return (b.min + b.max) / 2
    }

    private func overlap(_ t: Rig, _ a: String, _ b: String) throws -> Double { try body(t, a).boolean(try body(t, b), SK_COMMON).volume }

    private let up = SIMD3<Double>(0, 0, 1)

    private func openBox(_ t: Rig) async throws {
        try await set(t, "BoxHeight", 30)
        try await run(t, "create_box", ["width": 60, "length": 40, "height": "BoxHeight", "id": "case"])
        try await run(t, "create_shell", ["body": "case", "open_faces": .array([.string(try face(t, "case", up))]), "thickness": 2])
    }

    // MARK: ready-made parts

    @Test func aSnapLidGoesOnABox() async throws {
        let t = await open()
        try await openBox(t)
        let whole = try body(t, "case").volume
        let r = try await run(t, "create_snap_lid", ["body": "case", "id": "lid", "thickness": 2.5])
        #expect(t.model.result?.bodies.count == 2 && r.feature?.type == "Snap Lid")
        #expect(try body(t, "case").volume < whole, "the groove is cut in the box")
        #expect(try overlap(t, "case", "lid") < 0.01)
        let names = t.model.document.parameters.map(\.name)
        #expect(names.contains("LidClearance") && names.contains("LidSnap") && !names.contains("LidThickness"), "what was sent is not made a parameter: \(names)")
        #expect(t.model.document.parameters.allSatisfy { $0.name == "BoxHeight" || !$0.comment.isEmpty })
        let before = try body(t, "lid").volume
        _ = try await t.service.modifyFeature(documentID: t.id, featureID: "lid", settings: ["thickness": 4], unlink: false)
        #expect(try body(t, "lid").volume > before + 60 * 40)
        // A solid block has nothing to put a lid on.
        try await run(t, "create_box", ["width": 10, "length": 10, "height": 10, "u": 100, "id": "block"])
        #expect(await refusal(t, "create_snap_lid", ["body": "block"]).contains("no opening"))
    }

    @Test func aScrewPostReachesTheRimAndFollowsTheBox() async throws {
        let t = await open()
        try await openBox(t)
        let floor = try face(t, "case", up, farthest: false)
        try await run(t, "create_screw_post", ["face": .string(floor), "at": [18, 10, 0], "screw": "M3", "id": "post"])
        func top() throws -> Double {
            let b = try body(t, "case")
            return try b.faceNames.compactMap { n -> Double? in
                guard let f = try? b.faceFrame(n), simd_dot(f.normal, up) > 0.999, let m = try? b.measure(.face(n)), abs(m.centroid.x - 18) < 0.1, abs(m.centroid.y - 10) < 0.1 else { return nil }
                return f.origin.z
            }.max() ?? .nan
        }
        #expect(abs(try top() - 29.5) < 1e-6, "half a millimetre under the rim")
        try await set(t, "BoxHeight", 45)
        #expect(abs(try top() - 44.5) < 1e-6)
        // The bolt goes through the lid into the post, and gets its hole there.
        try await run(t, "create_snap_lid", ["body": "case", "id": "lid"])
        let lid = try body(t, "lid").volume
        try await run(t, "create_bolt", ["face": .string(try wall(t, "case")), "id": "screw"])
        #expect(t.model.result?.bolts["screw"] != nil)
        #expect(try body(t, "lid").volume < lid - 5)
    }

    @Test func aHingeJoinsTwoPartsSideBySide() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 30, "length": 50, "height": 8, "u": -19.5, "id": "left"])
        let side = try face(t, "left", SIMD3(1, 0, 0))
        #expect(await refusal(t, "create_hinge", ["face": .string(side)]).contains("no other part"))
        try await run(t, "create_box", ["width": 30, "length": 50, "height": 8, "u": 19.5, "id": "right"])
        try await run(t, "create_hinge", ["face": .string(try face(t, "left", SIMD3(1, 0, 0))), "id": "hinge", "position": 5])
        let made = try #require(t.model.result?.hinges["hinge"])
        #expect(made.first == "left" && made.second == "right" && t.model.result?.bodies.count == 2)
        #expect(try overlap(t, "left", "right") < 0.001)
        _ = try await t.service.modifyFeature(documentID: t.id, featureID: "hinge", settings: ["position": -5, "pin_diameter": 2.5], unlink: true)
        #expect(t.model.result?.errors.isEmpty == true)
    }

    @Test func aBoltHoldsTwoPlatesWithANut() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 30, "length": 30, "height": 8, "id": "under"])
        try await run(t, "create_plane", ["base": "xy", "offset": 8, "id": "seam"])
        try await run(t, "create_box", ["width": 30, "length": 30, "height": 5, "id": "over", "plane": "plane:seam"])
        let a = try body(t, "under").volume, b = try body(t, "over").volume
        try await run(t, "create_bolt", ["face": .string(try face(t, "over", up)), "size": "M4", "head": "hex", "nut": "hex_pocket", "at": [5, 5, 0], "id": "bolt"])
        let info = try #require(t.model.result?.bolts["bolt"])
        #expect(info.length >= 13 - 4 && BoltSize.named("M4")!.lengths.contains(info.length), "\(info.length)")
        #expect(try body(t, "under").volume < a - 50)
        #expect(try body(t, "over").volume < b - 50)
        guard case .bolt(let f)? = t.model.document.features.last?.kind else { Issue.record("no bolt"); return }
        #expect(f.size == "M4" && f.head == .hex && f.nut == .hexPocket)
        let read = try await t.service.getFeature(documentID: t.id, featureID: "bolt").feature.parameters
        #expect(read["nut"] == .text("hex_pocket"), "read back as it is sent")
        _ = try await t.service.modifyFeature(documentID: t.id, featureID: "bolt", settings: ["u": 0, "v": 0], unlink: false)
        // Tight unless said, and changed on the bolt that is there.
        #expect(read["joint"] == .text("tight") && t.model.document.turningBolt("bolt") == nil)
        _ = try await t.service.modifyFeature(documentID: t.id, featureID: "bolt", settings: ["joint": "turns"], unlink: false)
        #expect(t.model.document.turningBolt("bolt") == "bolt")
        #expect(try await t.service.getFeature(documentID: t.id, featureID: "bolt").feature.parameters["joint"] == .text("turns"))
        await #expect(throws: AIError.self) { try await t.service.modifyFeature(documentID: t.id, featureID: "bolt", settings: ["joint": "loose"], unlink: false) }
        _ = try await t.service.modifyFeature(documentID: t.id, featureID: "bolt", settings: ["joint": "tight"], unlink: false)
        #expect(t.model.document.turningBolt("bolt") == nil)
        let top = try face(t, "over", up)
        #expect(await refusal(t, "create_bolt", ["face": .string(top), "joint": "loose"]).contains("turns"))
        try await run(t, "create_bolt", ["face": .string(top), "nut": "surface", "joint": "turns", "at": [-8, -8, 0], "id": "pivot"])
        #expect(t.model.document.turningBolt("pivot") == "pivot")
        #expect(await refusal(t, "create_bolt", ["face": .string(top), "size": "M9"]).contains("M3"))
        #expect(await refusal(t, "create_bolt", ["face": .string(top), "length": 13.7]).contains("not sold"))
    }

    /// Two blocks that meet along one edge: told when it is made, by the step's own warning, by `is_valid`, by the design check and by the
    /// strength test alike.
    @Test func aBodyThatOnlyTouchesItselfIsToldEverywhereAlike() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 20, "length": 20, "height": 8, "id": "a"])
        #expect(t.model.touchesItself("a") == false)
        let made = try await run(t, "create_box", ["width": 20, "length": 20, "height": 8, "u": 20, "v": 20, "operation": "join", "target": "a", "id": "b"])
        #expect(made.message.contains("only touch along a line"), "\(made.message)")
        #expect(made.bodies.map(\.isValid) == [false])
        #expect(try await t.service.checkDesign(documentID: t.id, bed: nil, minWall: nil).findings.contains { $0.code == "INVALID_BODY" })
        for _ in 0..<400 where t.model.flaws.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(t.model.flaws == ["a": "b"] && t.model.warningText(of: "b")?.contains("only touch along a line") == true)
        let shape = try #require(t.model.bodies.first), names = shape.body.faceNames
        func side(_ up: Double) throws -> FaceRef {
            FaceRef(body: "a", face: try #require(names.first { (try? shape.body.faceFrame($0)).map { $0.normal.z * up > 0.9 } ?? false }))
        }
        let setup = StressSetup(body: "a", held: [try side(-1)], pushes: [StressPush(faces: [try side(1)], amount: 5, unit: .newtons, direction: .down)], size: .coarse)
        #expect(throws: StressError.touchesItself(shape.name)) { try StressRun.run(setup, bodies: [(shape, nil)]) }
    }

    @Test func printShapesAndMountsGoOnAFace() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 90, "length": 90, "height": 10, "id": "plate"])
        let top = try face(t, "plate", up)
        let before = try body(t, "plate").volume
        try await run(t, "create_print_shape", ["shape": "fan", "kind": "60 mm", "face": .string(top), "id": "fan"])
        #expect(try body(t, "plate").volume < before - 20_000)
        guard case .printShape(let fan)? = t.model.document.features.last?.kind else { Issue.record("no fan"); return }
        #expect(fan.variant == "60 mm" && fan.size == "FanScrewSpacing" && t.model.document.parameters.first { $0.name == "FanScrewSpacing" }?.expression == "50 mm")
        let round = try wall(t, "plate")
        #expect(await refusal(t, "create_print_shape", ["shape": "fan", "kind": "61 mm", "face": .string(top)]).contains("40 mm"))
        #expect(await refusal(t, "create_print_shape", ["shape": "keyhole", "face": .string(round)]).contains("not a flat face"))
        #expect(await refusal(t, "create_print_shape", ["shape": "ball", "margin": 3, "face": .string(top)]).contains("no margin"))
        // Two halves of a joint share their size.
        try await run(t, "create_box", ["width": 30, "length": 30, "height": 20, "u": 100, "id": "arm"])
        try await run(t, "create_print_shape", ["shape": "ball", "face": .string(try face(t, "arm", up)), "size": 12, "id": "ball"])
        try await run(t, "create_box", ["width": 30, "length": 30, "height": 20, "u": 150, "id": "foot"])
        try await run(t, "create_print_shape", ["shape": "socket", "face": .string(try face(t, "foot", up)), "id": "socket"])
        guard case .printShape(let socket)? = t.model.document.features.last?.kind else { Issue.record("no socket"); return }
        #expect(socket.size.hasPrefix("12"), "\(socket.size)")
        _ = try await t.service.modifyFeature(documentID: t.id, featureID: "socket", settings: ["gap": 0.3], unlink: true)
        #expect(t.model.result?.errors.isEmpty == true)
    }

    @Test func aCoilIsWound() async throws {
        let t = await open()
        try await run(t, "create_coil", ["diameter": 20, "tube": 2, "pitch": 5, "turns": 4, "id": "spring"])
        let round = Double.pi * 20
        let length: Double = 4 * (round * round + 25).squareRoot()
        #expect(abs(try body(t, "spring").volume / (.pi * length) - 1) < 0.02)
        #expect(await refusal(t, "create_coil", ["diameter": 20, "tube": 4, "pitch": 3, "turns": 4]).contains("run into each other"))
    }

    @Test func gearsAreDrawnInASketchAndFollowParameters() async throws {
        let t = await open()
        try await run(t, "set_parameter", ["name": "BigTeeth", "value": 45, "unit": "none"])
        try await run(t, "create_sketch", ["plane": "xy", "id": "s"])
        let r = try await run(t, "edit_sketch", ["sketch_id": "s", "add": [
            ["type": "gear", "id": "small", "teeth": 15, "module": 1.5, "bore": 5],
            ["type": "gear", "id": "big", "teeth": "BigTeeth", "module": 1.5, "center": ["1.5 * (15 + BigTeeth) / 2", 0], "backlash": 0.15],
        ]])
        #expect(r.sketch?.gears.count == 2 && r.sketch?.gears.first?["id"] == .text("small"))
        try await run(t, "create_extrude", ["sketch_id": "s", "profiles": [["at": [5, 0]]], "distance": 8, "id": "pinion"])
        try await run(t, "create_extrude", ["sketch_id": "s", "profiles": [["at": [45, 0]]], "distance": 8, "id": "wheel"])
        #expect(try overlap(t, "pinion", "wheel") < 0.01)
        func right() throws -> Double { try body(t, "wheel").measure(.body).bounds.max.x }
        #expect(abs(try right() - (45 + 1.5 * 23.5)) < 0.2)
        try await set(t, "BigTeeth", 30)
        #expect(abs(try right() - (33.75 + 1.5 * 16)) < 0.2, "the wheel and where it stands follow")
        let changed = try await t.service.modifyFeature(documentID: t.id, featureID: "s", settings: ["small.bore": 6], unlink: false)
        #expect(changed.changes.first?.field == "small.bore")
        #expect(await refusal(t, "edit_sketch", ["sketch_id": "s", "add": [["type": "gear", "teeth": 2.5, "module": 1]]]).contains("whole number"))
    }

    /// Below 17 teeth a gear cut in metal has its foot cut away; nobody said so.
    @Test func aGearWithFewTeethIsTold() async throws {
        let t = await open()
        try await run(t, "create_sketch", ["plane": "xy", "id": "s"])
        func said(_ gear: JSONValue) async throws -> String { try await run(t, "edit_sketch", ["sketch_id": "s", "add": [gear]]).message }
        let few = try await said(["type": "gear", "id": "a", "teeth": 12, "module": 1.5])
        #expect(few.contains("12 teeth") && few.contains("17"), "\(few)")
        #expect(try await !said(["type": "gear", "id": "b", "teeth": 17, "module": 1.5, "center": [60, 0]]).contains("few"))
        #expect(try await !said(["type": "gear", "id": "c", "teeth": 12, "module": 1.5, "center": [0, 60], "pressure_angle": 25]).contains("few"))
    }

    /// The Ellipse tool was only there by hand: an assistant had to trace an oval with a spline.
    @Test func anEllipseIsDrawnAndFollowsParameters() async throws {
        let t = await open()
        try await run(t, "set_parameter", ["name": "Long", "value": 160])
        try await run(t, "create_sketch", ["plane": "xy", "id": "s"])
        let r = try await run(t, "edit_sketch", ["sketch_id": "s", "add": [["type": "ellipse", "id": "oval", "width": "Long", "height": 110, "center": [5, 0]]]])
        #expect(r.sketch?.degreesOfFreedom == 0)
        try await run(t, "create_extrude", ["sketch_id": "s", "profiles": "solid", "distance": 10, "id": "b"])
        // The kernel draws an ellipse as four curves, a few hundredths of a percent off the true one.
        #expect(abs(try body(t, "b").volume - .pi * 80 * 55 * 10) < 60)
        try await set(t, "Long", 120)
        let b = try body(t, "b").measure(.body).bounds
        #expect(abs(b.max.x - 65) < 0.01 && abs(b.max.y - 55) < 0.01, "\(b)")
        #expect(await refusal(t, "edit_sketch", ["sketch_id": "s", "add": [["type": "ellipse", "width": 10]]]).contains("height"))
    }

    /// The ring of a planetary gear:a disc with the ring's hole, and a planet that runs in it.
    @Test func aRingWithItsTeethInsideTakesAPlanet() async throws {
        let t = await open()
        try await run(t, "create_sketch", ["plane": "xy", "id": "s"])
        let r = try await run(t, "edit_sketch", ["sketch_id": "s", "add": [
            ["type": "circle", "id": "rim", "diameter": 96],
            ["type": "gear", "id": "ring", "teeth": 54, "module": 1.5, "backlash": 0.1, "inside": true],
        ]])
        #expect(r.sketch?.gears.first?["inside"] == .text("true"))
        try await run(t, "create_extrude", ["sketch_id": "s", "profiles": [["at": [46, 0]]], "distance": 8, "id": "wheel"])
        try await run(t, "create_sketch", ["plane": "xy", "id": "p"])
        try await run(t, "edit_sketch", ["sketch_id": "p", "add": [["type": "gear", "id": "planet", "teeth": 18, "module": 1.5, "backlash": 0.1, "center": [27, 0]]]])
        try await run(t, "create_extrude", ["sketch_id": "p", "profiles": [["at": [27, 0]]], "distance": 8, "id": "planet"])
        #expect(try overlap(t, "wheel", "planet") < 0.001)
        #expect(await refusal(t, "edit_sketch", ["sketch_id": "s", "add": [["type": "gear", "teeth": 54, "module": 1, "bore": 5, "inside": true]]]).contains("no bore"))
    }

    @Test func aThreadOfAnySizeCanBeMadeAndChanged() async throws {
        let t = await open()
        try await run(t, "create_sketch", ["plane": "xy", "id": "s"])
        try await run(t, "edit_sketch", ["sketch_id": "s", "add": [["type": "circle", "diameter": 40]]])
        try await run(t, "create_extrude", ["sketch_id": "s", "profiles": "solid", "distance": 20, "id": "neck"])
        let b = try body(t, "neck")
        let round = try #require(b.faceNames.first { (try? b.faceCylinder($0)) != nil })
        try await run(t, "create_thread", ["faces": [.string("face:neck/\(round)")], "diameter": 40, "pitch": 4, "id": "thread"])
        guard case .thread(let f)? = t.model.document.features.last?.kind else { Issue.record("no thread"); return }
        #expect(f.standard == .custom && t.model.result?.errors.isEmpty == true)
        _ = try await t.service.modifyFeature(documentID: t.id, featureID: "thread", settings: ["pitch": 3], unlink: false)
        #expect(t.model.result?.errors.isEmpty == true)
    }

    // MARK: joining

    /// A post cut off by a curved roof and joined to it leaves no circle on the outside, also when the part was hollowed in between.
    @Test func aPostThatEndsInACurvedRoofLeavesNoOutlineOnIt() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 70, "length": 30, "height": 40, "id": "case"])
        try await run(t, "create_sketch", ["plane": "xy", "id": "roof_s"])
        try await run(t, "edit_sketch", ["sketch_id": "roof_s", "add": [
            ["type": "arc", "id": "c", "from": [-40, 20], "through": [0, 30], "to": [40, 20]],
            ["type": "polyline", "id": "l", "points": [[40, 20], [40, 0], [-40, 0], [-40, 20]]],
        ]])
        try await run(t, "create_revolve", ["sketch_id": "roof_s", "profiles": "solid", "axis": "x", "operation": "intersect", "target": "case", "id": "roof"])
        try await run(t, "create_sketch", ["plane": "xy", "id": "post_s"])
        try await run(t, "edit_sketch", ["sketch_id": "post_s", "add": [["type": "circle", "center": [10, 3], "diameter": 8], ["type": "circle", "center": [-20, 0], "diameter": 6]]])
        try await run(t, "create_extrude", ["sketch_id": "post_s", "profiles": "solid", "distance": 50, "id": "post"])
        try await run(t, "create_combine", ["target": "post", "tools": ["case"], "operation": "intersect", "keep_tools": true])
        // Split first: the upper piece is a body of its own, that has to know its roof is still the one the posts end in.
        try await run(t, "create_plane", ["base": "xy", "offset": 5, "id": "low"])
        try await run(t, "create_split", ["bodies": ["case"], "plane": "plane:low", "id": "cut"])
        let top = "case~cut~1"
        try await run(t, "create_shell", ["body": .string(top), "open_faces": .array([.string(try face(t, top, -up))]), "thickness": 2])
        let roofs = { (b: KBody) in b.faceNames.filter { $0.hasPrefix("roof.side.c") }.count }
        let before = (roofs(try body(t, top)), roofs(try body(t, "post")))
        #expect(before == (1, 2))
        let area = try body(t, top).measure(.face("roof.side.c")).size
        let whole = try body(t, top).volume
        try await run(t, "create_combine", ["target": .string(top), "tools": ["post"], "operation": "join"])
        let b = try body(t, top)
        #expect(b.isValid && b.volume > whole + 1000)
        #expect(roofs(b) == 1, "\(b.faceNames)")
        #expect(abs(try b.measure(.face("roof.side.c")).size - area) < 1e-3, "the roof is whole, as it was before")
        #expect(t.model.result?.errors.isEmpty == true)
    }

    // MARK: positions

    @Test func aHolePlacedWithParametersFollowsThem() async throws {
        let t = await open()
        try await set(t, "Width", 40)
        try await run(t, "create_box", ["width": "Width", "length": 40, "height": 10, "id": "plate"])
        let top = try face(t, "plate", up)
        try await run(t, "create_hole", ["face": .string(top), "at": ["Width / 2 - 8", "-Width / 8", 0], "diameter": 5, "through_all": true, "id": "hole"])
        var middle = try holeMiddle(t, "plate")
        #expect(abs(middle.x - 12) < 1e-3 && abs(middle.y + 5) < 1e-3, "\(middle)")
        try await set(t, "Width", 64)
        middle = try holeMiddle(t, "plate")
        #expect(abs(middle.x - 24) < 1e-3 && abs(middle.y + 8) < 1e-3, "\(middle)")
    }

    @Test func aFaceTellsWhereItsPositionsAreMeasuredFrom() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 40, "length": 30, "height": 10, "u": 7, "id": "plate"])
        let side = try face(t, "plate", SIMD3(1, 0, 0))
        let info = try #require(try await t.service.getBody(documentID: t.id, bodyID: "plate").faces.first { $0.id == side })
        let o = try #require(info.origin), u = try #require(info.uAxis), v = try #require(info.vAxis)
        let at = [27.0, -4, 6]
        let uv = [u, v].map { axis in (0..<3).reduce(0) { $0 + (at[$1] - o[$1]) * axis[$1] } }
        try await run(t, "create_hole", ["face": .string(side), "u": .double(uv[0]), "v": .double(uv[1]), "diameter": 2, "depth": 5])
        let middle = try holeMiddle(t, "plate")
        #expect(abs(middle.y - at[1]) < 1e-3 && abs(middle.z - at[2]) < 1e-3, "\(middle) for \(at)")
    }

    // MARK: small wrong answers

    @Test func aMoveByAParameterThatIsZeroNowIsMade() async throws {
        let t = await open()
        try await set(t, "Opening", 0)
        try await run(t, "create_box", ["width": 10, "length": 10, "height": 10, "id": "drawer"])
        try await run(t, "create_move", ["bodies": ["drawer"], "dx": "Opening", "id": "slide"])
        try await set(t, "Opening", 25)
        #expect(abs(try body(t, "drawer").measure(.body).bounds.max.x - 30) < 0.01)
        #expect(await refusal(t, "create_move", ["bodies": ["drawer"], "dx": 0]).contains("zero"), "a plain 0 moves nothing, ever")
    }

    @Test func aHelperPlaneIsHiddenOnceItIsUsed() async throws {
        let t = await open()
        try await run(t, "create_plane", ["base": "xy", "offset": 15, "id": "mid"])
        #expect(!t.model.document.hidden.contains("mid"))
        try await run(t, "create_sketch", ["plane": "plane:mid", "id": "s"])
        #expect(t.model.document.hidden.contains("mid"))
    }

    @Test func theOutlineOfACutIsNotAHoleOnAnyAxis() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 40, "length": 40, "height": 40, "id": "b"])
        try await run(t, "create_shell", ["body": "b", "open_faces": .array([.string(try face(t, "b", up))]), "thickness": 3])
        for axis in ["x", "y", "z"] {
            let r = try await t.service.sliceBody(documentID: t.id, bodyID: "b", axis: axis, offsets: [axis == "z" ? 20 : 0], tolerance: 0.02, includePoints: false)
            #expect(r.sections[0].loops.map(\.hole) == (axis == "z" ? [false, true] : [false]), "\(axis): \(r.sections[0].loops)")
        }
    }

    @Test func aPictureShowsThePartPutTogetherWhileItIsLaidOutToPrint() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 40, "length": 40, "height": 5, "id": "under"])
        try await run(t, "create_box", ["width": 40, "length": 40, "height": 5, "plane": .string(try face(t, "under", up)), "id": "over"])
        func heights() -> [Float] { ViewportSnapshot.shown(t.model).map { m in stride(from: 2, to: m.mesh.positions.count, by: 3).map { m.mesh.positions[$0] }.max() ?? 0 } }
        #expect(heights() == [5, 10])
        t.model.setWorkspace(.print)
        #expect(heights() == [5, 10])
    }

    @Test func aCountersinkHasNoDepthOfItsOwn() async throws {
        let t = await open()
        try await run(t, "create_box", ["width": 40, "length": 40, "height": 8, "id": "plate"])
        let top = try face(t, "plate", up)
        try await run(t, "create_hole", ["face": .string(top), "preset": "m4-flat-head", "id": "sunk"])
        let read = try await t.service.getFeature(documentID: t.id, featureID: "sunk").feature.parameters
        #expect(read["head_diameter"] != nil && read["head_angle"] != nil && read["head_depth"] == nil)
    }
}
