// Writes a stress model as a CalculiX input file: the same 10-node tetrahedra (C3D10, whose node order Tet10 uses), the same
// held degrees of freedom and the same nodal loads, so CalculiX can referee the solver in the tests.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum CalculixExport {
    /// A number as CalculiX reads it: it refuses a field longer than 20 characters, so 13 significant digits.
    static func number(_ v: Double) -> String { String(format: "%.12e", v) }

    /// `loads`: the force on each degree of freedom (3 per node), as `StressSolver.nodalForces` gives them. A stiff push
    /// becomes CalculiX's own rigid body with the force on its reference node, and a tie CalculiX's own tie: both made its
    /// own way, so they referee Dimensions' links rather than repeat them.
    public static func input(_ model: StressModel, loads: [Double]) -> String {
        let mesh = model.mesh
        var s = "** Dimensions stress test\n*NODE, NSET=Nall\n"
        for (i, p) in mesh.nodes.enumerated() {
            s += "\(i + 1), \(number(p.x)), \(number(p.y)), \(number(p.z))\n"
        }
        // Each material's elements are a set of their own.
        let sets = model.materials.indices.map { m in mesh.elements.indices.filter { e in model.elementMaterial.isEmpty ? m == 0 : model.elementMaterial[e] == m } }
        for (m, set) in sets.enumerated() where !set.isEmpty {
            s += "*ELEMENT, TYPE=C3D10, ELSET=E\(m)\n"
            for e in set {
                let nodes: [String] = mesh.elements[e].n.map { String($0 + 1) }
                s += "\(e + 1), " + nodes.joined(separator: ", ") + "\n"
            }
        }
        s += "*ELSET, ELSET=Eall\n" + sets.indices.filter { !sets[$0].isEmpty }.map { "E\($0)" }.joined(separator: ", ") + "\n"

        // Stiff pushes: a reference node (where the force acts) and a rotation node each, past the mesh's own. A bearing
        // push's nodes go into the rigid body every way, where Dimensions holds them only into the wall and along the hole:
        // not a referee for that.
        var next = mesh.nodes.count + 1
        var plates: [(ref: Int, force: SIMD3<Double>)] = []
        for (k, push) in model.pushes.enumerated() {
            guard case .stiff(_, let force, let at, _) = push else { continue }
            s += "*NODE, NSET=Nref\(k)\n\(next), \(number(at.x)), \(number(at.y)), \(number(at.z))\n"
            s += "\(next + 1), \(number(at.x)), \(number(at.y)), \(number(at.z))\n"
            s += "*NSET, NSET=Rigid\(k)\n" + lines(StressSolver.stiffTies(mesh, push).map { Int($0.node) + 1 })
            s += "*RIGID BODY, NSET=Rigid\(k), REF NODE=\(next), ROT NODE=\(next + 1)\n"
            plates.append((next, force))
            next += 2
        }
        // Ties: the glued nodes as a node surface, onto the element faces (C3D10 face numbers) under the other side.
        if !model.ties.isEmpty {
            var faceOf: [[UInt32]: (Int, Int)] = [:]
            let corners = [[0, 1, 2], [0, 3, 1], [1, 3, 2], [2, 3, 0]]
            for (e, el) in mesh.elements.enumerated() {
                for (f, c) in corners.enumerated() { faceOf[c.map { el.n[$0] }.sorted()] = (e + 1, f + 1) }
            }
            for (k, tie) in model.ties.enumerated() {
                s += "*NSET, NSET=Glued\(k)\n" + lines(StressSolver.faceNodes(mesh, tie.faces).map { Int($0) + 1 })
                s += "*SURFACE, NAME=GluedS\(k), TYPE=NODE\nGlued\(k)\n*SURFACE, NAME=Onto\(k), TYPE=ELEMENT\n"
                let wanted = Set(tie.onto)
                for t in mesh.boundary where wanted.contains(t.face) {
                    if let (e, f) = faceOf[Array(t.n[0..<3]).sorted()] { s += "\(e), S\(f)\n" }
                }
                s += "*TIE, NAME=Tie\(k), POSITION TOLERANCE=\(number(tie.gap)), ADJUST=NO\nGluedS\(k), Onto\(k)\n"
            }
        }
        s += "*BOUNDARY\n"
        for (i, held) in StressSolver.heldDegrees(model).enumerated() where held {
            s += "\(i / 3 + 1), \(i % 3 + 1), \(i % 3 + 1), 0.\n"
        }
        for (m, mat) in model.materials.enumerated() where !sets[m].isEmpty {
            s += "*MATERIAL, NAME=Plastic\(m)\n*ELASTIC\n\(number(mat.youngsModulus)), \(number(mat.poisson))\n"
            s += "*SOLID SECTION, ELSET=E\(m), MATERIAL=Plastic\(m)\n"
        }
        s += "*STEP\n*STATIC\n*CLOAD\n"
        for (i, f) in loads.enumerated() where f != 0 {
            s += "\(i / 3 + 1), \(i % 3 + 1), \(number(f))\n"
        }
        for p in plates { for a in 0..<3 where p.force[a] != 0 { s += "\(p.ref), \(a + 1), \(number(p.force[a]))\n" } }
        s += "*NODE PRINT, NSET=Nall\nU\n*EL PRINT, ELSET=Eall\nS\n*END STEP\n"
        return s
    }

    /// Numbers 16 to a line, as CalculiX's sets take them.
    static func lines(_ numbers: [Int]) -> String {
        stride(from: 0, to: numbers.count, by: 16).map { numbers[$0..<min($0 + 16, numbers.count)].map(String.init).joined(separator: ", ") + "\n" }.joined()
    }
}
