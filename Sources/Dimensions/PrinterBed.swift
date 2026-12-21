// Show Printer Bed: the chosen printer's bed and build volume drawn round the part, placed as an export for printing lays it
// (centred on the bed, standing on it), and a label that says whether it fits and how much room is left.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

/// Whether a part of `size` (its box, mm) fits a printer of `volume`: as it stands, or turned a quarter about the vertical
/// (a long part across the bed's longer side).
struct BedFit: Equatable {
    let size: SIMD3<Double>
    let volume: SIMD3<Double>

    init(size: SIMD3<Double>, volume: SIMD3<Double>) {
        self.size = size
        self.volume = volume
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

    /// The part's footprint as it goes on the bed: as it stands, or turned when only that fits.
    private var placed: SIMD3<Double> { turned ? SIMD3(size.y, size.x, size.z) : size }

    var fits: Bool { Self.inside(size, usable) || turned }
    var turned: Bool { !Self.inside(size, usable) && Self.inside(SIMD3(size.y, size.x, size.z), usable) }
    /// Room left each way (width, depth, height) inside the margin, when it fits.
    var spare: SIMD3<Double> { simd_max(usable - placed, .zero) }
    /// How far it runs over the room inside the margin each way, as it stands (when it does not fit at all).
    var over: SIMD3<Double> { simd_max(size - usable, .zero) }

    func text(printer: String) -> String {
        func mm(_ v: Double) -> String { String(Int(v.rounded(.down))) }
        if fits {
            let s = spare
            return "Fits the \(printer)\(turned ? " turned a quarter" : "") · \(mm(s.x)) × \(mm(s.y)) × \(mm(s.z)) mm to spare"
        }
        let o = over
        let parts = [(o.x, "wide"), (o.y, "deep"), (o.z, "tall")].filter { $0.0 > Self.tolerance }
            .map { "\(Int($0.0.rounded(.up))) mm too \($0.1)" }
        return "Too big for the \(printer) · " + parts.joined(separator: ", ")
    }
}

#if os(macOS)
extension DocumentModel {
    /// Where the bed goes round the part: the part's box centred on it, standing on it (as the export for printing lays it), the
    /// bed turned a quarter when only that fits. Nil with nothing to show.
    private var bedPlacement: (fit: BedFit, lo: SIMD3<Float>, hi: SIMD3<Float>)? {
        guard printerBedShown, let b = sceneBounds else { return nil }
        let size = b.max - b.min
        let fit = BedFit(size: SIMD3(Double(size.x), Double(size.y), Double(size.z)), volume: Preferences.printerVolume)
        let v = SIMD3<Float>(Float(fit.volume.x), Float(fit.volume.y), Float(fit.volume.z))
        let footprint = fit.turned ? SIMD2(v.y, v.x) : SIMD2(v.x, v.y)
        let middle = SIMD2((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2)
        let lo = SIMD3(middle.x - footprint.x / 2, middle.y - footprint.y / 2, b.min.z)
        return (fit, lo, SIMD3(lo.x + footprint.x, lo.y + footprint.y, b.min.z + v.z))
    }

    /// The bed's outline under the part and the build volume's twelve edges, for the viewport.
    func addBedOverlay(to o: inout SketchOverlay) {
        guard let (fit, lo, hi) = bedPlacement else { return }
        func corner(_ i: Int, _ z: Float) -> SIMD3<Float> {
            SIMD3(i == 0 || i == 3 ? lo.x : hi.x, i < 2 ? lo.y : hi.y, z)
        }
        func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>) {
            o.bed.append(SegmentInstance(ax: a.x, ay: a.y, az: a.z, bx: b.x, by: b.y, bz: b.z, id: 0))
        }
        // The plate's outline; the build volume's top is a faint layer of its own, with no lines up to it.
        for i in 0..<4 { line(corner(i, lo.z), corner((i + 1) % 4, lo.z)) }
        func quad(_ z: Float) -> [FaceVertex] {
            [0, 1, 2, 0, 2, 3].map { corner($0, z) }.map { FaceVertex(px: $0.x, py: $0.y, pz: $0.z, nx: 0, ny: 0, nz: 1, id: 0) }
        }
        o.bedPlate = quad(lo.z)
        if showBedTop { o.bedTop = quad(hi.z) }
        o.bedTooBig = !fit.fits
    }

    /// Whether the part fits and the room left, at the bed's front edge.
    func bedLabels() -> [DimensionLabel] {
        guard let (fit, lo, hi) = bedPlacement else { return [] }
        var label = DimensionLabel(id: "printer-bed", world: SIMD3((lo.x + hi.x) / 2, lo.y, lo.z),
                                   text: fit.text(printer: Preferences.printerTitle), editing: false)
        label.passesClicks = true
        label.outward = SIMD3(0, -1, 0)
        return [label]
    }
}
#endif
