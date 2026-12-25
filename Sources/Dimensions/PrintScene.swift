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
    case asDrawn, upsideDown, onItsSide

    init(_ pose: PrintLayout.Pose) {
        let up = pose.turn.act(SIMD3<Double>(0, 0, 1)).z
        self = up > 0.5 ? .asDrawn : up < -0.5 ? .upsideDown : .onItsSide
    }

    /// "printed upside down".
    var words: String {
        switch self {
        case .asDrawn: "printed as drawn"
        case .upsideDown: "printed upside down"
        case .onItsSide: "printed on its side"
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
    }

    var key: Key
    var ids: [FeatureID]
    /// Each body on its best side, not turned on the bed yet and not placed: what the check reads.
    var flat: [PrintLayout.Laid]
    /// The same bodies, turned and placed.
    var plates: PrintLayout.Plates

    /// The room each body takes on the bed, turned as it is.
    var placedSizes: [SIMD3<Double>] { plates.bodies.map(\.size) }

    func pose(of id: FeatureID) -> PrintLayout.Pose? { ids.firstIndex(of: id).map { plates.bodies[$0].pose } }
    func way(of id: FeatureID) -> PrintWay? { ids.firstIndex(of: id).map { PrintWay(flat[$0].pose) } }
}

extension DocumentModel {
    /// The shown bodies as they print. Nil when there is nothing to print, or a body can't be turned.
    var printScene: PrintScene? {
        let bodies = printBodies
        guard !bodies.isEmpty else { return nil }
        let bed = Preferences.printerVolume
        let key = PrintScene.Key(bodies: bodies.map { ObjectIdentifier($0.body) }, ids: bodies.map(\.id), bed: bed, turn: printTurn,
                                 downs: bodies.map(pickedDown))
        if let kept = printSceneCache, kept.key == key { return kept }
        // Turning it on the bed leaves each body on the side it was on: only the placing is done again.
        let same = printSceneCache.flatMap { $0.key.bodies == key.bodies && $0.key.bed == bed && $0.key.downs == key.downs ? $0.flat : nil }
        let groups = printGroups(bodies)
        guard let flat = same ?? (try? PrintLayout.laid(bodies.map(\.body), bed: bed, downs: key.downs, groups: groups)),
              let plates = try? PrintLayout.plates(flat, bed: bed, turn: printTurn, groups: groups) else { return nil }
        let scene = PrintScene(key: key, ids: bodies.map(\.id), flat: flat, plates: plates)
        printSceneCache = scene
        return scene
    }

    /// What the viewport draws in Print.
    var printShownMeshes: [BodyMesh] {
        guard let scene = printScene else { return [] }
        if let kept = printMeshCache, kept.key == scene.key, kept.revision == sceneRevision { return kept.meshes }
        let shown = meshes.compactMap { m in
            scene.pose(of: m.id).map { BodyMesh(index: m.index, id: m.id, name: m.name, mesh: m.mesh.moved($0)) }
        }
        printMeshCache = (scene.key, sceneRevision, shown)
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
