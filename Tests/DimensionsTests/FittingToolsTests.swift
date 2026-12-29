// Snap Lid, Hinge and Screw Post as they are used: press, click, change a parameter, undo, save and open, and a refusal that changes nothing.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct FittingToolsTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box(_ id: FeatureID, x: Double = 0, _ w: Double, _ l: Double, _ h: String) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(x) mm", width: "\(w) mm", length: "\(l) mm", height: h, operation: .newBody)))
    }

    /// An open box, 80 × 50 × 30, walls 2.
    private var openBox: [Feature] {
        [box("b", 80, 50, "30 mm"), Feature(id: "shell", name: "shell", .shell(ShellFeature(body: "b", faces: [FaceRef(body: "b", face: "b.top")])))]
    }

    /// Two blocks side by side.
    private func pair(apart: Double = 8.8) -> [Feature] { [box("a", x: -20 - apart / 2, 40, 50, "15 mm"), box("b", x: 20 + apart / 2, 40, 50, "15 mm")] }

    private func open(_ features: [Feature], _ parameters: [Parameter] = []) async throws -> (model: DocumentModel, undo: UndoManager) {
        var d = CADDocument(parameters: parameters)
        d.features = features
        let model = DocumentModel(document: d), undo = UndoManager()
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        model.undoManager = undo
        return (model, undo)
    }

    /// A click from above at a point, on the face of the body it hits first.
    private func click(_ model: DocumentModel, x: Double, y: Double) async throws {
        let origin = SIMD3(x, y, 200.0), down = SIMD3(0.0, 0, -1)
        model.clickRay = (origin, down)
        model.clickRayNext = (origin + SIMD3(0.01, 0, 0), down)
        var best: (pick: PickID, z: Double)?
        for (i, mesh) in model.meshes.enumerated() {
            guard let body = model.result?.body(mesh.id) else { continue }
            for (k, name) in mesh.mesh.faceNames.enumerated() {
                if let hit = body.faceHit(name, origin: origin, direction: down), hit.z > best?.z ?? -.infinity { best = (PickID(body: i, face: k), hit.z) }
            }
        }
        model.click(try #require(best).pick, additive: false)
        try await settle(model)
    }

    /// One Undo takes the whole step back, parameters and all, and Redo brings it back.
    private func undoesInOneStep(_ model: DocumentModel, _ undo: UndoManager, to before: CADDocument) async throws {
        let after = model.document
        // Every change of the document is an undo step of its own; without a run loop the undo manager can't show that here.
        #expect(model.documentRevision == 1, "one change since it was opened")
        undo.undo()
        try await settle(model)
        #expect(model.document == before && !undo.canUndo, "one undo step")
        undo.redo()
        try await settle(model)
        #expect(model.document == after)
    }

    private func value(_ model: DocumentModel, _ name: String) throws -> Double { try model.parameterValues.value(of: name, kind: .length) }

    private func set(_ model: DocumentModel, _ name: String, _ expression: String) async throws {
        model.mutate("Edit Parameter") { d in
            if let i = d.parameters.firstIndex(where: { $0.name == name }) { d.parameters[i].expression = expression }
        }
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(name) = \(expression): \(model.result?.errors ?? [:])")
    }

    private func gap(_ model: DocumentModel, _ a: FeatureID, _ b: FeatureID) throws -> Double {
        try #require(model.result?.body(a)).distance(.body, to: try #require(model.result?.body(b)), .body).distance
    }

    // MARK: Snap Lid

    @Test func snapLidPutsALidOnTheOnlyBoxInOneClick() async throws {
        try await withOwnPrinterSettings { settings in
            settings.set(0.3, forKey: Preferences.fitClearance)
            let (model, undo) = try await open(openBox)
            let before = model.document
            model.run(.snapLid)
            try await settle(model)
            #expect(model.alert == nil && model.pendingTool == nil)
            #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
            #expect(model.bodies.map(\.name) == ["Body1", "Lid"])
            #expect(try value(model, "LidClearance") == 0.3, "the user's own clearance")
            #expect(model.document.parameters.map(\.name) == ["LidClearance", "LidThickness", "LidRimDepth", "LidRimWall", "LidSnap"])
            #expect(model.document.parameters.allSatisfy { !$0.comment.isEmpty }, "a note on every one")
            try await undoesInOneStep(model, undo, to: before)
        }
    }

    @Test func aFilamentsOwnClearanceIsUsed() async throws {
        try await withOwnPrinterSettings { settings in
            settings.set(0.3, forKey: Preferences.fitClearance)
            let petg = try JSONEncoder().encode([FilamentFit(filament: "PETG", clearance: 0.45, tried: 0.45, answer: .good)])
            Preferences.filamentFitResults = try #require(FilamentFits(rawValue: String(decoding: petg, as: UTF8.self)))
            let (model, _) = try await open(openBox)
            model.mutate("Filament") { $0.bodyFilaments["b"] = "PETG" }
            model.run(.snapLid)
            try await settle(model)
            #expect(try value(model, "LidClearance") == 0.45)
        }
    }

    @Test func theLidsParametersChangeIt() async throws {
        let (model, _) = try await open(openBox)
        model.run(.snapLid)
        try await settle(model)
        let lid = try #require(model.bodies.last?.id)
        try await set(model, "LidThickness", "5 mm")
        #expect(abs(try #require(model.result?.body(lid)?.bounds).max.z - 35) < 0.05)
        try await set(model, "LidRimDepth", "10 mm")
        #expect(abs(try #require(model.result?.body(lid)?.bounds).min.z - 20) < 0.05)
        for clearance in ["0.1 mm", "0.5 mm"] {
            try await set(model, "LidClearance", clearance)
            let a = try #require(model.result?.body("b")), b = try #require(model.result?.body(lid))
            #expect(a.isValid && b.isValid)
        }
        // A bigger box gets a bigger lid.
        model.updateFeature("b", "Edit") { f in
            if case .primitive(var p) = f.kind { p.width = "120 mm"; f.kind = .primitive(p) }
        }
        try await settle(model)
        let b = try #require(model.result?.body(lid)?.bounds)
        #expect(abs(b.max.x - b.min.x - 120) < 0.05)
        #expect(model.result?.errors.isEmpty == true)
    }

    @Test func namesAlreadyInTheDesignAreLeftAlone() async throws {
        let (model, _) = try await open(openBox, [Parameter("LidThickness", "9 mm", comment: "mine")])
        model.run(.snapLid)
        try await settle(model)
        #expect(model.document.parameters.first == Parameter("LidThickness", "9 mm", comment: "mine"))
        #expect(Set(model.document.parameters.map { $0.name.lowercased() }).count == model.document.parameters.count)
        #expect(model.result?.errors.isEmpty == true)
        let lid = try #require(model.bodies.last?.id)
        #expect(abs(try #require(model.result?.body(lid)?.bounds).max.z - 33) < 0.05, "3 mm thick, not the user's 9")
    }

    @Test func withMorePartsItWaitsForTheBoxToBeClicked() async throws {
        let (model, undo) = try await open(openBox + [box("c", x: 100, 20, 20, "20 mm")])
        let before = model.document
        model.run(.snapLid)
        #expect(model.pendingTool == .snapLid && model.document == before)
        try await click(model, x: 100, y: 0)
        #expect(model.alert?.title.contains("no opening") == true && model.document == before && !undo.canUndo)
        #expect(model.pendingTool == .snapLid, "another part can be clicked")
        model.alert = nil
        try await click(model, x: 39, y: 0)
        #expect(model.alert == nil && model.pendingTool == nil && model.bodies.count == 3)
        try await undoesInOneStep(model, undo, to: before)
    }

    @Test func aSolidBlockGetsNoLidAndNothingChanges() async throws {
        let (model, undo) = try await open([box("b", 40, 40, "20 mm")])
        let before = model.document
        model.run(.snapLid)
        try await settle(model)
        #expect(model.alert?.message.contains("Shell") == true)
        #expect(model.document == before && !undo.canUndo && model.pendingTool == nil)
    }

    @Test func aBoxWithThinWallsSaysWhyAndNothingChanges() async throws {
        let thin = [box("b", 80, 50, "30 mm"), Feature(id: "shell", name: "shell", .shell(ShellFeature(body: "b", faces: [FaceRef(body: "b", face: "b.top")], thickness: "0.8 mm")))]
        let (model, undo) = try await open(thin)
        let before = model.document
        model.run(.snapLid)
        try await settle(model)
        #expect(model.alert?.title == "Body1 can't take a snap lid" && model.alert?.message.contains("too thin") == true, "\(model.alert?.message ?? "")")
        #expect(model.document == before && !undo.canUndo)
    }

    // MARK: Hinge

    @Test func hingeJoinsTheOnlyTwoPartsInOneClick() async throws {
        for (fit, expected) in [(0.1, 0.3), (0.2, 0.4), (0.25, 0.5)] {
            try await withOwnPrinterSettings { settings in
                settings.set(fit, forKey: Preferences.fitClearance)
                let (model, undo) = try await open(pair(apart: 10))
                let before = model.document
                model.run(.hinge)
                try await settle(model)
                #expect(model.alert == nil && model.pendingTool == nil, "\(model.alert?.message ?? "")")
                #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
                #expect(abs(try value(model, "HingeClearance") - expected) < 1e-9)
                #expect(abs(try gap(model, "a", "b") - expected) < 1e-3, "as measured in the parts")
                #expect(model.bodies.count == 2)
                #expect(model.document.parameters.map(\.name) == ["HingeClearance", "HingeThickness", "HingePinThickness", "HingeKnuckleLength"])
                #expect(model.document.parameters.allSatisfy { !$0.comment.isEmpty })
                try await undoesInOneStep(model, undo, to: before)
                try await set(model, "HingeClearance", "0.6 mm")
                #expect(abs(try gap(model, "a", "b") - 0.6) < 1e-3)
            }
        }
    }

    /// Where along the parts it was clicked is where it goes, as far as the parts reach.
    @Test func aClickedHingeGoesWhereTheClickWas() async throws {
        let long = [box("a", x: -24.4, 40, 120, "15 mm"), box("b", x: 24.4, 40, 120, "15 mm"), box("c", x: 200, 20, 20, "5 mm")]
        for (y, expected) in [(30.0, 30.0), (0, 0), (58, 44.6)] {
            let (model, _) = try await open(long)
            model.run(.hinge)
            #expect(model.pendingTool == .hinge)
            try await click(model, x: -10, y: y)
            #expect(model.alert == nil, "\(model.alert?.message ?? "")")
            let at = try #require(model.result?.hinges.values.first).origin
            #expect(abs(at.x) < 1e-6, "midway between them")
            let hinge = try #require(model.document.features.lazy.compactMap { f in if case .hinge(let h) = f.kind { h } else { nil } }.first)
            #expect(abs(abs(try value(model, hinge.position)) - expected) < 0.06, "\(hinge.position) for \(y)")
        }
    }

    @Test func partsTooCloseSayHowFarToMoveAndNothingChanges() async throws {
        let (model, undo) = try await open(pair(apart: 4))
        let before = model.document
        model.run(.hinge)
        try await settle(model)
        #expect(model.alert?.title == "A hinge doesn't fit here" && model.alert?.message.contains("only 4 mm") == true, "\(model.alert?.message ?? "")")
        #expect(model.document == before && !undo.canUndo)
    }

    @Test func onePartAloneGetsNoHinge() async throws {
        let (model, undo) = try await open([box("a", 40, 40, "10 mm")])
        let before = model.document
        model.run(.hinge)
        try await click(model, x: 0, y: 0)
        #expect(model.alert?.title.contains("no other part") == true && model.document == before && !undo.canUndo)
    }

    /// Exported one file each, parts on one hinge still share theirs: apart they could never be joined.
    @Test func hingedPartsAreExportedTogether() async throws {
        let (model, _) = try await open(pair() + [box("c", x: 100, 20, 20, "5 mm")])
        model.run(.hinge)
        try await click(model, x: -5, y: 0)
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dimensions-hinge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let written = model.writeIndividually(model.bodies, format: .stl, into: dir)
        #expect(written.map(\.lastPathComponent) == ["Body1 and Body2.stl", "Body3.stl"])
    }

    // MARK: Screw Post

    private func posts(_ model: DocumentModel) -> [ScrewPostFeature] {
        model.document.features.compactMap { f in if case .screwPost(let p) = f.kind { p } else { nil } }
    }

    private func height(_ model: DocumentModel, x: Double, y: Double) throws -> Double {
        // Beside the hole, on the post.
        let body = try #require(model.result?.body("b"))
        let heights: [Double] = body.faceNames.compactMap { body.faceHit($0, origin: SIMD3(x + 2.5, y, 200), direction: SIMD3(0, 0, -1))?.z }
        return try #require(heights.max())
    }

    @Test func aPostGoesWhereItIsClickedUpToTheRim() async throws {
        try await withOwnPrinterSettings { settings in
            var tested = BoltTestResults()
            tested["M3"] = BoltTestResult(size: "M3", bites: 2.8)
            settings.set(tested.rawValue, forKey: Preferences.boltTests)
            let (model, undo) = try await open(openBox)
            let before = model.document
            model.run(.screwPost)
            #expect(model.pendingTool == .screwPost)
            try await click(model, x: 30, y: 15)
            #expect(model.alert == nil, "\(model.alert?.message ?? "")")
            #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
            #expect(abs(try height(model, x: 30, y: 15) - 29.5) < 1e-3, "half a millimetre under the rim, where it was clicked")
            #expect(try value(model, "PostScrewHole") == 2.8, "the tested hole")
            #expect(model.document.parameters.map(\.name) == ["PostThickness", "PostBelowRim", "PostScrewHole", "PostHoleDepth"])
            #expect(model.document.parameters.allSatisfy { !$0.comment.isEmpty })
            #expect(model.bodies.count == 1)
            try await undoesInOneStep(model, undo, to: before)
            // The next one is like it, and both change together.
            model.run(.screwPost)
            try await click(model, x: -30, y: -15)
            #expect(posts(model).count == 2 && model.document.parameters.count == 4)
            try await set(model, "PostBelowRim", "3 mm")
            #expect(abs(try height(model, x: 30, y: 15) - 27) < 1e-3)
            #expect(abs(try height(model, x: -30, y: -15) - 27) < 1e-3)
            // A higher box has higher posts.
            model.updateFeature("b", "Edit") { f in
                if case .primitive(var p) = f.kind { p.height = "50 mm"; f.kind = .primitive(p) }
            }
            try await settle(model)
            #expect(abs(try height(model, x: 30, y: 15) - 47) < 1e-3)
            #expect(model.result?.errors.isEmpty == true)
        }
    }

    @Test func theInspectorChangesTheScrewAndTheHeight() async throws {
        try await withOwnPrinterSettings { _ in
            let (model, _) = try await open(openBox)
            model.run(.screwPost)
            try await click(model, x: 25, y: 10)
            let id = try #require(model.document.features.last?.id), m4 = try #require(BoltSize.named("M4"))
            model.setPostScrew(id, m4)
            try await settle(model)
            #expect(posts(model).first?.screw == "M4")
            #expect(abs(try value(model, "PostScrewHole") - m4.pilot) < 1e-9)
            #expect(try value(model, "PostThickness") == ScrewPostFeature.sizes(for: m4).diameter)
            #expect(model.document.parameters.first { $0.name == "PostScrewHole" }?.comment.contains("M4") == true)
            model.setPostUpToRim(false, of: id)
            try await settle(model)
            #expect(try value(model, try #require(posts(model).first?.height)) == 27.5, "the height it has")
            #expect(abs(try height(model, x: 25, y: 10) - 29.5) < 1e-3)
            model.setPostUpToRim(true, of: id)
            try await settle(model)
            #expect(posts(model).first?.height == nil && model.result?.errors.isEmpty == true)
        }
    }

    @Test func onAPlateItHasAHeightAndAddBoltTakesItsScrew() async throws {
        try await withOwnPrinterSettings { _ in
            let (model, _) = try await open([box("b", 40, 40, "3 mm")])
            model.run(.screwPost)
            try await click(model, x: 5, y: 5)
            #expect(model.alert == nil, "\(model.alert?.message ?? "")")
            #expect(abs(try height(model, x: 5, y: 5) - 13) < 1e-3)
            #expect(try value(model, "PostHeight") == 10)
            let found = try #require(model.boltHole(nil, ray: (SIMD3(5, 5, 200), SIMD3(0, 0, -1))))
            #expect(abs(2 * found.cylinder.radius - 2.6) < 1e-6)
        }
    }

    @Test func aPostOverTheEdgeSaysWhyAndNothingChanges() async throws {
        let (model, undo) = try await open([box("b", 40, 40, "3 mm")])
        let before = model.document
        model.run(.screwPost)
        try await click(model, x: 19, y: 0)
        #expect(model.alert?.title == "A post can't go there" && model.alert?.message.contains("over the edge") == true, "\(model.alert?.message ?? "")")
        #expect(model.document == before && !undo.canUndo && model.pendingTool == .screwPost)
    }

    // MARK: A lid on the printer

    /// The flat area of an STL that lies on the bed, and its box.
    private func onTheBed(_ url: URL) throws -> (area: Double, lo: SIMD3<Double>, hi: SIMD3<Double>) {
        var corners: [SIMD3<Double>] = []
        // An 80-byte heading, the number of triangles, then 50 bytes each: its normal, its three corners and two bytes to spare.
        let data = try Data(contentsOf: url)
        func number(_ at: Int) -> Double { data.withUnsafeBytes { Double($0.loadUnaligned(fromByteOffset: at, as: Float.self)) } }
        for t in stride(from: 84, to: data.count - 49, by: 50) {
            for c in 1...3 { corners.append(SIMD3(number(t + c * 12), number(t + c * 12 + 4), number(t + c * 12 + 8))) }
        }
        try #require(!corners.isEmpty)
        var out = (area: 0.0, lo: SIMD3<Double>(repeating: .infinity), hi: SIMD3<Double>(repeating: -.infinity))
        for t in stride(from: 0, to: corners.count - 2, by: 3) {
            let p = Array(corners[t..<t + 3])
            for q in p { out.lo = simd_min(out.lo, q); out.hi = simd_max(out.hi, q) }
            if p.allSatisfy({ abs($0.z) < 0.01 }) { out.area += simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) / 2 }
        }
        return out
    }

    /// As Snap Lid leaves it, the lid prints with its plate on the bed and its ring up, and the box on its floor: in Print and in the file.
    @Test func theLidPrintsPlateDownAndTheBoxOnItsFloor() async throws {
        func round(_ d: Double) -> [Feature] {
            [Feature(id: "b", name: "b", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "30 mm", diameter: "\(d) mm"))), openBox[1]]
        }
        let small = [box("b", 25, 14, "40 mm"), openBox[1]]
        for (what, features, foot, changes) in [
            ("box", openBox, 80.0 * 50, [:]), ("thin lid", openBox, 80 * 50, ["LidThickness": "1 mm"]),
            ("no click", openBox, 80 * 50, ["LidSnap": "0 mm"]), ("thick lid, deep ring", openBox, 80 * 50, ["LidThickness": "8 mm", "LidRimDepth": "12 mm"]),
            ("round", round(60), .pi * 900, [:]), ("small and round", round(16), .pi * 64, [:]), ("small and tall", small, 25 * 14, [:]),
        ] as [(String, [Feature], Double, [String: String])] {
            let (model, _) = try await open(features)
            model.run(.snapLid)
            try await settle(model)
            for (name, value) in changes { try await set(model, name, value) }
            let lid = try #require(model.bodies.last)
            model.setWorkspace(.print)
            let scene = try #require(model.printScene)
            #expect(scene.way(of: "b") == .asDrawn, "\(what)")
            #expect(scene.way(of: lid.id) == .upsideDown, "\(what)")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dimensions-lid-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let files = model.writeIndividually(model.bodies, format: .stl, into: dir, layOut: true)
            try #require(files.count == 2)
            let thick = try value(model, "LidThickness"), deep = try value(model, "LidRimDepth")
            let made = try onTheBed(files[1]), under = try onTheBed(files[0])
            #expect(abs(made.lo.z) < 0.01 && abs(made.hi.z - thick - deep) < 0.02, "\(what): \(made)")
            // All of the plate but its rounded edge, and all of the box's floor.
            #expect(made.area > 0.6 * foot && made.area <= foot + 0.1, "\(what): \(made.area) of \(foot) mm² on the bed")
            #expect(abs(under.lo.z) < 0.01 && abs(under.area - foot) < 0.01 * foot, "\(what): \(under.area) of \(foot) mm² on the bed")
        }
    }

    /// The side the user picks wins over that.
    @Test func aLidTheUserTurnedStaysTurned() async throws {
        let (model, _) = try await open(openBox)
        model.run(.snapLid)
        try await settle(model)
        let lid = try #require(model.bodies.last)
        let side = try #require(lid.body.faceNames.first { n in
            guard let f = try? lid.body.faceFrame(n), let m = try? lid.body.measure(.face(n)) else { return false }
            return f.normal.x > 0.999 && m.bounds.max.x > 39.99
        })
        let i = try #require(model.meshes.firstIndex { $0.id == lid.id })
        model.setWorkspace(.print)
        model.toggleSideDownPick()
        model.pickSideDown(PickID(body: i, face: try #require(model.meshes[i].mesh.faceNames.firstIndex(of: side))))
        try await settle(model)
        #expect(model.printScene?.way(of: lid.id) == .onItsSide && model.printScene?.way(of: "b") == .asDrawn)
    }

    // MARK: A bolt into a post

    private func bolts(_ model: DocumentModel) -> [(id: FeatureID, bolt: BoltFeature)] {
        model.document.features.compactMap { f in if case .bolt(let b) = f.kind { (f.id, b) } else { nil } }
    }

    private func volume(_ model: DocumentModel, _ id: FeatureID) throws -> Double { try #require(model.result?.body(id)).volume }

    /// Bolts in the finished design with something wrong.
    private func faults(_ model: DocumentModel) throws -> [String] { BoltCheck.run(try #require(model.result)).flatMap { $0.issues.map(\.message) } }

    /// An open box with a post at (25, 10) and a lid over it: made with Snap Lid, or a plain plate lying on the rim.
    private func lidOverPost(height: Double = 30, snap: Bool) async throws -> (model: DocumentModel, undo: UndoManager, lid: FeatureID) {
        let (model, undo) = try await open([box("b", 80, 50, "\(height) mm"), openBox[1]])
        model.run(.screwPost)
        try await click(model, x: 25, y: 10)
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        if snap {
            model.run(.snapLid)
        } else {
            model.mutate("Plate") { d in
                d.features.append(Feature(id: "top", name: "top", .plane(PlaneFeature(base: .xy, offset: "\(height) mm"))))
                d.features.append(Feature(id: "plate", name: "plate", .primitive(PrimitiveFeature(kind: .box, plane: .plane("top"), width: "80 mm", length: "50 mm", height: "3 mm",
                                                                                                   operation: .newBody))))
            }
        }
        try await settle(model)
        #expect(model.alert == nil && model.result?.errors.isEmpty == true, "\(model.alert?.message ?? "") \(model.result?.errors ?? [:])")
        return (model, undo, try #require(model.bodies.last?.id))
    }

    /// How wide the holes are that go through a body at (x, y).
    private func holes(_ model: DocumentModel, _ id: FeatureID, x: Double, y: Double) throws -> [Double] {
        let body = try #require(model.result?.body(id))
        return body.faceNames.compactMap { n in
            guard let c = try? body.faceCylinder(n), c.isHole, simd_length(SIMD2(c.start.x - x, c.start.y - y)) < 0.01 else { return nil }
            return (2000 * c.radius).rounded() / 1000
        }
    }

    /// Clicked on the lid, near enough over the post: the bolt goes through the lid and into the post's own hole, which stays as it is.
    @Test func aBoltClickedOnTheLidGoesIntoThePostUnderIt() async throws {
        try await withOwnPrinterSettings { _ in
            for snap in [true, false] {
                // In a low box an M3 bolt is long enough to go right through the floor; in a high one it is not.
                for height in [15.0, 30] {
                    for off in [0.0, 1.5] {
                        let what = "\(snap ? "snap lid" : "plate"), \(height) high, \(off) mm off"
                        let (model, _, lid) = try await lidOverPost(height: height, snap: snap)
                        let box = try volume(model, "b"), whole = try volume(model, lid)
                        model.run(.bolt)
                        try await click(model, x: 25 + off, y: 10)
                        #expect(model.alert == nil && model.result?.errors.isEmpty == true, "\(what): \(model.result?.errors ?? [:])")
                        #expect(bolts(model).count == 1)
                        #expect(abs(try volume(model, "b") - box) < 1e-6, "\(what): the post stays as it is")
                        #expect(try holes(model, lid, x: 25, y: 10) == [3.4], "\(what): a hole to slip through, over the post's")
                        let drilled = try whole - volume(model, lid)
                        #expect(abs(drilled - .pi * 1.7 * 1.7 * 3) < 0.05, "\(what): that and no more")
                        let id = try #require(bolts(model).first?.id), b = try #require(model.result?.body(id)?.bounds)
                        #expect(abs(b.max.z - height - 6) < 0.02, "\(what): the head lies on the lid")
                        #expect(b.min.z < height - 0.5 - 6 && b.min.z >= height - 10.5, "\(what): it reaches into the hole and not to its bottom: \(b.min.z)")
                        let wrong = try faults(model)
                        #expect(wrong.isEmpty, "\(what): \(wrong)")
                    }
                }
            }
        }
    }

    /// Clicked on the post's hole itself, with the lid hidden to get at it.
    @Test func aBoltClickedOnThePostsHoleGoesThroughTheLidOverIt() async throws {
        try await withOwnPrinterSettings { _ in
            for snap in [true, false] {
                let (model, _, lid) = try await lidOverPost(snap: snap)
                let box = try volume(model, "b")
                model.setHidden([lid], true)
                try await settle(model)
                model.run(.bolt)
                model.clickRay = (SIMD3(25, 10, 200), SIMD3(0, 0, -1)); model.clickRayNext = nil
                model.click(nil, additive: false)
                try await settle(model)
                #expect(model.alert == nil && model.result?.errors.isEmpty == true, "\(model.alert?.message ?? "") \(model.result?.errors ?? [:])")
                #expect(abs(try volume(model, "b") - box) < 1e-6)
                #expect(try holes(model, lid, x: 25, y: 10) == [3.4])
                let wrong = try faults(model)
                #expect(wrong.isEmpty, "\(wrong)")
            }
        }
    }

    /// It is one undo step, is saved with the file, goes along when the post is moved or the box gets higher, and its head can be sunk. Away
    /// from the post the lid gets an ordinary bolt, and without the lid it is a bolt in a hole.
    @Test func theBoltFollowsItsPost() async throws {
        try await withOwnPrinterSettings { settings in
            var tested = BoltTestResults()
            tested["M3"] = BoltTestResult(size: "M3", bites: 2.8, slides: 3.6)
            settings.set(tested.rawValue, forKey: Preferences.boltTests)
            let (made, _, lid) = try await lidOverPost(snap: true)
            let (model, undo) = try await open(made.document.features, made.document.parameters)
            let before = model.document
            model.run(.bolt)
            try await click(model, x: 26, y: 10)
            #expect(try holes(model, lid, x: 25, y: 10) == [3.6], "the tested hole")
            try await undoesInOneStep(model, undo, to: before)
            #expect(try JSONDecoder().decode(CADDocument.self, from: try JSONEncoder().encode(model.document)) == model.document)
            // The post 5 mm further, in a higher box.
            let post = try #require(model.document.features.first { if case .screwPost = $0.kind { true } else { false } }?.id)
            model.updateFeature(post, "Move Post") { f in
                if case .screwPost(var p) = f.kind { p.u = "\(p.u) - 5 mm"; f.kind = .screwPost(p) }
            }
            model.updateFeature("b", "Edit") { f in
                if case .primitive(var p) = f.kind { p.height = "40 mm"; f.kind = .primitive(p) }
            }
            try await settle(model)
            #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
            #expect(try holes(model, lid, x: 20, y: 10) == [3.6] || holes(model, lid, x: 30, y: 10) == [3.6])
            var wrong = try faults(model)
            #expect(wrong.isEmpty, "\(wrong)")
            let id = try #require(bolts(model).first?.id)
            @MainActor func change(_ edit: @escaping (inout BoltFeature) -> Void) async throws {
                model.updateFeature(id, "Edit") { f in if case .bolt(var b) = f.kind { edit(&b); f.kind = .bolt(b) } }
                try await settle(model)
                #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
                wrong = try faults(model)
                #expect(wrong.isEmpty, "\(wrong)")
            }
            try await change { $0.head = .flat }
            #expect(abs(try #require(model.result?.body(id)?.bounds).max.z - 43) < 0.3, "level with the lid")
            try await set(model, "LidThickness", "6 mm")
            try await change { $0.head = .socket; $0.sunk = true }
            #expect(abs(try #require(model.result?.body(id)?.bounds).max.z - 45.5) < 0.02, "half a millimetre under the lid's top")
            // No lid any more.
            model.deleteFeature(lid)
            try await settle(model)
            #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        }
        try await withOwnPrinterSettings { _ in
            let (model, _, lid) = try await lidOverPost(snap: true)
            model.run(.bolt)
            try await click(model, x: -10, y: 0)
            #expect(bolts(model).first?.bolt.inHole == false)
            #expect(try holes(model, lid, x: -10, y: 0) == [3.4])
        }
    }

    /// With no lid over it the bolt goes in the post by itself, its head on the post.
    @Test func aBoltInAnOpenPostIsAsBefore() async throws {
        try await withOwnPrinterSettings { _ in
            let (model, _) = try await open(openBox)
            model.run(.screwPost)
            try await click(model, x: 25, y: 10)
            let box = try volume(model, "b")
            model.run(.bolt)
            model.clickRay = (SIMD3(25, 10, 200), SIMD3(0, 0, -1)); model.clickRayNext = nil
            model.click(nil, additive: false)
            try await settle(model)
            #expect(model.alert == nil && model.result?.errors.isEmpty == true)
            #expect(bolts(model).count == 1)
            #expect(abs(try volume(model, "b") - box) < 1e-6)
            let wrong = try faults(model)
            #expect(wrong.isEmpty, "\(wrong)")
        }
    }

    // MARK: Files

    @Test func allThreeAreSavedAndOpenedAgainAndOlderFilesStayAsTheyWere() async throws {
        let (model, _) = try await open(openBox)
        model.run(.screwPost)
        try await click(model, x: 25, y: 0)
        model.run(.snapLid)
        try await settle(model)
        #expect(model.alert == nil && model.result?.errors.isEmpty == true, "\(model.alert?.message ?? "") \(model.result?.errors ?? [:])")
        let (two, _) = try await open(pair())
        two.run(.hinge)
        try await settle(two)
        for made in [model, two] {
            let back = try JSONDecoder().decode(CADDocument.self, from: try JSONEncoder().encode(made.document))
            #expect(back == made.document)
            let again = DocumentModel(document: back)
            try await settle(again)
            #expect(again.result?.errors.isEmpty == true && again.bodies.map(\.name) == made.bodies.map(\.name))
            #expect(zip(again.bodies, made.bodies).allSatisfy { abs($0.body.volume - $1.body.volume) < 1e-6 })
        }
        var old = CADDocument()
        old.features = openBox
        let text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(!["snapLid", "hinge", "screwPost", "printShape"].contains { text.contains($0) })
    }

    /// Renaming a parameter reaches into the new steps.
    @Test func aRenamedParameterIsFollowed() async throws {
        let (model, _) = try await open(openBox)
        model.run(.snapLid)
        try await settle(model)
        var doc = model.document
        try doc.renameParameter("LidClearance", to: "Gap")
        guard case .snapLid(let lid)? = doc.features.last?.kind else { Issue.record("no lid"); return }
        #expect(lid.clearance == "Gap")
    }
}
