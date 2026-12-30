// A part's strength tests, as the model keeps them: several named tests (CADDocument.stressTests), one worked on at a time;
// holding and pushing picked faces; running one or all of them off the main thread; which result is out of date; which test
// leaves the least margin.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation

/// What a test's result was worked out from. When any of it is different, the result is out of date (`stressStale`).
struct StressBasis {
    /// The bodies the test took in and the filament line of each that has one, and the bodies it left out, as built then.
    var bodies: [FeatureID: ObjectIdentifier] = [:]
    var filaments: [FeatureID: String] = [:]
    var others: [FeatureID: ObjectIdentifier] = [:]
    /// The printer's build volume: the layers lie the way the part fits it.
    var bed: SIMD3<Double>
    var setup: StressSetup
    /// The walls and infill, for a run that failed (a result keeps its own).
    var fill: PrintFill?
}

extension DocumentModel {
    /// The test being worked on: the chosen one, else the first.
    var activeStressTest: StressSetup? {
        document.stressTests.first { $0.id == activeStressTestID } ?? document.stressTests.first
    }

    /// What the active test's last run found.
    var stressOutcome: StressOutcome? { activeStressTest.flatMap { test in stressOutcomes[test.id]?.judged(longTerm: test.longTerm) } }

    /// "Test N", the smallest N no test has.
    static func nextStressTestName(_ tests: [StressSetup]) -> String {
        let taken = Set(tests.map(\.name))
        return (1...).lazy.map { "Test \($0)" }.first { !taken.contains($0) }!
    }

    // MARK: tests

    /// A new, empty test on the body of the one being worked on (or the first body); it becomes the one worked on.
    func newStressTest() {
        guard let body = activeStressTest.map(\.body).flatMap({ isReference($0) ? nil : $0 }) ?? ownBodies.first?.id else {
            stressMessage = bodies.isEmpty ? "Model a body first." : "Every body here is for reference only, so there is nothing to test."
            return
        }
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
        stressFailures[id] = nil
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

    /// The Test workspace is open on its Strength side.
    var strengthOpen: Bool { workspace == .test && testMode == .strength }

    /// The walls and infill the part prints with, as set in Bambu Studio (usual values for what it can't say).
    var printFill: PrintFill {
        var fill = PrintFill(printProcess)
        fill.solidSpots = document.printChoices.solidSpots ?? []
        return fill
    }

    /// Whether any face is picked: Fixed here and Push wait for one.
    var hasPickedFaces: Bool { selection.contains { faceRef($0) != nil } }

    /// The picked faces, on any bodies (a test takes in every body its faces are on); nil, with the reason, when none.
    private func pickedFaces() -> (body: FeatureID, faces: [FaceRef])? {
        let refs = selection.compactMap { faceRef($0) }
        guard let first = refs.first else { stressMessage = "Click a face of the part first."; return nil }
        stressMessage = nil
        return (first.body, refs)
    }

    /// The picked faces, as the bar over the view offers them: nil when nothing but faces is picked, or not in Strength.
    var strengthPickedFaces: [FaceRef]? {
        guard strengthOpen, !selection.isEmpty else { return nil }
        let refs = selection.compactMap { faceRef($0) }
        return refs.count == selection.count ? refs : nil
    }

    /// Changes the active test (made, as "Test 1" and so on, when there is none).
    private func editActiveStressTest(_ action: String, body: FeatureID, _ change: @escaping (inout StressSetup) -> Void) {
        let id = activeStressTest?.id ?? UUID().uuidString
        let name = Self.nextStressTestName(document.stressTests)
        mutate(action) { doc in
            if let i = doc.stressTests.firstIndex(where: { $0.id == id }) {
                change(&doc.stressTests[i])
                noteFacing(&doc.stressTests[i])
            } else {
                var test = StressSetup(id: id, name: name, body: body)
                change(&test)
                noteFacing(&test)
                doc.stressTests.append(test)
            }
        }
        activeStressTestID = id
        stressFailures[id] = nil  // that was about the test as it was
        strengthPeek = nil  // the row or mark pointed at may be gone or changed
    }

    /// The weight about to be put on, said in another unit.
    func sayNextWeight(in unit: StressPush.Unit) {
        var push = StressPush(faces: [], amount: stressPushAmount, unit: stressPushUnit, direction: stressPushDirection)
        push.say(in: unit)
        (stressPushAmount, stressPushUnit) = (push.amount, push.unit)
    }

    /// The weight about to be put on, pointed another way.
    func aimNextWeight(_ direction: StressPush.Direction) {
        var push = StressPush(faces: [], amount: stressPushAmount, unit: stressPushUnit, direction: stressPushDirection)
        push.aim(direction)
        (stressPushUnit, stressPushDirection) = (push.unit, push.direction)
    }

    /// Changes a setting of a test.
    func changeStressTest(_ id: String, _ action: String, _ change: @escaping (inout StressSetup) -> Void) {
        mutate(action) { doc in
            if let i = doc.stressTests.firstIndex(where: { $0.id == id }) { change(&doc.stressTests[i]) }
        }
        stressFailures[id] = nil  // that was about the test as it was
        stressMessage = nil  // and so was this
    }

    /// What the active test still needs before it can run; nil when it can.
    var stressTestMissing: String? {
        guard let test = activeStressTest else { return "Needs a weight first." }
        if stressTurn(test) != nil { return "Say which way is down first." }
        if test.pushes.isEmpty && !test.ownWeight { return "Needs a weight first." }
        return stands(test) ? nil : "Needs a fixed face first."
    }

    func holdSelectedFaces() {
        guard let (body, faces) = pickedFaces() else { return }
        // A face is held or pushed, never both: a weight on a held face goes straight into the hold.
        if let test = activeStressTest, test.pushes.contains(where: { !Set($0.faces).isDisjoint(with: faces) }) {
            stressMessage = "That face has a weight on it. Fix a different face."
            return
        }
        editActiveStressTest("Fix Faces", body: body) { test in
            for f in faces where !test.held.contains(f) { test.held.append(f) }
        }
        selection = []
    }

    /// `spread` nil: through a stiff object when the faces are on several bodies (something resting across them), else evenly.
    func pushOnSelectedFaces(amount: Double, unit: StressPush.Unit, direction: StressPush.Direction,
                             spread: StressPush.Spread? = nil) {
        guard let (body, faces) = pickedFaces() else { return }
        if let test = activeStressTest, !Set(test.held).isDisjoint(with: faces) {
            stressMessage = "That face is fixed. Push on a face that is free to move."
            return
        }
        let spread = spread ?? (Set(faces.map(\.body)).count > 1 ? .stiff : .even)
        editActiveStressTest("Push on Faces", body: body) { test in
            // A face is in one weight: picking it again for another takes it out of the first.
            for i in test.pushes.indices { test.pushes[i].faces.removeAll { faces.contains($0) } }
            test.pushes.removeAll { $0.faces.isEmpty }
            var push = StressPush(faces: faces, amount: amount, unit: unit, direction: direction, spread: spread)
            push.aim(direction)
            test.pushes.append(push)
        }
        if spread == .spot, let last = activeStressTest?.pushes.indices.last { spreadStressPush(last, .spot) }  // starts at the faces' middle
        selection = []
    }

    /// Takes the faces out of the active test: no longer held, no longer pushed.
    func freeSelectedFaces() {
        guard let (_, faces) = pickedFaces(), let test = activeStressTest else { return }
        changeStressTest(test.id, "Free Faces") { t in
            t.held.removeAll { faces.contains($0) }
            for p in t.pushes.indices { t.pushes[p].faces.removeAll { faces.contains($0) } }
            t.pushes.removeAll { $0.faces.isEmpty }
        }
        selection = []
        strengthPeek = nil
    }

    /// The faces a test fixes or pushes that none of `bodies` has.
    static func goneFaces(of test: StressSetup, from bodies: [BodyResult]) -> [FaceRef] {
        let there = Dictionary(bodies.map { ($0.id, Set($0.body.faceNames)) }, uniquingKeysWith: { a, _ in a })
        return (test.held + test.pushes.flatMap(\.faces)).filter { there[$0.body]?.contains($0.face) != true }
    }

    /// What a test lost with the faces that are `gone`, in words.
    func lostLines(_ test: StressSetup, _ gone: [FaceRef]) -> [String] {
        gone.isEmpty ? [] : StressPanel.lostLines(test, gone: gone) { id in
            document.bodyNames[id] ?? bodies.first { $0.id == id }?.name ?? document.features.first { $0.id == id }?.name
        }
    }

    /// Takes faces that are gone out of the test, which can't be picked any more, and the weights that were only on them; then it is tested again.
    func takeOutGoneFaces(_ gone: [FaceRef]) {
        guard let test = activeStressTest else { return }
        let gone = Set(gone)
        changeStressTest(test.id, "Take Out What Is Gone") { t in
            t.held.removeAll(where: gone.contains)
            for p in t.pushes.indices { t.pushes[p].faces.removeAll(where: gone.contains) }
            t.pushes.removeAll { $0.faces.isEmpty }
        }
        strengthPeek = nil
        if stressTestMissing == nil { runStressTest() }
    }

    /// The test with the expressions of its weights worked out; one that can't be stays at its last number.
    func workedOut(_ test: StressSetup) -> StressSetup {
        var out = test
        for i in out.pushes.indices { out.pushes[i] = (try? out.pushes[i].workedOut(parameterValues)) ?? out.pushes[i] }
        return out
    }

    /// Sets a number of a weight as typed: a number, or an expression of the part's parameters. Says why one can't be used.
    func writeStressPush(_ index: Int, _ size: StressPush.Size, _ text: String) {
        guard let test = activeStressTest, test.pushes.indices.contains(index) else { return }
        var push = test.pushes[index]
        do { try push.write(text, to: size, with: parameterValues) } catch {
            stressMessage = "“\(text)” can't be used here: \(error)."
            return
        }
        if push != test.pushes[index] { editStressPush(index) { $0 = push } }
    }

    /// Gives a weight another way to meet its faces; one at a single place starts at their middle.
    func spreadStressPush(_ index: Int, _ spread: StressPush.Spread) {
        guard let test = activeStressTest, test.pushes.indices.contains(index) else { return }
        let middle = faceAnchor(test.pushes[index].faces)?.point
        editStressPush(index) {
            $0.spread = spread
            if spread == .spot, $0.at == nil, let m = middle { $0.at = SIMD3((m.x * 100).rounded() / 100, (m.y * 100).rounded() / 100, (m.z * 100).rounded() / 100) }
        }
    }

    /// Changes one weight of the active test (its amount, unit, direction or how it spreads).
    func editStressPush(_ index: Int, _ change: @escaping (inout StressPush) -> Void) {
        guard let test = activeStressTest, test.pushes.indices.contains(index) else { return }
        changeStressTest(test.id, "Change Weight") { if $0.pushes.indices.contains(index) { change(&$0.pushes[index]) } }
    }

    /// What the picked faces are in the active test: all held, all in one weight (its index), or a mix / nothing.
    enum PickedRole: Equatable { case free, held, pushed(Int), mixed }
    var strengthPickedRole: PickedRole {
        guard let faces = strengthPickedFaces, !faces.isEmpty, let test = activeStressTest else { return .free }
        if faces.allSatisfy(test.held.contains) { return .held }
        if let p = test.pushes.firstIndex(where: { push in faces.allSatisfy(push.faces.contains) }) { return .pushed(p) }
        let touched = faces.contains { f in test.held.contains(f) || test.pushes.contains { $0.faces.contains(f) } }
        return touched ? .mixed : .free
    }

    // MARK: results

    /// A test's result no longer matches the part: its body was rebuilt or given another filament, another body came up against
    /// it (it would be glued on and carry some of the load), or the test, the printer or the print's walls and infill changed
    /// since the run. Whether the weight stays on doesn't count: it changes how the result is judged, not the result.
    /// `exceptSides`: another side down in Print is no reason. How the load works the plastic hardly changes with it, only what the
    /// layers make of it (Print ▸ Compare Sides works that out for each side).
    func stressStale(_ id: String, exceptSides: Bool = false) -> Bool {
        guard let outcome = stressOutcomes[id], let ran = stressRanOn[id] else { return false }
        if outcome.fill != printFill || ran.bed != Preferences.printerVolume { return true }
        let picked = pickedLayersUp  // another side down in Print: the layers lie another way
        if !exceptSides, outcome.parts.contains(where: { outcome.pickedUps[$0.id] != picked[$0.id] }) { return true }
        guard var test = document.stressTests.first(where: { $0.id == id }) else { return true }
        test.longTerm = ran.setup.longTerm
        test.facing = ran.setup.facing  // a note about the part, not a part of the test
        test.name = ran.setup.name
        test = workedOut(test)  // a weight that follows a parameter changes with it
        let now = Dictionary(bodies.map { ($0.id, ObjectIdentifier($0.body)) }, uniquingKeysWith: { a, _ in a })
        if test != ran.setup || ran.bodies.contains(where: { now[$0.key] != $0.value }) { return true }
        if ran.filaments != filamentLines(of: ran.bodies.keys) { return true }
        // A body it was tested without is back.
        if outcome.missing.contains(where: { ran.bodies[$0.body] == nil && now[$0.body] != nil }) { return true }
        // Bodies that were not there, or were elsewhere, and now reach the tested ones.
        let changed = bodies.filter { ran.bodies[$0.id] == nil && ran.others[$0.id] != now[$0.id] && !isReference($0.id) && !isHidden($0.id) }
        guard !changed.isEmpty else { return false }
        let tested = bodies.filter { ran.bodies[$0.id] != nil }.compactMap(\.body.bounds)
        return changed.contains { b in
            guard let box = b.body.bounds else { return false }
            let near = SIMD3(repeating: 0.1)  // more than the gap the test glues over
            return tested.contains { all(box.min - near .<= $0.max) && all($0.min .<= box.max + near) }
        }
    }

    /// Why a test's last run gave no result, while the test and the part are still what it ran on. Undo and a change in the
    /// design say nothing to the test, so it is compared here.
    func stressFailure(_ id: String) -> String? {
        guard let why = stressFailures[id] else { return nil }
        guard let ran = stressFailedOn[id] else { return why }
        guard var test = document.stressTests.first(where: { $0.id == id }) else { return nil }
        test.longTerm = ran.setup.longTerm
        test.facing = ran.setup.facing
        test.name = ran.setup.name
        test = workedOut(test)
        let named = Set(ran.setup.bodies)
        let taken = testable(naming: named)
        let now = Dictionary(taken.map { ($0.id, ObjectIdentifier($0.body)) }, uniquingKeysWith: { a, _ in a })
        let same = test == ran.setup && now == ran.bodies && filamentLines(of: now.keys) == ran.filaments
            && ran.fill == printFill && ran.bed == Preferences.printerVolume
        return same ? why : nil
    }

    /// What the panel says besides the active test's failure, which it gives by itself; nothing about a failure that is over.
    var stressNote: String? {
        guard let message = stressMessage, message != StressPanel.turnedLine else { return nil }
        if let id = activeStressTest?.id, message == stressFailures[id] { return nil }
        // With several tests run at once the message starts with the test's name.
        if stressFailures.contains(where: { message.hasSuffix($0.value) && stressFailure($0.key) == nil }) { return nil }
        return message
    }

    /// The filament lines given to `ids`, those that have one.
    private func filamentLines(of ids: some Sequence<FeatureID>) -> [FeatureID: String] {
        var lines: [FeatureID: String] = [:]
        for id in ids { lines[id] = filamentLine(of: id) }
        return lines
    }

    /// The active test's result is out of date.
    var stressStale: Bool { activeStressTest.map { stressStale($0.id) } ?? false }

    /// The test that leaves the least margin (across the layers too, and cut for creep where the weight stays on), among
    /// those whose results are up to date; nil with fewer than two to compare.
    var weakestStressTest: String? {
        let fresh = document.stressTests.compactMap { t in
            stressOutcomes[t.id].flatMap { o in
                let tape = t.tape ? StressPanel.tapeMargin(o, longTerm: t.longTerm) ?? .infinity : .infinity
                return stressStale(t.id) || stressFailure(t.id) != nil ? nil : (t.id, min(tape, o.safeMargin(longTerm: t.longTerm)))
            }
        }
        guard fresh.count >= 2 else { return nil }
        return fresh.min { $0.1 < $1.1 }?.0
    }

    // MARK: running

    /// Runs the active test off the main thread; the panel shows its progress and can stop it.
    func runStressTest() {
        // Said at once, before any meshing: what is missing, and how to add it.
        guard let test = activeStressTest else { stressMessage = StressPanel.nextStep(nil); return }
        guard !test.pushes.isEmpty || test.ownWeight else {
            stressMessage = test.held.isEmpty ? StressPanel.nextStep(nil) : StressPanel.message(for: StressError.noLoad)
            return
        }
        guard stressTurn(test) == nil else { stressMessage = StressPanel.turnedLine; return }
        guard stands(test) else { stressMessage = StressPanel.message(for: StressError.notHeld); return }
        runStressTests([test])
    }

    /// Runs every test, one after another, in one task.
    func runAllStressTests() {
        let ready = document.stressTests.filter { stressTurn($0) == nil }
        guard !ready.isEmpty else { stressMessage = StressPanel.turnedLine; return }
        runStressTests(ready)
    }

    /// Runs `tests` in order; each result is kept as it comes. One that fails says why (with its name when there are several).
    func runStressTests(_ tests: [StressSetup]) {
        struct Job: @unchecked Sendable {
            /// The test as set up, and as it runs (standing on the desk when nothing is fixed).
            let test: StressSetup; let run: StressSetup
            let document: CADDocument; let bodies: [(body: BodyResult, filament: String?)]
            /// Hidden bodies, which stay out: each one's box, to say so when it lies against the tested ones.
            let hidden: [(name: String, min: SIMD3<Double>, max: SIMD3<Double>)]
            /// The same for balls that are only a reference and not called steel.
            let plainBalls: [(name: String, min: SIMD3<Double>, max: SIMD3<Double>)]
        }
        let fill = printFill, fillKnown = printProcess != nil, layersUp = pickedLayersUp
        let bed = Preferences.printerVolume
        let jobs = tests.map { test in
            let test = workedOut(test)
            let run = asRun(test), named = Set(run.bodies)
            // A reference body (the pencil in its stand) is not part of the print: it carries nothing unless the test names it, or it is a
            // bolt or a bearing. A hidden one is left out too.
            return Job(test: test, run: run, document: document,
                       bodies: testable(naming: named).map { (body: $0, filament: filamentLine(of: $0.id)) },
                       hidden: bodies.filter { isHidden($0.id) && !named.contains($0.id) && !isReference($0.id) }
                           .compactMap { b in b.body.bounds.map { (b.name, $0.min, $0.max) } },
                       plainBalls: bodies.filter { b in
                           isReference(b.id) && !isHidden(b.id) && !named.contains(b.id) && !document.isHardware(b.id, named: b.name)
                               && LooseBall(b.body, faces: b.body.faceNames) != nil
                       }.compactMap { b in b.body.bounds.map { (b.name, $0.min, $0.max) } })
        }.filter { !$0.run.bodies.isEmpty || !$0.bodies.isEmpty }
        guard !jobs.isEmpty else { stressMessage = StressPanel.message(for: StressError.notHeld); return }
        stressTask?.cancel()
        stressGeneration += 1
        let generation = stressGeneration
        stressRunning = true
        stressProgress = 0
        stressStartedAt = Date()
        stressMessage = nil
        stressRunningIDs = Set(jobs.map(\.test.id))
        for id in stressRunningIDs { stressFailures[id] = nil; stressFailedOn[id] = nil }
        watchStressFacing()
        let count = Double(jobs.count), several = jobs.count > 1
        stressTask = Task.detached(priority: .userInitiated) { [weak self] in
            for (k, job) in jobs.enumerated() {
                if Task.isCancelled { break }
                do {
                    // Stop (or a new run) cancels this task; the ticket passes that on to Netgen, which otherwise meshes on.
                    let ticket = MeshTicket()
                    // On a thread of its own: meshing (and waiting for Netgen's turn) blocks for seconds, and must not take
                    // one of the few shared task threads everything else runs on. The ticket stops it.
                    var outcome = try await withTaskCancellationHandler {
                        try await withCheckedThrowingContinuation { (done: CheckedContinuation<StressOutcome, Error>) in
                            let work = Thread {
                                done.resume(with: Result {
                                    try StressRun.run(job.run, document: job.document, bodies: job.bodies, layersUp: layersUp, fill: fill,
                                                      onDesk: job.test.held.isEmpty, check: true, ticket: ticket) { p in
                                        Task { @MainActor in
                                            guard let self, self.stressGeneration == generation else { return }
                                            self.stressProgress = (Double(k) + p) / count
                                        }
                                    }
                                })
                            }
                            work.stackSize = 8 << 20  // Netgen recurses deep
                            work.start()
                        }
                    } onCancel: {
                        ticket.cancel()
                    }
                    try Task.checkCancellation()
                    outcome.onDesk = job.test.held.isEmpty
                    outcome.fillKnown = fillKnown
                    let boxes = job.bodies.filter { b in outcome.parts.contains { $0.id == b.body.id } }.compactMap(\.body.body.bounds)
                    func against(_ those: [(name: String, min: SIMD3<Double>, max: SIMD3<Double>)]) -> [String] {
                        those.filter { h in
                            boxes.contains { all(h.min - StressJointFinder.play .<= $0.max) && all($0.min .<= h.max + StressJointFinder.play) }
                        }.map(\.name)
                    }
                    outcome.leftOut = against(job.hidden)
                    outcome.plainBalls = against(job.plainBalls)
                    await MainActor.run { [outcome] in
                        guard let self, self.stressGeneration == generation, self.stressRunningIDs.contains(job.test.id) else { return }
                        self.stressRun += 1
                        self.stressOutcomes[job.test.id] = outcome
                        let used = Set(outcome.parts.map(\.id))
                        var basis = StressBasis(bed: bed, setup: job.test)
                        for (body, filament) in job.bodies {
                            if used.contains(body.id) {
                                basis.bodies[body.id] = ObjectIdentifier(body.body)
                                basis.filaments[body.id] = filament
                            } else {
                                basis.others[body.id] = ObjectIdentifier(body.body)
                            }
                        }
                        self.stressRanOn[job.test.id] = basis
                        self.stressRunNumbers[job.test.id] = self.stressRun
                        self.showStressBend = true  // a fresh result is shown bent, even if the last one was turned flat
                    }
                } catch is CancellationError {
                    break
                } catch {
                    await MainActor.run {
                        guard let self, self.stressGeneration == generation else { return }
                        // What is gone is most likely why.
                        let gone = Self.goneFaces(of: job.test, from: job.bodies.map(\.body))
                        let why = (self.lostLines(job.test, gone) + [StressPanel.message(for: error)]).joined(separator: " ")
                        self.stressMessage = several ? "\(job.test.name): \(why)" : why
                        self.stressFailures[job.test.id] = why
                        var basis = StressBasis(bed: bed, setup: job.test, fill: fill)
                        for (body, filament) in job.bodies {
                            basis.bodies[body.id] = ObjectIdentifier(body.body)
                            basis.filaments[body.id] = filament
                        }
                        self.stressFailedOn[job.test.id] = basis
                        self.stressOutcomes[job.test.id] = nil  // the last answer was to another question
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
