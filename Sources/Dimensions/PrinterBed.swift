// Show Printer Bed: the chosen printer's bed and build volume drawn round the part, placed as an export for printing lays it
// (centred on the bed, standing on it), and a label that says whether it fits and how much room is left.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADKernel
import Foundation
import simd

/// Whether a part of `size` (its box, mm) fits a printer of `volume`: as it stands, or turned a quarter about the vertical
/// (a long part across the bed's longer side).
struct BedFit: Equatable {
    let size: SIMD3<Double>
    let volume: SIMD3<Double>

    /// Print ▸ Turn on bed: how far the part is turned about the vertical (degrees).
    let turn: Double

    init(size: SIMD3<Double>, volume: SIMD3<Double>, turn: Double = 0) {
        self.size = size
        self.volume = volume
        self.turn = turn
    }

    /// The box a part of `size` (its box as modelled) takes on the bed turned by `degrees` about the vertical: the box round its
    /// turned corners. The height stays.
    static func footprint(of size: SIMD3<Double>, turnedBy degrees: Double) -> SIMD3<Double> {
        let a = degrees * .pi / 180
        let c = abs(cos(a)), s = abs(sin(a))
        return SIMD3(size.x * c + size.y * s, size.x * s + size.y * c, size.z)
    }

    /// Fit diagonally: the smallest turn (to half a degree, 0 to 90) at which the part fits, 0 when it fits as it is; nil when no
    /// turn makes it fit (too tall, or too long even corner to corner).
    static func fittingTurn(size: SIMD3<Double>, volume: SIMD3<Double>) -> Double? { fittingTurn(sizes: [size], volume: volume) }

    /// The same for several bodies that are turned alike: the smallest turn at which each of them fits.
    static func fittingTurn(sizes: [SIMD3<Double>], volume: SIMD3<Double>) -> Double? {
        stride(from: 0.0, through: 90, by: 0.5).first { turn in
            sizes.allSatisfy { BedFit(size: $0, volume: volume, turn: turn).fits }
        }
    }

    /// What the bed says about bodies that are each laid on their own: whether every one fits, and how many plates they take.
    static func text(sizes: [SIMD3<Double>], volume: SIMD3<Double>, plates: Int, printer: String) -> (text: String, fits: Bool) {
        let fits = sizes.map { BedFit(size: $0, volume: volume) }
        if let bad = fits.first(where: { !$0.fits }) { return (bad.text(printer: printer), false) }
        if let only = fits.first, fits.count == 1 { return (only.text(printer: printer), true) }
        return ("Fits the \(printer)" + (plates > 1 ? " on \(plates) plates" : ""), true)
    }

    /// What is kept free all round, for a brim and the edge of the bed: the same margin Split cuts its pieces to, so the label and
    /// Split agree on what fits.
    static let margin = 3.0
    /// The volume a part may fill: the build volume less the margin each side.
    static func usable(_ volume: SIMD3<Double>) -> SIMD3<Double> { simd_max(volume - SIMD3(repeating: 2 * margin), .zero) }
    private var usable: SIMD3<Double> { Self.usable(volume) }

    /// A hair over still counts as fitting (the box of a tessellated part is a little loose).
    private static let tolerance = 0.01

    private static func inside(_ size: SIMD3<Double>, _ volume: SIMD3<Double>) -> Bool {
        size.x <= volume.x + tolerance && size.y <= volume.y + tolerance && size.z <= volume.z + tolerance
    }

    /// The part's box on the bed at its turn.
    private var base: SIMD3<Double> { turn == 0 ? size : Self.footprint(of: size, turnedBy: turn) }
    /// The part's footprint as it goes on the bed: as it stands, or turned a further quarter when only that fits.
    private var placed: SIMD3<Double> { turned ? SIMD3(base.y, base.x, base.z) : base }

    var fits: Bool { Self.inside(base, usable) || turned }
    var turned: Bool { !Self.inside(base, usable) && Self.inside(SIMD3(base.y, base.x, base.z), usable) }
    /// Room left each way (width, depth, height) inside the margin, when it fits.
    var spare: SIMD3<Double> { simd_max(usable - placed, .zero) }
    /// How far it runs over the room inside the margin each way, as it stands (when it does not fit at all).
    var over: SIMD3<Double> { simd_max(base - usable, .zero) }

    func text(printer: String) -> String {
        func mm(_ v: Double) -> String { String(Int(v.rounded(.down))) }
        if fits {
            let s = spare
            let at = turn == 0 ? "" : " at \(AIValues.number((turn * 10).rounded() / 10))°"
            return "Fits the \(printer)\(at)\(turned ? " turned a quarter" : "") · \(mm(s.x)) × \(mm(s.y)) × \(mm(s.z)) mm to spare"
        }
        let o = over
        let parts = [(o.x, "wide"), (o.y, "deep"), (o.z, "tall")].filter { $0.0 > Self.tolerance }
            .map { "\(Int($0.0.rounded(.up))) mm too \($0.1)" }
        return "Too big for the \(printer) · " + parts.joined(separator: ", ")
    }
}

#if os(macOS)
/// The plate as it is drawn: the area that is printed on, with a grid, and a tab to lift it by at the front and the back, like the
/// spring steel sheet of a real printer. Nothing is printed on the tabs.
enum BedPlate {
    /// The grid's squares, mm, and every how many a stronger line comes.
    static let square: Float = 10
    static let strongEvery = 5

    /// How far the tabs stick out.
    static func tab(_ size: SIMD2<Float>) -> Float { min(14, 0.08 * min(size.x, size.y)) }

    /// A tab's corners at the front, left to right: at the plate's edge, twice further out where it is narrower, and at the edge again.
    private static func frontTab(_ size: SIMD2<Float>) -> [SIMD2<Float>] {
        let out = tab(size), from = 0.28 * size.x, to = 0.72 * size.x
        return [SIMD2(from, 0), SIMD2(from + out, -out), SIMD2(to - out, -out), SIMD2(to, 0)]
    }
    /// The same at the back, right to left.
    private static func backTab(_ size: SIMD2<Float>) -> [SIMD2<Float>] { frontTab(size).map { size - $0 } }

    /// The plate's edge all round, from its front left corner.
    static func outline(_ size: SIMD2<Float>) -> [SIMD2<Float>] {
        [SIMD2(0, 0)] + frontTab(size) + [SIMD2(size.x, 0), size] + backTab(size) + [SIMD2(0, size.y)]
    }

    /// The area that is printed on, as two triangles.
    static func area(_ size: SIMD2<Float>) -> [SIMD2<Float>] {
        fan([SIMD2(0, 0), SIMD2(size.x, 0), size, SIMD2(0, size.y)])
    }

    /// The plate with its tabs, as triangles.
    static func plate(_ size: SIMD2<Float>) -> [SIMD2<Float>] { area(size) + fan(frontTab(size)) + fan(backTab(size)) }

    private static func fan(_ c: [SIMD2<Float>]) -> [SIMD2<Float>] { [c[0], c[1], c[2], c[0], c[2], c[3]] }

    /// The grid's lines, from the middle out, with the border of the area that is printed on among the strong ones. A bed too big for
    /// the squares gets bigger ones.
    static func grid(_ size: SIMD2<Float>) -> (faint: [(SIMD2<Float>, SIMD2<Float>)], strong: [(SIMD2<Float>, SIMD2<Float>)]) {
        var step = square
        while max(size.x, size.y) / step > 100 { step *= 10 }
        var faint: [(SIMD2<Float>, SIMD2<Float>)] = [], strong = faint
        func across(_ length: Float, _ line: (Float) -> (SIMD2<Float>, SIMD2<Float>)) {
            let most = Int((length / 2 / step).rounded(.down))
            for i in -most...most {
                let at = length / 2 + Float(i) * step
                guard at > 0.01, at < length - 0.01 else { continue }
                if i % strongEvery == 0 { strong.append(line(at)) } else { faint.append(line(at)) }
            }
            strong += [line(0), line(length)]
        }
        across(size.x) { (SIMD2($0, 0), SIMD2($0, size.y)) }
        across(size.y) { (SIMD2(0, $0), SIMD2(size.x, $0)) }
        return (faint, strong)
    }

    /// Adds the plate, and the top of the build volume if `top`. `place`: where a point of the bed is in the view, from its front left corner.
    static func add(to o: inout SketchOverlay, volume: SIMD3<Float>, top: Bool, place: (SIMD3<Float>) -> SIMD3<Float>) {
        let size = SIMD2(volume.x, volume.y)
        func line(_ from: SIMD2<Float>, _ to: SIMD2<Float>) -> SegmentInstance {
            let a = place(SIMD3(from, 0)), b = place(SIMD3(to, 0))
            return SegmentInstance(ax: a.x, ay: a.y, az: a.z, bx: b.x, by: b.y, bz: b.z, id: 0)
        }
        func filled(_ corners: [SIMD2<Float>], _ z: Float) -> [FaceVertex] {
            corners.map { place(SIMD3($0, z)) }.map { FaceVertex(px: $0.x, py: $0.y, pz: $0.z, nx: 0, ny: 0, nz: 1, id: 0) }
        }
        let edge = outline(size), lines = grid(size)
        for i in edge.indices { o.bed.append(line(edge[i], edge[(i + 1) % edge.count])) }
        o.bedGrid += lines.faint.map { line($0.0, $0.1) }
        o.bedGridStrong += lines.strong.map { line($0.0, $0.1) }
        o.bedPlate += filled(plate(size), 0)
        if top { o.bedTop += filled(area(size), volume.z) }
    }
}

extension DocumentModel {
    /// View ▸ Show Printer Bed. Turned on, the whole bed comes into view: it is far bigger than most parts, and round one that
    /// fills the view nothing of it would show. A sketch being drawn keeps its view.
    func togglePrinterBed() {
        showPrinterBed.toggle()
        guard showPrinterBed, workspace != .print, sketchSession == nil, let (_, _, lo, hi, middle) = bedPlacement else { return }
        let corners = BedPlate.outline(SIMD2(hi.x - lo.x, hi.y - lo.y)).map { bedPoint(lo + SIMD3($0, 0), about: middle) }
        let part = explodedSceneBounds.map { [$0.min, $0.max] } ?? []
        send(.fit(min: (corners + part).reduce(corners[0], simd_min), max: (corners + part).reduce(corners[0], simd_max)))
    }

    /// The boxes of the shown bodies that get printed, as modelled: a reference body stands for a real thing and never goes on the bed.
    private var printedBoxes: [(min: SIMD3<Float>, max: SIMD3<Float>)] {
        let shown = visibleMeshes.filter { !isReference($0.id) }
        // All of them, as nearly always: what the view knows already.
        if shown.count == 1, visibleMeshes.count == 1, let b = sceneBounds { return [b] }
        return shown.compactMap { m in
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
            let p = m.mesh.positions
            guard !p.isEmpty else { return nil }
            for i in stride(from: 0, to: p.count, by: 3) {
                let v = SIMD3(p[i], p[i + 1], p[i + 2])
                lo = simd_min(lo, v); hi = simd_max(hi, v)
            }
            return (lo, hi)
        }
    }

    /// Where the bed goes round the part, before it is turned: the box of the shown bodies centred on it, standing on it, the bed
    /// turned a quarter when only that fits. `lo`/`hi` are as for an unturned part; the bed is then turned by −printTurn about
    /// `middle` (the part stays as modelled in the view, so the bed turns the other way round it). With nothing to print it lies
    /// round the origin in Design, and is nil elsewhere.
    /// `text` and `fits` go by each body on its own, as Print lays them, not by the box round all of them.
    private var bedPlacement: (text: String, fits: Bool, lo: SIMD3<Float>, hi: SIMD3<Float>, middle: SIMD2<Float>)? {
        guard printerBedShown else { return nil }
        let boxes = printedBoxes
        guard let first = boxes.first else {
            guard workspace == .design else { return nil }
            // Nothing to print yet: the bed lies round the origin, to design on.
            let v = Preferences.printerVolume
            let half = SIMD3<Float>(Float(v.x) / 2, Float(v.y) / 2, 0)
            let text = "Bed of the \(Preferences.printerTitle) · " + [v.x, v.y, v.z].map(AIValues.number).joined(separator: " × ") + " mm"
            return (text, true, -half, half + SIMD3(0, 0, Float(v.z)), .zero)
        }
        func size(_ b: (min: SIMD3<Float>, max: SIMD3<Float>)) -> SIMD3<Double> { SIMD3<Double>(b.max - b.min) }
        let b = boxes.dropFirst().reduce(first) { (simd_min($0.min, $1.min), simd_max($0.max, $1.max)) }
        let bed = Preferences.printerVolume
        let verdict: (text: String, fits: Bool)
        if workspace != .mold, workspace != .split, let scene = printScene {
            verdict = printFit(scene)
        } else {  // these two show pieces of their own, laid out already
            verdict = BedFit.text(sizes: boxes.map { BedFit.footprint(of: size($0), turnedBy: printTurn) }, volume: bed, plates: 1,
                                  printer: Preferences.printerTitle)
        }
        let fit = BedFit(size: size(b), volume: bed, turn: printTurn)
        let v = SIMD3<Float>(Float(fit.volume.x), Float(fit.volume.y), Float(fit.volume.z))
        let footprint = fit.turned ? SIMD2(v.y, v.x) : SIMD2(v.x, v.y)
        let middle = SIMD2((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2)
        let lo = SIMD3(middle.x - footprint.x / 2, middle.y - footprint.y / 2, b.min.z)
        return (verdict.text, verdict.fits, lo, SIMD3(lo.x + footprint.x, lo.y + footprint.y, b.min.z + v.z), middle)
    }

    /// A point of the unturned bed, turned by −printTurn about `middle`.
    private func bedPoint(_ p: SIMD3<Float>, about middle: SIMD2<Float>) -> SIMD3<Float> {
        let a = Float(-printTurn * .pi / 180)
        let d = SIMD2(p.x, p.y) - middle
        let r = SIMD2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a)) + middle
        return SIMD3(r.x, r.y, p.z)
    }

    /// Print ▸ Turn on bed: turns the part about the vertical on the bed, as one undo step. Print placement only: no timeline
    /// step, nothing rebuilt; the bed drawing, the print check and the export for printing follow it. Kept to −180…180°.
    func setPrintTurn(_ degrees: Double) {
        printTurnPreview = nil
        let d = Self.keptTurn(degrees)
        if d != document.printTurn { mutate("Turn on Bed") { $0.printTurn = d } }
        printLayoutChanged()
    }

    /// Shows a turn on the bed while the slider is dragged, without changing the document.
    func previewPrintTurn(_ degrees: Double) {
        printTurnPreview = Self.keptTurn(degrees)
        printLayoutChanged()
    }

    /// The same turn between −180° and 180°, both of which stay as they are: they are the two ends of the slider.
    static func keptTurn(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        return abs(d) < 1e-9 ? 0 : d
    }

    /// Fit diagonally: turns the part to the smallest angle at which every body, on its best side, fits the printer. The angle, or nil
    /// when no turn makes them fit (then the part is left as it was).
    @discardableResult func fitDiagonally() -> Double? {
        guard let angle = fittingPrintTurn else { return nil }
        setPrintTurn(angle)
        return angle
    }

    /// The turn Fit diagonally would choose; nil when no turn makes every body fit.
    var fittingPrintTurn: Double? {
        printScene.flatMap { BedFit.fittingTurn(sizes: $0.flat.map(\.size), volume: Preferences.printerVolume) }
    }

    /// What Fit diagonally says: the turn it chose, that none was needed, or that no turn makes it fit.
    static func fitDiagonallyNote(_ angle: Double?) -> String {
        guard let angle else { return "No turn makes it fit this printer. Use Split to cut it into pieces that fit." }
        return angle == 0 ? "It fits as it is: no turn needed." : "Turned \(AIValues.number(angle))°: now it fits."
    }

    /// The plate under the part and the build volume's top, a faint layer with no lines up to it, for the viewport.
    func addBedOverlay(to o: inout SketchOverlay) {
        if workspace == .print { return addPrintBeds(to: &o) }
        guard let (_, fits, lo, hi, middle) = bedPlacement else { return }
        BedPlate.add(to: &o, volume: hi - lo, top: showBedTop) { bedPoint(lo + $0, about: middle) }
        o.bedTooBig = !fits
    }

    /// In Print the bodies stand on the bed as they print, turned and placed, so the bed itself lies square: one for each plate.
    private func addPrintBeds(to o: inout SketchOverlay) {
        guard let scene = printScene else { return }
        let v = SIMD3<Float>(scene.key.bed)
        for plate in 0..<scene.plates.count {
            let at = PrintLayout.corner(ofPlate: plate, bed: scene.key.bed)
            BedPlate.add(to: &o, volume: v, top: showBedTop) { $0 + SIMD3(Float(at.x), Float(at.y), 0) }
        }
        o.bedTooBig = !printFit(scene).fits
    }

    private func printFit(_ scene: PrintScene) -> (text: String, fits: Bool) {
        BedFit.text(sizes: scene.placedSizes, volume: scene.key.bed, plates: scene.plates.count, printer: Preferences.printerTitle)
    }

    /// Whether the part fits and the room left, while the bed is shown: the status bar says it in a pill of its own.
    var bedVerdict: (text: String, fits: Bool)? {
        guard sketchSession == nil else { return nil }
        if workspace == .print { return printScene.map(printFit) }
        return bedPlacement.map { ($0.text, $0.fits) }
    }
}
#endif
