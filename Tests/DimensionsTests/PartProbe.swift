// Not a test of its own: rebuilds a saved part with some sizes changed and says what every step leaves, to find the step that breaks it.
// PART_PROBE=/path/part.dimensions PART_SET="Length=120 mm;Width=60 mm" swift test --filter PartProbe
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel
@testable import Dimensions

@Suite struct PartProbe {
    static let environment = ProcessInfo.processInfo.environment
    static var path: String? { environment["PART_PROBE"] }

    @Test(.enabled(if: path != nil)) func run() throws {
        var doc = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: Self.path!)))
        for change in (Self.environment["PART_SET"] ?? "").split(separator: ";") {
            let sides = change.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let at = try #require(doc.parameters.firstIndex { $0.name == sides[0] })
            doc.parameters[at].expression = sides[1]
        }
        // PART_STEPS="a,b,c": only these steps, in this order.
        if let steps = Self.environment["PART_STEPS"]?.split(separator: ",").map(String.init) {
            doc.features = steps.compactMap { id in doc.features.first { $0.id == id } }
        }
        let cache = RegenCache()
        // PART_CHECK=1: only how long building it takes, and looking for faulty solids after that (on bodies nothing has looked at yet).
        if Self.environment["PART_CHECK"] != nil {
            let clock = ContinuousClock()
            var r = RegenResult()
            print("PROBE built in \(clock.measure { r = Regenerator.regenerate(doc) })")
            for b in r.bodies {
                var sound = false
                let took = clock.measure { sound = b.body.isValid }
                print("PROBE \(b.name), \(b.body.faceNames.count) faces: \(sound ? "sound" : "FAULTY"), looked at in \(took)")
            }
            return
        }
        // PART_STL=folder: only an STL of every finished body, and whether each mesh the app makes of it covers every face.
        if let folder = Self.environment["PART_STL"] {
            for (n, b) in Regenerator.regenerate(doc, cache: cache).bodies.enumerated() {
                let open = try [(0.05, 0.35), (0.05, 0.12), (0.02, 0.35)].compactMap { try b.body.tessellate(linearDeflection: $0.0, angularDeflection: $0.1).openFace }
                let file = URL(fileURLWithPath: folder).appendingPathComponent("\(n).stl")
                var said = "ok"
                do { try KBody.exportSTL([b.body], to: file) } catch { said = "\(error)" }
                print("PROBE \(n) \(b.name) \(String(format: "%.2f", b.body.volume)) open \(open) | \(said)")
            }
            return
        }
        for n in 1...doc.features.count {
            doc.rollback = n
            let r = Regenerator.regenerate(doc, cache: cache), f = doc.features[n - 1]
            print("PROBE \(n) \(f.name) [\(f.id)] \(r.errors[f.id] ?? "ok") | "
                + r.bodies.map { "\($0.id) \(String(format: "%.2f", $0.body.volume))\($0.body.isValid ? "" : " FAULTY")" }.joined(separator: ", "))
            // PART_SIDES=1: the ways every finished body could stand on the bed, the chosen one first.
            if Self.environment["PART_SIDES"] != nil, n == doc.features.count {
                for b in r.bodies {
                    let ways = PrintLayout.sides(of: b.body, bed: SIMD3(256, 256, 256))
                    print("SIDE \(b.id) chosen \(PrintLayout.best(ways).down)")
                    for w in ways {
                        print("SIDE \(b.id) \(w.down) hanging \(Int(w.overhang)) contact \(Int(w.contact)) height \(Int(w.height)) steady \(w.steady) fits \(w.fits)")
                    }
                }
            }
            // PART_FACES=step id: the faces of every body after that step.
            if Self.environment["PART_FACES"] == f.id {
                for b in r.bodies {
                    for name in b.body.faceNames {
                        let m = try? b.body.measure(.face(name))
                        print("FACE \(b.id) \(name) \(m.map { "\($0.geometry) area \($0.size) at \($0.centroid)" } ?? "?")")
                    }
                }
            }
        }
    }
}
