// Not a test of behaviour: what a twist sweep in a saved part costs, split into making its shape and joining or cutting it.
// Run with: TWIST_PROBE_FILE=/path/to/part.dimensions [TWIST_PROBE_FEATURE="Twist Sweep2"] swift test --filter TwistSweepPerfProbe
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

@Suite(.serialized) struct TwistSweepPerfProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TWIST_PROBE_FILE"] != nil))
    func shapeAndCombineSeparately() throws {
        let env = ProcessInfo.processInfo.environment
        let doc = try CADDocument.decode(try #require(FileManager.default.contents(atPath: env["TWIST_PROBE_FILE"]!)))
        for (i, feature) in doc.features.enumerated() {
            guard case .twistSweep(let saved) = feature.kind, env["TWIST_PROBE_FEATURE"].map({ $0 == feature.name }) ?? true else { continue }
            var before = doc
            before.features = Array(doc.features[..<i])
            let r0 = Regenerator.regenerate(before)
            let f = saved
            var alone = f
            alone.operation = .newBody
            for round in 1...2 {
                var r = r0
                let t0 = Date()
                try Regenerator.twistSweep(alone, feature, &r)
                let shape = Date().timeIntervalSince(t0)
                r = r0
                let t1 = Date()
                try Regenerator.twistSweep(f, feature, &r)
                let whole = Date().timeIntervalSince(t1)
                let faces = r.bodies.map { "\($0.id) \($0.body.faceNames.count) faces" }.joined(separator: ", ")
                print("TWIST \(feature.name) round \(round): shape \(Int(shape * 1000)) ms, with \(f.operation) \(Int(whole * 1000)) ms (\(faces))")
            }
        }
    }

    /// What an edit of a parameter costs until the part is on screen, as the app rebuilds it: the progressive rebuild first (slow
    /// features left out, at the app's 0.4 s), then the full one. TWIST_PROBE_EDIT="name=expression".
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TWIST_PROBE_EDIT"] != nil && ProcessInfo.processInfo.environment["TWIST_PROBE_FILE"] != nil))
    func anEditAsTheAppRebuildsIt() throws {
        let env = ProcessInfo.processInfo.environment
        var doc = try CADDocument.decode(try #require(FileManager.default.contents(atPath: env["TWIST_PROBE_FILE"]!)))
        let edit = env["TWIST_PROBE_EDIT"]!.split(separator: "=", maxSplits: 1).map(String.init)
        let i = try #require(doc.parameters.firstIndex { $0.name == edit[0] })
        let cache = RegenCache()
        _ = Regenerator.regenerate(doc, cache: cache)
        for (round, value) in [edit[1], doc.parameters[i].expression].enumerated() {
            doc.parameters[i].expression = value
            let t0 = Date()
            // TWIST_PROBE_OLD=1: as before slow features waited (only threads did).
            let draft = Regenerator.regenerate(doc, cache: cache, progressiveThreads: 0.4,
                                               slowFeatureSeconds: env["TWIST_PROBE_OLD"] != nil ? .infinity : 0.3)
            let shown = Date().timeIntervalSince(t0)
            let full = Regenerator.regenerate(doc, cache: cache)
            let done = Date().timeIntervalSince(t0)
            print("EDIT round \(round + 1) \(edit[0]) = \(value): on screen after \(Int(shown * 1000)) ms (\(draft.threadsLeftOut) left out), "
                  + "complete after \(Int(done * 1000)) ms, errors \(full.errors.count)")
        }
    }
}
