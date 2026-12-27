// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import SwiftUI
import Testing
@testable import Dimensions

extension KeyWindowTests {
    /// Fields for a plain number (a weight, grams, a height over the bed), typed into with key events.
    @Suite(.serialized) @MainActor struct NumberFieldTests {
        @Observable final class Load {
            var amount = 1.0
            var unit = StressPush.Unit.kilograms
            var direction = StressPush.Direction.down
            var spread = StressPush.Spread.even
        }

        private struct Weight: View {
            @Bindable var load: Load
            var body: some View {
                StrengthWeightControls(amount: $load.amount, unit: $load.unit, direction: $load.direction, spread: $load.spread)
                    .environment(\.locale, Locale(identifier: "de_DE"))
            }
        }

        private func settle() async { try? await Task.sleep(for: .milliseconds(80)) }

        private func key(_ window: NSWindow, _ chars: String, code: UInt16 = 0) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
                window.sendEvent(e)
            }
        }

        private func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { (($0 as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + fields(in: $0) }
        }

        /// A window with the view in it, and its `index`-th field being typed into, its text selected.
        private func open(_ view: some View, field index: Int = 0) async throws -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            await settle()
            var all = fields(in: host)
            // The field comes with the view's first layout, which takes its time while other tests keep the Mac busy.
            for _ in 0..<200 where !all.indices.contains(index) { await settle(); all = fields(in: host) }
            try #require(all.indices.contains(index))
            window.makeFirstResponder(all[index])
            all[index].selectText(nil)
            await settle()
            return window
        }

        /// The app writes a dot itself, so a dot is a decimal point wherever the Mac is; so is a comma.
        @Test(arguments: ["1.25", "1,25"]) func aDotAndACommaAreBothADecimalPoint(_ typed: String) async throws {
            let load = Load()
            let window = try await open(Weight(load: load))
            for c in typed { key(window, String(c)); await settle() }
            #expect(load.amount == 1.25)
            key(window, "\r", code: 36)
            await settle()
            #expect(load.amount == 1.25)
            window.close()
        }

        @Test func fastTypingLosesNoDigit() async throws {
            let load = Load()
            let window = try await open(Weight(load: load))
            for c in "2075" { key(window, String(c)) }
            await settle()
            #expect(load.amount == 2075)
            window.close()
        }

        /// In the real bar Return took the last digit off again: 60 kg was tested as 6.
        @Test(arguments: [true, false]) func returnKeepsEveryDigitOfAWeight(_ slowly: Bool) async throws {
            let box = Feature(id: "a", name: "Post", .primitive(PrimitiveFeature(kind: .box, plane: .xy, height: "40 mm", operation: .newBody)))
            let model = DocumentModel(document: CADDocument(features: [box]))
            try await Task.sleep(for: .milliseconds(5))
            for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
            model.openTest(.strength)
            model.click(PickID(body: 0, face: 0), additive: false)
            model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
            model.click(PickID(body: 0, face: 0), additive: false)
            let window = try await open(StrengthFaceBar(model: model))
            let host = try #require(window.contentView)
            for typed in ["60", "125", "4"] {
                fields(in: host).first?.selectText(nil)
                await settle()
                for c in typed { key(window, String(c)); if slowly { await settle() } }
                key(window, "\r", code: 36)
                await settle()
                #expect(model.activeStressTest?.pushes.first?.amount == Double(typed))
                #expect(fields(in: host).first?.stringValue == typed)
            }
            window.close()
        }

        /// A height in Print's rows: every key made another row of it, and the second digit went nowhere.
        @Test func aHeightOfTwoDigitsCanBeTyped() async throws {
            let box = Feature(id: "a", name: "Post", .primitive(PrimitiveFeature(kind: .box, plane: .xy, height: "40 mm", operation: .newBody)))
            let model = DocumentModel(document: CADDocument(features: [box]))
            try await Task.sleep(for: .milliseconds(5))
            for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
            model.addLayerRange(to: "a")
            _ = try #require(model.document.printChoices.layerRanges(of: "a").first)
            let window = try await open(PrintSpecialRows(model: model))
            for c in "12" { key(window, String(c)); await settle() }
            key(window, "\r", code: 36)
            await settle()
            #expect(model.document.printChoices.layerRanges(of: "a").first?.from == 12)
            window.close()
        }
    }

    /// The bar over picked faces in Test, in the real view told of changes the way ContentView tells it.
    @Suite(.serialized) @MainActor struct StrengthBarShowsTests {
        private struct Shown: View {
            let model: DocumentModel
            var body: some View {
                ViewportView(model: model, sceneRevision: model.sceneRevision, overlayRevision: model.overlayRevision,
                             highlighted: model.highlighted, picked: model.selection,
                             fitRevision: model.fitRevision, cameraRevision: 0, orthographic: false,
                             showGrid: true, showConstraints: true)
            }
        }

        private func has<V: NSView>(_ kind: V.Type, in view: NSView) -> Bool { view.subviews.contains { $0 is V || has(kind, in: $0) } }

        /// Pointing at a weight's label lights its faces, so clicking it changed nothing on screen, and the bar to change the
        /// weight stayed away until the pointer left.
        @Test func aClickedLabelShowsTheBar() async throws {
            let box = Feature(id: "a", name: "Post", .primitive(PrimitiveFeature(kind: .box, plane: .xy, height: "40 mm", operation: .newBody)))
            let model = DocumentModel(document: CADDocument(features: [box]))
            try await Task.sleep(for: .milliseconds(5))
            for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
            model.openTest(.strength)
            let m = model.meshes[0].mesh
            let t = try #require((0..<m.triangleFace.count).first { t in (0..<3).allSatisfy { k in abs(m.positions[Int(m.indices[3 * t + k]) * 3 + 2] - 40) < 1e-3 } })
            model.click(PickID(body: 0, face: Int(m.triangleFace[t])), additive: false)
            model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
            model.selection = []

            let host = NSHostingView(rootView: Shown(model: model))
            host.frame = NSRect(x: 0, y: 0, width: 800, height: 560)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(400))
            let mark = try #require(model.strengthMarks.first { if case .push = $0.kind { true } else { false } })
            model.peekStrengthFaces(mark.faces)
            try await Task.sleep(for: .milliseconds(300))
            let frame = try #require(host.superview)
            #expect(!has(SelfSizingHostingView<StrengthFaceBar>.self, in: frame))
            model.pickMark(mark)
            try await Task.sleep(for: .milliseconds(400))
            #expect(has(SelfSizingHostingView<StrengthFaceBar>.self, in: frame))

            // A field with the caret hands the end of a click on to the view behind it. The press wasn't in the view, so it is no
            // click there: it let go of the faces, and the bar went in the middle of typing.
            func viewport(in view: NSView) -> ViewportMTKView? {
                (view as? ViewportMTKView) ?? view.subviews.lazy.compactMap { viewport(in: $0) }.first
            }
            let view = try #require(viewport(in: frame))
            let picked = model.selection
            #expect(!picked.isEmpty)
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: view.convert(NSPoint(x: 3, y: view.bounds.height - 3), to: nil), modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                eventNumber: 0, clickCount: 1, pressure: 0))
            }
            view.mouseUp(with: try mouse(.leftMouseUp))
            try await Task.sleep(for: .milliseconds(500))  // a click waits up to 0.3 s for what is under it
            #expect(model.selection == picked)
            view.mouseDown(with: try mouse(.leftMouseDown))
            view.mouseUp(with: try mouse(.leftMouseUp))
            try await Task.sleep(for: .milliseconds(500))
            #expect(model.selection.isEmpty)  // a whole click on nothing still does
            model.selection = picked
            view.mouseUp(with: try mouse(.leftMouseUp))
            try await Task.sleep(for: .milliseconds(500))
            #expect(model.selection == picked)  // and the press before is not this one's
            window.close()
        }
    }
}
