// How long the print takes and what its supports weigh, from the user's own Bambu Studio: the shown bodies, as they lie on the bed and with
// the part's own settings, are sliced once in the background while Print's column is open. Until it is done, or without Bambu Studio, the
// app's own estimate of the filament stands in.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import Foundation
import Observation
import simd

@MainActor @Observable final class PrintEstimator {
    enum Status: Equatable {
        case idle, working
        case ready(PrintEstimate)
        case failed(String)
    }

    /// What an answer is about: another one of these and it has to be worked out again.
    struct Question: Equatable {
        var scene: PrintScene.Key
        var choices: PrintChoices
        var colors: Colors
        var presets: BambuStudioSlicer.Presets?
    }

    /// The colours it is printed in: for each one on the plates its own and its faces', and what is on each filament.
    struct Colors: Equatable, Sendable {
        var bodies: [BodyColor?] = []
        var faces: [[String: BodyColor]] = []
        var slots: [BodyColor?] = []
        /// The filament line each slot's bodies were given ("PETG HF"). Nil: none, or not the same one for all of them.
        var lines: [String?] = []
        /// Another filament is needed for another colour.
        var isMixed: Bool { slots.count > 1 }
    }

    private(set) var status = Status.idle
    /// The supports of the answer in `status`, where the bodies stand on the plates.
    private(set) var supports: SupportMesh?
    /// The filament lines given to bodies that Bambu Studio has no preset of for the printer: sliced as the picked filament.
    private(set) var unknownLines: [String] = []
    /// Goes up when Bambu Studio may have other presets picked.
    private(set) var asked = 0

    /// Slices the 3MF file and reads the answer. Tests put a fake one here.
    typealias Slicer = @Sendable (_ file: URL, _ presets: BambuStudioSlicer.Presets?) async throws -> PrintEstimate
    @ObservationIgnored var slicer: Slicer = PrintEstimator.bambuStudio
    @ObservationIgnored var presets: @Sendable () -> BambuStudioSlicer.Presets? = { BambuStudioSlicer.selectedPresets() }
    @ObservationIgnored var pause = Duration.milliseconds(900)
    @ObservationIgnored var filamentPreset: @Sendable (_ line: String, _ presets: BambuStudioSlicer.Presets) -> String? = { BambuStudioSlicer.filamentPreset(line: $0, in: $1) }
    @ObservationIgnored private var answered: Question?
    /// Counts the runs, so that one that is stopped doesn't touch what a later one says.
    @ObservationIgnored private var runs = 0

    struct Unreadable: Error, LocalizedError {
        var errorDescription: String? { "Bambu Studio said nothing about the time." }
    }

    struct LeftOut: Error, LocalizedError {
        var count: Int
        var errorDescription: String? { count == 1 ? "one part does not fit on the bed, so it was left out." : "\(count) parts do not fit on the bed, so they were left out." }
    }

    nonisolated static let bambuStudio: Slicer = { file, presets in
        // The part's own settings are in the file already.
        let out = try await BambuStudioSlicer.slice(stl: file, presets: presets)
        defer { try? FileManager.default.removeItem(at: out.folder) }
        guard let estimate = PrintEstimate(slicedIn: out.folder) else { throw Unreadable() }
        return estimate
    }

    func presetsMayHaveChanged() { asked += 1 }

    /// Whether the answer is about these bodies as they lie, with these settings and colours.
    func answers(scene: PrintScene.Key, choices: PrintChoices, colors: @autoclosure () -> Colors) -> Bool {
        guard let answered, answered.scene == scene, answered.choices == choices else { return false }
        return answered.colors == colors()
    }

    private static func short(_ preset: String) -> String { preset.components(separatedBy: " @").first ?? preset }

    /// The printer, process and filaments it goes by: "Bambu Lab P2S 0.4 nozzle, 0.20mm Standard and Bambu PLA Basic".
    var settingsWords: String? {
        guard let p = answered?.presets else { return nil }
        return [p.machine, Self.short(p.process)].joined(separator: ", ") + (slicedFilament.map { " and \($0)" } ?? "")
    }

    /// The filament it was sliced in, or several of them.
    var slicedFilament: String? {
        var names: [String] = []
        for f in (answered?.presets?.filaments ?? []).prefix(max(1, answered?.colors.slots.count ?? 1)).map(Self.short) where !names.contains(f) { names.append(f) }
        return names.isEmpty ? nil : names.joined(separator: " and ")
    }

    /// The printer it was sliced for, as Bambu Studio names it.
    var slicedPrinter: String? { answered?.presets?.machine }

    /// Works it out once nothing has changed for a moment. Cancelling the task stops Bambu Studio.
    func run(_ scene: PrintScene, choices: PrintChoices, spots: [[SolidSpot]], colors: Colors = Colors()) async {
        var picked = presets()
        if choices.vase == true { picked?.choices = choices }  // the one setting Bambu Studio has for a whole plate only
        // In the filament each was given, else in the one picked in Bambu Studio.
        var unknown: [String] = []
        if let presets = picked, let first = presets.filaments.first {
            picked?.filaments = (0..<max(1, colors.slots.count)).map { slot in
                guard colors.lines.indices.contains(slot), let line = colors.lines[slot] else { return first }
                if let own = filamentPreset(line, presets) { return own }
                if !unknown.contains(line) { unknown.append(line) }
                return first
            }
        }
        if colors.isMixed { picked?.colors = colors.slots.map { $0?.hex ?? "#808080" } }
        let question = Question(scene: scene.key, choices: choices, colors: colors, presets: picked)
        if question == answered { return }
        runs += 1
        let run = runs
        answered = nil
        supports = nil
        status = .working
        do {
            try await Task.sleep(for: pause)
            let boxes = scene.sources.indices.map { scene.box($0).map { SIMD3<Float>($0.min) } ?? .zero }
            let (estimate, mesh) = try await Self.slice(scene.plates.bodies.map(\.body), ids: scene.placedIDs, choices: choices, spots: spots, colors: colors,
                                                        presets: question.presets, boxes: boxes, slicer: slicer)
            try Task.checkCancellation()
            guard run == runs else { return }
            answered = question
            unknownLines = unknown
            supports = mesh
            status = .ready(estimate)
        } catch {
            guard run == runs else { return }
            // Stopped, because Print was left: nothing is being worked out any more.
            if Task.isCancelled || error is CancellationError { status = .idle; return }
            answered = question
            unknownLines = unknown
            status = .failed((error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }

    @concurrent private static func slice(_ bodies: [KBody], ids: [FeatureID], choices: PrintChoices, spots: [[SolidSpot]], colors: Colors,
                                          presets: BambuStudioSlicer.Presets?, boxes: [SIMD3<Float>], slicer: Slicer) async throws -> (PrintEstimate, SupportMesh?) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dimensions-estimate-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: file) }
        // One colour is left out: Bambu Studio's command line then takes the filament picked in it.
        try ThreeMF.write(bodies.enumerated().map { n, body in
            (name: "Body \(n + 1)", body: body, color: colors.isMixed ? colors.bodies[n] : nil, faceColors: colors.isMixed ? colors.faces[n] : [:])
        }, to: file, deflection: 0.05, choices: choices, spots: spots, ids: ids)
        try Task.checkCancellation()
        var estimate = try await slicer(file, presets)
        // What it left out would be missing from the time and the weight.
        let missing = estimate.leftOut(of: bodies.count).count
        guard missing == 0 else { throw LeftOut(count: missing) }
        let mesh = SupportMesh(estimate.supports, boxes: boxes)
        estimate.supports = []  // drawn from the mesh from here on: a tree's lines are tens of megabytes
        return (estimate, mesh)
    }
}

extension DocumentModel {
    /// What the estimate is about now, for the view to ask again when it changes.
    struct EstimateQuestion: Equatable {
        var scene: PrintScene.Key?
        var choices: PrintChoices
        var colors: PrintEstimator.Colors
        var asked: Int
    }

    var estimateQuestion: EstimateQuestion {
        EstimateQuestion(scene: printScene?.key, choices: printedChoices, colors: estimateColors, asked: printEstimator.asked)
    }

    private var estimateColors: PrintEstimator.Colors {
        guard let scene = printScene else { return .init() }
        let slots = printSlots
        // Which lines the bodies on each slot were given. One without a colour is on the first, as in the file.
        var lines = [Set<String?>](repeating: [], count: max(1, slots.count))
        for id in scene.ids {
            let line = filamentLine(of: id)
            let used = [printColor(of: id)] + faceColors(of: id).values.map { $0 } + document.printChoices.colorChanges(of: id).map(\.color)
            for c in used { lines[c.flatMap { slots.firstIndex(of: $0) } ?? 0].insert(line) }
        }
        return .init(bodies: scene.placedIDs.map(printColor), faces: scene.placedIDs.map(faceColors), slots: slots,
                     lines: lines.map { $0.count == 1 ? $0.first! : nil })
    }

    /// Bambu Studio's answer about the part as it is now. One about how it was before a change is none: in Print it is being worked out
    /// again, elsewhere nobody asked.
    var estimateStatus: PrintEstimator.Status {
        switch printEstimator.status {
        case .idle, .working: return printEstimator.status
        case .ready, .failed:
            // The key is cheap to make; the plates are only laid out when it is the one they were kept for.
            guard let key = printSceneKey, printEstimator.answers(scene: key, choices: printedChoices, colors: estimateColors) else {
                return workspace == .print && !printBodies.isEmpty ? .working : .idle
            }
            return printEstimator.status
        }
    }

    /// What Bambu Studio warned about, with the bodies called what they are called here: the file it gets has them as "Body 1", "Body 2"…
    var slicerWarnings: [String] {
        let ids = printScene?.placedIDs ?? []
        return (currentEstimate?.warnings ?? []).map { warning in
            warning.replacing(#/\bBody ([0-9]+)\b/#) { match in
                guard let n = Int(match.1), ids.indices.contains(n - 1) else { return String(match.0) }
                return bodyName(ids[n - 1])
            }
        }
    }

    /// A good deal of filament goes into changing colours that no single body needs: each is of one colour, and they share a plate.
    var manyColoursOnOnePlate: Bool {
        guard let e = currentEstimate, e.purgedGrams > 5, e.purgedGrams > 0.15 * e.grams, let scene = printScene else { return false }
        return Set(scene.ids.map { printColor(of: $0) }).count > 1
            && scene.ids.allSatisfy { faceColors(of: $0).isEmpty && document.printChoices.colorChanges(of: $0).isEmpty }
    }

    var currentEstimate: PrintEstimate? { if case .ready(let e) = estimateStatus { e } else { nil } }

    /// What the slicer's weight is of: the filament the bodies were given, else the one it was really sliced in.
    var weighedFilament: String {
        let lines = printBodies.map { filamentLine(of: $0.id) }
        let own = lines.contains { $0 != nil } && printEstimator.unknownLines.isEmpty
        return own ? filamentLabel : printEstimator.slicedFilament ?? filamentLabel
    }

    /// Where the slice is about something else than what is chosen here: the filament, or the printer.
    var estimateNote: String? {
        var out: [String] = []
        let unknown = printEstimator.unknownLines
        if !unknown.isEmpty, let used = printEstimator.slicedFilament {
            out.append("Bambu Studio has no \(ListFormatter.localizedString(byJoining: unknown)) for this printer, so these numbers are for \(used).")
        }
        if Preferences.printerID != Preferences.bambuStudioPrinterID, let machine = printEstimator.slicedPrinter {
            let chosen = Preferences.printerTitle, sliced = machine.replacing(#/ [0-9.]+ nozzle$/#, with: "")
            let isOneOfThem = PrinterPreset.preset(Preferences.printerID)?.includes(sliced) ?? false
            if chosen != sliced, !isOneOfThem { out.append("Sliced for the \(sliced), which is picked in Bambu Studio. Here \(chosen) is chosen.") }
        }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }

    /// The supports to draw: Bambu Studio's own, under the bodies as they lie now.
    var shownSupports: SupportMesh? {
        guard workspace == .print, showSupports, sketchSession == nil, plateDrag == nil, let mesh = printEstimator.supports, currentEstimate != nil else { return nil }
        return mesh
    }

    /// The part's own print settings as far as they can be carried out: Vase counts only for what can be printed as one.
    var printedChoices: PrintChoices {
        guard document.printChoices.vase == true, vaseProblem != nil else { return document.printChoices }
        return document.printChoices.withoutVase
    }

    /// The same for a file of these bodies: whether they make a vase is only known of what Print shows.
    func printedChoices(for ids: [FeatureID]) -> PrintChoices {
        Set(ids) == Set(printBodies.map(\.id)) ? printedChoices : document.printChoices.withoutVase
    }

    func estimatePrint() async {
        guard let scene = printScene else { return }
        await printEstimator.run(scene, choices: printedChoices, spots: solidSpots(of: scene.placedIDs, poses: scene.plates.bodies.map(\.pose)),
                                 colors: estimateColors)
    }

    /// Where the printer has to wait for a nut, in mm over the bed, lowest first.
    var nutPausesOnBed: [(height: Double, screw: String?, body: FeatureID)] {
        guard let result, let scene = printScene else { return [] }
        return Regenerator.nutPauses(in: document, result).compactMap { pause in
            guard let pose = scene.pose(of: pause.body) else { return nil }
            return (pose.point(pause.roof).z, pause.screw, pause.body)
        }.sorted { $0.height < $1.height }
    }

    /// A pocket that no longer opens upwards as the part prints now: its nut can't be put in.
    var hasTurnedNutPocket: Bool {
        guard let result, let scene = printScene else { return false }
        return Regenerator.nutPauses(in: document, result).contains { pause in
            scene.pose(of: pause.body).map { $0.turn.act(pause.up).z < 0.99 } ?? false
        }
    }
}
#endif
