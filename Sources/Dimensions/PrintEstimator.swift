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
        /// Another filament is needed for another colour.
        var isMixed: Bool { slots.count > 1 }
    }

    private(set) var status = Status.idle
    /// Goes up when Bambu Studio may have other presets picked.
    private(set) var asked = 0

    /// Slices the 3MF file and reads the answer. Tests put a fake one here.
    typealias Slicer = @Sendable (_ file: URL, _ presets: BambuStudioSlicer.Presets?) async throws -> PrintEstimate
    @ObservationIgnored var slicer: Slicer = PrintEstimator.bambuStudio
    @ObservationIgnored var presets: @Sendable () -> BambuStudioSlicer.Presets? = { BambuStudioSlicer.selectedPresets() }
    @ObservationIgnored var pause = Duration.milliseconds(900)
    @ObservationIgnored private var answered: Question?

    struct Unreadable: Error, LocalizedError {
        var errorDescription: String? { "Bambu Studio said nothing about the time." }
    }

    nonisolated static let bambuStudio: Slicer = { file, presets in
        // The part's own settings are in the file already.
        let out = try await BambuStudioSlicer.slice(stl: file, presets: presets)
        defer { try? FileManager.default.removeItem(at: out.folder) }
        guard let estimate = PrintEstimate(slicedIn: out.folder) else { throw Unreadable() }
        return estimate
    }

    func presetsMayHaveChanged() { asked += 1 }

    /// The process and filament it goes by: "0.20mm Standard and Bambu PLA Basic".
    var settingsWords: String? {
        guard let p = answered?.presets else { return nil }
        func short(_ s: String) -> String { s.components(separatedBy: " @").first ?? s }
        return ([short(p.process)] + p.filaments.prefix(1).map(short)).joined(separator: " and ")
    }

    /// Works it out once nothing has changed for a moment. Cancelling the task stops Bambu Studio.
    func run(_ scene: PrintScene, choices: PrintChoices, spots: [[SolidSpot]], colors: Colors = Colors()) async {
        var picked = presets()
        if choices.vase == true { picked?.choices = choices }  // the one setting Bambu Studio has for a whole plate only
        if colors.isMixed, let first = picked?.filaments.first {
            picked?.filaments = Array(repeating: first, count: colors.slots.count)
            picked?.colors = colors.slots.map { $0?.hex ?? "#808080" }
        }
        let question = Question(scene: scene.key, choices: choices, colors: colors, presets: picked)
        if question == answered { return }
        answered = nil
        status = .working
        do {
            try await Task.sleep(for: pause)
            let estimate = try await Self.slice(scene.plates.bodies.map(\.body), ids: scene.placedIDs, choices: choices, spots: spots, colors: colors,
                                                presets: question.presets, slicer: slicer)
            try Task.checkCancellation()
            answered = question
            status = .ready(estimate)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            answered = question
            status = .failed((error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }

    @concurrent private static func slice(_ bodies: [KBody], ids: [FeatureID], choices: PrintChoices, spots: [[SolidSpot]], colors: Colors,
                                          presets: BambuStudioSlicer.Presets?, slicer: Slicer) async throws -> PrintEstimate {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dimensions-estimate-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: file) }
        // One colour is left out: Bambu Studio's command line then takes the filament picked in it.
        try ThreeMF.write(bodies.enumerated().map { n, body in
            (name: "Body \(n + 1)", body: body, color: colors.isMixed ? colors.bodies[n] : nil, faceColors: colors.isMixed ? colors.faces[n] : [:])
        }, to: file, deflection: 0.05, choices: choices, spots: spots, ids: ids)
        try Task.checkCancellation()
        return try await slicer(file, presets)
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
        EstimateQuestion(scene: printScene?.key, choices: document.printChoices, colors: estimateColors, asked: printEstimator.asked)
    }

    private var estimateColors: PrintEstimator.Colors {
        guard let scene = printScene else { return .init() }
        return .init(bodies: scene.placedIDs.map(printColor), faces: scene.placedIDs.map(faceColors), slots: printSlots)
    }

    func estimatePrint() async {
        guard let scene = printScene else { return }
        await printEstimator.run(scene, choices: document.printChoices, spots: solidSpots(of: scene.placedIDs, poses: scene.plates.bodies.map(\.pose)),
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
