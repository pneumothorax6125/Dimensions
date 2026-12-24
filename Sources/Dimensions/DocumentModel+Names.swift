// Names of features and planes, as the panels and messages say them. Shared by the Mac and the iPad app.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation

extension DocumentModel {
    func featureName(_ id: FeatureID) -> String { document.features.first { $0.id == id }?.name ?? "missing" }

    /// A body as the browser lists it.
    func bodyName(_ id: FeatureID) -> String { meshes.first { $0.id == id }?.name ?? featureName(id) }

    /// A face or an edge has only the kernel's name, which says nothing to a person: the body it is on does.
    func faceName(_ face: FaceRef) -> String { "Face of \(bodyName(face.body))" }
    func edgeName(_ edge: EdgeRef) -> String { "Edge of \(bodyName(edge.body))" }

    /// What kind of step this is, called what its tool is called.
    func stepType(_ feature: Feature) -> String {
        if case .split(let s) = feature.kind { return s.stepTitle }
        return feature.typeName
    }

    /// What the pointer is over, for the status bar.
    func title(of pick: PickID) -> String? {
        if let id = constructionPlane(of: pick) { return featureName(id) }
        return faceRef(pick).map(faceName) ?? edgeRef(of: pick).map(edgeName)
    }

    /// An axis a plane turns about, as the Inspector and the tool's panel say it.
    func axisName(_ axis: PatternAxis) -> String {
        switch axis {
        case .x: return "X axis"
        case .y: return "Y axis"
        case .z: return "Z axis"
        case .edge(let e): return edgeName(e)
        case .cylinder(let f): return "Round face of \(bodyName(f.body))"
        }
    }

    /// "XY plane", "Plane1" (a construction plane) or "Face of Body1".
    func planeName(_ plane: PlaneRef) -> String {
        switch plane {
        case .xy: return "XY plane"
        case .xz: return "XZ plane"
        case .yz: return "YZ plane"
        case .face(let f): return faceName(f)
        case .plane(let id): return featureName(id)
        }
    }
}

extension SplitFeature {
    /// The name of the tool that made this step: one kind of step does both.
    var stepTitle: String { tool == .parts ? DesignTool.separateTitle : DesignTool.split.rawValue }
}
