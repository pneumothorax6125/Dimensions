// A tessellated body for the viewport, and the cache that keeps the meshes of bodies a rebuild did not touch.
// Shared by the Mac and the iPad app: nothing here knows about a window system.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation

/// A tessellated body for the viewport.
struct BodyMesh: Sendable {
    var index: Int
    var id: FeatureID
    var name: String
    var mesh: Mesh
}

/// Display meshes of the last rebuild's bodies: a body a rebuild didn't touch (the same kernel
/// body) keeps its mesh instead of being tessellated again.
final class MeshCache: @unchecked Sendable {
    private let lock = NSLock()
    private var meshes: [ObjectIdentifier: (body: KBody, mesh: Mesh, quick: Bool)] = [:]  // holds the body, so its id isn't reused

    /// `quick`: while a size is dragged, when a body is drawn anew many times a second. Its round edges are coarser then, until the
    /// next call without it.
    func meshes(for bodies: [BodyResult], quick: Bool = false) -> [BodyMesh] {
        lock.lock(); defer { lock.unlock() }
        var kept: [ObjectIdentifier: (body: KBody, mesh: Mesh, quick: Bool)] = [:]
        var out: [BodyMesh] = []
        for (i, b) in bodies.enumerated() {
            let key = ObjectIdentifier(b.body)
            var entry = meshes[key]
            if entry == nil || (entry?.quick == true && !quick) {
                entry = (try? quick ? b.body.tessellate() : b.body.viewMesh()).map { (b.body, $0, quick) }
            }
            guard let entry else { continue }
            kept[key] = entry
            out.append(BodyMesh(index: i, id: b.id, name: b.name, mesh: entry.mesh))
        }
        meshes = kept
        return out
    }
}
