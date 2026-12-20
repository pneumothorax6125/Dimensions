// A part that takes a while to build reports how far it has got, and stops once it is done.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@Suite @MainActor struct LoadingProgressTests {
    /// Counts the progress steps the model is given, each as it is set.
    @MainActor final class Noted {
        var steps = 0
        func watch(_ model: DocumentModel) {
            withObservationTracking { _ = model.regenProgress } onChange: { [weak self] in
                // Only a step is set while the rebuild runs; the end clears isRegenerating before it clears the progress.
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if model.isRegenerating { self.steps += 1 }
                    Task { @MainActor in self.watch(model) }
                }
            }
        }
    }

    @Test func aSlowPartReportsProgressWhileItOpensAndNoneAfter() async throws {
        let model = DocumentModel(document: .manifoldDemo())
        // Every time the progress is set, told as it happens: looking every few milliseconds missed it all when the tests
        // running alongside held the main actor, and the steps came and went between two looks.
        let noted = Noted()
        noted.watch(model)
        var seen: [RegenProgress] = []
        for _ in 0..<4000 where model.isRegenerating || model.result == nil {
            if let p = model.regenProgress, seen.last != p { seen.append(p) }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.result != nil)
        #expect(noted.steps > 0, "a build of several seconds shows its progress")
        #expect(seen.allSatisfy { $0.done < $0.total })
        #expect(seen.map(\.done) == seen.map(\.done).sorted())
        #expect(model.regenProgress == nil)
    }

    @Test func aQuickPartNeverShowsProgress() async throws {
        let model = DocumentModel(document: .demo())
        var shown = false
        for _ in 0..<1000 where model.isRegenerating || model.result == nil {
            if model.regenProgress != nil { shown = true }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(model.result != nil)
        #expect(!shown)
    }
}
