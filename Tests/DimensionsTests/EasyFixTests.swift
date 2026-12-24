// Small bugs from the review of 22 December 2026, one test each (the Linear issue is named above each).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import SwiftUI
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct EasyFixTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func open(_ kind: PrimitiveKind = .box, width: String = "20 mm", length: String = "20 mm", height: String = "10 mm",
                      diameter: String = "20 mm") async throws -> DocumentModel {
        var d = CADDocument()
        var p = PrimitiveFeature(kind: kind, plane: .xy, width: width, length: length, height: height)
        p.diameter = diameter
        d.features = [Feature(id: "b", name: "Box1", .primitive(p))]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func pick(_ model: DocumentModel, _ face: String) throws -> PickID {
        PickID(body: 0, face: try #require(model.meshes.first?.mesh.faceNames.firstIndex(of: face)))
    }

    // MARK: Strength

    /// DIM-39: 2 kg became 2 N, a tenth of the weight.
    @Test func changingTheUnitKeepsTheWeight() async throws {
        var push = StressPush(faces: [], amount: 2, unit: .kilograms, direction: .down)
        push.say(in: .newtons)
        #expect(push.unit == .newtons && abs(push.amount - 19.62) < 1e-9, "\(push.amount) N")
        push.say(in: .newtons)
        #expect(abs(push.amount - 19.62) < 1e-9, "the same unit again changes nothing")
        push.say(in: .kilograms)
        #expect(push.unit == .kilograms && abs(push.amount - 2) < 1e-9, "\(push.amount) kg")

        let model = DocumentModel(document: CADDocument())
        model.stressPushAmount = 2
        model.sayNextWeight(in: .newtons)
        #expect(model.stressPushUnit == .newtons && abs(model.stressPushAmount - 19.62) < 1e-9, "the weight about to be put on too")
    }

    /// DIM-40: "It would tip over" stayed up after the weight was changed.
    @Test func anOldErrorGoesWhenTheTestIsChanged() async throws {
        let model = try await open()
        model.setWorkspace(.test)
        model.click(try pick(model, "b.top"), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.stressMessage = "It would tip over."
        model.editStressPush(0) { $0.amount = 0.5 }
        #expect(model.stressMessage == nil)
    }

    // MARK: Print, Split and Mold

    /// DIM-44: while the part itself was still rebuilding, Export was on and wrote the pieces of the part as it was.
    @Test func theOldPiecesAreNotExportedWhileThePartRebuilds() async throws {
        let model = try await open()
        model.makeSplit(of: "b")
        for _ in 0..<2000 where model.splitBuilding || model.splitResults.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.splitExportMissing == nil, "built: it can be exported")
        model.mutate("Taller") { d in
            if case .primitive(var p) = d.features[0].kind { p.height = "15 mm"; d.features[0].kind = .primitive(p) }
        }
        try #require(model.isRegenerating && !model.splitBuilding, "the part rebuilds first, the split after it")
        #expect(model.splitExportMissing != nil)
        try await settle(model)
        for _ in 0..<2000 where model.splitBuilding { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.splitExportMissing == nil)
        model.setWorkspace(.design)
    }

    /// The same for a mold.
    @Test func theOldMoldIsNotExportedWhileThePartRebuilds() async throws {
        let model = try await open()
        model.makeMold(of: "b")
        for _ in 0..<4000 where model.moldBuilding || model.moldResults.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.moldExportMissing == nil, "built: it can be exported")
        model.mutate("Taller") { d in
            if case .primitive(var p) = d.features[0].kind { p.height = "15 mm"; d.features[0].kind = .primitive(p) }
        }
        try #require(model.isRegenerating && !model.moldBuilding)
        #expect(model.moldExportMissing != nil)
        try await settle(model)
        for _ in 0..<4000 where model.moldBuilding { try await Task.sleep(for: .milliseconds(5)) }
        model.setWorkspace(.design)
    }

    /// DIM-46: a long thin part that fits corner to corner was only told to be cut or made smaller.
    @Test func aPartThatFitsDiagonallyIsOfferedTheTurn() async throws {
        let room = BedFit.usable(Preferences.printerVolume)
        let long = "\(Int((1.3 * min(room.x, room.y)).rounded())) mm"
        let model = try await open(width: long, length: "8 mm", height: "6 mm")
        let finding = try #require(model.printFindings().first { $0.code == "TOO_BIG" })
        #expect(!finding.message.contains("any orientation"), "\(finding.message)")
        #expect(PrintCheckPanel.advice(for: finding, model)?.contains("diagonally") == true)
        let remedy = try #require(PrintCheckPanel.remedy(finding, model))
        #expect(remedy.title == "Turn to Fit")
        remedy.action()
        #expect(!model.printFindings().contains { $0.code == "TOO_BIG" })

        // One that no turn makes fit still goes to Split.
        let huge = "\(Int((2 * max(room.x, room.y)).rounded())) mm"
        let big = try await open(width: huge, length: huge, height: "6 mm")
        let tooBig = try #require(big.printFindings().first { $0.code == "TOO_BIG" })
        #expect(PrintCheckPanel.remedy(tooBig, big)?.title == "Split It…")
        #expect(PrintCheckPanel.advice(for: tooBig, big)?.contains("diagonally") == false)
    }

    // MARK: Design, Start and Help

    /// DIM-60: Hole Here was grey on the side of a cylinder, where the Hole tool itself works.
    @Test func holeHereWorksOnARoundFace() async throws {
        let model = try await open(.cylinder, height: "30 mm")
        let names = try #require(model.meshes.first?.mesh.faceNames)
        let body = try #require(model.result?.bodies.first?.body)
        let side = try #require(names.indices.first { (try? body.faceFrame(names[$0])) == nil }, "a cylinder has a round face")
        let ray = (SIMD3<Double>(100, 0, 15), SIMD3<Double>(-1, 0, 0))
        let items = model.contextItems(for: PickID(body: 0, face: side), ray: ray)
        var hole: (enabled: Bool, action: () -> Void)?
        for case .action(let title, _, let enabled, let action) in items where title == "Hole Here" { hole = (enabled, action) }
        #expect(try #require(hole).enabled)
        hole?.action()
        guard case .hole? = model.document.features.last?.kind else { Issue.record("no hole was made"); return }
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        model.run(.hole)
        let prompt = try #require(model.toolPrompt)
        #expect(!prompt.contains("flat"), "\(prompt)")
        model.cancelTool()
    }

    /// DIM-64: a part with only parameters counted as a bare Start page, whose window closes without asking to save.
    @Test func aPartWithParametersIsNotOnlyAStartPage() {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.start)
        #expect(model.isOnlyStartPage)
        model.mutate("Add Parameter") { $0.parameters.append(Parameter("Width", "20 mm")) }
        #expect(!model.isOnlyStartPage && !model.hasNothingInIt)
    }

    /// DIM-71: the bulk rename pointed Help at a channel nobody checked, and called SimplMaker's sponsor page Dimensions'.
    @Test func theHelpLinksGoWhereTheySay() {
        #expect(HelpLinks.videos.absoluteString == "https://www.youtube.com/@SimplMaker")
        #expect(HelpLinks.supportTitle.contains("SimplMaker") && !HelpLinks.supportTitle.contains("Dimensions"))
    }

    // MARK: Settings and Render

    /// DIM-72: Thick is the same glass as Regular, so it is offered only for the blur, where it differs.
    @Test func glassOffersOnlyTheMaterialsThatDiffer() {
        #expect(Preferences.PanelMaterial.choices(in: .glass) == [.thin, .regular])
        #expect(Preferences.PanelMaterial.choices(in: .blur) == [.thin, .regular, .thick])
    }

    /// DIM-75: the mouse table was wider than the Settings window.
    @Test func theMouseTableFitsTheSettingsWindow() throws {
        let host = NSHostingView(rootView: SettingsView(pane: .navigation))
        let width = host.fittingSize.width
        host.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()
        // The table's fixed columns push the whole page wider than the window when they don't fit it.
        func pages(in view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(pages) }
        let page = try #require(pages(in: host).first)
        let frame = page.convert(page.bounds, to: host)
        #expect(frame.minX >= 0 && frame.maxX <= width, "the page runs from \(frame.minX) to \(frame.maxX) in a window \(width) wide")
    }

    /// DIM-78: the crosshair followed into Design and swallowed the first click there.
    @Test func leavingRenderStopsPickingTheFocus() async throws {
        let model = try await open()
        model.setWorkspace(.render)
        model.togglePickingRenderFocus()
        #expect(model.pickingRenderFocus)
        model.setWorkspace(.design)
        #expect(!model.pickingRenderFocus)
    }
}
