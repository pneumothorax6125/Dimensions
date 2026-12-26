// File ▸ Drawing With Sizes: making the page from the part as it is, what a click on the page means, adding and taking off sizes, and the
// PDF and the print. The window is in DrawingDialog.swift, the page in DrawingLayout.swift.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import PDFKit
import simd

extension DocumentModel {
    /// File ▸ Drawing With Sizes…: a page with the front, top and right side of the shown bodies together, then a page for each of them.
    func openDrawing() {
        guard !printBodies.isEmpty else {
            alert = onlyShownForReference ?? (bodies.isEmpty
                ? AlertInfo(title: "There's nothing to draw", message: "Create a body first, for example by extruding a sketch.") : Self.everyBodyHidden)
            return
        }
        showDrawing = true
    }

    private var onlyShownForReference: AlertInfo? {
        guard !bodies.isEmpty, ownBodies.isEmpty else { return nil }
        return AlertInfo(title: "There's nothing to draw", message: "Bolts and bodies that are for reference only are left out of the drawing.")
    }

    /// Works the views out from the shown bodies, away from the main thread: a part with threads takes seconds.
    /// `body`: just that one, for its own page.
    func makeDrawing(of body: FeatureID? = nil) async throws -> PartDrawing {
        let shown = printBodies.filter { body == nil || $0.id == body }
        let work = Task.detached(priority: .userInitiated) {
            guard KernelActivity.shared.begin() else { throw CancellationError() }  // the app is quitting
            defer { KernelActivity.shared.end() }
            return try PartDrawing(shown)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// The bodies the page is of: a new one of these means the page has to be made again.
    var drawnBodies: [ObjectIdentifier] { printBodies.map { ObjectIdentifier($0.body) } }

    /// The pages in their order: everything together (nil), then each shown body by itself. A lone body has one page.
    var drawingPages: [FeatureID?] {
        let shown = printBodies.map(\.id)
        return [nil] + (shown.count > 1 ? shown.map { $0 } : [])
    }

    /// What a page is called in the list of pages.
    func drawingPageTitle(_ body: FeatureID?) -> String { body.map(bodyName) ?? "Whole Thing" }

    /// `body`: the page is that body's own, and `d` the drawing of it alone.
    func drawingPage(_ d: PartDrawing, of body: FeatureID? = nil) -> DrawingPage {
        let pages = drawingPages
        var words = DrawingLayout.Words(name: body.map { "\(partName): \(bodyName($0))" } ?? partName, date: Date().formatted(date: .abbreviated, time: .omitted),
                                        units: MeasureUnits(us: Preferences.unitSystemSetting.isUS))
        words.body = body
        words.count = pages.count
        words.number = (pages.firstIndex(of: body) ?? 0) + 1
        words.notShown = Set(bodies.map(\.id)).subtracting(d.bodies)
        let features = document.features
        words.thread = { Self.threadName($0, in: features) }
        return DrawingLayout.page(d, document.drawing, words)
    }

    /// The size of the thread a step cut, "M8x1.25". The kernel names a further face of the step "<step>.2", ".3"..., and puts more in
    /// front of it on a mirrored or patterned copy.
    static func threadName(_ name: String, in features: [Feature]) -> String? {
        for f in features {
            guard case .thread(let t) = f.kind, let at = name.range(of: f.id, options: .backwards) else { continue }
            let rest = name[at.upperBound...]
            guard rest.isEmpty || rest.hasPrefix("."), at.lowerBound == name.startIndex || f.id.count > 8 else { continue }
            let n = Int(rest.dropFirst()) ?? 1
            let size = n > 1 && !t.moreSpecs.isEmpty ? t.moreSpecs[safe: n - 2]?.size : t.size
            return size == "Custom" ? nil : size
        }
        return nil
    }

    // MARK: the sizes

    /// Adds a size to the page of `body` (nil: of everything together).
    func addToDrawing(_ size: DrawingSize, on part: PartDrawing, of body: FeatureID? = nil) {
        let sheet = document.drawing
        var size = size
        size.page = body
        guard let new = part.measure(size), !sheet.added.contains(where: {
            DrawingLayout.isOn($0, part, body) && ($0.isSame(as: size) || Self.saysTheSame($0, size, on: part))
        }) else { return }
        // The whole width again, from an edge along the front, says nothing new either.
        if case .between(let a, let b, let value) = new, let row = Self.row(size, a, b) {
            let whole: (id: String, axis: Int)? = switch (size.view, row.axis) {
            case (.front, 0): ("width", 0)
            case (.front, _): ("height", 2)
            case (.right, 0): ("depth", 1)
            default: nil
            }
            if let whole, abs(value - part.extent[whole.axis]) < 1e-6, !sheet.leftOut.contains(body.map { "\($0)/\(whole.id)" } ?? whole.id) { return }
        }
        mutate("Add Size to Drawing") { $0.drawing.added.append(size) }
    }

    /// The stretch a size takes along a level (0) or upright (1) row; nil for a slanted one.
    private static func row(_ s: DrawingSize, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> (axis: Int, from: Double, to: Double)? {
        let i = s.kind == .across || abs(a.y - b.y) < 1e-6 ? 0 : s.kind == .up || abs(a.x - b.x) < 1e-6 ? 1 : nil
        return i.map { ($0, min(a[$0], b[$0]), max(a[$0], b[$0])) }
    }

    /// Whether two sizes give the same number between the same lines: the two long sides of a plate are as long as each other.
    private static func saysTheSame(_ s: DrawingSize, _ o: DrawingSize, on part: PartDrawing) -> Bool {
        guard s.view == o.view, let m = part.measure(s), let n = part.measure(o) else { return false }
        switch (m, n) {
        case (.between(let a, let b, _), .between(let c, let d, _)):
            guard let x = row(s, a, b), let y = row(o, c, d) else { return false }
            return x.axis == y.axis && abs(x.from - y.from) < 1e-6 && abs(x.to - y.to) < 1e-6
        case (.circle(let c, let r), .circle(let d, let q)): return abs(r - q) < 1e-6 && simd_length(c - d) < 1e-6
        default: return false
        }
    }

    /// Takes a size off the page: an added one is gone, an automatic one can be put back.
    func takeOffDrawing(_ e: DrawingPage.Entry) {
        mutate("Remove Size from Drawing") { doc in
            if e.added { doc.drawing.added.removeAll { $0.id == e.id } } else { doc.drawing.leftOut.formUnion(e.keys) }
        }
    }

    func putBackOnDrawing(_ e: DrawingPage.Entry) {
        mutate("Add Size to Drawing") { $0.drawing.leftOut.subtract(e.keys) }
    }

    // MARK: PDF and paper

    /// Asks where to put the PDF and writes it.
    func saveDrawing(_ pages: [DrawingPage]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(CADService.safeFileName(partName)) drawing.pdf"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        writeDrawing(pages, to: url)
    }

    @discardableResult
    func writeDrawing(_ pages: [DrawingPage], to url: URL) -> Bool {
        do {
            guard let data = DrawingPage.pdf(pages, title: partName) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
            lastExport = (documentRevision, [url])
            return true
        } catch {
            alert = .notSaved(url)
            return false
        }
    }

    /// The system's print window, set to A4 and to the pages' true size.
    func printDrawing(_ pages: [DrawingPage]) {
        guard let operation = Self.printOperation(pages, title: partName) else { return }
        operation.run()
    }

    static func printOperation(_ pages: [DrawingPage], title: String) -> NSPrintOperation? {
        guard let page = pages.first, let data = DrawingPage.pdf(pages, title: title), let pdf = PDFDocument(data: data), let info = NSPrintInfo.shared.copy() as? NSPrintInfo else { return nil }
        info.paperSize = NSSize(width: DrawingPage.a4.x * DrawingPage.pointsPerMM, height: DrawingPage.a4.y * DrawingPage.pointsPerMM)
        info.orientation = page.size.x > page.size.y ? .landscape : .portrait
        info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
        info.scalingFactor = 1
        // Never fitted to the paper: the scale on the page would be wrong. Pages that lie the other way than the first are turned.
        let mixed = pages.contains { ($0.size.x > $0.size.y) != (page.size.x > page.size.y) }
        let operation = pdf.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: mixed)
        operation?.jobTitle = title
        return operation
    }
}

/// What can be clicked on a page: the numbers on it, and the points and edges of the part a size can be measured from.
struct DrawingTargets {
    enum Hit: Equatable {
        case number(id: String)
        case point(DrawingView, DrawingSpot, at: SIMD2<Double>)
        case edge(DrawingView, EdgeRef)
    }
    private struct Point { var view: DrawingView, spot: DrawingSpot, at: SIMD2<Double>, depth: Double }
    private struct Edge { var view: DrawingView, ref: EdgeRef, line: [SIMD2<Double>], depth: Double }
    private var numbers: [(id: String, box: DrawingBox)] = []
    private var points: [Point] = []
    private var edges: [Edge] = []
    private let part: PartDrawing

    init(_ part: PartDrawing, _ page: DrawingPage) {
        self.part = part
        numbers = page.texts.compactMap { t in t.id.map { ($0, t.box) } }
        for (view, placed) in page.views {
            // Points behind each other are one on the page: the one nearest the reader is meant.
            struct Key: Hashable { var x: Int, y: Int }
            var nearest: [Key: Point] = [:]
            let n = view.frame.normal
            for e in part.edges {
                for place in e.places {
                    guard let p = e.point(place, in: view) else { continue }
                    let at = placed.toPage(view.project(p)), depth = simd_dot(p, n), key = Key(x: Int((at.x * 50).rounded()), y: Int((at.y * 50).rounded()))
                    if depth > nearest[key]?.depth ?? -.infinity { nearest[key] = Point(view: view, spot: .init(edge: e.ref, place: place), at: at, depth: depth) }
                }
                let line = e.outline(in: view)
                guard !line.isEmpty else { continue }
                let middle = e.kind == .line ? (e.start + e.end) / 2 : e.center
                edges.append(Edge(view: view, ref: e.ref, line: line.map(placed.toPage), depth: simd_dot(middle, n)))
            }
            points += nearest.values
        }
    }

    /// What is under the pointer, within `reach` mm of paper. With a first point picked, only the points of its view count.
    func hit(_ p: SIMD2<Double>, reach: Double, after first: (view: DrawingView, spot: DrawingSpot)? = nil) -> Hit? {
        if first == nil, let n = numbers.first(where: { $0.box.grown(0.5).contains(p) }) { return .number(id: n.id) }
        let near = points.filter { ($0.view == first?.view || first == nil) && $0.spot != first?.spot && simd_length($0.at - p) <= reach }
            .min { simd_length($0.at - p) < simd_length($1.at - p) }
        if let near { return .point(near.view, near.spot, at: near.at) }
        guard first == nil else { return nil }
        var best: (distance: Double, depth: Double, edge: Edge)?
        for e in edges {
            let d = zip(e.line, e.line.dropFirst()).map { Self.distance(p, $0, $1) }.min() ?? .infinity
            guard d <= reach else { continue }
            // Of edges behind each other, the one nearest the reader.
            if best == nil || d < best!.distance - 0.02 || (d < best!.distance + 0.02 && e.depth > best!.depth) { best = (d, e.depth, e) }
        }
        return best.map { .edge($0.edge.view, $0.edge.ref) }
    }

    func place(of spot: DrawingSpot, in view: DrawingView) -> SIMD2<Double>? {
        points.first { $0.view == view && $0.spot == spot }?.at
    }

    /// An edge on the page, to light it up.
    func line(of ref: EdgeRef, in view: DrawingView) -> [SIMD2<Double>] { edges.first { $0.view == view && $0.ref == ref }?.line ?? [] }

    /// The sizes a click on an edge can mean: a circle's or arc's own, a straight edge's length. Two only for an edge that slants towards
    /// the reader: the page shows it shorter than it is, so just how far it goes across and up can be read there.
    func sizes(of ref: EdgeRef, in view: DrawingView) -> [DrawingSize] {
        guard let e = part.edge(ref) else { return [] }
        if e.isRound(in: view) { return [DrawingSize(view: view, kind: .round, from: .init(edge: ref, place: .center))] }
        switch e.kind {
        case .line:
            let n = view.frame.normal, slants = abs(simd_dot(e.end - e.start, n)) > 1e-6
            let all = sizes(from: .init(edge: ref, place: .start), to: .init(edge: ref, place: .end), in: view)
            return slants && all.count > 1 ? all.filter { $0.kind != .straight } : all.count > 1 ? all.filter { $0.kind == .straight } : all
        case .circle:  // from its side: as wide as its diameter
            let across = sizes(from: .init(edge: ref, place: .left), to: .init(edge: ref, place: .right), in: view)
            return across.isEmpty ? sizes(from: .init(edge: ref, place: .bottom), to: .init(edge: ref, place: .top), in: view) : Array(across.prefix(1))
        case .arc, .other: return []
        }
    }

    /// The sizes between two points: one when they are level or one above the other, else across, up and straight.
    func sizes(from a: DrawingSpot, to b: DrawingSpot, in view: DrawingView) -> [DrawingSize] {
        let all = [DrawingSize.Kind.across, .up, .straight].map { DrawingSize(view: view, kind: $0, from: a, to: b) }.filter { part.measure($0) != nil }
        return all.count == 3 ? all : Array(all.prefix(1))
    }

    private static func distance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = b - a, t = min(max(simd_dot(p - a, d) / max(simd_dot(d, d), 1e-12), 0), 1)
        return simd_length(p - a - t * d)
    }
}
