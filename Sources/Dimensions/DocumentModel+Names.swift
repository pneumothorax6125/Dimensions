// Names of features and planes, as the panels and messages say them. Shared by the Mac and the iPad app.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation

extension DocumentModel {
    func featureName(_ id: FeatureID) -> String { document.features.first { $0.id == id }?.name ?? "missing" }

    /// A body as the browser lists it. (A new name needs no rebuild, so what was built last can still have the old one.)
    func bodyName(_ id: FeatureID) -> String { document.bodyNames[id] ?? meshes.first { $0.id == id }?.name ?? featureName(id) }

    /// The part's name: its file's, without the ending, else the one it was given before it had a file.
    var partName: String { fileURL?.deletingPathExtension().lastPathComponent ?? unsavedName ?? "Untitled" }

    #if os(macOS)
    /// Names a part that has no file yet, for its tab, the Save panel and its exports.
    func namePart(_ name: String) {
        unsavedName = name
        nameHostDocument(name)
    }
    #endif

    static let everyBodyHidden = AlertInfo(title: "Every body is hidden", message: "Show the bodies you want, then try again.")

    /// A face by where it is: "Top face of Box1", "Round face of Peg". The kernel's own name says nothing to a person. With
    /// `before`, as that step found it (a shell takes the faces it opens away). One that is gone is only "Face of Box1".
    func faceName(_ face: FaceRef, before step: FeatureID? = nil) -> String {
        let body = step.flatMap { result?.featureInputs[$0]?[face.body] } ?? result?.body(face.body)
        let place = body.flatMap { Self.facePlace(face.face, of: $0) }
        return (place.map { "\($0) face" } ?? "Face") + " of \(bodyName(face.body))"
    }

    /// Where a face of a body is: which way it looks, or that it is round. Nil when the body has no such face.
    private static func facePlace(_ face: String, of body: KBody) -> String? {
        if let n = (try? body.faceFrame(face))?.normal {
            if n.z > 0.999 { return "Top" }
            if n.z < -0.999 { return "Bottom" }
            if n.x > 0.999 { return "Right" }
            if n.x < -0.999 { return "Left" }
            if n.y > 0.999 { return "Back" }
            if n.y < -0.999 { return "Front" }
            return "Slanted"
        }
        if (try? body.faceCylinder(face)) != nil { return "Round" }
        return body.faceNames.contains(face) ? "Curved" : nil
    }

    /// An edge by its number on the body: "Edge 3 of Box1". One that is gone is only "Edge of Box1".
    func edgeName(_ edge: EdgeRef, before step: FeatureID? = nil) -> String {
        let body = step.flatMap { result?.edgeFeatureInputs[$0]?[edge.body] ?? result?.featureInputs[$0]?[edge.body] } ?? result?.body(edge.body)
        let number = body?.edgeNames.firstIndex(of: edge.edge).map { " \($0 + 1)" } ?? ""
        return "Edge\(number) of \(bodyName(edge.body))"
    }

    /// What kind of step this is, called what its tool is called.
    func stepType(_ feature: Feature) -> String {
        if case .split(let s) = feature.kind { return s.stepTitle }
        return feature.typeName
    }

    /// What the pointer is over, for the status bar.
    func title(of pick: PickID) -> String? {
        if let id = constructionPlane(of: pick) { return featureName(id) }
        return faceRef(pick).map { faceName($0) } ?? edgeRef(of: pick).map { edgeName($0) }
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

    /// "Floor (XY)" (as the view labels it), "Plane1" (a construction plane) or "Face of Body1".
    func planeName(_ plane: PlaneRef) -> String {
        switch plane {
        case .xy: return OriginPlane.xy.label
        case .xz: return OriginPlane.xz.label
        case .yz: return OriginPlane.yz.label
        case .face(let f): return faceName(f)
        case .plane(let id): return featureName(id)
        }
    }
}

extension SplitFeature {
    /// The name of the tool that made this step: one kind of step does both.
    var stepTitle: String { tool == .parts ? DesignTool.separateTitle : DesignTool.split.rawValue }
}
