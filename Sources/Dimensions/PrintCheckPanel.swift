// Check for Printing (View menu): the design check an assistant runs (DesignChecker), shown in a panel. It measures the shown bodies
// against the printer chosen in the Settings and lists what is likely to go wrong when printed: parts too big for the bed, overhangs
// that need support, walls too thin for the nozzle, gaps that fuse shut, fits that are too tight. Clicking a finding selects the
// faces or bodies it is about. It checks again after every change while it is open. Mac only, like the checker.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI

struct PrintCheckPanel: View {
    @Bindable var model: DocumentModel
    static let width: CGFloat = 300
    @State private var findings: [DesignFinding]?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            HStack {
                Text("Check for Printing").font(.headline)
                Spacer()
                HeaderIconButton(systemImage: "xmark", help: "Close the print check") { model.showPrintCheck = false }
            }
            if Preferences.printerIsFallback {
                Text("Bambu Studio couldn't be read, so this checks against \(Self.sizeText(Preferences.printerVolume)), which may not be your printer. Open Bambu Studio, or pick the printer with Printer at the left of the toolbar.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(Self.printerLine(title: Preferences.printerTitle, volume: Preferences.printerVolume))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let findings {
                if findings.isEmpty {
                    Label(Self.nothingFound, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: DS.Spacing.space3) {
                            ForEach(findings, id: \.rowID) { f in row(f) }
                        }
                    }
                    .frame(maxHeight: 360)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ProgressView().controlSize(.small)
            }
            if let grams {
                Divider()
                VStack(alignment: .leading, spacing: DS.Spacing.space1) {
                    Text("About \(Self.gramsText(grams)) of \(model.filamentLabel)" + (Self.costText(grams).map { ", \($0)" } ?? ""))
                        .font(.callout)
                    Text("With \(Self.settingsText). A slicer's number can differ by a fifth.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .help("Estimated from the bodies' volume and surface; set a filament price in Settings ▸ Printing to see the cost")
            }
        }
        .padding(DS.Spacing.space6)
        .frame(width: Self.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
        // Checked again after each change, once the part has rebuilt.
        .task(id: model.documentRevision) {
            await model.rebuilt()
            findings = model.printFindings()
            grams = model.filamentGrams()
        }
    }

    @State private var grams: Double?

    /// The infill and walls the estimate takes, and where from: "20 % infill and 3 walls, from Bambu Studio".
    static var settingsText: String {
        let process = Preferences.bambuStudioProcess
        let infill = process?.infill ?? FilamentEstimate.infill, walls = process?.wallLoops ?? FilamentEstimate.walls
        return "\(Int((infill * 100).rounded())) % infill and \(walls) walls" + (process?.infill != nil ? ", from Bambu Studio" : "")
    }

    static func gramsText(_ g: Double) -> String {
        g < 10 ? String(format: "%.1f g", g) : "\(Int(g.rounded())) g"
    }

    /// The filament's cost at the price per kilogram set in the Settings; nil when none is set.
    static func costText(_ grams: Double) -> String? {
        let perKilo = UserDefaults.standard.double(forKey: Preferences.filamentPricePerKg)
        guard perKilo > 0 else { return nil }
        return (grams / 1000 * perKilo).formatted(.currency(code: Locale.current.currency?.identifier ?? "USD").precision(.fractionLength(2)))
    }

    private func row(_ f: DesignFinding) -> some View {
        Button { model.showFinding(f) } label: {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.space3) {
                Image(systemName: Self.symbol(f.severity))
                    .foregroundStyle(Self.color(f.severity))
                VStack(alignment: .leading, spacing: DS.Spacing.space1) {
                    Text(f.message).font(.callout)
                    if let advice = Self.advice[f.code] {
                        Text(advice).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Select what this is about")
        .accessibilityLabel("\(Self.severityWord(f.severity)): \(f.message)")
        .accessibilityHint(Self.advice[f.code] ?? "")
    }

    /// The severity as VoiceOver says it.
    static func severityWord(_ severity: String) -> String {
        switch severity {
        case "error": return "Problem"
        case "warning": return "Warning"
        default: return "Note"
        }
    }

    static func symbol(_ severity: String) -> String {
        switch severity {
        case "error": return "xmark.octagon.fill"
        case "warning": return "exclamationmark.triangle.fill"
        default: return "info.circle"
        }
    }

    static func color(_ severity: String) -> Color {
        switch severity {
        case "error": return .red
        case "warning": return .orange
        default: return .secondary
        }
    }

    /// The line under the title: what the part is checked against, and where that is changed.
    static func printerLine(title: String, volume: SIMD3<Double>) -> String {
        "Checked against \(title), \(sizeText(volume)). Change the printer with Printer at the left of the toolbar."
    }

    static func sizeText(_ v: SIMD3<Double>) -> String {
        [v.x, v.y, v.z].map { String(format: "%g", $0) }.joined(separator: " × ") + " mm"
    }

    /// What to do about each kind of finding, in the app's words (the checker's own advice names an assistant's tools).
    static let advice: [String: String] = [
        "FEATURE_ERROR": "Click it to open that step and fix it, or delete the step.",
        "INVALID_BODY": "Look for features that only touch: make them overlap a little.",
        "TOO_BIG": "Use Split in the Print toolbar to cut it into pieces that fit, or make it smaller.",
        "NEEDS_ROTATING": "Use Turn on Bed: Reset, or Fit Diagonally.",
        "OVERHANG": "Turn the part so a big flat face is down, put a 45° chamfer under it, or print with supports.",
        "THIN_WALL": "Make it thicker, or leave it if it is only decoration.",
        "NARROW_GAP": "Open it to 0.2 mm or more, or close it if it is not meant to be a gap.",
        "CLEARANCE": "About 0.2 mm on each side slides; 0.1 mm or less fuses.",
        "SMALL_FOOTPRINT": "Lay it on a bigger face, widen its foot, or turn on a brim in Bambu Studio.",
    ]

    /// The checks about printing: the ones about parameters are for an assistant building the part, and a part off the bed is set down
    /// on it when exported for printing.
    /// Said when the check finds nothing: what it looked at, and what it can't yet.
    static let nothingFound = "Nothing found on flat and round faces. Curved undersides (domes, rounded bottom edges) are not checked."

    /// The check in one line. Never a tick when there was nothing to look at.
    static func verdict(of findings: [DesignFinding], anythingToPrint: Bool) -> (words: String, good: Bool) {
        guard anythingToPrint else { return ("Nothing to print yet", false) }
        let worst = findings.filter { $0.severity != "note" }.count
        if worst > 0 { return (worst == 1 ? "1 thing to look at" : "\(worst) things to look at", false) }
        return ("Ready to print", true)
    }

    static let printCodes: Set<String> = ["FEATURE_ERROR", "INVALID_BODY", "TOO_BIG", "NEEDS_ROTATING", "OVERHANG", "SHORT_BRIDGES",
                                          "THIN_WALL", "NARROW_GAP", "CLEARANCE", "SMALL_FOOTPRINT"]
}

private extension DesignFinding {
    /// What the row is about, as its identity in the list: the same finding keeps its row when the list is checked again.
    var rowID: String { "\(code)|\(about.joined(separator: ","))|\(message)" }
}

extension DocumentModel {
    /// The print check of the shown bodies, against the printer chosen in the Settings.
    func printFindings() -> [DesignFinding] {
        let volume = Preferences.printerVolume
        // Each body is checked the way it is printed; how bodies fit together is judged where they are drawn.
        let drawn = DesignChecker.bodyData(of: self, shownOnly: true)
        let scene = printScene
        let data = scene.map { scene in zip(scene.ids, scene.flat).map { DesignChecker.bodyData(id: $0, $1.body) } } ?? drawn
        let laidOut = scene.map { scene in
            DesignChecker.LaidOut(drawn: drawn, sizes: Dictionary(zip(scene.ids, scene.placedSizes), uniquingKeysWith: { a, _ in a }))
        }
        let errors = document.features.compactMap { f in errorText(of: f.id).map { (feature: f.name, message: $0) } }
        let names = Dictionary(bodies.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return DesignChecker.check(bodies: data, laidOut: laidOut, errors: errors, parameterCount: document.parameters.count, fixedSizes: [],
                                   featureCount: document.features.count, bed: [volume.x, volume.y, volume.z], minWall: 1.2,
                                   fit: Preferences.fitClearanceValue, layer: Preferences.printLayerHeight, turn: document.printTurn,
                                   names: names)
            .filter { PrintCheckPanel.printCodes.contains($0.code) }
    }

    /// About how many grams of filament the shown bodies take to print (FilamentEstimate): each body in the plastic of the filament
    /// it was given (PLA when none), at the infill and walls of the print settings picked in Bambu Studio (15 % and 2 without it).
    /// Nil with no bodies.
    func filamentGrams(infill: Double? = nil, walls: Int? = nil) -> Double? {
        let process = infill == nil || walls == nil ? Preferences.bambuStudioProcess : nil
        let infill = infill ?? process?.infill ?? FilamentEstimate.infill
        let walls = walls ?? process?.wallLoops ?? FilamentEstimate.walls
        let shown = ownBodies.filter { !isHidden($0.id) }
        guard !shown.isEmpty else { return nil }
        return shown.reduce(0) { total, b in
            let (volume, area) = bodyVolumeAndArea(b)
            return total + FilamentEstimate.grams(volume: volume, area: area, density: FilamentEstimate.density(line: filamentLine(of: b.id)),
                                                  infill: infill, walls: walls)
        }
    }

    /// The filament line a body was given, or the one of the body it was made from.
    func filamentLine(of id: FeatureID) -> String? {
        document.bodyFilaments[id] ?? document.bodyFilaments[Regenerator.rootBody(id)]
    }

    /// What the shown bodies are printed in: the one filament line they share, "PLA" when none was given, or "filament" for a mix.
    var filamentLabel: String {
        let lines = Set(ownBodies.filter { !isHidden($0.id) }.map { filamentLine(of: $0.id) ?? "PLA" })
        return lines.count == 1 ? lines.first! : "filament"
    }

    /// A body's volume and surface area (mm³, mm²), kept for the same kernel body: the area is measured from its faces, which is
    /// slow for a big body, and the status bar asks on every redraw.
    private func bodyVolumeAndArea(_ b: BodyResult) -> (Double, Double) {
        let key = ObjectIdentifier(b.body)
        if let known = Self.areaCache.value(for: key) { return known }
        let value = (b.body.volume, (try? b.body.measure(.body))?.size ?? 0)
        Self.areaCache.set(value, for: key, keeping: b.body)
        return value
    }

    static let areaCache = BodyAreaCache()

    /// The faces and bodies a finding is about, as picks in the viewport.
    func picks(for finding: DesignFinding) -> [PickID] {
        finding.about.compactMap { ref in
            if ref.hasPrefix("face:") {
                let rest = ref.dropFirst("face:".count)
                guard let slash = rest.firstIndex(of: "/") else { return nil }
                let body = String(rest[..<slash]), face = String(rest[rest.index(after: slash)...])
                guard let m = meshes.first(where: { $0.id == body }), let i = m.mesh.faceNames.firstIndex(of: face) else { return nil }
                return PickID(body: m.index, face: i)
            }
            return meshes.firstIndex { $0.id == ref }.map { PickID(wholeBody: $0) }
        }
    }

    /// Selects what a finding is about, so it shows in the viewport. Left alone while a tool or a sketch is busy.
    func showFinding(_ finding: DesignFinding) {
        guard pendingTool == nil, sketchSession == nil else { return }
        // A step that doesn't build is named, not a face: open it in the inspector.
        if finding.code == "FEATURE_ERROR", let name = finding.about.first,
           let step = document.features.first(where: { $0.name == name }) {
            selection = []
            selectedFeature = step.id
            return
        }
        let picks = picks(for: finding)
        guard !picks.isEmpty else { return }
        selectedFeature = nil
        selection = picks
    }
}

/// Bodies' volume and surface area, by kernel body: a body a rebuild did not touch keeps its numbers. Holds the bodies, so an id
/// is not reused; forgets everything once it holds a few hundred.
final class BodyAreaCache: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ObjectIdentifier: (body: KBody, value: (Double, Double))] = [:]

    func value(for key: ObjectIdentifier) -> (Double, Double)? {
        lock.lock(); defer { lock.unlock() }
        return values[key]?.value
    }

    func set(_ value: (Double, Double), for key: ObjectIdentifier, keeping body: KBody) {
        lock.lock(); defer { lock.unlock() }
        if values.count > 400 { values = [:] }
        values[key] = (body, value)
    }
}
