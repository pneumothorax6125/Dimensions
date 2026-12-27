// Print ▸ Test Piece: click the spot that has to fit, print just that bit, and say how it fitted. The clearance is remembered for the
// filament, and the change it asks for in the design is offered: on one click where one parameter is the gap, in words where none is.
// Nothing in the design changes without that click. The cutting and the search are in CADKernel (FitPiece.swift, FitGap.swift).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI
import simd

extension CADDocument {
    /// The gap on each side that slides, for something made on this body: its filament's own, or the one for every filament.
    func fitClearance(of body: FeatureID) -> Double {
        Preferences.fitClearance(filament: bodyFilaments[body] ?? bodyFilaments[Regenerator.rootBody(body)])
    }
}

extension DocumentModel {
    func fitClearance(of body: FeatureID) -> Double { document.fitClearance(of: body) }

    /// The same for the part as a whole, for the checks: with several filaments, that of the one that needs the most room.
    var fitClearance: Double {
        ownBodies.filter { !isHidden($0.id) }.map { fitClearance(of: $0.id) }.max() ?? Preferences.fitClearanceValue
    }

    static let fitSpotPrompt = "Click the spot that has to fit: the wall of a hole or pocket, or the side of what goes in"
    /// What the hint line says while a spot is being picked: the question, or why the last click didn't answer it.
    var fitSpotPrompt: String {
        if let fitSpotNote { return fitSpotNote }
        return switch faultPick {
        case .tight?: "Click the hole or the wall that was too tight"
        case .loose?: "Click the hole or the wall that was too loose"
        case .broke?: "Click where it broke"
        default: Self.fitSpotPrompt
        }
    }

    func endFitSpotPick() {
        guard pickingFitSpot else { return }
        pickingFitSpot = false
        faultPick = nil
        fitSpotNote = nil
        overlayRevision += 1
    }
}

#if os(macOS)
/// What there is at a spot: the names of the two sides, and the gap between them.
struct FitReading: Equatable, Sendable {
    var name: String
    var otherName: String?
    var gap: FitGap?
    /// The other side is part of the print, too; if not, it stands for a real thing.
    var printsOther = false
    /// The clicked face is on what goes in, or on what it goes into.
    var side = FitGap.Side.unknown
    /// Why no test piece can be made of it.
    var problem: String?

    static func mm(_ v: Double) -> String { String(format: "%g mm", (v * 1000).rounded() / 1000) }

    /// The spot in one line, for the list of spots.
    var title: String { otherName.map { "\(name) and \($0)" } ?? name }

    var words: String {
        guard let otherName else {
            return "The spot is on \(name). The design doesn't show what goes there, so the app can't tell how big the gap is."
        }
        let where_ = switch side {
        case .opening: "\(otherName) goes into \(name) here"
        case .insert: "\(name) goes into \(otherName) here"
        case .unknown: "\(name) meets \(otherName) here"
        }
        guard let each = gap?.each else { return "\(where_). The app can't tell how big the gap is." }
        return "\(where_). The gap in the design is \(Self.mm(each)) on each side."
    }

    /// What to change by hand for `change` mm more room on each side (less than nothing: less room).
    func byHand(_ change: Double) -> String {
        let each = Self.mm(abs(change)), both = Self.mm(2 * abs(change)), more = change > 0
        let wider = more ? "wider" : "narrower", thinner = more ? "narrower" : "wider"
        switch side {
        case .opening:
            return "In the design, make the opening in \(name) \(both) \(wider) (\(each) on each side)" + (printsOther ? ", or \(otherName ?? "") \(both) \(thinner)." : ".")
        case .insert:
            return "In the design, make \(name) \(both) \(thinner) (\(each) on each side)" + (printsOther ? ", or the opening in \(otherName ?? "") \(both) \(wider)." : ".")
        case .unknown:
            return "In the design, leave \(each) \(more ? "more" : "less") room on each side of this spot."
        }
    }
}

/// What the app offers to do about a piece that didn't fit.
struct FitCorrection: Equatable, Sendable {
    /// The gap to try next, on each side; nil where the design doesn't show the gap.
    var target: Double?
    /// The parameter that is the gap, when there is exactly one.
    var change: Change?
    /// What to say: what the button does, or what to change by hand and why the app doesn't.
    var words: String

    struct Change: Equatable, Sendable {
        var name: String
        var from: Double, to: Double
        var title: String { "Change \(name): \(FitReading.mm(from)) → \(FitReading.mm(to))" }
    }
}

extension DocumentModel {
    // MARK: picking

    /// The toolbar's, the menu's and the palette's Test Piece: asks for the spot, or shows the ones there are.
    func startFitPiece() {
        setWorkspace(.print)
        if document.fitSpots.isEmpty { startFitSpotPick() } else { showFitPiece = true }
    }

    /// The button pressed (or its panel closed, which also happens as a pick begins and must not end that). Pressed while it waits for a
    /// click, it stops waiting.
    func toggleFitPiece(_ on: Bool) {
        if !on { showFitPiece = false } else if pickingFitSpot { endFitSpotPick() } else { startFitPiece() }
    }

    func startFitSpotPick() {
        if pendingTool != nil { cancelTool() }
        endSideDownPick()
        showFitPiece = false  // a panel over the part would take the click
        selection = []
        fitSpotNote = printBodies.isEmpty ? "Show a body first: hidden ones aren't printed" : nil
        pickingFitSpot = true
        overlayRevision += 1
    }

    /// The same click, for where a print that is in the log went wrong.
    func startFaultPick(_ fault: PrintLogEntry.Fault) {
        setWorkspace(.print)
        startFitSpotPick()
        faultPick = fault
    }

    /// Prints the place where the part broke solid, with more walls.
    private func printSolid(_ body: FeatureID, at p: SIMD3<Double>) {
        let size = (result?.body(body)?.bounds).map { simd_distance($0.min, $0.max) } ?? 0
        let spot = SolidSpot(body: body, at: p, radius: min(max(8, 0.12 * size), 30), walls: (printProcess?.wallLoops ?? 2) + 2)
        mutate("Print Where It Broke Solid") { $0.printChoices.solidSpots = ($0.printChoices.solidSpots ?? []) + [spot] }
        overlayRevision += 1
    }

    /// The part that was printed is its own test piece: what was said about it is kept with the spot, as if one had been printed.
    func noteFit(_ id: String, _ answer: FitAnswer) async {
        guard let spot = document.fitSpots.first(where: { $0.id == id }) else { return }
        let reading = await fitReading(spot)
        guard reading.problem == nil, document.fitSpots.contains(where: { $0.id == id }) else { return }
        let piece = FitSpot.Piece(gap: reading.gap?.each.map { ($0 * 1000).rounded() / 1000 }, filament: fitFilament(of: spot.face.body))
        mutate("Printed Fit") { doc in if let i = doc.fitSpots.firstIndex(where: { $0.id == id }) { doc.fitSpots[i].piece = piece } }
        answerFit(id, answer)
    }

    /// A click while a spot is being picked.
    func pickFitSpot(_ pick: PickID?) {
        guard let pick else { return }
        let fault = faultPick
        guard let ref = faceRef(pick), let body = result?.body(ref.body), let box = try? body.measure(.face(ref.face)).bounds else {
            fitSpotNote = fault == .broke ? "That isn't a face. Click the part where it broke" : "That isn't a face. Click the wall that has to fit"
            return
        }
        guard !isReference(ref.body) else {
            fitSpotNote = "\(bodyName(ref.body)) isn't printed. Click " + (fault == .broke ? "a part that is" : "the part that goes round it")
            return
        }
        // In Print the bodies lie on the bed; the spot is kept where it is in the design.
        var at = SIMD3<Double>(repeating: 0.5)
        defer {
            if let fault, fault.isFit, let id = fitSpotID, !pickingFitSpot { Task { await noteFit(id, fault == .tight ? .tooTight : .loose) } }
        }
        if let ray = clickRay {
            let pose = workspace == .print ? printScene?.pose(of: ref.body) ?? .init() : .init()
            let back = pose.turn.inverse
            if let p = body.faceHit(ref.face, origin: back.act(ray.origin - pose.shift), direction: back.act(ray.direction)) {
                for i in 0..<3 where box.max[i] - box.min[i] > 1e-6 { at[i] = min(max((p[i] - box.min[i]) / (box.max[i] - box.min[i]), 0), 1) }
            }
        }
        clickRay = nil; clickRayNext = nil
        endFitSpotPick()
        if fault == .broke { return printSolid(ref.body, at: box.min + at * (box.max - box.min)) }
        // The same face again is the same spot: what was said about it stays.
        if let known = document.fitSpots.first(where: { $0.face == ref }) {
            fitSpotID = known.id
            mutate("Move Fit Spot") { doc in if let i = doc.fitSpots.firstIndex(where: { $0.id == known.id }) { doc.fitSpots[i].at = at } }
        } else {
            let spot = FitSpot(face: ref, at: at)
            fitSpotID = spot.id
            mutate("Pick Fit Spot") { $0.fitSpots.append(spot) }
        }
        selection = [pick]
        showFitPiece = true
    }

    /// The spot the panel is about: the one chosen, or the newest.
    var fitSpot: FitSpot? { document.fitSpots.first { $0.id == fitSpotID } ?? document.fitSpots.last }

    func removeFitSpot(_ id: String) {
        mutate("Remove Fit Spot") { $0.fitSpots.removeAll { $0.id == id } }
    }

    // MARK: what is there

    /// Looks at the spot in the part as it is now.
    func fitReading(_ spot: FitSpot) async -> FitReading {
        await rebuilt()
        let name = bodyName(spot.face.body), face = spot.face.face
        guard let result, let own = result.body(spot.face.body), own.hasFace(face) else {
            return FitReading(name: name, problem: "This spot is gone from the design. Pick it again.")
        }
        // What stands for a real thing counts also when it is hidden to see the part.
        let others = result.bodies.filter { $0.id != spot.face.body && !document.isBoltPart($0.id) && (!isHidden($0.id) || isReference($0.id)) }
            .map { (id: $0.id, body: $0.body) }
        let bolts = result.bodies.filter { document.isBoltPart($0.id) }.map { (id: $0.id, body: $0.body) }
        let found = await Task.detached(priority: .userInitiated) { () -> (gap: FitGap?, bolt: Bool, side: FitGap.Side) in
            let gap = FitFinder.gap(at: face, of: own, others: others)
            var side = gap?.side ?? .unknown
            if side == .unknown, let c = try? own.faceCylinder(face) { side = c.isHole ? .opening : .insert }
            return (gap, gap == nil && FitFinder.gap(at: face, of: own, others: bolts) != nil, side)
        }.value
        var out = FitReading(name: name, otherName: found.gap.map { bodyName($0.other) }, gap: found.gap,
                             printsOther: found.gap.map { !isReference($0.other) } ?? false, side: found.side)
        if found.bolt {
            out.problem = "A bolt goes in here. Bolt Fit, next to this button, finds the size its hole needs."
        } else if found.gap?.onlyRests == true, let other = out.otherName {
            out.problem = "\(name) only lies against \(other) here, so there is nothing to fit. Pick a side wall instead."
        } else if isHidden(spot.face.body) {
            out.problem = "\(name) is hidden. Show it to print a test piece of it."
        }
        return out
    }

    /// The filament a body is printed in, as the clearances are kept.
    func fitFilament(of body: FeatureID) -> String { filamentLine(of: body) ?? "PLA" }

    // MARK: the piece

    struct FitPieceError: Error { var message: String }

    /// The test piece as a part of its own: both sides of the fit, in their filaments and with this part's print settings.
    func fitPieceDocument(_ spot: FitSpot, _ reading: FitReading) async throws -> CADDocument {
        guard reading.problem == nil else { throw FitPieceError(message: reading.problem ?? "") }
        guard let scene = printScene, let body = result?.body(spot.face.body), let i = scene.ids.firstIndex(of: spot.face.body) else {
            throw FitPieceError(message: "\(reading.name) can't be laid out for printing.")
        }
        let own = FitPiece.Side(body: body, pose: scene.flat[i].pose), bed = Preferences.printerVolume
        let other = reading.gap.flatMap { g in
            result?.body(g.other).map { b in FitPiece.Side(body: b, pose: scene.ids.firstIndex(of: g.other).map { scene.flat[$0].pose } ?? .init()) }
        }
        let made = try await Task.detached(priority: .userInitiated) { () -> [(step: Data, bottom: String?)] in
            let pieces: [KBody]
            do {
                pieces = try FitPiece.cut(own, face: spot.face.face, at: spot.at, gap: reading.gap, other: other, printsOther: reading.printsOther, bed: bed)
            } catch let error as KernelError { throw FitPieceError(message: error.message + ".") }
            return try pieces.enumerated().map { n, piece in
                let step = try Self.stepData(of: piece)
                let read = try Regenerator.importedBody(step, featureID: "piece\(n + 1)")
                return (step, FitPiece.bottom(of: read))
            }
        }.value
        var doc = CADDocument()
        for (n, piece) in made.enumerated() {
            let id = "piece\(n + 1)", from = n == 0 ? spot.face.body : reading.gap?.other ?? spot.face.body
            let name = "\(n == 0 ? reading.name : reading.otherName ?? reading.name), test piece"
            doc.addFeature(Feature(id: id, name: name, .importBody(ImportFeature(fileName: "\(name).step", data: piece.step))))
            doc.bodyNames[id] = name
            doc.bodyFilaments[id] = filamentLine(of: from)
            doc.bodyColors[id] = document.bodyColors[from]
            if let bottom = piece.bottom { doc.printDown[id] = bottom }
        }
        doc.printChoices = document.printChoices.withoutPlaces  // those are about the whole part
        return doc
    }

    /// Cuts the test piece, notes the gap it has, and hands it over to be opened. What went wrong, if anything did.
    func openFitPiece(_ id: String, open: (CADDocument) -> Void) async -> String? {
        guard let spot = document.fitSpots.first(where: { $0.id == id }) else { return nil }
        let reading = await fitReading(spot)
        do {
            let made = try await fitPieceDocument(spot, reading)
            let piece = FitSpot.Piece(gap: reading.gap?.each.map { ($0 * 1000).rounded() / 1000 }, filament: fitFilament(of: spot.face.body))
            mutate("Test Piece") { doc in if let i = doc.fitSpots.firstIndex(where: { $0.id == id }) { doc.fitSpots[i].piece = piece } }
            open(made)
            return nil
        } catch {
            return (error as? FitPieceError)?.message ?? "\(error)"
        }
    }

    // MARK: how it fitted

    /// Keeps the answer with the spot, and the clearance it comes to for the filament.
    func answerFit(_ id: String, _ answer: FitAnswer) {
        guard var spot = document.fitSpots.first(where: { $0.id == id }), spot.piece != nil else { return }
        spot.say(answer)
        mutate("Test Piece Result") { doc in if let i = doc.fitSpots.firstIndex(where: { $0.id == id }) { doc.fitSpots[i] = spot } }
        guard let said = spot.tries.last else { return }
        var fits = Preferences.filamentFitResults
        fits.learn(said, next: FitTry.next(after: spot.tries))
        if fits != Preferences.filamentFitResults { Preferences.filamentFitResults = fits }
    }

    /// What to do about the last answer; nil when nothing was said yet, or it fits.
    func fitCorrection(_ spot: FitSpot, _ reading: FitReading) async -> FitCorrection? {
        guard let answer = spot.answer, answer != .good, reading.problem == nil else { return nil }
        let step = answer == .tooTight ? FitTry.step : -FitTry.step
        guard let target = FitTry.next(after: spot.tries), let gap = reading.gap, let each = gap.each else {
            return FitCorrection(target: nil, words: reading.byHand(step))
        }
        let goal = "\(FitReading.mm(target)) on each side"
        guard abs(target - each) > 5e-4 else {
            return FitCorrection(target: target, words: "The design has \(goal) now. Open a new test piece and print it.")
        }
        await rebuilt()
        let doc = document, face = spot.face, references = referenceIDs
        let remedy = await Task.detached(priority: .userInitiated) {
            FitFinder.remedy(in: doc, face: face, gap: gap, to: target, skipping: references)
        }.value
        let hand = " " + reading.byHand(target - each)
        switch remedy {
        case .parameter(let name, let from, let to, let also):
            let names = also.map(bodyName)
            return FitCorrection(target: target, change: .init(name: name, from: from, to: to),
                                 words: "That makes the gap \(goal). Everything else that uses \(name) changes with it"
                                     + (names.isEmpty ? "." : ", also in \(names.formatted(.list(type: .and)))."))
        case .unclear:
            return FitCorrection(target: target, words: "Try \(goal). No parameter of the design is this gap, so the app leaves the change to you." + hand)
        case .several(let names):
            return FitCorrection(target: target, words: "Try \(goal). \(names.formatted(.list(type: .and))) all set this gap, so the app leaves the change to you." + hand)
        case .worked(let name):
            return FitCorrection(target: target, words: "Try \(goal). \(name) is this gap, but it is worked out by a formula, so the app leaves the change to you." + hand)
        }
    }

    /// The one click that changes the design.
    func applyFitCorrection(_ change: FitCorrection.Change) {
        let values = parameterValues
        mutate("Change \(change.name)") { $0.setParameterExpression(change.name, formatDimension(change.to, kind: .length), values: values) }
    }
}

/// Test Piece, under its button in Print.
struct FitPiecePanel: View {
    let model: DocumentModel
    let close: () -> Void
    @Environment(\.newDocument) private var newDocument
    @State private var reading: FitReading?
    @State private var correction: FitCorrection?
    @State private var working = false
    @State private var problem: String?

    /// What the panel's words depend on: worked out again when any of it changes.
    private struct Moment: Equatable { var revision: Int; var spot: String? }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("Test Piece").font(.headline)
            Text("Print only the spot that has to fit, and try it before you print the whole part.").foregroundStyle(.secondary)
            if let spot = model.fitSpot {
                if model.document.fitSpots.count > 1 {
                    Picker("Spot", selection: Binding(get: { spot.id }, set: { model.fitSpotID = $0 })) {
                        ForEach(Array(model.document.fitSpots.enumerated()), id: \.element.id) { i, s in
                            Text("\(i + 1): \(model.bodyName(s.face.body))").tag(s.id)
                        }
                    }
                }
                if let reading { steps(spot, reading) } else { ProgressView().controlSize(.small) }
                HStack {
                    Button("Pick Another Spot") { model.startFitSpotPick() }
                    Spacer()
                    Button("Remove This Spot") { model.removeFitSpot(spot.id) }
                }
            } else {
                Button("Pick the Spot") { model.startFitSpotPick() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: Moment(revision: model.documentRevision, spot: model.fitSpot?.id)) {
            problem = nil
            correction = nil  // it was about the part as it was
            guard let spot = model.fitSpot else { reading = nil; return }
            let now = await model.fitReading(spot)
            guard !Task.isCancelled else { return }
            reading = now
            let next = await model.fitCorrection(spot, now)
            guard !Task.isCancelled else { return }
            correction = next
        }
    }

    @ViewBuilder private func steps(_ spot: FitSpot, _ reading: FitReading) -> some View {
        Text(reading.problem ?? reading.words)
        if reading.problem == nil {
            Text("1. Print the test piece, in \(model.fitFilament(of: spot.face.body)).")
            Button(working ? "Cutting…" : "Open Test Piece") {
                working = true
                Task {
                    problem = await model.openFitPiece(spot.id) { doc in
                        close()
                        PartWindows.open { newDocument { CADFile(document: doc) } }
                    }
                    working = false
                }
            }
            .disabled(working)
            .help("A new part with just this spot. This part stays as it is")
            if let problem { PanelMessage(problem) }
            Text("2. How does it fit?")
            Picker("How does it fit?", selection: Binding(get: { spot.answer }, set: { if let a = $0 { model.answerFit(spot.id, a) } })) {
                ForEach(FitAnswer.allCases, id: \.self) { Text($0.title).tag(FitAnswer?.some($0)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(spot.piece == nil)
            if spot.piece == nil { Text("Open the test piece first.").font(.caption).foregroundStyle(.secondary) }
        }
        if spot.answer == .good {
            Text("It fits. The whole part can be printed.")
        } else if spot.answer != nil, reading.problem == nil {
            if let correction {
                if let change = correction.change { Button(change.title) { model.applyFitCorrection(change) } }
                Text(correction.words)
            } else {
                HStack(spacing: DS.Spacing.space3) {
                    ProgressView().controlSize(.small)
                    Text("Looking for the number that sets this gap…").foregroundStyle(.secondary)
                }
            }
        }
        if !spot.tries.isEmpty {
            Text("Tried here: " + spot.tries.map(Self.triedWords).joined(separator: "; ") + ".").font(.caption).foregroundStyle(.secondary)
        }
    }

    static func triedWords(_ t: FitTry) -> String {
        (t.gap.map { "\(FitReading.mm($0)) was \(t.answer.words)" } ?? t.answer.words) + " in \(t.filament)"
    }
}

/// The clearances found with test pieces, each with a way to forget it. In the Fit panel and in the Settings.
struct FilamentFitList: View {
    @AppStorage(Preferences.filamentFits) private var fits = FilamentFits()

    static func words(_ f: FilamentFit) -> String {
        "\(FitReading.mm(f.clearance)) each side (" + (f.answer == .good ? "tried, good" : "\(FitReading.mm(f.tried)) was \(f.answer.words)") + ")"
    }

    var body: some View {
        ForEach(fits.found, id: \.filament) { f in
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(f.filament)
                    Text(Self.words(f)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: DS.Spacing.space5)
                Button("Forget") { fits.forget(f.filament) }
                    .controlSize(.small)
                    .accessibilityLabel("Forget \(f.filament)")
                    .help("Use the number for every filament again")
            }
        }
    }
}
#endif
