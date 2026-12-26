// File ▸ Drawing With Sizes: the page is true to scale, says the part's real sizes, never writes over itself or the part, and keeps what
// the user adds and takes off.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
@testable import CADKernel
import Foundation
import PDFKit
import simd
import SwiftUI
import Testing
@testable import Dimensions

/// Parts to draw. Boxes stand with their middle at zero.
enum DrawingParts {
    static func box(_ id: String, _ w: Double, _ l: Double, _ h: Double, x: Double = 0, z: Double = 0) -> [Feature] {
        var all = [Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(x) mm", width: "\(w) mm", length: "\(l) mm", height: "\(h) mm")))]
        if z != 0 {
            var move = MoveFeature(bodies: [id])
            move.dz = "\(z) mm"
            all.append(Feature(id: id + "up", name: id + " up", .move(move)))
        }
        return all
    }

    struct Drill { var id: String, body: String, at: SIMD3<Double>, d: String, depth: String?, head: String? }

    /// A hole into the flat face of the body that holds the point. Its place is given in the world, where the page shows it.
    static func hole(_ id: String, on body: String, _ x: Double, _ y: Double, _ z: Double, _ d: String, depth: String? = nil, head: String? = nil) -> Drill {
        Drill(id: id, body: body, at: SIMD3(x, y, z), d: d, depth: depth, head: head)
    }

    static func part(_ features: [Feature], _ holes: [Drill], then: [Feature] = []) -> CADDocument {
        var doc = CADDocument()
        doc.features = features
        let made = Regenerator.regenerate(doc)
        for h in holes {
            guard let body = made.body(h.body), let bounds = body.bounds else { Issue.record("no body \(h.body)"); continue }
            // The flat face through the point that faces away from the body's middle.
            let hit = body.faceNames.lazy.compactMap { name -> (String, SIMD2<Double>)? in
                guard let f = try? body.faceFrame(name) else { return nil }
                let v = h.at - f.origin
                guard abs(simd_dot(v, f.normal)) < 1e-6, simd_dot(f.normal, h.at - (bounds.min + bounds.max) / 2) > 1e-6 else { return nil }
                return (name, SIMD2(simd_dot(v, f.xAxis), simd_dot(v, f.yAxis)))
            }.first
            guard let (face, uv) = hit else { Issue.record("no face under \(h.id)"); continue }
            var f = HoleFeature(face: FaceRef(body: h.body, face: face), u: "\(uv.x) mm", v: "\(uv.y) mm", diameter: h.d, depth: h.depth, tipAngle: "0 deg")
            if let head = h.head { f.kind = .counterbore; f.headDiameter = head; f.headDepth = "3 mm" }
            doc.features.append(Feature(id: h.id, name: h.id, .hole(f)))
        }
        doc.features += then
        return doc
    }

    /// 80 x 50 x 8: four screw holes with room for the head, one 20 wide in the middle, and two 5 deep.
    static var plate: CADDocument {
        let corners = [(-32.0, -17.0), (32, -17), (32, 17), (-32, 17)]
        return part(box("p", 80, 50, 8), corners.enumerated().map { hole("s\($0)", on: "p", $1.0, $1.1, 8, "4.5 mm", head: "8 mm") }
            + [hole("m", on: "p", 0, 0, 8, "20 mm"), hole("a", on: "p", -20, 0, 8, "6 mm", depth: "5 mm"), hole("b", on: "p", 20, 0, 8, "6 mm", depth: "5 mm")])
    }

    /// An open box and the lid lying on it with two screw holes, and a hole for a cable in the box's front.
    static var boxWithLid: CADDocument {
        let shell = Feature(id: "sh", name: "sh", .shell(ShellFeature(body: "b", faces: [FaceRef(body: "b", face: "b.top")], thickness: "3 mm", inside: true)))
        return part(box("b", 90, 60, 40) + [shell] + box("lid", 90, 60, 3, z: 40),
                    [hole("c", on: "b", 20, -30, 20, "12 mm", depth: "10 mm"),
                     hole("l1", on: "lid", -38, -23, 43, "3.4 mm"), hole("l2", on: "lid", 38, 23, 43, "3.4 mm")])
    }

    /// A flange: 60 wide, a 25 bore, six holes round it.
    static var flange: CADDocument {
        part([Feature(id: "f", name: "f", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "12 mm", diameter: "60 mm")))],
             [hole("bore", on: "f", 0, 0, 12, "25 mm")]
                + (0..<6).map { hole("r\($0)", on: "f", 22 * cos(Double($0) * .pi / 3), 22 * sin(Double($0) * .pi / 3), 12, "4.2 mm") })
    }

    /// A table top on two sides, 1400 long, with a hole for a cable in each side.
    static var table: CADDocument {
        part(box("t", 1400, 700, 25, z: 715) + box("l", 25, 600, 715, x: -650) + box("r", 25, 600, 715, x: 650),
             [hole("lh", on: "l", -662.5, 100, 500, "35 mm"), hole("rh", on: "r", 662.5, 100, 500, "35 mm")])
    }

    /// Smaller than the letters of its own sizes.
    static var tiny: CADDocument { part(box("t", 4, 3, 1.6), [hole("h", on: "t", 0.5, 0, 1.6, "1.1 mm")]) }

    /// Twelve holes all of another width, and one with a thread.
    static var many: CADDocument {
        part(box("b", 120, 40, 10), (0..<12).map { hole("h\($0)", on: "b", Double($0) * 9 - 50, 10, 10, "\(2 + Double($0) * 0.3) mm") }
                + [hole("t", on: "b", 0, -10, 10, "6.8 mm")],
             then: [Feature(id: "th", name: "th", .thread(ThreadFeature(face: FaceRef(body: "b", face: "t.hole.wall"), standard: .metric, size: "M8x1.25")))])
    }

    /// The plate leaning over: its holes are round in none of the views.
    static var leaning: CADDocument {
        var doc = plate
        doc.features.append(Feature(id: "lean", name: "lean", .rotate(RotateFeature(bodies: ["p"], axis: .y, angle: "30 deg"))))
        return doc
    }

    static var all: [(String, CADDocument)] {
        [("plate", plate), ("leaning plate", leaning), ("box with lid", boxWithLid), ("flange", flange), ("table", table), ("tiny", tiny), ("many holes", many), ("demo", .demo()),
         ("ribs", .ribDemo()), ("bolt fit board", .boltFitTest(BoltSize.all[2]))]
    }
}

@MainActor @Suite struct DrawingTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<4000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func loaded(_ doc: CADDocument) async throws -> DocumentModel {
        let model = DocumentModel(document: doc)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        return model
    }

    private func value(_ page: DrawingPage, _ title: String) -> String? { page.entries.first { $0.title == title }?.value }

    /// Whatever would make a page hard to read: writing over writing, over the part, off the page, or with a line through it.
    private func faults(_ page: DrawingPage) -> [String] {
        var out: [String] = []
        let paper = DrawingBox(lo: SIMD2(9.9, 9.9), hi: page.size - 9.9)
        for (i, t) in page.texts.enumerated() {
            for o in page.texts[(i + 1)...] where t.box.meets(o.box) { out.append("\(t.string) over \(o.string)") }
            for (v, p) in page.views where t.box.meets(p.box) { out.append("\(t.string) over the \(v.title) view") }
            if !paper.contains(t.box.lo) || !paper.contains(t.box.hi) { out.append("\(t.string) off the page") }
            for s in page.strokes where zip(s.points, s.points.dropFirst()).contains(where: { t.box.inside($0, $1) != nil }) { out.append("a line through \(t.string)") }
        }
        let boxes = Array(page.views.values)
        for i in boxes.indices { for j in boxes.indices where i < j && boxes[i].box.meets(boxes[j].box) { out.append("views over each other") } }
        for s in page.strokes where !s.points.allSatisfy({ paper.contains($0) }) { out.append("a line off the page") }
        for e in page.entries where e.state == .shown && !page.texts.contains(where: { $0.id == e.id || $0.string.contains(e.value) }) { out.append("\(e.title) \(e.value) is said to be there and isn't") }
        return out
    }

    // MARK: the page

    @Test func thePageIsA4AndTheViewsAreTrueToScale() async throws {
        let model = try await loaded(DrawingParts.plate)
        let part = try await model.makeDrawing()
        let page = model.drawingPage(part)
        let pdf = try #require(page.pdf(title: "Plate").flatMap(PDFDocument.init(data:)))
        let paper = try #require(pdf.page(at: 0)).bounds(for: .mediaBox).size
        #expect(pdf.pageCount == 1)
        #expect(abs(max(paper.width, paper.height) / 72 * 25.4 - 297) < 0.01 && abs(min(paper.width, paper.height) / 72 * 25.4 - 210) < 0.01, "\(paper)")
        #expect(page.scale.title == "1:1")
        let front = try #require(page.views[.front]), top = try #require(page.views[.top]), right = try #require(page.views[.right])
        #expect(simd_length(front.box.size - SIMD2(80, 8)) < 1e-3 && simd_length(top.box.size - SIMD2(80, 50)) < 1e-3
            && simd_length(right.box.size - SIMD2(50, 8)) < 1e-3)
        // Each view lies on the side it is seen from, in line with the front.
        #expect(top.box.lo.y > front.box.hi.y && abs(top.box.lo.x - front.box.lo.x) < 1e-9)
        #expect(right.box.lo.x > front.box.hi.x && abs(right.box.lo.y - front.box.lo.y) < 1e-9)
        // What is drawn fills those boxes: the lines themselves are to scale.
        for v in [front, top, right] {
            let drawn = page.strokes.filter { $0.style == .edge }.flatMap(\.points).filter { v.box.grown(0.01).contains($0) }
            let lo = drawn.reduce(v.box.hi) { simd_min($0, $1) }, hi = drawn.reduce(v.box.lo) { simd_max($0, $1) }
            #expect(simd_length(lo - v.box.lo) < 1e-3 && simd_length(hi - v.box.hi) < 1e-3)
        }
        // The line to check a print with.
        #expect(page.strokes.contains { $0.points.count == 2 && abs(simd_length($0.points[1] - $0.points[0]) - 50) < 1e-9 && $0.points[0].y < 20 })
    }

    @Test func thePDFHoldsLettersAndLinesNotAPicture() async throws {
        let model = try await loaded(DrawingParts.plate)
        let data = try #require(model.drawingPage(try await model.makeDrawing()).pdf(title: "Plate"))
        let text = try #require(PDFDocument(data: data)?.string)
        for word in ["Front", "Top", "Right side", "80", "50", "Scale 1:1", "4× Ø4.5", "2× Ø6, 5 deep"] { #expect(text.contains(word), "\(word) in \(text)") }
        #expect(data.range(of: Data("/Subtype /Image".utf8)) == nil && data.range(of: Data("/Subtype/Image".utf8)) == nil)
    }

    /// The letters are the app's own font, regular and bold, and the PDF takes them along to a computer that doesn't have it.
    @Test func thePDFIsSetInInstrumentSans() async throws {
        for (bold, style) in [(false, "Regular"), (true, "Bold")] {
            let font = DrawingFont.font(10, bold: bold)
            #expect(CTFontCopyFamilyName(font) as String == "Instrument Sans" && CTFontCopyName(font, kCTFontStyleNameKey) as String? == style)
            // Every sign a page can write: another font would step in for one that is missing.
            var signs = Array("0123456789.,:×Ø·…% ABCMRSPabcdeghilmnoprstuwxz".utf16), glyphs = [CGGlyph](repeating: 0, count: signs.count)
            #expect(CTFontGetGlyphsForCharacters(font, &signs, &glyphs, signs.count))
        }
        #expect(DrawingFont.licence.contains("SIL OPEN FONT LICENSE"))
        let model = try await loaded(DrawingParts.plate)
        let data = try #require(model.drawingPage(try await model.makeDrawing()).pdf(title: "Plate"))
        let document = try #require(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)), page = try #require(document.page(at: 1)?.dictionary)
        var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
        #expect(CGPDFDictionaryGetDictionary(page, "Resources", &resources))
        #expect(CGPDFDictionaryGetDictionary(try #require(resources), "Font", &fonts))
        var names: [String] = []
        CGPDFDictionaryApplyBlock(try #require(fonts), { _, object, _ in
            var font: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, .dictionary, &font), let font, CGPDFDictionaryGetName(font, "BaseFont", &name), let name { names.append(String(cString: name)) }
            return true
        }, nil)
        #expect(!names.isEmpty && names.allSatisfy { $0.contains("InstrumentSans") }, "\(names)")
    }

    @Test func theOverallAndHoleSizesAreThereByThemselves() async throws {
        let plate = try await loaded(DrawingParts.plate), page = plate.drawingPage(try await plate.makeDrawing())
        #expect(value(page, "Width") == "80" && value(page, "Depth") == "50" && value(page, "Height") == "8")
        #expect(Set(page.entries.dropFirst(3).map(\.value)) == ["4× Ø4.5 hole, Ø8 recess 3 deep", "2× Ø6, 5 deep", "Ø20"])
        #expect(page.entries.allSatisfy { e in e.state == .shown && page.texts.contains { $0.id == e.id && $0.string == e.value } })

        let flange = try await loaded(DrawingParts.flange), round = flange.drawingPage(try await flange.makeDrawing())
        #expect(value(round, "Width") == "Ø60" && value(round, "Height") == "12" && value(round, "Holes") == "6× Ø4.2" && value(round, "Hole") == "Ø25")
        #expect(round.scale.factor >= 1)

        let many = try await loaded(DrawingParts.many), page3 = many.drawingPage(try await many.makeDrawing())
        #expect(page3.entries.contains { $0.value == "M8x1.25 thread" }, "\(page3.entries.map(\.value))")
        #expect(page3.entries.filter { $0.title == "Hole" }.count == 13)

        let table = try await loaded(DrawingParts.table), large = table.drawingPage(try await table.makeDrawing())
        #expect(value(large, "Width") == "1400" && value(large, "Depth") == "700" && value(large, "Height") == "740" && large.scale.factor <= 0.1)
    }

    /// First everything together, without what is inside; then each part by itself, with its own sizes.
    @Test func severalPartsGetAPageEachAfterTheOneOfThemAll() async throws {
        let model = try await loaded(DrawingParts.boxWithLid)
        #expect(model.drawingPages == [nil, "b", "lid"])
        var pages: [DrawingPage] = []
        for body in model.drawingPages { pages.append(model.drawingPage(try await model.makeDrawing(of: body), of: body)) }
        let all = pages[0], box = pages[1], lid = pages[2]
        #expect(all.entries.map(\.title) == ["Width", "Depth", "Height"] && value(all, "Height") == "43")
        #expect(!all.strokes.contains { $0.style == .hidden } && box.strokes.contains { $0.style == .hidden })
        #expect(value(box, "Height") == "40" && value(box, "Hole") == "Ø12" && value(box, "Holes") == nil)
        #expect(value(lid, "Height") == "3" && value(lid, "Holes") == "2× Ø3.4" && value(lid, "Hole") == nil)
        for (i, p) in pages.enumerated() { #expect(p.texts.contains { $0.string.hasSuffix("Page \(i + 1) of 3") }) }
        #expect(lid.texts.contains { $0.bold && $0.string.hasSuffix(": " + model.bodyName("lid")) })

        // One PDF, each page of its own true size.
        let pdf = try #require(DrawingPage.pdf(pages, title: "Box").flatMap(PDFDocument.init(data:)))
        #expect(pdf.pageCount == 3)
        for (i, p) in pages.enumerated() {
            let paper = try #require(pdf.page(at: i)).bounds(for: .mediaBox).size
            #expect(abs(paper.width / 72 * 25.4 - p.size.x) < 0.01 && abs(paper.height / 72 * 25.4 - p.size.y) < 0.01, "page \(i + 1): \(paper)")
        }

        // A lone part keeps its one page.
        let plate = try await loaded(DrawingParts.plate), one = plate.drawingPage(try await plate.makeDrawing())
        #expect(plate.drawingPages == [nil] && !one.texts.contains { $0.string.contains("Page ") } && one.strokes.contains { $0.style == .hidden })
    }

    /// A tall part too: the pages of a drawing all lie the same way, in the hand and in the printer.
    @Test func everyPageLiesOnItsSide() async throws {
        let tower = DrawingParts.part(DrawingParts.box("t", 40, 40, 170), [])
        for (name, doc) in DrawingParts.all + [("tower", tower)] {
            let model = try await loaded(doc)
            for body in model.drawingPages {
                let page = model.drawingPage(try await model.makeDrawing(of: body), of: body)
                #expect(page.size == SIMD2(297, 210) && faults(page).isEmpty, "\(name), \(body ?? "all"): \(page.size) \(faults(page))")
            }
        }
    }

    /// What is changed on one page stays off the others.
    @Test func eachPageKeepsItsOwnChanges() async throws {
        let model = try await loaded(DrawingParts.boxWithLid)
        let whole = try await model.makeDrawing(), lid = try await model.makeDrawing(of: "lid")
        func all() -> DrawingPage { model.drawingPage(whole) }
        func own() -> DrawingPage { model.drawingPage(lid, of: "lid") }
        model.takeOffDrawing(try #require(own().entries.first { $0.title == "Width" }))
        #expect(own().entries[0].state == .off && all().entries[0].state == .shown)

        let screw = try #require(lid.edges.first { $0.kind == .circle })
        let size = DrawingSize(view: .top, kind: .round, from: .init(edge: screw.ref, place: .center))
        model.addToDrawing(size, on: lid, of: "lid")
        #expect(own().entries.last?.added == true && !all().entries.contains(where: \.added))
        model.addToDrawing(size, on: whole)
        #expect(all().entries.last?.added == true && model.document.drawing.added.count == 2, "it can be on both")

        // With the box hidden the lid is all there is: its size is still there.
        model.setHidden(["b"], true)
        #expect(model.drawingPages == [nil])
        #expect(model.drawingPage(try await model.makeDrawing()).entries.contains(where: \.added))

        model.mutate("") { $0.drawing.behindAll = true }
        #expect(all().strokes.contains { $0.style == .hidden })
    }

    /// 51.726 says more than any printer can do; a clearance of 0.15 has to stay what it is.
    @Test func sizesAreAsFineAsAPrinter() {
        let mm = MeasureUnits()
        #expect([51.726, 20.401, 112, 45.0001, 9.999, 3.45, 0.15, 9.96].map(mm.sheet) == ["51.7", "20.4", "112", "45", "10", "3.45", "0.15", "9.96"])
        #expect(MeasureUnits(us: true).sheet(25.4 * 1.2346) == "1.235")
    }

    @Test func aHoleThatWidensIsSaidInWords() {
        func hole(_ bores: [DrawingHoles.Bore], _ n: Int = 1) -> String {
            DrawingLayout.hole(DrawingHoles(view: .top, bores: bores, centers: (0..<n).map { SIMD2(Double($0), 0) }, faces: ["b/f"]), .init(name: "", date: ""))
        }
        #expect(hole([.init(diameter: 2.5, depth: 20.401), .init(diameter: 3.4), .init(diameter: 6, depth: 3)], 2)
            == "2× Ø2.5 hole 20.4 deep, Ø3.4 wider part, Ø6 recess 3 deep")
        #expect(hole([.init(diameter: 5.5, depth: 8)]) == "Ø5.5, 8 deep" && hole([.init(diameter: 1.2)]) == "Ø1.2")
    }

    @Test func nothingIsWrittenOverAnythingElse() async throws {
        for (name, doc) in DrawingParts.all {
            let model = try await loaded(doc)
            for body in model.drawingPages {
                let page = model.drawingPage(try await model.makeDrawing(of: body), of: body)
                #expect(faults(page).isEmpty, "\(name), \(body ?? "all"): \(faults(page))")
            }
        }
    }

    /// Every edge the page offers, added at once: far more than anyone would, and still readable.
    @Test func manyAddedSizesStillDontMeet() async throws {
        for (name, doc) in [("plate", DrawingParts.plate), ("box with lid", DrawingParts.boxWithLid), ("tiny", DrawingParts.tiny), ("ribs", .ribDemo())] {
            let model = try await loaded(doc)
            let part = try await model.makeDrawing()
            let targets = DrawingTargets(part, model.drawingPage(part))
            var some = 0
            for view in DrawingView.allCases {
                for e in part.edges.prefix(14) {
                    for s in targets.sizes(of: e.ref, in: view) { model.addToDrawing(s, on: part); some += 1 }
                }
            }
            // And slanted ones, between corners.
            let lines = part.edges.filter { $0.kind == .line }.map(\.ref)
            for (a, b) in zip(lines, lines.dropFirst(5)).prefix(4) {
                model.addToDrawing(DrawingSize(view: .front, kind: .straight, from: .init(edge: a, place: .start), to: .init(edge: b, place: .end)), on: part)
            }
            let page = model.drawingPage(part)
            #expect(some > 5 && faults(page).isEmpty, "\(name), \(some) sizes, \(page.scale.title): \(faults(page))")
            #expect(page.entries.allSatisfy { e in e.state != .shown || page.texts.contains { $0.id == e.id } }, "\(name): each one is on the page")
        }
    }

    @Test func inchesWhenTheAppIsSetToInches() async throws {
        let model = try await loaded(DrawingParts.plate)
        let part = try await model.makeDrawing()
        let page = DrawingLayout.page(part, DrawingSheet(), .init(name: "Plate", date: "", units: MeasureUnits(us: true)))
        #expect(page.entries[0].value.hasPrefix("3.1") && page.texts.contains { $0.string.contains("Sizes in inches") })
    }

    // MARK: adding and removing

    @Test func aClickOnAnEdgeAddsItsSizeAndAClickOnTheNumberTakesItOff() async throws {
        let model = try await loaded(DrawingParts.plate)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }
        let part = try await model.makeDrawing()
        let page = model.drawingPage(part), targets = DrawingTargets(part, page)
        // The round edge of the hole in the middle, away from its outermost points.
        let top = try #require(page.views[.top])
        guard case .edge(let view, let ref)? = targets.hit(top.toPage(SIMD2(10 * cos(0.7), 10 * sin(0.7))), reach: 0.5) else { Issue.record("no edge there"); return }
        let sizes = targets.sizes(of: ref, in: view)
        #expect(view == .top && sizes.count == 1 && sizes[0].kind == .round)
        step { model.addToDrawing(sizes[0], on: part) }
        step { model.addToDrawing(targets.sizes(of: ref, in: view)[0], on: part) }
        // The plate's long edge at the front says what the width already does.
        for e in part.edges where e.kind == .line { for s in targets.sizes(of: e.ref, in: .front) { step { model.addToDrawing(s, on: part) } } }
        #expect(model.document.drawing.added.count == 1, "the same size once")
        #expect(!model.isRegenerating, "a size on the page rebuilds nothing")
        let with = model.drawingPage(part), entry = try #require(with.entries.last)
        #expect(entry.added && entry.value == "Ø20")

        let number = try #require(with.texts.first { $0.id == entry.id })
        #expect(DrawingTargets(part, with).hit(number.box.center, reach: 0.5) == .number(id: entry.id))
        step { model.takeOffDrawing(entry) }
        #expect(model.document.drawing.isEmpty)
        undo.undo()
        #expect(model.document.drawing.added.count == 1)
    }

    @Test func twoPointsGiveTheDistanceBetweenThem() async throws {
        let model = try await loaded(DrawingParts.plate)
        let part = try await model.makeDrawing()
        let page = model.drawingPage(part), targets = DrawingTargets(part, page), top = try #require(page.views[.top])
        func spot(_ x: Double, _ y: Double, after: (DrawingView, DrawingSpot)? = nil) throws -> DrawingSpot {
            guard case .point(.top, let s, _)? = targets.hit(top.toPage(SIMD2(x, y)), reach: 0.3, after: after.map { (view: $0.0, spot: $0.1) }) else {
                throw CocoaError(.featureUnsupported)
            }
            return s
        }
        let a = try spot(-32, -17), level = try spot(32, -17, after: (.top, a)), slanted = try spot(32, 17, after: (.top, a))
        let one = targets.sizes(from: a, to: level, in: .top)
        #expect(one.count == 1 && one[0].kind == .across)
        guard case .between(_, _, let d)? = part.measure(one[0]) else { Issue.record("not measured"); return }
        #expect(abs(d - 64) < 1e-6)
        let three = targets.sizes(from: a, to: slanted, in: .top)
        let values = three.compactMap { s -> Double? in if case .between(_, _, let v)? = part.measure(s) { v } else { nil } }
        #expect(three.map(\.kind) == [.across, .up, .straight])
        #expect(zip(values, [64, 34, (64.0 * 64 + 34 * 34).squareRoot()]).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test func anAutomaticSizeCanBeTakenOffAndPutBack() async throws {
        let model = try await loaded(DrawingParts.plate)
        let part = try await model.makeDrawing()
        for e in model.drawingPage(part).entries {
            model.takeOffDrawing(e)
            let off = model.drawingPage(part)
            #expect(off.entries.first { $0.id == e.id }?.state == .off && !off.texts.contains { $0.id == e.id })
            model.putBackOnDrawing(e)
            #expect(model.drawingPage(part).texts.contains { $0.id == e.id })
        }
        #expect(model.document.drawing.isEmpty)
    }

    @Test func addedSizesAreSavedAndFollowThePart() async throws {
        let model = try await loaded(DrawingParts.plate)
        let part = try await model.makeDrawing()
        let targets = DrawingTargets(part, model.drawingPage(part))
        let hole = try #require(part.edges.first { $0.kind == .circle && abs($0.radius - 10) < 1e-6 })
        model.addToDrawing(try #require(targets.sizes(of: hole.ref, in: .top).first), on: part)
        let again = try await loaded(JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(model.document)))
        #expect(again.document.drawing == model.document.drawing && !again.document.drawing.isEmpty)

        again.mutate("Wider Hole") { doc in
            guard let i = doc.features.firstIndex(where: { $0.id == "m" }), case .hole(var h) = doc.features[i].kind else { return }
            h.diameter = "22 mm"
            doc.features[i].kind = .hole(h)
        }
        try await settle(again)
        #expect(again.drawingPage(try await again.makeDrawing()).entries.last?.value == "Ø22")

        // Without the hole there is nothing to measure: said, not guessed.
        again.mutate("Delete Hole") { $0.features.removeAll { $0.id == "m" } }
        try await settle(again)
        let page = again.drawingPage(try await again.makeDrawing()), entry = try #require(page.entries.last)
        #expect(entry.state == .gone && entry.value.isEmpty && !page.texts.contains { $0.id == entry.id })
        #expect(page.texts.contains { $0.string.contains("1 added size is missing") } && faults(page).isEmpty)
    }

    @Test func onlyTheShownBodiesAreDrawn() async throws {
        let model = try await loaded(DrawingParts.boxWithLid)
        let part = try await model.makeDrawing()
        #expect(value(model.drawingPage(part), "Height") == "43" && part.bodies == ["b", "lid"])
        let screw = try #require(part.edges.first { $0.ref.body == "lid" && $0.kind == .circle })
        model.addToDrawing(DrawingSize(view: .top, kind: .round, from: .init(edge: screw.ref, place: .center)), on: part)
        model.setHidden(["lid"], true)
        let alone = model.drawingPage(try await model.makeDrawing())
        #expect(value(alone, "Height") == "40" && alone.entries.last?.state == .bodyNotShown)
        #expect(!alone.texts.contains { $0.string.contains("missing") }, "a hidden body's size is not lost")
        model.setHidden(["b"], true)
        model.openDrawing()
        #expect(!model.showDrawing && model.alert != nil)
    }

    // MARK: where it is

    @Test func theCommandIsInThePaletteAndInPrint() async throws {
        let model = try await loaded(DrawingParts.tiny)
        try #require(model.paletteItems().first { $0.title == "Drawing With Sizes…" }).perform()
        #expect(model.showDrawing && model.alert == nil)
        #expect(PrintToolbar(model: model).sections.contains { $0.id == "drawing" })
    }

    @Test func paperIsPrintedAtItsTrueSize() async throws {
        let model = try await loaded(DrawingParts.plate)
        let page = model.drawingPage(try await model.makeDrawing())
        let info = try #require(DocumentModel.printOperation([page], title: "Plate")).printInfo
        #expect(info.scalingFactor == 1 && info.orientation == (page.size.x > page.size.y ? .landscape : .portrait))
        let paper = info.paperSize
        #expect(abs(max(paper.width, paper.height) - 841.9) < 1.5 && abs(min(paper.width, paper.height) - 595.3) < 1.5, "\(paper)")
    }

    @Test func theFileIsWritten() async throws {
        let model = try await loaded(DrawingParts.tiny)
        let page = model.drawingPage(try await model.makeDrawing())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.writeDrawing([page], to: url) && PDFDocument(url: url)?.pageCount == 1 && model.lastExport?.files == [url])
        #expect(!model.writeDrawing([page], to: URL(fileURLWithPath: "/no such folder/a.pdf")) && model.alert != nil)
    }

    /// The views are made in the background; what is left for the main thread, at each click, has to be quick even for a part with
    /// hundreds of faces and threads.
    @Test func aHeavyPartsPageIsLaidOutQuickly() async throws {
        let model = try await loaded(.manifoldDemo())
        let part = try await model.makeDrawing()
        let clock = ContinuousClock()
        var page: DrawingPage?
        let layout = clock.measure { page = model.drawingPage(part) }
        let laid = try #require(page), targets = clock.measure { _ = DrawingTargets(part, laid) }
        #expect(layout < .seconds(2) && targets < .seconds(2), "\(layout), \(targets)")  // many times what it takes: other tests run beside it
        #expect(faults(laid).isEmpty, "\(faults(laid))")
        if let dir = ProcessInfo.processInfo.environment["DRAWING_DIR"] {
            print("PAGE manifold: \(laid.scale.title), layout \(layout), targets \(targets), \(laid.strokes.count) lines")
            try laid.pdf(title: "Manifold")?.write(to: URL(fileURLWithPath: dir + "/manifold.pdf"))
        }
    }

    /// Only for looking at (DRAWING_DIR=folder): the sample pages, and the window.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRAWING_DIR"] != nil)) func thePagesAndTheWindowToLookAt() async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DRAWING_DIR"]!)
        for (name, doc) in DrawingParts.all {
            let model = try await loaded(doc)
            let part = try await model.makeDrawing()
            if name == "ribs" {
                let targets = DrawingTargets(part, model.drawingPage(part))
                for v in DrawingView.allCases { for e in part.edges.prefix(14) { for s in targets.sizes(of: e.ref, in: v) { model.addToDrawing(s, on: part) } } }
            }
            let page = model.drawingPage(part)
            var pages = [page]
            for body in model.drawingPages.dropFirst() { pages.append(model.drawingPage(try await model.makeDrawing(of: body), of: body)) }
            try #require(DrawingPage.pdf(pages, title: name)).write(to: dir.appendingPathComponent("\(name).pdf"))
            guard name == "box with lid" else { continue }
            let gone = DrawingSpot(edge: EdgeRef(body: "b", edge: "gone"), place: .center)
            model.mutate("") { $0.drawing.added.append(DrawingSize(view: .top, kind: .round, from: gone)) }
            let host = NSHostingView(rootView: DrawingDialog(model: model, part: part).background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("window.png"))
            withExtendedLifetime(window) {}
        }
    }
}
