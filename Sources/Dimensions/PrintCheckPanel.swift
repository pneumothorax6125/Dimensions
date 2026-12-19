// Check for Printing (View menu): the design check an assistant runs (DesignChecker), shown in a panel. It measures the shown bodies
// against the printer chosen in the Settings and lists what is likely to go wrong when printed: parts too big for the bed, overhangs
// that need support, walls too thin for the nozzle, gaps that fuse shut, fits that are too tight. Clicking a finding selects the
// faces or bodies it is about. It checks again after every change while it is open. Mac only, like the checker.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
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
            Text("Against \(Preferences.printerTitle), \(Self.sizeText(Preferences.printerVolume)). Choose the printer in Settings ▸ Printing.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let findings {
                if findings.isEmpty {
                    Label("Nothing found: it should print as it is.", systemImage: "checkmark.circle.fill")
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
                    Text("About \(Self.gramsText(grams)) of PLA" + (Self.costText(grams).map { ", \($0)" } ?? ""))
                        .font(.callout)
                    Text("With 15 % infill. A slicer's number can differ by a fifth.")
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

    static func sizeText(_ v: SIMD3<Double>) -> String {
        [v.x, v.y, v.z].map { String(format: "%g", $0) }.joined(separator: " × ") + " mm"
    }

    /// What to do about each kind of finding, in the app's words (the checker's own advice names an assistant's tools).
    static let advice: [String: String] = [
        "FEATURE_ERROR": "Fix or remove that feature first.",
        "INVALID_BODY": "Look for features that only touch: make them overlap a little.",
        "TOO_BIG": "Split it into pieces that fit (Split to Print), or make it smaller.",
        "NEEDS_ROTATING": "Exporting for printing turns it to fit.",
        "OVERHANG": "Turn the part so a big flat face is down, put a 45° chamfer under it, or print with supports.",
        "PRINT_ORIENTATION": "Exporting for printing turns it over for you.",
        "THIN_WALL": "Make it thicker, or leave it if it is only decoration.",
        "NARROW_GAP": "Open it to 0.2 mm or more, or close it if it is not meant to be a gap.",
        "CLEARANCE": "About 0.2 mm on each side slides; 0.1 mm or less fuses.",
    ]

    /// The checks about printing: the ones about parameters are for an assistant building the part, and a part off the bed is set down
    /// on it when exported for printing.
    static let printCodes: Set<String> = ["FEATURE_ERROR", "INVALID_BODY", "TOO_BIG", "NEEDS_ROTATING", "OVERHANG", "SHORT_BRIDGES",
                                          "PRINT_ORIENTATION", "THIN_WALL", "NARROW_GAP", "CLEARANCE"]
}

private extension DesignFinding {
    /// What the row is about, as its identity in the list: the same finding keeps its row when the list is checked again.
    var rowID: String { "\(code)|\(about.joined(separator: ","))|\(message)" }
}

extension DocumentModel {
    /// The print check of the shown bodies, against the printer chosen in the Settings.
    func printFindings() -> [DesignFinding] {
        let volume = Preferences.printerVolume
        let data = DesignChecker.bodyData(of: self, shownOnly: true)
        let errors = document.features.compactMap { f in result?.errors[f.id].map { (feature: f.name, message: $0) } }
        let names = Dictionary(bodies.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return DesignChecker.check(bodies: data, errors: errors, parameterCount: document.parameters.count, fixedSizes: [],
                                   featureCount: document.features.count, bed: [volume.x, volume.y, volume.z], minWall: 1.2, names: names)
            .filter { PrintCheckPanel.printCodes.contains($0.code) }
    }

    /// About how many grams of PLA the shown bodies take to print (FilamentEstimate); nil with no bodies.
    func filamentGrams() -> Double? {
        let shown = bodies.filter { !isHidden($0.id) }
        guard !shown.isEmpty else { return nil }
        return shown.reduce(0) { total, b in
            total + FilamentEstimate.grams(volume: b.body.volume, area: (try? b.body.measure(.body))?.size ?? 0)
        }
    }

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
        let picks = picks(for: finding)
        guard !picks.isEmpty else { return }
        selectedFeature = nil
        selection = picks
    }
}
