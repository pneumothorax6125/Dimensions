// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// The drag handle's size field, driven with real key events through a window.
@Suite @MainActor struct HandleFieldKeyTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func key(_ window: NSWindow, _ chars: String, code: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            window.sendEvent(e)
        }
    }

    private func allSubviews(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + allSubviews(of: $0) } }

    @Test func returnCommitsTheSizeAndFinishesTheFeature() async throws {
        let model = DocumentModel(document: CADDocument())
        try await settle(model)
        model.clickRay = (SIMD3(0, 0, 50), SIMD3(0, 0, -1))
        model.run(.box)
        model.click(OriginPlane.xy.pickID, additive: false)
        try await settle(model)

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.draw(view.bounds)  // lays out the handle field
        try await Task.sleep(for: .milliseconds(100))  // lets the new feature focus its field (queued on the main queue)
        // The field sits in the controls layer, beside the window's content in its frame view.
        let frameView = try #require(window.contentView?.superview)
        let field = try #require(allSubviews(of: frameView).compactMap { $0 as? ValueField }.first { $0.input == nil })
        #expect(field.currentEditor() != nil, "a new feature's size field has the focus")
        view.draw(view.bounds)
        #expect(field.toolTip == nil, "it opens under the pointer: its tip would cover Cancel and Create")

        key(window, "3", code: 20)
        key(window, "0", code: 29)
        #expect(field.stringValue == "30")
        key(window, "\r", code: 36)
        #expect(field.currentEditor() == nil, "Return leaves the field")
        guard case .primitive(let p)? = model.document.features.last?.kind else { Issue.record("expected a box"); return }
        #expect(p.height == "30 mm")
        #expect(model.selectedFeature == nil && model.dragHandle == nil, "Return finishes the feature: the handle goes away")
        try await settle(model)
    }

    /// With the arrow's tip above the window, the field was put at the very top, over the toolbar's buttons.
    @Test func aFieldStaysOffTheToolbar() async throws {
        var document = CADDocument()
        document.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10", length: "10", height: "150")))]
        let model = DocumentModel(document: document)
        try await settle(model)
        model.selectedFeature = "b"

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.chromeTop = 52
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.draw(view.bounds)
        let handle = try #require(model.dragHandles.first)
        let tip = SIMD3<Float>(Float(handle.anchor.x), Float(handle.anchor.y), Float(handle.anchor.z))
        let at = try #require(renderer.camera.project(tip, viewSize: view.bounds.size))
        #expect(at.y < 52, "the arrow is above the view's clear part, or this tests nothing: \(at)")
        let frameView = try #require(window.contentView?.superview)
        let field = try #require(allSubviews(of: frameView).compactMap { $0 as? ValueField }.first { $0.input == nil && !$0.isHidden })
        #expect(field.frame.minY >= 52, "\(field.frame)")

        // And off the timeline, with its buttons, when the arrow is below the window.
        view.panelInsets = (0, 0, 100)
        renderer.camera.target.z += 400
        view.draw(view.bounds)
        let low = try #require(renderer.camera.project(tip, viewSize: view.bounds.size))
        #expect(low.y > 500, "\(low)")
        #expect(field.frame.maxY <= 500, "\(field.frame)")
        let bar = try #require(allSubviews(of: frameView).first { $0 is SelfSizingHostingView<FeatureHUD> })
        #expect(bar.frame.maxY <= 500 && !bar.frame.intersects(field.frame), "\(bar.frame), field \(field.frame)")

        // And between the side panels, wherever a size typed far too big sends the arrow: on the left it covered the Browser's title.
        view.panelInsets = (250, 260, 100)
        for side in [Float(400), -400] {
            renderer.camera.target += renderer.camera.right * side
            view.draw(view.bounds)
            let off = try #require(renderer.camera.project(tip, viewSize: view.bounds.size))
            #expect(off.x < 200 || off.x > 600, "\(off)")
            #expect(field.frame.minX >= 250 && field.frame.maxX <= 540, "\(field.frame)")
            renderer.camera.target -= renderer.camera.right * side
        }
    }

    /// An extrude's options are wider than the room between the panels of a small window, and lay over the panel on the right.
    @Test func theOptionsBarFitsBetweenThePanels() async throws {
        var sketch = Sketch()
        _ = sketch.addRectangle(0, 0, 20, 20, lineIDs: ["A", "B", "C", "D"])
        var document = CADDocument()
        document.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: sketch)))]
        let model = DocumentModel(document: document)
        try await settle(model)
        model.click(try #require(model.profileGroup(of: PickID(region: 0, slot: 1)).first), additive: false)
        model.run(.extrude)
        try await settle(model)

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.panelInsets = (260, 260, 0)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.draw(view.bounds)
        let frameView = try #require(window.contentView?.superview)
        let bar = try #require(allSubviews(of: frameView).first { $0 is SelfSizingHostingView<FeatureHUD> })
        #expect(bar.frame.minX >= 260 && bar.frame.maxX <= 740, "\(bar.frame)")
        let tall = bar.frame.height

        view.panelInsets = (100, 100, 0)  // with the room for it, one row again
        view.draw(view.bounds)
        #expect(bar.frame.height < tall, "\(bar.frame)")
    }

    /// With the depth's field in hand, a ready-made hole that goes through made that field the diameter's, still holding the
    /// depth: Return stored 10 mm as the diameter.
    @Test(arguments: [nil, "12"]) func aFieldThatChangesItsMeaningShowsTheNewSize(typed: String?) async throws {
        var document = CADDocument()
        document.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40", length: "40", height: "20"))),
                             Feature(id: "h", name: "Hole1", .hole(HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "0", v: "0", diameter: "5 mm", depth: "10 mm")))]
        let model = DocumentModel(document: document)
        try await settle(model)
        model.selectedFeature = "h"

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.draw(view.bounds)
        let frameView = try #require(window.contentView?.superview)
        let field = try #require(allSubviews(of: frameView).compactMap { $0 as? ValueField }.first { $0.caption == "Depth" })
        window.makeFirstResponder(field)
        if let typed {  // a depth typed and not yet entered: it was stored a second time, as the diameter
            field.selectText(nil)
            (field.currentEditor() as? NSTextView)?.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(model.handleDraft == typed)
        }
        model.updateFeature("h", "Hole") { feature in
            guard case .hole(var hole) = feature.kind else { return }
            if let typed { #expect(hole.depth.map { $0.hasPrefix(typed) } == true) }
            hole.depth = nil
            feature.kind = .hole(hole)
        }
        try await settle(model)
        view.draw(view.bounds)
        #expect(field.caption == "Diameter" && field.stringValue == "5 mm", "\(field.caption) \(field.stringValue)")
        key(window, "\r", code: 36)
        guard case .hole(let hole)? = model.document.features.last?.kind else { Issue.record("expected a hole"); return }
        #expect(hole.diameter == "5 mm")
    }

    /// A size changed in the Inspector while the field on the part had the focus: the field kept the old one, and Return put it back.
    @Test func aFieldNobodyTypedInFollowsTheInspector() async throws {
        var document = CADDocument()
        document.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40", length: "40", height: "20 mm")))]
        let model = DocumentModel(document: document)
        try await settle(model)
        model.selectedFeature = "b"
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.draw(view.bounds)
        let frameView = try #require(window.contentView?.superview)
        let field = try #require(allSubviews(of: frameView).compactMap { $0 as? ValueField }.first { $0.stringValue == "20 mm" })
        window.makeFirstResponder(field)
        #expect(field.currentEditor() != nil)
        model.updateFeature("b", "Height") { feature in
            guard case .primitive(var p) = feature.kind else { return }
            p.height = "30 mm"
            feature.kind = .primitive(p)
        }
        try await settle(model)
        view.draw(view.bounds)
        #expect(field.stringValue == "30 mm")
        #expect(field.currentEditor() != nil, "still ready to be typed in")
        key(window, "\r", code: 36)
        guard case .primitive(let p)? = model.document.features.last?.kind else { Issue.record("expected a box"); return }
        #expect(p.height == "30 mm")
    }

    /// A hole shows two fields side by side.They held only numbers, so there was no telling the depth from the diameter.
    @Test func eachOfAHolesFieldsSaysWhatItSets() async throws {
        var document = CADDocument()
        document.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40", length: "40", height: "20"))),
                             Feature(id: "h", name: "Hole1", .hole(HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "0", v: "0", diameter: "5 mm", depth: "10 mm")))]
        let model = DocumentModel(document: document)
        try await settle(model)
        model.selectedFeature = "h"

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.draw(view.bounds)
        let frameView = try #require(window.contentView?.superview)
        let fields = allSubviews(of: frameView).compactMap { $0 as? ValueField }.filter { $0.input == nil }
        #expect(Set(fields.map(\.caption)) == ["Depth", "Diameter"], "\(fields.map(\.caption))")
        for field in fields {
            #expect(field.accessibilityLabel() == field.caption)
            // The value keeps the room it had, shown or typed, and starts after the caption.
            #expect(field.frame.width - field.captionRoom == 110)
            window.makeFirstResponder(field)
            let editor = try #require(field.currentEditor())
            let typed = field.convert(editor.bounds, from: editor)
            #expect(typed.minX >= field.captionRoom, "\(field.caption): typing at \(typed) under a caption \(field.captionRoom) wide")
        }
    }
}

/// A typed size that can't be used says why, next to the field.
@Suite @MainActor struct HandleProblemTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func refusedSizesExplainThemselves() async throws {
        var d = CADDocument()
        d.parameters = [Parameter("p1", "13 mm")]
        d.features = [Feature(id: "c", name: "Cylinder1", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "5", diameter: "40")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.run(.move)
        try await settle(model)
        model.setRotating(true, of: try #require(model.selectedFeature))
        #expect(!model.previewHandle("p1"))
        #expect(model.handleProblem == "That's a length (13 mm), but this needs an angle")
        #expect(!model.commitHandle("p2"))
        #expect(model.handleProblem?.contains("p2") == true, "\(model.handleProblem ?? "")")
        #expect(model.previewHandle("30"))
        #expect(model.handleProblem == nil)

        model.finishFeatureEdit()
        model.selection = []
        model.click(PickID(body: 0, edge: 0), additive: false)
        model.run(.fillet)
        model.confirmTool()
        try await settle(model)
        #expect(model.previewHandle("p1"), "13 mm is a fine length…")
        try await settle(model)
        #expect(model.handleProblem == "That size is too big for the faces beside it. Try a smaller one.", "\(model.handleProblem ?? "")")
    }
}

/// Clicking OK (or away) closes the handle before its field hands over what was typed; the size
/// still goes to the feature the field was for, and a parameter there keeps driving it.
@Suite @MainActor struct HandleCommitAfterCloseTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func okKeepsATypedParameter() async throws {
        var d = CADDocument()
        d.parameters = [Parameter("p2", "1 mm")]
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20", length: "20", height: "10")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.click(PickID(body: 0, edge: 0), additive: false)
        model.run(.fillet)
        model.confirmTool()
        try await settle(model)
        let fillet = try #require(model.document.features.last?.id)
        #expect(model.previewHandle("p2"))  // typing
        model.finishFeatureEdit()           // OK: the handle goes…
        #expect(model.dragHandle == nil)
        #expect(model.commitHandle("p2", for: fillet))  // …then the field ends editing
        guard case .fillet(let f)? = model.document.features.last?.kind else { Issue.record("expected a fillet"); return }
        #expect(f.size == "p2")
        try await settle(model)
        let v1 = try #require(model.result?.body("b")).volume
        model.setParameter("p2", expression: "3 mm")
        try await settle(model)
        let v2 = try #require(model.result?.body("b")).volume
        #expect(v2 < v1 - 1e-6, "a bigger fillet takes more material off: \(v1) → \(v2)")
    }
}

/// Typing a Move or Rotate size, previewing it, and switching axis without losing it.
@Suite @MainActor struct TransformTypingTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func model() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20", length: "10", height: "5")))]
        let m = DocumentModel(document: d)
        try await settle(m)
        return m
    }

    @Test func rotatePreviewsWhileTyping() async throws {
        let m = try await model()
        m.run(.move)
        #expect(m.picksWholeBodies)
        m.click(PickID(body: 0, face: 0), additive: false)
        try await settle(m)
        m.setRotating(true, of: try #require(m.selectedFeature))
        m.setTransformAxis(.z, of: try #require(m.selectedFeature))
        let before = try #require(m.result?.body("b")?.bounds)
        m.handleDraft = "90"
        #expect(m.previewHandle("90"))
        try await settle(m)
        let turned = try #require(m.result?.body("b")?.bounds)
        #expect(abs((turned.max.x - turned.min.x) - (before.max.y - before.min.y)) < 1e-6, "the preview shows it turned")
    }

    /// "It can't be zero": a move typed back to nothing was refused, and so was Return on a pasted copy, which starts at 0.
    @Test func aMoveOrTurnMayBeZero() async throws {
        let m = try await model()
        m.run(.move)
        m.click(PickID(body: 0, face: 0), additive: false)
        try await settle(m)
        let id = try #require(m.selectedFeature)
        #expect(m.commitHandle("0 mm"), "\(m.handleProblem ?? "")")
        #expect(m.commitHandle("12") && m.commitHandle("0"), "\(m.handleProblem ?? "")")
        guard case .move(let mf)? = m.document.features.last?.kind else { Issue.record("expected a move"); return }
        #expect(mf.dx == "0 mm")
        m.setRotating(true, of: id)
        #expect(m.commitHandle("0"), "\(m.handleProblem ?? "")")
    }

    @Test func switchingAxisKeepsWhatWasTyped() async throws {
        let m = try await model()
        m.run(.move)
        m.click(PickID(body: 0, face: 0), additive: false)
        try await settle(m)
        let id = try #require(m.selectedFeature)
        m.handleDraft = "15"  // typed in the field, not stored yet
        m.setTransformAxis(.y, of: id)
        guard case .move(let mf)? = m.document.features.last?.kind else { Issue.record("expected a move"); return }
        #expect(mf.dx == "15 mm" && mf.dy == "0 mm" && mf.arrow == .y)
        #expect(m.handleDraft == nil && m.dragHandle?.label == "Move Y")
    }
}
