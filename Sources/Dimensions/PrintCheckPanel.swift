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

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            HStack {
                Text("Check for Printing").font(.headline)
                Spacer()
                HeaderIconButton(systemImage: "xmark", help: "Close the print check") { model.showPrintCheck = false }
            }
            ScrollView { PrintCheckResult(model: model) }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DS.Spacing.space6)
        .frame(width: Self.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }

    /// The infill and walls the estimate takes, and where from: "20 % infill and 3 walls, from Bambu Studio".
    static func settingsText(of model: DocumentModel) -> String {
        let process = model.printProcess, chosen = model.document.printChoices
        let infill = process?.infill ?? FilamentEstimate.infill, walls = process?.wallLoops ?? FilamentEstimate.walls
        let own = chosen.infill != nil || chosen.walls != nil
        return settingsText(infill: infill, walls: walls, fromBambu: process?.infill != nil && !own) + (own ? ", as chosen for this part" : "")
    }

    static func settingsText(infill: Double, walls: Int, fromBambu: Bool) -> String {
        "\(Int((infill * 100).rounded())) % infill and \(walls) wall\(walls == 1 ? "" : "s")" + (fromBambu ? ", from Bambu Studio" : "")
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

    /// The severity as VoiceOver says it.
    static func severityWord(_ severity: String) -> String {
        switch severity {
        case "error": return "Problem"
        case "warning": return "Warning"
        default: return "Note"
        }
    }

    static func tone(_ severity: String) -> PanelTone {
        switch severity {
        case "error": return .bad
        case "warning": return .caution
        default: return .plain
        }
    }

    /// What the part is checked against.
    static func printerLine(title: String, volume: SIMD3<Double>) -> String { "Checked for \(title), \(sizeText(volume))." }

    /// The same when Bambu Studio, which says what the printer is, couldn't be read.
    static func unknownPrinterLine(volume: SIMD3<Double>) -> String {
        "Your printer isn't known, so this checks for a bed of \(sizeText(volume)). Choose yours under Printer in Print's toolbar."
    }

    static func sizeText(_ v: SIMD3<Double>) -> String {
        [v.x, v.y, v.z].map { String(format: "%g", $0) }.joined(separator: " × ") + " mm"
    }

    /// What to do about each kind of finding, in the app's words (the checker's own advice names an assistant's tools).
    static let advice: [String: String] = [
        "FEATURE_ERROR": "Open that step and fix it, or delete it.",
        "INVALID_BODY": "Look for steps that only touch: make them overlap a little.",
        "TOO_BIG": "Cut it into pieces that fit, or make it smaller.",
        "NEEDS_ROTATING": "It fits when it is turned on the bed.",
        "OVERHANG": "Put a 45° chamfer under it, put another side down, or print with supports.",
        "THIN_WALL": "Make it thicker, or leave it if it is only decoration.",
        "NARROW_GAP": "Open it to 0.2 mm or more, or close it if it is not meant to be a gap.",
        "CLEARANCE": "About 0.2 mm on each side slides; 0.1 mm or less fuses.",
        "SMALL_FOOTPRINT": "Widen its foot, or turn on a brim in Bambu Studio.",
        "ROUND_OVERHANG": "Use a 45° chamfer there instead of a round, put another side down, or print with supports.",
        "SIDEWAYS_HOLE": "Give it a pointed roof, or put another side down so the hole points up.",
        "WARPING": "Print it with a brim, and round its upright corners by 3 mm or more.",
        "MID_AIR": "Print with supports, put another side down, or join it to the wall beside it with a 45° slope.",
        "LONG_BRIDGE": "Put a rib or a post under it, slope it at 45°, or print with supports.",
        "SEALED_HOLLOW": "Open it with a hole, cut the part in two, or fill it: infill saves the plastic anyway.",
        "SMALL_DETAIL": "Make it bigger or bolder: two lines of the nozzle read well.",
        "SHALLOW_DETAIL": "Make it two or three layers deep.",
        "SMALL_HOLE": "Draw it a little wider, or drill it to size afterwards.",
    ]

    /// The same for a finding about this part.
    @MainActor static func advice(for f: DesignFinding, _ model: DocumentModel) -> String? {
        if f.code == "TOO_BIG", model.fittingPrintTurn != nil { return "It fits when it lies diagonally on the bed." }
        if f.code == "BOLT_FIT" || f.code == "WARPING" { return f.fix }  // it depends on the bolt, or on the plastic
        return advice[f.code]
    }

    /// The button that does what the advice says, for the ones the app can do.
    @MainActor static func remedy(_ f: DesignFinding, _ model: DocumentModel) -> (title: String, action: () -> Void)? {
        switch f.code {
        case "FEATURE_ERROR": ("Open the Step", { model.showFinding(f) })
        case "TOO_BIG" where model.fittingPrintTurn != nil, "NEEDS_ROTATING": ("Turn to Fit", { model.fitDiagonally() })
        case "TOO_BIG": ("Split It…", { model.setWorkspace(.split) })
        case "SIDEWAYS_HOLE": ("Make Teardrop", { model.makeTeardrop(f) })
        case "OVERHANG", "ROUND_OVERHANG", "THIN_WALL", "NARROW_GAP", "BOLT_FIT", "MID_AIR", "LONG_BRIDGE", "SEALED_HOLLOW", "SMALL_DETAIL",
             "SHALLOW_DETAIL", "SMALL_HOLE": ("Show in Design", { model.showInDesign(f) })
        default: nil
        }
    }

    /// Under every result: what the check can't see.
    static let notChecked = "Judged from the shape. Layers shows how it is really sliced."

    /// The check in one line. Never a tick when there was nothing to look at.
    static func verdict(of findings: [DesignFinding], anythingToPrint: Bool) -> (words: String, good: Bool) {
        guard anythingToPrint else { return ("Nothing to print yet", false) }
        let worst = findings.filter { $0.severity != "note" }.count
        if worst > 0 { return (worst == 1 ? "1 thing to look at" : "\(worst) things to look at", false) }
        return ("Ready to print", true)
    }

    /// The checks about printing: the ones about parameters are for an assistant building the part, and a part off the bed is set down
    /// on it when exported for printing.
    static let printCodes: Set<String> = ["FEATURE_ERROR", "INVALID_BODY", "TOO_BIG", "NEEDS_ROTATING", "OVERHANG", "SHORT_BRIDGES",
                                          "THIN_WALL", "NARROW_GAP", "CLEARANCE", "SMALL_FOOTPRINT", "BOLT_FIT",
                                          "ROUND_OVERHANG", "SIDEWAYS_HOLE", "WARPING",
                                          "MID_AIR", "LONG_BRIDGE", "SEALED_HOLLOW", "SMALL_DETAIL", "SHALLOW_DETAIL", "SMALL_HOLE"]
}

/// What a print check's answer depends on: when any of it changes, the part is checked again.
struct PrintCheckMoment: Equatable {
    let revision: Int, printer: String
    /// The bed, the gap on each side that slides, the layer height and how wide a line is: from the Settings, or from Bambu Studio.
    let volume: SIMD3<Double>, fitGap: Double, layer: Double, line: Double

    @MainActor init(_ model: DocumentModel) {
        revision = model.documentRevision
        printer = Preferences.printerID
        volume = Preferences.printerVolume
        fitGap = model.fitClearance
        layer = model.printLayerHeight
        line = model.printLineWidth
    }
}

/// The check's answer and what it is about, in Print's panel and in the check opened over the design.
struct PrintCheckResult: View {
    let model: DocumentModel
    @State private var findings: [DesignFinding]?
    // The settings the check depends on, read in `body` so that it draws again (and so checks again) when one is changed.
    @AppStorage(Preferences.printer) private var printerID = Preferences.defaultPrinterID
    @AppStorage(Preferences.fitClearance) private var fitGap = 0.0
    @AppStorage(Preferences.filamentFits) private var filamentFits = FilamentFits()
    @AppStorage(Preferences.printerCustomX) private var bedX = 0.0
    @AppStorage(Preferences.printerCustomY) private var bedY = 0.0
    @AppStorage(Preferences.printerCustomZ) private var bedZ = 0.0
    /// Counts the times the app came forward: Bambu Studio may have been set to something else meanwhile.
    @State private var returns = 0

    var body: some View {
        let _ = (printerID, fitGap, filamentFits,bedX, bedY, bedZ, returns)
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            if let findings {
                let verdict = PrintCheckPanel.verdict(of: findings, anythingToPrint: !model.printBodies.isEmpty)
                let broken = findings.contains { $0.severity == "error" }
                PanelVerdict(words: verdict.words, tone: verdict.good ? .good : model.printBodies.isEmpty ? .plain : broken ? .bad : .caution)
                ForEach(findings, id: \.rowID) { f in row(f) }
            } else {
                HStack(spacing: DS.Spacing.space3) {
                    ProgressView().controlSize(.small)
                    Text("Checking…").foregroundStyle(.secondary)
                }
            }
            if Preferences.printerIsFallback {
                PanelMessage(PrintCheckPanel.unknownPrinterLine(volume: Preferences.printerVolume))
            }
            Text((Preferences.printerIsFallback ? "" : PrintCheckPanel.printerLine(title: Preferences.printerTitle, volume: Preferences.printerVolume) + " ")
                + PrintCheckPanel.notChecked)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in returns += 1 }
        // Checked again after each change, once the part has rebuilt.
        .task(id: PrintCheckMoment(model)) {
            await model.rebuilt()
            let bolts = await model.boltFits()
            guard !Task.isCancelled else { return }
            findings = model.printFindings(bolts: bolts)
        }
    }

    private func row(_ f: DesignFinding) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space2) {
            Button { model.showFinding(f) } label: {
                PanelMessage(f.message, tone: PrintCheckPanel.tone(f.severity)) {
                    if let advice = PrintCheckPanel.advice(for: f, model) {
                        Text(advice).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Show it in the view")
            .accessibilityLabel("\(PrintCheckPanel.severityWord(f.severity)): \(f.message)")
            .accessibilityHint(PrintCheckPanel.advice(for: f, model) ?? "")
            if let remedy = PrintCheckPanel.remedy(f, model) {
                Button(remedy.title, action: remedy.action).controlSize(.small).padding(.leading, DS.Spacing.space8)
            }
        }
    }
}

private extension DesignFinding {
    /// What the row is about, as its identity in the list: the same finding keeps its row when the list is checked again.
    var rowID: String { "\(code)|\(about.joined(separator: ","))|\(message)" }
}

extension DocumentModel {
    /// The print check of the shown bodies, against the printer chosen in the Settings. `bolts`: how the bolts fit (`boltFits`).
    func printFindings(bolts: [BoltFit] = []) -> [DesignFinding] {
        let volume = Preferences.printerVolume
        // Each body is checked the way it is printed; how bodies fit together is judged where they are drawn.
        let drawn = DesignChecker.bodyData(of: self, shownOnly: true)
        let scene = printScene
        let data = scene.map { scene in
            zip(scene.ids, scene.flat).map { id, laid in
                DesignChecker.bodyData(id: id, laid.body, mesh: meshes.first { $0.id == id }?.mesh, pose: laid.pose, filament: filamentLine(of: id))
            }
        } ?? drawn
        let laidOut = scene.map { scene in
            DesignChecker.LaidOut(drawn: drawn, sizes: Dictionary(zip(scene.ids, scene.placedSizes), uniquingKeysWith: { a, _ in a }))
        }
        let errors = document.features.compactMap { f in errorText(of: f.id).map { (feature: f.name, message: $0) } }
        let names = Dictionary(bodies.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return DesignChecker.listed(DesignChecker.check(bodies: data, laidOut: laidOut, errors: errors, parameterCount: document.parameters.count, fixedSizes: [],
                                   featureCount: document.features.count, bed: [volume.x, volume.y, volume.z],
                                   minWall: DesignChecker.minWall(line: printLineWidth), line: printLineWidth,
                                   fit: fitClearance, layer: printLayerHeight, turn: printTurn,
                                   names: names, bolts: bolts.filter { !isHidden($0.body) })
            .filter { PrintCheckPanel.printCodes.contains($0.code) })
    }

    /// About how many grams of filament the shown bodies take to print (FilamentEstimate): each body in the plastic of the filament
    /// it was given (PLA when none), at the infill and walls of the print settings picked in Bambu Studio (15 % and 2 without it).
    /// Nil with no bodies.
    func filamentGrams(infill: Double? = nil, walls: Int? = nil) -> Double? {
        let process = infill == nil || walls == nil ? printProcess : nil
        let infill = infill ?? process?.infill ?? FilamentEstimate.infill
        let walls = walls ?? process?.wallLoops ?? FilamentEstimate.walls
        let shown = ownBodies.filter { !isHidden($0.id) }
        guard !shown.isEmpty else { return nil }
        return shown.reduce(0) { total, b in
            let (volume, area) = bodyVolumeAndArea(b)
            return total + Double(document.printPlan.count(of: b.id)) * FilamentEstimate.grams(volume: volume, area: area, density: FilamentEstimate.density(line: filamentLine(of: b.id)),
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
            if workspace.hidesTimeline { setWorkspace(.design) }  // steps are opened there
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
