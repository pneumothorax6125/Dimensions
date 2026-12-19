// A part's strength tests, as the model keeps them: several named tests (CADDocument.stressTests), one worked on at a time;
// holding and pushing picked faces; running one or all of them off the main thread; which result is out of date; which test
// leaves the least margin.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation

extension DocumentModel {
    /// The test being worked on: the chosen one, else the first.
    var activeStressTest: StressSetup? {
        document.stressTests.first { $0.id == activeStressTestID } ?? document.stressTests.first
    }

    /// What the active test's last run found.
    var stressOutcome: StressOutcome? { activeStressTest.flatMap { stressOutcomes[$0.id] } }

    /// "Test N", the smallest N no test has.
    static func nextStressTestName(_ tests: [StressSetup]) -> String {
        let taken = Set(tests.map(\.name))
        return (1...).lazy.map { "Test \($0)" }.first { !taken.contains($0) }!
    }

    // MARK: tests

    /// A new, empty test on the body of the one being worked on (or the first body); it becomes the one worked on.
    func newStressTest() {
        guard let body = activeStressTest?.body ?? bodies.first?.id else { stressMessage = "Model a body first."; return }
        let test = StressSetup(name: Self.nextStressTestName(document.stressTests), body: body)
        mutate("New Test") { $0.stressTests.append(test) }
        activeStressTestID = test.id
        stressMessage = nil
    }

    /// A copy of a test, to change one thing (a heavier weight, another direction); the copy is the one worked on.
    func duplicateStressTest(_ id: String) {
        guard let i = document.stressTests.firstIndex(where: { $0.id == id }) else { return }
        var copy = document.stressTests[i]
        copy.id = UUID().uuidString
        copy.name = "\(copy.name) copy"
        mutate("Duplicate Test") { $0.stressTests.insert(copy, at: i + 1) }
        activeStressTestID = copy.id
    }

    func renameStressTest(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = document.stressTests.firstIndex(where: { $0.id == id }) else { return }
        mutate("Rename Test") { $0.stressTests[i].name = name }
    }

    /// Deletes a test (undoable) and what its run found (not: undone, it shows as not run). A run working on it stops.
    func deleteStressTest(_ id: String) {
        if stressRunningIDs.contains(id) { cancelStressTest() }
        stressOutcomes[id] = nil
        stressRanOn[id] = nil
        stressRunNumbers[id] = nil
        if activeStressTestID == id { activeStressTestID = nil }
        mutate("Delete Test") { $0.stressTests.removeAll { $0.id == id } }
        stressMessage = nil
    }

    func chooseStressTest(_ id: String) {
        activeStressTestID = id
        stressMessage = nil
    }

    // MARK: holding and pushing

    /// The picked faces, if they all belong to one body the active test can take; otherwise nil, with the reason in the panel.
    private func pickedFaces() -> (body: FeatureID, faces: [FaceRef])? {
        let refs = selection.compactMap { faceRef($0) }
        guard let first = refs.first else { stressMessage = "Pick the faces first."; return nil }
        guard refs.allSatisfy({ $0.body == first.body }) else { stressMessage = "Pick faces of one body."; return nil }
        // A test is on one body: one with something set up keeps it (while that body is there).
        if let test = activeStressTest, test.body != first.body, !(test.held.isEmpty && test.pushes.isEmpty),
           let owner = bodies.first(where: { $0.id == test.body }) {
            stressMessage = "This test is on \(owner.name). Make a new test for that body."
            return nil
        }
        stressMessage = nil
        return (first.body, refs)
    }

    /// Changes the active test (made, as "Test 1" and so on, when there is none), moved to `body` if it is on another.
    private func editActiveStressTest(_ action: String, body: FeatureID, _ change: @escaping (inout StressSetup) -> Void) {
        let id = activeStressTest?.id ?? UUID().uuidString
        let name = Self.nextStressTestName(document.stressTests)
        mutate(action) { doc in
            if let i = doc.stressTests.firstIndex(where: { $0.id == id }) {
                if doc.stressTests[i].body != body { doc.stressTests[i].body = body; doc.stressTests[i].held = []; doc.stressTests[i].pushes = [] }
                change(&doc.stressTests[i])
            } else {
                var test = StressSetup(id: id, name: name, body: body)
                change(&test)
                doc.stressTests.append(test)
            }
        }
        activeStressTestID = id
    }

    func holdSelectedFaces() {
        guard let (body, faces) = pickedFaces() else { return }
        editActiveStressTest("Hold Faces", body: body) { test in
            for f in faces where !test.held.contains(f) { test.held.append(f) }
        }
    }

    func pushOnSelectedFaces(amount: Double, unit: StressPush.Unit, direction: StressPush.Direction) {
        guard let (body, faces) = pickedFaces() else { return }
        editActiveStressTest("Push on Faces", body: body) { test in
            test.pushes.append(StressPush(faces: faces, amount: amount, unit: unit, direction: direction))
        }
    }

    // MARK: results

    /// A test's result no longer matches the part: its body was rebuilt or the test changed since the run.
    func stressStale(_ id: String) -> Bool {
        guard stressOutcomes[id] != nil, let ran = stressRanOn[id] else { return false }
        guard let test = document.stressTests.first(where: { $0.id == id }),
              let body = bodies.first(where: { $0.id == ran.setup.body })?.body else { return true }
        return ObjectIdentifier(body) != ran.body || test != ran.setup
    }

    /// The active test's result is out of date.
    var stressStale: Bool { activeStressTest.map { stressStale($0.id) } ?? false }

    /// The test that leaves the least margin (across the layers too), among those whose results are up to date; nil with fewer
    /// than two to compare.
    var weakestStressTest: String? {
        let fresh = document.stressTests.compactMap { t in stressOutcomes[t.id].flatMap { stressStale(t.id) ? nil : (t.id, $0) } }
        guard fresh.count >= 2 else { return nil }
        return fresh.min { min($0.1.margin, $0.1.layerMargin) < min($1.1.margin, $1.1.layerMargin) }?.0
    }

    // MARK: running

    /// Runs the active test off the main thread; the panel shows its progress and can stop it.
    func runStressTest() {
        guard let test = activeStressTest else { stressMessage = "Hold at least one face."; return }
        runStressTests([test])
    }

    /// Runs every test, one after another, in one task.
    func runAllStressTests() { runStressTests(document.stressTests) }

    /// Runs `tests` in order; each result is kept as it comes. One that fails says why (with its name when there are several).
    func runStressTests(_ tests: [StressSetup]) {
        struct Job: @unchecked Sendable { let test: StressSetup; let body: KBody; let filament: String? }
        let jobs = tests.compactMap { t in
            bodies.first(where: { $0.id == t.body }).map { Job(test: t, body: $0.body, filament: filamentLine(of: t.body)) }
        }
        guard !jobs.isEmpty else { stressMessage = "Hold at least one face."; return }
        stressTask?.cancel()
        stressGeneration += 1
        let generation = stressGeneration
        stressRunning = true
        stressProgress = 0
        stressMessage = nil
        stressRunningIDs = Set(jobs.map(\.test.id))
        let count = Double(jobs.count), several = jobs.count > 1
        stressTask = Task.detached(priority: .userInitiated) { [weak self] in
            for (k, job) in jobs.enumerated() {
                if Task.isCancelled { break }
                do {
                    let outcome = try StressRun.run(job.test, body: job.body, filament: job.filament) { p in
                        Task { @MainActor in
                            guard let self, self.stressGeneration == generation else { return }
                            self.stressProgress = (Double(k) + p) / count
                        }
                    }
                    try Task.checkCancellation()
                    await MainActor.run {
                        guard let self, self.stressGeneration == generation, self.stressRunningIDs.contains(job.test.id) else { return }
                        self.stressRun += 1
                        self.stressOutcomes[job.test.id] = outcome
                        self.stressRanOn[job.test.id] = (ObjectIdentifier(job.body), job.test)
                        self.stressRunNumbers[job.test.id] = self.stressRun
                        if outcome.missingFaces > 0 {
                            let what = outcome.missingFaces == 1 ? "1 face is no longer on the part and was left out."
                                : "\(outcome.missingFaces) faces are no longer on the part and were left out."
                            self.stressMessage = several ? "\(job.test.name): \(what)" : what
                        }
                    }
                } catch is CancellationError {
                    break
                } catch {
                    await MainActor.run {
                        guard let self, self.stressGeneration == generation else { return }
                        let why = StressPanel.message(for: error)
                        self.stressMessage = several ? "\(job.test.name): \(why)" : why
                    }
                }
            }
            await MainActor.run {
                guard let self, self.stressGeneration == generation else { return }
                self.stressRunning = false
                self.stressRunningIDs = []
            }
        }
    }

    func cancelStressTest() {
        stressTask?.cancel()
        stressGeneration += 1
        stressRunning = false
        stressRunningIDs = []
    }
}
