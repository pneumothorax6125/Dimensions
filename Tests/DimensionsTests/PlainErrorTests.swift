// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// A step that can't build says so in words the user can act on, not the kernel's ("edge not found: plate.end|…"),
/// and a step whose edges are gone offers Pick Again.
@Suite @MainActor struct PlainErrorTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// The demo part with its chamfer pointed at an edge an earlier change took away.
    private func lostEdge() async throws -> DocumentModel {
        var doc = CADDocument.demo()
        let i = try #require(doc.features.firstIndex { $0.id == "topedge" })
        guard case .chamfer(var e) = doc.features[i].kind else { Issue.record("not a chamfer"); throw CancellationError() }
        e.edges = [EdgeRef(body: "plate", edge: "plate.gone|plate.side.L3")]
        doc.features[i].kind = .chamfer(e)
        let model = DocumentModel(document: doc)
        try await settle(model)
        return model
    }

    @Test func aStepWhoseEdgeIsGoneSaysSoPlainlyAndOffersPickAgain() async throws {
        let model = try await lostEdge()
        let raw = try #require(model.result?.errors["topedge"])
        #expect(raw.contains("edge not found"), "the kernel's own words: \(raw)")
        let text = try #require(model.errorText(of: "topedge"))
        #expect(!text.contains("not found") && !text.contains("plate.gone"), Comment(rawValue: text))
        #expect(text == "The edges this step used are gone after an earlier change. Click Pick Again and choose them.")
        #expect(model.canPickAgain("topedge"))
    }

    @Test func pickAgainReplacesTheEdgesAndTheStepBuilds() async throws {
        let model = try await lostEdge()
        model.pickAgain("topedge")
        #expect(model.pendingTool == .chamfer && model.repicking == "topedge")
        #expect(model.toolPrompt?.hasPrefix("Click the edges or faces for Top Chamfer") == true, "\(model.toolPrompt ?? "nil")")
        let edge = try #require(model.meshes.first { $0.id == "plate" }?.mesh.edgeNames.firstIndex(of: "plate.end|plate.side.L3"))
        let body = try #require(model.meshes.firstIndex { $0.id == "plate" })
        model.click(PickID(body: body, edge: edge), additive: false)
        #expect(model.document.features.count == CADDocument.demo().features.count, "a click doesn't make a new chamfer")
        model.confirmTool()
        try await settle(model)
        guard case .chamfer(let e)? = model.document.features.first(where: { $0.id == "topedge" })?.kind else {
            Issue.record("the chamfer is gone"); return
        }
        #expect(e.edges == [EdgeRef(body: "plate", edge: "plate.end|plate.side.L3")])
        #expect(model.result?.errors["topedge"] == nil, "\(model.result?.errors["topedge"] ?? "")")
        #expect(model.pendingTool == nil && model.repicking == nil)
    }

    @Test func thePlainWords() {
        #expect(FeatureErrorWords.plain("face not found: Face12", canPickAgain: true)
                == "The faces this step used are gone after an earlier change. Click Pick Again and choose them.")
        #expect(FeatureErrorWords.plain("edge not found: E3", canPickAgain: false)
                == "The edges this step used are gone after an earlier change. Undo that change, or delete this step and make it again.")
        #expect(FeatureErrorWords.plain("edge not found: E3", canPickAgain: false, inSketch: true).contains("Clean Up Stale Projections"),
                "deleting the sketch would throw the rest of the drawing away")
        #expect(FeatureErrorWords.plain("the body with the projected edge plate.end|plate.side.L3 is missing", canPickAgain: false, inSketch: true)
                == FeatureErrorWords.plain("edge not found: E3", canPickAgain: false, inSketch: true))
        #expect(FeatureErrorWords.plain("the construction plane failed or is missing", canPickAgain: false, inSketch: true)
                == "The plane this sketch was drawn on is gone after an earlier change. Click Put on Another Face and choose where it goes.")
        #expect(FeatureErrorWords.plain("sketch plane: face is not planar: b.top", canPickAgain: false, inSketch: true)
                == "The face this sketch was drawn on is no longer flat after an earlier change. Click Put on Another Face and choose where it goes.")
        #expect(FeatureErrorWords.plain("Fillet could not be built: OpenCascade failed inside it. A slightly different size may work", canPickAgain: false)
                == "This shape couldn't be made at this size. Try a slightly smaller or larger value.")
        #expect(FeatureErrorWords.plain("kernel: BRep_API: command not done", canPickAgain: false)
                == "This shape couldn't be made at this size. Try a slightly smaller or larger value.")
        #expect(FeatureErrorWords.plain("the radius is too big for the edge", canPickAgain: false) == "The radius is too big for the edge")
        #expect(FeatureErrorWords.plain("fillet failed (size too large for the adjacent faces?)", canPickAgain: false)
                == "That size is too big for the faces beside it. Try a smaller one.")
        #expect(FeatureErrorWords.plain("chamfer produced an invalid solid", canPickAgain: false)
                == "This shape couldn't be made at this size. Try a slightly smaller or larger value.")
    }

    /// Rounding a line that has no corner said "try a slightly smaller or larger value", after trying five of them itself.
    @Test func roundingASmoothSeamSaysThereIsNoCorner() async throws {
        let model = DocumentModel(document: .demo())
        try await settle(model)
        let seam = try #require(model.smoothEdgePicks().first)
        let steps = model.document.features.count
        for fillet in [true, false] {
            model.alert = nil
            model.selection = [PickID(raw: seam)]
            #expect(model.addEdgeFeature(fillet: fillet))
            try await settle(model)
            #expect(model.alert?.message.hasPrefix("There is no corner here") == true, "\(model.alert?.message ?? "nothing said")")
            #expect(model.document.features.count == steps)
        }
    }

    /// An edge that can't be rounded at any size is not answered with "try a smaller one".
    @Test func anEdgeNoSizeFitsIsNotToldToTryASmallerOne() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/examples/headphone-stand.dimensions")
        let model = DocumentModel(document: try CADDocument.decode(Data(contentsOf: file)))
        try await settle(model)
        let body = try #require(model.meshes.first { $0.id == "saddle" })
        let edge = try #require(body.mesh.edgeNames.firstIndex(of: "saddle.end|waist.side.front"))
        model.selection = [PickID(body: body.index, edge: edge)]
        #expect(model.addEdgeFeature(fillet: true))
        for _ in 0..<8 { try await settle(model) }
        let said = try #require(model.alert?.message)
        #expect(said.hasPrefix("Even 0.0625 mm doesn't work on this edge"), Comment(rawValue: said))
    }

    @Test func thePrintCheckNamesABrokenStepPlainlyAndAClickOpensIt() async throws {
        #expect(PrintCheckPanel.advice["FEATURE_ERROR"] == "Open that step and fix it, or delete it.")
        let model = try await lostEdge()
        let finding = try #require(model.printFindings().first { $0.code == "FEATURE_ERROR" })
        #expect(!finding.message.contains("not found"), Comment(rawValue: finding.message))
        model.showFinding(finding)
        #expect(model.selectedFeature == "topedge")
    }
}
