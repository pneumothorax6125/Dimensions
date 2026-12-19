// Writes a stress model as a CalculiX input file: the same 10-node tetrahedra (C3D10, whose node order Tet10 uses), the same
// held degrees of freedom and the same nodal loads, so CalculiX can referee the solver in the tests.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum CalculixExport {
    /// A number as CalculiX reads it: it refuses a field longer than 20 characters, so 13 significant digits.
    static func number(_ v: Double) -> String { String(format: "%.12e", v) }

    /// `loads`: the force on each degree of freedom (3 per node), as `StressSolver.nodalForces` gives them.
    public static func input(_ model: StressModel, loads: [Double]) -> String {
        var s = "** Dimensions stress test\n*NODE, NSET=Nall\n"
        for (i, p) in model.mesh.nodes.enumerated() {
            s += "\(i + 1), \(number(p.x)), \(number(p.y)), \(number(p.z))\n"
        }
        s += "*ELEMENT, TYPE=C3D10, ELSET=Eall\n"
        for (i, e) in model.mesh.elements.enumerated() {
            let nodes: [String] = e.n.map { String($0 + 1) }
            s += "\(i + 1), " + nodes.joined(separator: ", ") + "\n"
        }
        s += "*BOUNDARY\n"
        for (i, held) in StressSolver.heldDegrees(model).enumerated() where held {
            s += "\(i / 3 + 1), \(i % 3 + 1), \(i % 3 + 1), 0.\n"
        }
        let m = model.material
        s += "*MATERIAL, NAME=Plastic\n*ELASTIC\n\(number(m.youngsModulus)), \(number(m.poisson))\n"
        s += "*SOLID SECTION, ELSET=Eall, MATERIAL=Plastic\n*STEP\n*STATIC\n*CLOAD\n"
        for (i, f) in loads.enumerated() where f != 0 {
            s += "\(i / 3 + 1), \(i % 3 + 1), \(number(f))\n"
        }
        s += "*NODE PRINT, NSET=Nall\nU\n*EL PRINT, ELSET=Eall\nS\n*END STEP\n"
        return s
    }
}
