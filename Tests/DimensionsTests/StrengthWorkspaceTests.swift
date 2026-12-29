// The Strength workspace: the stress test's own place. The colours show there only, a part changed elsewhere is tested again
// on coming back, a run going when leaving still finishes, and the status bar says the margin.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
@testable import CADStress
import Foundation
import Synchronization
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct StrengthWorkspaceTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A PLA bar 100 × 10 × 10 held at x-min with 1 kg on x-max, at Coarse, in Strength.
    private func bar() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "bar", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "100 mm",
                                                                                   length: "10 mm", height: "10 mm")))]
        d.bodyFilaments = ["bar": "PLA Basic"]
        let model = DocumentModel(document: d)
        // Solid, whatever is picked in Bambu Studio on this Mac.
        model.printSettings = { BambuStudioProcess(name: "Solid", layerHeight: 0.2, lineWidth: 0.42, infill: 1) }
        try await settle(model)
        model.setWorkspace(.test)
        let mesh = try #require(model.meshes.first).mesh
        let xs = stride(from: 0, to: mesh.positions.count, by: 3).map { mesh.positions[$0] }
        func face(atX x: Float) -> Int {
            let t = (0..<mesh.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(mesh.positions[Int(mesh.indices[3 * t + k]) * 3] - x) < 1e-3 }
            }!
            return Int(mesh.triangleFace[t])
        }
        model.click(PickID(body: 0, face: face(atX: xs.min()!)), additive: false)
        model.holdSelectedFaces()
        model.click(PickID(body: 0, face: face(atX: xs.max()!)), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.selection = []
        return model
    }

    /// Two 10 × 10 × 50 posts, 40 mm apart along x, standing on z = 0, in Strength (bodies "a" and "b"). The pick of each
    /// one's face at z.
    private func posts() async throws -> (model: DocumentModel, face: (Int, Float) -> PickID) {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Post A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm",
                                                                                     height: "50 mm"))),
                      Feature(id: "b", name: "Post B", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "40 mm", width: "10 mm",
                                                                                     length: "10 mm", height: "50 mm", operation: .newBody)))]
        d.bodyFilaments = ["a": "PLA Basic", "b": "PLA Basic"]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.test)
        let meshes = model.meshes
        return (model, { body, z in
            let m = meshes[body].mesh
            let t = (0..<m.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(m.positions[Int(m.indices[3 * t + k]) * 3 + 2] - z) < 1e-3 }
            }!
            return PickID(body: body, face: Int(m.triangleFace[t]))
        })
    }

    /// One test takes faces of several bodies: both posts held at the foot, a stiff weight across both tops by default.
    @Test func oneTestTakesFacesOfSeveralBodies() async throws {
        let (model, face) = try await posts()
        #expect(model.meshes.count == 2)
        model.click(face(0, 0), additive: false)
        model.click(face(1, 0), additive: true)
        model.holdSelectedFaces()
        #expect(model.selection.isEmpty, "the bar goes once it has done its job")
        model.click(face(0, 50), additive: false)
        model.click(face(1, 50), additive: true)
        #expect(model.strengthPickedFaces?.count == 2)
        model.pushOnSelectedFaces(amount: 3, unit: .kilograms, direction: .down)
        let test = try #require(model.activeStressTest)
        #expect(test.bodies == ["a", "b"])
        #expect(test.held.count == 2)
        #expect(test.pushes.count == 1 && test.pushes[0].spread == .stiff, "something resting across two bodies is stiff")
        #expect(model.stressMessage == nil)
    }

    /// The picked faces' bar knows what they are: held, in a weight, or free; Free takes them out again.
    @Test func theBarKnowsWhatThePickedFacesAre() async throws {
        let (model, face) = try await posts()
        model.click(face(0, 0), additive: false)
        #expect(model.strengthPickedRole == .free)
        model.holdSelectedFaces()
        model.click(face(0, 0), additive: false)
        #expect(model.strengthPickedRole == .held)
        model.click(face(0, 50), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.click(face(0, 50), additive: false)
        #expect(model.strengthPickedRole == .pushed(0))
        #expect(model.activeStressTest?.pushes[0].spread == .even, "one body's face: spread evenly")
        model.freeSelectedFaces()
        #expect(model.activeStressTest?.pushes.isEmpty == true)
        model.setWorkspace(.design)
        model.click(face(0, 0), additive: false)
        #expect(model.strengthPickedFaces == nil, "no bar outside Strength")
    }

    /// A face is in one weight: pushing it again moves it to the new weight instead of loading it twice.
    @Test func aFacePushedAgainMovesToTheNewWeight() async throws {
        let (model, face) = try await posts()
        model.click(face(0, 50), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.click(face(0, 50), additive: false)
        model.pushOnSelectedFaces(amount: 5, unit: .kilograms, direction: .plusX)
        let pushes = try #require(model.activeStressTest?.pushes)
        #expect(pushes.count == 1 && pushes[0].amount == 5 && pushes[0].direction == .plusX)
    }

    /// The marks: a lock per body's held faces, an arrow with the weight on each push, pointing the push's way; none
    /// outside Strength. Clicking a mark picks its faces.
    @Test func theMarksShowWhatIsHeldAndPushed() async throws {
        let (model, face) = try await posts()
        model.click(face(0, 0), additive: false)
        model.click(face(1, 0), additive: true)
        model.holdSelectedFaces()
        model.click(face(1, 50), additive: false)
        model.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
        let marks = model.strengthMarks
        #expect(marks.filter { $0.kind == .held }.count == 2)
        let push = try #require(marks.first { if case .push = $0.kind { true } else { false } })
        #expect(push.kind == .push(0, label: "2 kg", spread: .even))
        #expect(simd_distance(push.direction ?? .zero, SIMD3(0, 0, -1)) < 1e-9)
        #expect(abs(push.point.z - 50) < 1e-6 && abs(push.point.x - 40) < 1e-6, "at the middle of the top of post B")
        model.selectFaces(push.faces)
        #expect(model.strengthPickedRole == .pushed(0))
        model.setWorkspace(.design)
        #expect(model.strengthMarks.isEmpty)
    }

    /// Fixed at both its ends a post has a lock on each, not one halfway up; faces that meet share one.
    @Test func eachFixedPlaceHasItsOwnLock() async throws {
        let (model, face) = try await posts()
        model.click(face(0, 0), additive: false)
        model.click(face(0, 50), additive: true)
        model.holdSelectedFaces()
        let locks = model.strengthMarks.filter { $0.kind == .held }
        #expect(locks.map(\.point.z).sorted() == [0, 50], "\(locks.map(\.point))")
        #expect(Set(locks.map(\.id)).count == 2)
        let all = model.meshes[0].mesh.faceNames.map { FaceRef(body: "a", face: $0) }
        #expect(model.faceGroups(all).count == 1, "a block's faces all meet")
    }

    /// Two posts under one stiff weight, run in the app: both are tested and colour together, each with its share.
    @Test func aTestOfTwoBodiesRunsAndShowsBoth() async throws {
        let (model, face) = try await posts()
        model.click(face(0, 0), additive: false)
        model.click(face(1, 0), additive: true)
        model.holdSelectedFaces()
        model.click(face(0, 50), additive: false)
        model.click(face(1, 50), additive: true)
        model.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.runStressTest()
        await model.stressTask?.value
        let o = try #require(model.stressOutcome, "\(model.stressMessage ?? "")")
        #expect(o.parts.map(\.id) == ["a", "b"])
        let shares = o.parts.compactMap { $0.carried?.z }
        #expect(shares.count == 2 && abs(shares[0] - shares[1]) < 0.02 * 19.62, "the weight sits in the middle: half each, not \(shares)")
        #expect(model.stressOverlay()?.bodyIndices == [0, 1])
    }

    private func lengthen(_ model: DocumentModel) async throws {
        model.mutate("Longer") { doc in
            if case .primitive(var p) = doc.features[0].kind { p.width = "120 mm"; doc.features[0].kind = .primitive(p) }
        }
        try await settle(model)
    }

    @Test func theColoursShowOnlyInStrength() async throws {
        let model = try await bar()
        model.runStressTest()
        await model.stressTask?.value
        #expect(model.stressOverlay() != nil)
        model.setWorkspace(.design)
        #expect(model.stressOverlay() == nil)
        model.setWorkspace(.test)
        #expect(model.stressOverlay() != nil)
        model.setTestMode(.motion)
        #expect(model.stressOverlay() == nil, "the Motion side shows the part itself")
    }

    @Test func comingBackAfterAChangeRunsAgain() async throws {
        let model = try await bar()
        model.runStressTest()
        await model.stressTask?.value
        model.setWorkspace(.design)
        try await lengthen(model)
        #expect(model.stressStale)
        model.setWorkspace(.test)
        #expect(model.stressRunning, "tested again on the way in")
        await model.stressTask?.value
        #expect(!model.stressStale)
    }

    @Test func aRunGoingWhenLeavingFinishes() async throws {
        let model = try await bar()
        model.runStressTest()
        model.setWorkspace(.print)
        await model.stressTask?.value
        #expect(model.stressOutcome != nil)
        model.setWorkspace(.test)
        #expect(model.stressOverlay() != nil)
    }

    @Test func theStatusSaysTheMargin() async throws {
        let empty = DocumentModel(document: CADDocument())
        #expect(StrengthToolbar.statusText(empty).isEmpty, "the panel says what to do first")
        let model = try await bar()
        #expect(StrengthToolbar.statusText(model) == "Test 1: not run yet")
        model.runStressTest()
        await model.stressTask?.value
        let text = StrengthToolbar.statusText(model)
        #expect(text.hasPrefix("Test 1: Tight, safety margin ") && text.hasSuffix("×"), "the weight left on counts the creep: \(text)")
        model.mutate("Short Push") { $0.stressTests[0].longTerm = false }
        let pushed = StrengthToolbar.statusText(model)
        #expect(pushed.hasPrefix("Test 1: Comfortable, "), "\(pushed)")
    }

    @Test func theMenuItemsGoToTheirSideOfTest() async throws {
        let model = try await bar()
        model.setWorkspace(.design)
        model.openTest(.motion)
        #expect(model.workspace == .test && model.motionOpen && !model.strengthOpen)
        model.openTest(.strength)
        #expect(model.workspace == .test && model.strengthOpen && !model.motionOpen)
    }

    /// Fixed faces are tinted pale blue and pushed ones pale orange, on the Strength side only.
    @Test func fixedAndPushedFacesAreTinted() async throws {
        let model = try await bar()
        let tints = try #require(model.strengthTints(for: model.visibleMeshes))
        #expect(tints.count == 1 && tints[0].count == 2)
        let colors = tints[0].values.compactMap(\.color)
        #expect(colors.contains { $0.z > $0.x } && colors.contains { $0.x > $0.z })
        model.setTestMode(.motion)
        #expect(model.strengthTints(for: model.visibleMeshes) == nil)
    }

    /// The infill counts: the same bar printed nearly hollow bends more, and changing the print settings makes the result old.
    @Test func thePrintSettingsCount() async throws {
        let model = try await bar()
        model.runStressTest()
        await model.stressTask?.value
        let solid = try #require(model.stressOutcome).result.maxDisplacement
        model.printSettings = { BambuStudioProcess(name: "Light", layerHeight: 0.2, lineWidth: 0.42, wallLoops: 2, infill: 0.1) }
        #expect(model.stressStale)
        model.runStressTest()
        await model.stressTask?.value
        let light = try #require(model.stressOutcome)
        #expect(light.result.maxDisplacement > 1.2 * solid, "\(light.result.maxDisplacement) against \(solid)")
        #expect(light.fill?.infill == 0.1 && !model.stressStale)
    }

    @Test func theStrengthToolsAreAllThere() async throws {
        let model = try await bar()
        #expect(StrengthToolbar(model: model).sections.map(\.id) == ["setup", "view"])
    }

    /// Run is off until the test can be run, and says what is missing.
    @Test func runSaysWhatIsMissing() async throws {
        let model = try await bar()
        #expect(model.stressTestMissing == nil)
        model.mutate("No Weight") { $0.stressTests[0].pushes = [] }
        #expect(model.stressTestMissing != nil)
    }

    /// Meshing reports no progress, so the panel says how long it has been going instead of showing a bar that sits still.
    @Test func theProgressLineSaysHowLongItHasBeenGoing() {
        #expect(StressPanel.progressLine(progress: 0, elapsed: 0.4) == "Preparing the part… 0 s")
        #expect(StressPanel.progressLine(progress: 0.1, elapsed: 12.7) == "Preparing the part… 12 s")
        #expect(StressPanel.progressLine(progress: 0.5, elapsed: 65) == "Working out the forces… 1 min 05 s")
        #expect(StressPanel.progressLine(progress: 0.2, elapsed: 3600) == "Working out the forces… 60 min 00 s")
    }

    /// The panel will not push on a held face, or hold a pushed one, and says why.
    @Test func aFaceIsEitherHeldOrPushed() async throws {
        let model = try await bar()
        let test = try #require(model.activeStressTest)
        let held = test.held[0], pushed = test.pushes[0].faces[0]
        let mesh = try #require(model.meshes.first).mesh
        func pick(_ ref: FaceRef) {
            let t = (0..<mesh.triangleFace.count).first { model.faceRef(PickID(body: 0, face: Int(mesh.triangleFace[$0]))) == ref }!
            model.click(PickID(body: 0, face: Int(mesh.triangleFace[t])), additive: false)
        }
        pick(held)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        #expect(model.activeStressTest?.pushes.count == 1)
        #expect(model.stressMessage == "That face is fixed. Push on a face that is free to move.")
        pick(pushed)
        model.holdSelectedFaces()
        #expect(model.activeStressTest?.held.count == 1)
        #expect(model.stressMessage == "That face has a weight on it. Fix a different face.")
    }

    /// Stop ends the mesh, so the next run starts at once instead of waiting behind it (Netgen meshes one part at a time).
    /// Stop works while a run waits for Netgen, which meshes one part at a time: before, Stop only reset the panel and the
    /// run went on waiting and then meshing, and every later run queued behind it.
    @Test func stopEndsARunWaitingForTheMesher() async throws {
        let model = try await bar()
        // Netgen busy, as behind an earlier run's long mesh: held by the test, and let go after 30 s whatever happens. The clock
        // starts on the thread that takes the turn: a test alongside may be waiting for that turn on the main thread, which this
        // one then needs to go on, and neither would ever move. A try that was let go too early says nothing, so it is made again;
        // a Stop that does not reach the waiting run is let go every time.
        for _ in 0..<8 {
            let busy = MeshTicket(), released = Mutex(false)
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                Thread {
                    busy.holdTurn()
                    c.resume()
                    Thread.sleep(forTimeInterval: 30)
                    released.withLock { $0 = true }
                    busy.releaseTurn()
                }.start()
            }
            defer { busy.releaseTurn() }
            model.runStressTest()
            try await Task.sleep(for: .milliseconds(300))
            let waiting = model.stressRunning
            model.cancelStressTest()
            await model.stressTask?.value
            if released.withLock({ $0 }) { continue }
            #expect(waiting, "it waits for its turn")
            return
        }
        Issue.record("the stopped run waited for Netgen's turn instead of ending")
    }

    @Test func aRunKeepsWhenItStarted() async throws {
        let model = try await bar()
        #expect(model.stressStartedAt == nil)
        let before = Date()
        model.runStressTest()
        let started = try #require(model.stressStartedAt)
        #expect(started >= before && started <= Date())
        await model.stressTask?.value
    }

    /// A click just beside a screw hole took the hole's edge. Nothing here works on an edge, so no buttons came and nothing said why.
    @Test func anEdgeDoesNotCatchAClickMeantForAFace() async throws {
        let model = try await bar()
        #expect(!model.edgesCanBePicked)
        model.setWorkspace(.design)
        #expect(model.edgesCanBePicked)
        model.click(PickID(body: 0, edge: 0), additive: false)
        #expect(model.selection.count == 1)
        model.setWorkspace(.test)
        #expect(model.selection.isEmpty, "an edge picked in Design is of no use here")
        model.setTestMode(.motion)
        #expect(model.edgesCanBePicked, "a groove or a gap may be asked about by its edge")

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.setScene(model.meshes, offsets: [])
        renderer.camera.setStandard(.home)
        let bounds = try #require(model.sceneBounds)
        renderer.camera.fit(min: bounds.min, max: bounds.max, aspect: 1.5)
        // The middle of the long top edge at the front.
        let edge = SIMD3<Float>((bounds.min.x + bounds.max.x) / 2, bounds.min.y, bounds.max.z)
        let at = try #require(renderer.camera.project(edge, viewSize: view.bounds.size))
        var picked: UInt32?
        renderer.onPick = { id, _ in picked = id }
        func pick(edges: Bool) async throws -> PickID.Kind {
            picked = nil
            renderer.edgesPickable = edges
            renderer.pickRequest = SIMD2(Int(at.x * window.backingScaleFactor), Int(at.y * window.backingScaleFactor))
            view.draw(view.bounds)
            for _ in 0..<200 where picked == nil { try await Task.sleep(for: .milliseconds(5)) }
            return PickID(raw: picked ?? 0).kind
        }
        #expect(try await pick(edges: true) == .edge)
        #expect(try await pick(edges: false) == .face)
    }
}
