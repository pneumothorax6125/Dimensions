// Print ▸ Pieces: how many of each body, where they lie on the plates, and which are printed, failed or still to do. All kept with the part.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import SwiftUI
import simd

/// One on the plate on its way to another spot.
struct PlateDrag: Equatable {
    /// The ones that move, by their place in the scene (more than one: a hinge's parts).
    var moving: [Int]
    /// Where the mouse took hold, on the level it is dragged along.
    var from: SIMD3<Double>
    var by = SIMD2<Double>.zero
}

extension DocumentModel {
    // MARK: how many

    /// The bodies that print together with this one, itself included.
    private func printMates(of body: FeatureID) -> [FeatureID] {
        let ids = bodies.map(\.id)
        return printGroups(of: ids).first { $0.contains { ids[$0] == body } }?.map { ids[$0] } ?? [body]
    }

    func setPrintCount(_ n: Int, of body: FeatureID) {
        guard n != document.printPlan.count(of: body) else { return }
        let mates = printMates(of: body)
        mutate("Number of Copies") { doc in for id in mates { doc.printPlan.setCount(n, of: id) } }
    }

    // MARK: where

    /// The user put the shown bodies where they are.
    var plateArrangedByHand: Bool { printBodies.contains { document.printPlan.places[$0.id]?.isEmpty == false } }

    func toggleArrangingPlate() {
        arrangingPlate.toggle()
        plateDrag = nil
        if arrangingPlate, pickingSideDown { toggleSideDownPick() }
        if arrangingPlate { endPainting() }
    }

    /// Takes hold of what the ray hits first on the plates. `body`: the one under the pointer, when it is known.
    func beginPlateDrag(origin: SIMD3<Double>, direction: SIMD3<Double>, body: FeatureID?) -> Bool {
        guard let scene = printScene else { return false }
        var best: (t: Double, i: Int)?
        for i in scene.plates.bodies.indices where body == nil || scene.placedIDs[i] == body {
            guard let box = scene.box(i) else { continue }
            var near = -Double.infinity, far = Double.infinity
            for a in 0..<3 {
                if abs(direction[a]) < 1e-12 {
                    if origin[a] < box.min[a] || origin[a] > box.max[a] { near = .infinity }
                    continue
                }
                let s = (box.min[a] - origin[a]) / direction[a], t = (box.max[a] - origin[a]) / direction[a]
                near = max(near, min(s, t)); far = min(far, max(s, t))
            }
            if near <= far, near < best?.t ?? .infinity { best = (near, i) }
        }
        guard let best, let group = scene.groups.first(where: { $0.contains(best.i) }) else { return false }
        plateDrag = PlateDrag(moving: group, from: origin + best.t * direction)
        return true
    }

    func dragOnPlate(origin: SIMD3<Double>, direction: SIMD3<Double>) {
        guard let drag = plateDrag, abs(direction.z) > 0.02 else { return }
        let t = (drag.from.z - origin.z) / direction.z
        guard t > 0 else { return }
        let p = origin + t * direction
        plateDrag?.by = SIMD2((p.x - drag.from.x).rounded(), (p.y - drag.from.y).rounded())
    }

    /// Lets go: where everything lies now is kept, so nothing else moves either.
    func endPlateDrag() {
        guard let drag = plateDrag else { return }
        plateDrag = nil
        guard drag.by != .zero, let scene = printScene else { return }
        let places = Self.places(in: scene, moving: drag)
        mutate("Move on the Plate") { doc in for (id, p) in places { doc.printPlan.places[id] = p } }
    }

    /// Where each copy lies once the drag is let go, the plates numbered without gaps.
    static func places(in scene: PrintScene, moving drag: PlateDrag) -> [FeatureID: [PrintPlace]] {
        let bed = scene.key.bed, step = bed.x + 2 * PrintLayout.gap
        var spots = [PrintPlace?](repeating: nil, count: scene.sources.count)
        for group in scene.groups {
            let boxes = group.compactMap { scene.box($0) }
            guard let first = boxes.first else { continue }
            let box = boxes.dropFirst().reduce(first) { (simd_min($0.min, $1.min), simd_max($0.max, $1.max)) }
            var middle = SIMD2((box.min.x + box.max.x) / 2, (box.min.y + box.max.y) / 2)
            var plate = scene.plates.plate[group[0]]
            if group == drag.moving {
                middle += drag.by
                plate = min(max(Int(((middle.x - bed.x / 2) / step).rounded()), 0), scene.plates.count)
            }
            middle -= PrintLayout.corner(ofPlate: plate, bed: bed)
            for i in group { spots[i] = PrintPlace(x: (middle.x * 10).rounded() / 10, y: (middle.y * 10).rounded() / 10, plate: plate) }
        }
        let used = Set(spots.compactMap { $0?.plate }).sorted()
        var out: [FeatureID: [PrintPlace]] = [:]
        for (i, spot) in spots.enumerated() {
            guard var spot else { continue }
            spot.plate = used.firstIndex(of: spot.plate) ?? 0
            out[scene.placedIDs[i], default: []].append(spot)
        }
        return out
    }

    /// Back to where Dimensions places everything itself.
    func arrangePlateAgain() {
        guard !document.printPlan.places.isEmpty else { return }
        mutate("Arrange Again") { $0.printPlan.places = [:] }
    }

    /// What is wrong with the arrangement: something off its plate, or two in each other's way. Only one made by hand can be.
    var plateTrouble: String? {
        guard plateArrangedByHand, let scene = printScene else { return nil }
        let bed = scene.key.bed, boxes = scene.plates.bodies.indices.map { scene.box($0) }
        func name(_ i: Int) -> String { bodyName(scene.placedIDs[i]) }
        for (i, box) in boxes.enumerated() {
            guard let box else { continue }
            let at = PrintLayout.corner(ofPlate: scene.plates.plate[i], bed: bed)
            if box.min.x < at.x - 0.1 || box.min.y < at.y - 0.1 || box.max.x > at.x + bed.x + 0.1 || box.max.y > at.y + bed.y + 0.1 {
                return "\(name(i)) sticks out over the edge of the plate."
            }
        }
        for group in scene.groups {
            for i in group {
                guard let a = boxes[i] else { continue }
                for j in boxes.indices where j > i && !group.contains(j) {
                    guard let b = boxes[j] else { continue }
                    if min(a.max.x, b.max.x) - max(a.min.x, b.min.x) > 0.5, min(a.max.y, b.max.y) - max(a.min.y, b.min.y) > 0.5 {
                        return "\(name(i)) and \(name(j)) may be in each other's way on the plate."
                    }
                }
            }
        }
        return nil
    }

    // MARK: how far

    enum PrintMark { case printedOne, printedAll, failedOne, startOver }

    func markPrint(_ mark: PrintMark, of ids: [FeatureID]) {
        let volumes = Dictionary(bodies.filter { ids.contains($0.id) }.map { ($0.id, $0.body.volume) }, uniquingKeysWith: { a, _ in a })
        mutate(mark == .failedOne ? "Print Failed" : mark == .startOver ? "Not Printed Yet" : "Printed") { doc in
            for (id, volume) in volumes {
                if mark == .startOver { doc.printPlan.progress[id] = nil; continue }
                var p = doc.printPlan.progress[id] ?? PrintProgress()
                // Prints of an older version of the body don't count towards this one.
                if p.isOutdated(volume: volume) { p = PrintProgress() }
                switch mark {
                case .printedOne: p.printed += 1
                case .printedAll: p.printed = max(p.printed, doc.printPlan.count(of: id))
                case .failedOne: p.failed += 1
                case .startOver: break
                }
                p.volume = volume
                doc.printPlan.progress[id] = p
            }
        }
    }

    /// "2 of 4 printed, 1 failed". Nil before anything was printed.
    func progressWords(of body: BodyResult) -> String? {
        guard let p = document.printPlan.progress[body.id] else { return nil }
        if p.isOutdated(volume: body.body.volume) { return "Changed since it was printed" }
        let n = document.printPlan.count(of: body.id)
        let failed = p.failed > 0 ? "\(p.failed) failed" : nil
        let good = p.printed == 0 ? nil : n == 1 && p.printed == 1 ? "Printed" : "\(p.printed) of \(max(n, p.printed)) printed"
        return [good, failed].compactMap { $0 }.joined(separator: ", ")
    }

    func isPrinted(_ body: BodyResult) -> Bool {
        guard let p = document.printPlan.progress[body.id], !p.isOutdated(volume: body.body.volume) else { return false }
        return p.printed >= document.printPlan.count(of: body.id)
    }

    /// Takes what is done off the plate, by hiding it.
    func hidePrinted() {
        let done = printBodies.filter(isPrinted).map(\.id)
        guard !done.isEmpty else { return }
        mutate("Hide What's Printed") { $0.hidden.formUnion(done) }
    }
}

/// The section in Print's column: a row for each body, hidden ones that are done included, so the whole project can be read off it.
struct PrintPieceRows: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let all = model.ownBodies, shown = model.printBodies, done = all.filter(model.isPrinted)
        ForEach(all.filter { b in shown.contains { $0.id == b.id } || model.document.printPlan.progress[b.id] != nil }) { row($0) }
        if all.count > 1, !model.document.printPlan.progress.isEmpty {
            LabeledContent("Whole project", value: done.count == all.count ? "All printed" : "\(done.count) of \(all.count) bodies printed")
        }
        if shown.contains(where: model.isPrinted), !shown.allSatisfy(model.isPrinted) {
            Button("Hide What's Printed") { model.hidePrinted() }
                .help("Leaves only what is still to print on the plate. Show the others again in the list at the left")
        }
        if model.plateArrangedByHand {
            LabeledContent("Places") {
                HStack(spacing: DS.Spacing.space4) {
                    Text("Arranged by you").foregroundStyle(.secondary)
                    Button("Arrange Again") { model.arrangePlateAgain() }
                        .controlSize(.small)
                        .help("Let Dimensions place everything side by side")
                }
            }
        }
        if let trouble = model.plateTrouble { PanelMessage(trouble) }
    }

    private func row(_ body: BodyResult) -> some View {
        let count = model.document.printPlan.count(of: body.id), words = model.progressWords(of: body)
        return HStack(spacing: DS.Spacing.space4) {
            VStack(alignment: .leading, spacing: 0) {
                Text(body.name).lineLimit(1).truncationMode(.middle).help(body.name)
                if let words { Text(words).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Text("× \(count)").monospacedDigit().foregroundStyle(count == 1 ? .secondary : .primary)
            Stepper("Copies of \(body.name)", value: Binding(get: { count }, set: { model.setPrintCount($0, of: body.id) }), in: 1...PrintPlan.mostCopies)
                .labelsHidden()
                .help("How many of it to print")
            Menu {
                if count > 1 {
                    Button("One Printed") { model.markPrint(.printedOne, of: [body.id]) }
                    Button("All \(count) Printed") { model.markPrint(.printedAll, of: [body.id]) }
                } else {
                    Button("Printed") { model.markPrint(.printedAll, of: [body.id]) }
                }
                Button("One Failed") { model.markPrint(.failedOne, of: [body.id]) }
                Divider()
                Button("Not Printed Yet") { model.markPrint(.startOver, of: [body.id]) }.disabled(words == nil)
            } label: {
                Image(systemName: model.isPrinted(body) ? "checkmark.circle.fill" : "circle").foregroundStyle(model.isPrinted(body) ? .green : .secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Note whether it is printed")
            .accessibilityLabel(model.isPrinted(body) ? "Printed" : "Not printed")
        }
    }
}
#endif
