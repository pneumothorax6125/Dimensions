// Where something sits on a face: its two fields, named by the way they go.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI
import simd

/// What the two directions of a face are called. A face's own directions follow how its body was made, so the first one can
/// run up a wall: "X" for a height is no help in finding a spot.
struct FaceAxisNames: Equatable {
    var u: String
    var v: String
    /// The first direction runs up: the level one is listed before it.
    var upFirst = false

    init(u: String, v: String, upFirst: Bool = false) { self.u = u; self.v = v; self.upFirst = upFirst }

    init(_ frame: Frame) {
        self.init(u: Self.name(of: frame.xAxis), v: Self.name(of: frame.yAxis),
                  upFirst: abs(frame.xAxis.z) > 1e-6 && abs(frame.yAxis.z) < 1e-6)
    }

    /// The axis it runs along ("−X": the other way); on a slope, which way it goes.
    private static func name(of d: SIMD3<Double>) -> String {
        for (axis, along) in [("X", d.x), ("Y", d.y), ("Z", d.z)] where abs(along) > 1 - 1e-6 { return along > 0 ? axis : "−" + axis }
        return abs(d.z) < 1e-6 ? "Across" : d.z > 0 ? "Up the slope" : "Down the slope"
    }
}

/// The two fields of a place on a face or a plane, the level one first.
struct PositionRows<T>: View {
    let edit: FeatureEdit<T>
    let names: FaceAxisNames
    let action: String
    let u: String
    let v: String
    let setU: (inout T, String) -> Void
    let setV: (inout T, String) -> Void

    /// `frame`: the directions u and v go in; nil while the face can't be found.
    init(_ edit: FeatureEdit<T>, on frame: Frame?, _ action: String, u: String, v: String,
         setU: @escaping (inout T, String) -> Void, setV: @escaping (inout T, String) -> Void) {
        self.edit = edit
        names = frame.map { FaceAxisNames($0) } ?? FaceAxisNames(u: "X", v: "Y")
        self.action = action
        self.u = u
        self.v = v
        self.setU = setU
        self.setV = setV
    }

    var body: some View {
        if names.upFirst {
            edit.row(names.v, v, action, setV)
            edit.row(names.u, u, action, setU)
        } else {
            edit.row(names.u, u, action, setU)
            edit.row(names.v, v, action, setV)
        }
    }
}

extension DocumentModel {
    /// The directions of the face a step is placed on, as it was before the step.
    func placeFrame(_ id: FeatureID, on face: FaceRef) -> Frame? { holeFace(id, HoleFeature(face: face, u: "0 mm", v: "0 mm")) }
}

extension PatternFeature {
    /// Straight or around. The axis comes along: rows go over the bed and rings go round the upright axis, unless another
    /// axis was chosen.
    mutating func change(to kind: PatternKind) {
        guard kind != self.kind else { return }
        self.kind = kind
        spacing = kind == .linear ? "20 mm" : "360 deg"
        if kind == .linear, axis == .z { axis = .x } else if kind == .circular, axis == .x { axis = .z }
    }
}
