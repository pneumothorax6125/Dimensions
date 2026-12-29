// The part as it goes on the printer: each body on its best side, standing on the bed, side by side. Exporting for printing writes
// it, Print draws it, and the print check reads it, all from here, so no two of them can be about a different way up.
// The part itself is not changed. Mac only, like Print.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import Foundation
import simd

/// How a body goes on the bed, against how it is drawn.
enum PrintWay: Equatable {
    case asDrawn, upsideDown, onItsSide, leaning

    init(_ pose: PrintLayout.Pose) {
        let up = pose.turn.act(SIMD3<Double>(0, 0, 1)).z, down = pose.turn.inverse.act(SIMD3<Double>(0, 0, -1))
        self = max(abs(down.x), abs(down.y), abs(down.z)) < 0.9 ? .leaning : up > 0.5 ? .asDrawn : up < -0.5 ? .upsideDown : .onItsSide
    }

    /// "printed upside down".
    var words: String {
        switch self {
        case .asDrawn: "printed as drawn"
        case .upsideDown: "printed upside down"
        case .onItsSide: "printed on its side"
        case .leaning: "printed leaning"
        }
    }
}

/// The bodies on their plates, kept until one of them, the printer or the turn on the bed changes.
struct PrintScene {
    struct Key: Equatable {
        var bodies: [ObjectIdentifier]
        var ids: [FeatureID]
        var bed: SIMD3<Double>
        var turn: Double
        /// The side the user put down, for each body that has one.
        var downs: [SIMD3<Double>?]
        var copies: [Int] = []
        /// Where the user put each copy of each body.
        var places: [[PrintPlace]] = []
    }

    var key: Key
    var ids: [FeatureID]
    /// Each body on its best side, not turned on the bed yet and not placed: what the check reads.
    var flat: [PrintLayout.Laid]
    /// The same bodies in the same order, turned and placed; then the further copies of those printed more than once.
    var plates: PrintLayout.Plates
    /// Which body each one on the plates is, by its place in `ids`.
    var sources: [Int]
    /// The ones on the plates that go together as they stand, like the parts of a hinge.
    var groups: [[Int]]

    /// The room each one on the plates takes, turned as it is.
    var placedSizes: [SIMD3<Double>] { plates.bodies.map(\.size) }
    /// The body of each one on the plates.
    var placedIDs: [FeatureID] { sources.map { ids[$0] } }

    func pose(of id: FeatureID) -> PrintLayout.Pose? { ids.firstIndex(of: id).map { plates.bodies[$0].pose } }
    func way(of id: FeatureID) -> PrintWay? { ids.firstIndex(of: id).map { PrintWay(flat[$0].pose) } }

    /// The ones on the plates in the order they are drawn: one of each body as `drawn` lists them, then the further copies.
    func placedOrder(of drawn: [FeatureID]) -> [Int] { drawn.compactMap { ids.firstIndex(of: $0) } + Array(ids.count..<max(ids.count, sources.count)) }

    /// The room one takes on the plates.
    func box(_ i: Int) -> (min: SIMD3<Double>, max: SIMD3<Double>)? { plates.bodies[i].box }
}

extension DocumentModel {
    /// What `printScene` is made from, without laying anything out. Nil when there is nothing to print.
    var printSceneKey: PrintScene.Key? {
        let bodies = printBodies, plan = document.printPlan
        guard !bodies.isEmpty else { return nil }
        return PrintScene.Key(bodies: bodies.map { ObjectIdentifier($0.body) }, ids: bodies.map(\.id), bed: Preferences.printerVolume, turn: printTurn,
                              downs: bodies.map(pickedDown), copies: bodies.map { plan.count(of: $0.id) }, places: bodies.map { plan.places[$0.id] ?? [] })
    }

    /// The shown bodies as they print. Nil when there is nothing to print, or a body can't be turned.
    var printScene: PrintScene? {
        guard let key = printSceneKey else { return nil }
        let bodies = printBodies, bed = key.bed
        if let kept = printSceneCache, kept.key == key { return kept }
        // Turning it on the bed leaves each body on the side it was on: only the placing is done again.
        let same = printSceneCache.flatMap { $0.key.bodies == key.bodies && $0.key.bed == bed && $0.key.downs == key.downs ? $0.flat : nil }
        let scene = try? makePrintScene(bodies, key: key, flat: same)
        printSceneCache = scene
        return scene
    }

    /// Lays bodies out as `key` says.
    func makePrintScene(_ bodies: [BodyResult], key: PrintScene.Key, flat: [PrintLayout.Laid]? = nil) throws -> PrintScene {
        let groups = printGroups(bodies)
        let flat = try flat ?? PrintLayout.laid(bodies.map(\.body), bed: key.bed, downs: key.downs, groups: groups)
        let all = PrintLayout.copies(key.copies, groups: groups)
        var seen = [Int](repeating: 0, count: bodies.count)
        let places = all.sources.map { source -> PrintPlace? in
            defer { seen[source] += 1 }
            return key.places[source].indices.contains(seen[source]) ? key.places[source][seen[source]] : nil
        }
        let plates = try PrintLayout.plates(all.sources.map { flat[$0] }, bed: key.bed, turn: key.turn, groups: all.groups, places: places)
        return PrintScene(key: key, ids: key.ids, flat: flat, plates: plates, sources: all.sources, groups: all.groups ?? all.sources.indices.map { [$0] })
    }

    /// What the viewport draws in Print.
    var printShownMeshes: [BodyMesh] {
        guard let scene = printScene else { return [] }
        let changes = document.printChoices.colorChanges ?? []
        if let kept = printMeshCache, kept.key == scene.key, kept.revision == sceneRevision, kept.changes == changes { return kept.meshes }
        let byID = Dictionary(meshes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // The bodies in the design's order, then the further copies: as `placedOrder` counts them. One that changes colour on the way up
        // is drawn in a piece for each colour.
        var shown: [BodyMesh] = [], parts: [PrintPart] = []
        for i in scene.placedOrder(of: meshes.map(\.id)) {
            guard let m = byID[scene.placedIDs[i]] else { continue }
            let mesh = m.mesh.moved(scene.plates.bodies[i].pose), low = Float(scene.box(i)?.min.z ?? 0), high = Float(scene.box(i)?.max.z ?? 0)
            let own = document.printChoices.colorChanges(of: m.id).filter { $0.height > 0 && low + Float($0.height) < high }
            if own.isEmpty {
                shown.append(BodyMesh(index: m.index, id: m.id, name: m.name, mesh: mesh)); parts.append(PrintPart(placed: i))
                continue
            }
            for k in 0...own.count {
                let from = k == 0 ? -Float.greatestFiniteMagnitude : low + Float(own[k - 1].height), to = k == own.count ? Float.greatestFiniteMagnitude : low + Float(own[k].height)
                shown.append(BodyMesh(index: m.index, id: m.id, name: m.name, mesh: mesh.between(from, to)))
                parts.append(PrintPart(placed: i, color: k == 0 ? nil : own[k - 1].color))
            }
        }
        printMeshCache = (scene.key, sceneRevision, changes, shown, parts)
        return shown
    }

    /// Another printer, or another turn on the bed: the bodies lie elsewhere. (`fit`: and are looked at whole again.)
    func printLayoutChanged(fit: Bool = false) {
        if workspace == .print { sceneRevision += 1 }
        overlayRevision += 1
        if fit, workspace == .print { fitRevision += 1 }
    }
}

extension Mesh {
    /// The same mesh, turned and shifted.
    func moved(_ pose: PrintLayout.Pose) -> Mesh {
        let r = simd_float3x3(simd_quatf(ix: Float(pose.turn.imag.x), iy: Float(pose.turn.imag.y), iz: Float(pose.turn.imag.z), r: Float(pose.turn.real)))
        let d = SIMD3<Float>(pose.shift)
        func each(_ a: [Float], _ shift: SIMD3<Float>) -> [Float] {
            var out = a
            for i in stride(from: 0, to: a.count - 2, by: 3) {
                let p = r * SIMD3(a[i], a[i + 1], a[i + 2]) + shift
                out[i] = p.x; out[i + 1] = p.y; out[i + 2] = p.z
            }
            return out
        }
        var m = self
        m.positions = each(positions, d)
        m.normals = each(normals, .zero)
        m.segments = each(segments, d)
        return m
    }
}
#endif
