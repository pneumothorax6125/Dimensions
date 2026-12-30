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

    /// Slices the 3MF file, which holds one plate, and reads the answer. `placed`: where each body stands in it. Tests put a fake one here.
    typealias Slicer = @Sendable (_ file: URL, _ presets: BambuStudioSlicer.Presets?, _ placed: [SlicedObject]) async throws -> PrintEstimate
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

    /// Why the plates can't be printed as they are laid out. The bodies are called as in the file ("Body 1"): see `named`.
    enum BadLayout: Error, LocalizedError {
        case leftOut([String])
        /// `room`: the printer's own bed in words, where it isn't the one the plates are drawn for.
        case overTheEdge(String, plate: Int, room: String?)
        case tooTall(String, room: Double)
        case noRoomForTower(plate: Int)

        var errorDescription: String? {
            switch self {
            case .leftOut(let names): "\(names.joined(separator: ", ")) \(names.count == 1 ? "does" : "do") not fit on the bed, so \(names.count == 1 ? "it was" : "they were") left out."
            case .overTheEdge(let name, let plate, let room):
                "\(name) reaches over the edge of plate \(plate)\(room.map { ", which is \($0) mm in Bambu Studio" } ?? ""). Move it, or turn it on the bed."
            case .tooTall(let name, let room): "\(name) is taller than the \(PrintEstimator.mm(room)) mm the printer in Bambu Studio can print."
            case .noRoomForTower(let plate): "there is no room left on plate \(plate) for the tower that changing colours needs. Move a part to another plate."
            }
        }
    }

    private nonisolated static func mm(_ v: Double) -> String { String(format: "%g", (v * 10).rounded() / 10) }

    nonisolated static let bambuStudio: Slicer = { file, presets, placed in
        // The part's own settings are in the file already. It is sliced as it is laid out here, not as Bambu Studio would pack it.
        let out = try await BambuStudioSlicer.slice(stl: file, presets: presets, keepsLayout: true)
        defer { try? FileManager.default.removeItem(at: out.folder) }
        guard let estimate = PrintEstimate(slicedIn: out.folder, placed: placed) else { throw Unreadable() }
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
            let (estimate, mesh) = try await Self.slice(scene.plates, bed: scene.key.bed, ids: scene.placedIDs, choices: choices, spots: spots, colors: colors,
                                                        presets: question.presets, slicer: slicer)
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

    /// Slices the plates one by one, each as it is laid out here: Bambu Studio's command line knows only one plate in another program's file.
    @concurrent private static func slice(_ scene: PrintLayout.Plates, bed: SIMD3<Double>, ids: [FeatureID], choices: PrintChoices, spots: [[SolidSpot]], colors: Colors,
                                          presets: BambuStudioSlicer.Presets?, slicer: Slicer) async throws -> (PrintEstimate, SupportMesh?) {
        // On the middle of the bed of the printer it is sliced for, should that be another one than is drawn.
        let room = presets.flatMap { BambuStudioSlicer.room(of: $0) } ?? (lo: .zero, hi: SIMD2(bed.x, bed.y), height: bed.z)
        let other = simd_distance(room.hi - room.lo, SIMD2(bed.x, bed.y)) > 0.1 ? "\(mm(room.hi.x - room.lo.x)) × \(mm(room.hi.y - room.lo.y))" : nil
        var choices = choices
        if colors.isMixed {  // every colour on the filament it has over all the plates, also on a plate without the others
            choices.colorSlots = Dictionary(colors.slots.enumerated().compactMap { n, c in c.map { ($0.hex, n + 1) } }, uniquingKeysWith: { a, _ in a })
        }
        var jobs: [(plate: Int, members: [Int], shift: SIMD3<Double>, placed: [SlicedObject], tower: SIMD2<Double>?)] = []
        for plate in Set(scene.plate).sorted() {
            let members = scene.plate.indices.filter { scene.plate[$0] == plate }
            let shift = (room.lo + room.hi - SIMD2(bed.x, bed.y)) / 2 - PrintLayout.corner(ofPlate: plate, bed: bed)
            var placed: [SlicedObject] = [], taken: [(lo: SIMD2<Double>, hi: SIMD2<Double>)] = []
            for i in members {
                guard let box = scene.bodies[i].box else { continue }
                let lo = SIMD2(box.min.x, box.min.y) + shift, hi = SIMD2(box.max.x, box.max.y) + shift, name = "Body \(i + 1)"
                guard lo.x > room.lo.x - 0.01, lo.y > room.lo.y - 0.01, hi.x < room.hi.x + 0.01, hi.y < room.hi.y + 0.01 else {
                    throw BadLayout.overTheEdge(name, plate: plate + 1, room: other)
                }
                guard box.max.z - box.min.z < room.height + 0.01 else { throw BadLayout.tooTall(name, room: room.height) }
                taken.append((lo, hi))
                // One that lies in another body is a part of that one in the file.
                if let host = choices.inlays?[ids[i]], host != ids[i], members.contains(where: { ids[$0] == host }) { continue }
                placed.append(SlicedObject(name: name, corner: SIMD3(Float(lo.x), Float(lo.y), 0), size: SIMD2<Float>(hi - lo)))
            }
            var tower: SIMD2<Double>?
            if colors.isMixed, filaments(of: members, ids, choices, colors).count > 1 {
                guard let spot = towerSpot(beside: taken, lo: room.lo, hi: room.hi) else { throw BadLayout.noRoomForTower(plate: plate + 1) }
                tower = spot
            }
            jobs.append((plate, members, SIMD3(shift.x, shift.y, 0), placed, tower))
        }

        var estimates: [PrintEstimate] = [], corners = [SIMD3<Float>](repeating: .zero, count: ids.count)
        for job in jobs {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("dimensions-estimate-\(UUID().uuidString).3mf")
            defer { try? FileManager.default.removeItem(at: file) }
            let moves = simd_length(job.shift) > 1e-9
            // One colour is left out: Bambu Studio's command line then takes the filament picked in it.
            try ThreeMF.write(job.members.map { n in
                let body = scene.bodies[n].body
                return (name: "Body \(n + 1)", body: moves ? try body.translated(job.shift) : body, color: colors.isMixed ? colors.bodies[n] : nil, faceColors: colors.isMixed ? colors.faces[n] : [:])
            }, to: file, deflection: 0.05, choices: choices, spots: job.members.map { n in
                n < spots.count ? spots[n].map { SolidSpot(body: $0.body, at: $0.at + job.shift, radius: $0.radius, walls: $0.walls) } : []
            }, ids: job.members.map { ids[$0] })
            try Task.checkCancellation()
            var own = presets
            own?.tower = job.tower
            let estimate = try await slicer(file, own, job.placed)
            // What it left out would be missing from the time and the weight.
            let missing = estimate.objects.isEmpty ? [] : job.placed.map(\.name).filter { !estimate.objects.contains($0) }
            guard missing.isEmpty else { throw BadLayout.leftOut(missing) }
            for i in job.members { corners[i] = SIMD3<Float>(scene.bodies[i].box?.min ?? .zero) }
            estimates.append(estimate)
        }
        var estimate = PrintEstimate(plates: estimates)
        let mesh = SupportMesh(estimate.supports, boxes: corners)
        estimate.supports = []  // drawn from the mesh from here on: a tree's lines are tens of megabytes
        return (estimate, mesh)
    }

    /// The filaments these bodies are printed with, by their place in `colors.slots`. What has no colour is on the first.
    private nonisolated static func filaments(of members: [Int], _ ids: [FeatureID], _ choices: PrintChoices, _ colors: Colors) -> Set<Int> {
        Set(members.flatMap { i in
            [colors.bodies[i]] + colors.faces[i].values.map { $0 } + choices.colorChanges(of: ids[i]).map { $0.color }
        }.map { c in c.flatMap { colors.slots.firstIndex(of: $0) } ?? 0 })
    }

    /// Where the tower for changing colours has the most room round it: its front left corner. How deep it gets depends on how much is
    /// changed; it is taken as square. Nil when it fits nowhere.
    nonisolated static func towerSpot(beside taken: [(lo: SIMD2<Double>, hi: SIMD2<Double>)], lo: SIMD2<Double>, hi: SIMD2<Double>, width: Double = 35, brim: Double = 3) -> SIMD2<Double>? {
        var best: (room: Double, at: SIMD2<Double>)?
        for x in stride(from: lo.x, through: hi.x, by: 2) {
            for y in stride(from: lo.y, through: hi.y, by: 2) {
                let p = SIMD2(x, y), edge = min(simd_reduce_min(p - lo), simd_reduce_min(hi - p))
                let room = taken.reduce(edge) { min($0, simd_reduce_max(simd_max($1.lo - p, p - $1.hi))) }
                if room > best?.room ?? 0 { best = (room, p) }
            }
        }
        guard let best, best.room >= width / 2 + brim else { return nil }
        return best.at - width / 2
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
            if case .failed(let why) = printEstimator.status { return .failed(named(why)) }
            return printEstimator.status
        }
    }

    /// What Bambu Studio warned about, with the bodies called what they are called here.
    var slicerWarnings: [String] { (currentEstimate?.warnings ?? []).map(named) }

    /// The bodies called what they are called here: the file Bambu Studio gets has them as "Body 1", "Body 2"…
    private func named(_ words: String) -> String {
        let ids = printScene?.placedIDs ?? []
        return words.replacing(#/\bBody ([0-9]+)\b/#) { match in
            guard let n = Int(match.1), ids.indices.contains(n - 1) else { return String(match.0) }
            return bodyName(ids[n - 1])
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

    /// The same for a file of these bodies: whether they make a vase is only known of what Print shows. With all of them each colour is
    /// on the filament Print says; a file of some of them numbers its own.
    func printedChoices(for ids: [FeatureID]) -> PrintChoices {
        guard Set(ids) == Set(printBodies.map(\.id)) else { return document.printChoices.withoutVase }
        var choices = printedChoices
        let slots = printSlots
        if slots.count > 1 {
            choices.colorSlots = Dictionary(slots.enumerated().compactMap { n, c in c.map { ($0.hex, n + 1) } }, uniquingKeysWith: { a, _ in a })
        }
        return choices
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
