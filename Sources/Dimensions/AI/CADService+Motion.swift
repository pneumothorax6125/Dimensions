// check_motion and check_track: the Test workspace's Motion checks (MotionCheck, TrackCheck) for an assistant. Read-only: they run on
// a copy, and leave the user's own motion setup and result alone.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation

struct MotionCheckResult: Encodable, Equatable {
    struct Clash: Encodable, Equatable {
        var a: FeatureID, b: FeatureID
        /// The parameter's values between which they overlap, and where it is deepest.
        var from: Double, to: Double, deepestAt: Double
        var depth: Double
        var at: [Double]
        var message: String
    }
    struct Gap: Encodable, Equatable {
        var a: FeatureID, b: FeatureID
        var distance: Double
        /// The parameter's value it is at.
        var value: Double
        var message: String
    }
    var success = true
    var documentId: String
    var revision: Int
    var clear: Bool
    /// The bodies that moved; none: the parameter moves nothing, and nothing was checked.
    var moved: [FeatureID]
    var verdict: String
    var clashes: [Clash]
    var gaps: [Gap]
    var steps: Int
    /// Said when features failed to build at some step, so a clash there may be missed.
    var notBuilt: String?
    /// Hidden bodies, which were left out.
    var hiddenNotChecked: String?
    /// Pieces that slide past each other closer than a print allows.
    var tooTight: String?
}

struct TrackCheckResult: Encodable, Equatable {
    struct Stroke: Encodable, Equatable {
        /// "press" or "release".
        var kind: String
        var number: Int
        var at: Double
        /// "end_of_travel", "end_of_groove", "locks", "released" or "jams".
        var result: String
        var point: [Double]
        var message: String
    }
    var success = true
    var documentId: String
    var revision: Int
    /// A latch: it locks at one press and lets go at another, without jamming.
    var works: Bool
    var jammed: Bool
    var locks: Bool
    var verdict: String
    var strokes: [Stroke]
    var steepestWallPassed: Double
    var warning: String?
}

extension CADService {
    func checkMotion(documentID: String?, parameter: String, from: String, to: String, steps: Int,
                     pairs: [(String, String)]) async throws -> MotionCheckResult {
        let (id, model) = try resolve(documentID)
        await model.rebuilt()
        let doc = model.document, revision = model.documentRevision
        guard doc.parameters.contains(where: { $0.name == parameter }) else {
            throw AIError(.featureNotFound, "There is no parameter named \(parameter).",
                          reason: doc.parameters.isEmpty ? "Make one that moves the part with set_parameter and use it in a create_move."
                              : "The parameters are: \(doc.parameters.map(\.name).joined(separator: ", ")).")
        }
        guard (1...MotionSetup.mostSteps).contains(steps) else { throw AIError(.invalidArguments, "steps must be from 1 to \(MotionSetup.mostSteps).") }
        for body in pairs.flatMap({ [$0.0, $0.1] }) where !model.bodies.contains(where: { $0.id == body }) {
            throw AIError(.featureNotFound, "There is no body with the id \(body).",
                          reason: "The bodies are: \(model.bodies.map(\.id).joined(separator: ", ")).")
        }
        let room = model.fitClearance
        let task = Task.detached(priority: .userInitiated) {
            try MotionCheck.run(doc, parameter: parameter, from: from, to: to, steps: steps, pairs: pairs.map { .init($0.0, $0.1) },
                                keepMeshes: false, room: room, stop: { Task.isCancelled })
        }
        let o: MotionOutcome
        do {
            o = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch let error as MotionCheck.Failure { throw AIError(.invalidArguments, MotionCheck.message(for: error)) }
        func at(_ step: Int) -> Double { Self.round(MotionCheck.shown(o.steps[step].value, o.unit)) }
        return MotionCheckResult(
            documentId: id, revision: revision, clear: MotionCheck.isClear(o), moved: o.moved.sorted(), verdict: MotionCheck.verdict(o),
            clashes: o.runs.map { run in
                let place = o.steps[run.worst].clashes.first { $0.pair == run.pair }?.at ?? .zero
                return .init(a: run.pair.a, b: run.pair.b, from: at(run.first), to: at(run.last),
                             deepestAt: at(run.worst), depth: Self.round(run.depth),
                             at: [place.x, place.y, place.z].map { Self.round($0) }, message: MotionCheck.line(run, o))
            },
            gaps: o.closest.map { c in
                .init(a: c.gap.pair.a, b: c.gap.pair.b, distance: Self.round(c.gap.distance), value: at(c.step),
                      message: MotionCheck.gapLine(c.gap, at: o.steps[c.step].value, o))
            },
            steps: steps, notBuilt: MotionCheck.problemLine(o), hiddenNotChecked: MotionCheck.skippedLine(o), tooTight: MotionCheck.tightLine(o))
    }

    func checkTrack(documentID: String?, groove: String, pinDiameter: Double, direction: String, travel: Double, cycles: Int,
                    steepestWall: Double) async throws -> TrackCheckResult {
        let (id, model) = try resolve(documentID)
        await model.rebuilt()
        let ways: [String: StressSetup.Down] = ["+x": .plusX, "-x": .minusX, "+y": .plusY, "-y": .minusY, "+z": .plusZ, "-z": .minusZ]
        guard let way = ways[direction.lowercased()] else {
            throw AIError(.invalidArguments, "direction must be +x, -x, +y, -y, +z or -z.")
        }
        guard (1...10).contains(cycles) else { throw AIError(.invalidArguments, "cycles must be from 1 to 10.") }
        guard (5...85).contains(steepestWall) else { throw AIError(.invalidArguments, "steepest_wall must be from 5 to 85 degrees.") }
        guard let result = model.result else { throw AIError(.invalidArguments, "The part has not been built yet.") }
        let place: TrackSetup.Groove
        if case .face(let ref)? = AIEntityRef(groove) {
            place = .face(ref)
        } else if result.sketches[groove] != nil {
            place = .sketch(groove)
        } else {
            throw AIError(.featureNotFound, "There is no face or sketch with the id \(groove).",
                          reason: "Use a flat face's id from get_body (\"face:body/name\") or a sketch's id from get_document.")
        }
        let revision = model.documentRevision
        let o: TrackOutcome, onlyJust: String?
        do {
            (o, onlyJust) = try await Task.detached(priority: .userInitiated) {
                let track = try DocumentModel.trackGroove(place, direction: way.vector, in: result)
                let o = try TrackCheck.run(track, pinDiameter: pinDiameter, travel: travel, cycles: cycles, stopsAt: steepestWall)
                return (o, TrackCheck.onlyJust(track, o, pinDiameter: pinDiameter, travel: travel, cycles: cycles, stopsAt: steepestWall))
            }.value
        } catch let e as DocumentModel.TrackGrooveError { throw AIError(.invalidArguments, e.message)
        } catch let e as TrackCheck.Failure { throw AIError(.invalidArguments, MotionCheck.message(for: e)) }
        return TrackCheckResult(
            documentId: id, revision: revision, works: TrackCheck.works(o), jammed: o.jammed, locks: o.locks, verdict: TrackCheck.verdict(o),
            strokes: o.strokes.map { s in
                let ended = switch s.end { case .travelEnd: "end_of_travel"; case .grooveEnd: "end_of_groove"; case .locks: "locks"; case .released: "released"; case .jam: "jams" }
                return .init(kind: s.press ? "press" : "release", number: s.number, at: Self.round(s.at), result: ended,
                             point: [s.point.x, s.point.y, s.point.z].map { Self.round($0) }, message: TrackCheck.line(s))
            },
            steepestWallPassed: Self.round(o.steepest, places: 10), 
            warning: [onlyJust, TrackCheck.riskyLine(o)].compactMap { $0 }.joined(separator: " ").nonEmpty)
    }
}
