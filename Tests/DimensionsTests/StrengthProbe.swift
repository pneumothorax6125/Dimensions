// Not a test of its own: runs the strength tests of a saved part, solid and as printed, and prints what they come to, to be compared with a
// calculation by hand. STRENGTH_PROBE=/path/part.dimensions swift test --filter StrengthProbe
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADStress
import Foundation
import simd
import Testing
@testable import CADKernel
@testable import Dimensions

@Suite struct StrengthProbe {
    static var path: String? { ProcessInfo.processInfo.environment["STRENGTH_PROBE"] }

    @Test(.enabled(if: path != nil)) func run() throws {
        var doc = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: Self.path!)))
        // STRENGTH_TESTS=/path/other.dimensions: the tests of that part, run on this one.
        if let other = ProcessInfo.processInfo.environment["STRENGTH_TESTS"] {
            doc.stressTests = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: other))).stressTests
        }
        let built = Regenerator.regenerate(doc)
        #expect(built.errors.isEmpty, "\(built.errors)")
        let bodies = built.bodies.map { (body: $0, filament: doc.bodyFilaments[$0.id]) }
        // STRENGTH_JOINTS=1: how the bodies hang together.
        if ProcessInfo.processInfo.environment["STRENGTH_JOINTS"] != nil {
            let entries = try built.bodies.map { b in
                (id: b.id, entry: StressJointFinder.Entry(body: b.body, surface: try StressRun.surface(of: b.body), bought: doc.isReference(b.id)))
            }
            let finder = StressJointFinder(entries, threads: []), names = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.entry.surface.names) })
            let found = try finder.gather(entries.map(\.id), anchored: { _ in true })
            for j in found.joints {
                print("JOINT \(j.body) \(names[j.body]![Int(j.face)]) onto \(j.onto) \(names[j.onto]![Int(j.ontoFace)]) gap \(j.gap) \(j.contact.map { "\($0)" } ?? "glued")")
            }
            for (i, a) in built.bodies.enumerated() {
                for b in built.bodies.dropFirst(i + 1) { print("APART \(a.id) \(b.id) \(try a.body.distance(.body, to: b.body, .body))") }
            }
        }
        // STRENGTH_TEST="Test 1": only that one.
        for test in doc.stressTests where ProcessInfo.processInfo.environment["STRENGTH_TEST"].map({ $0 == test.name }) ?? true {
            // The infill's share is its square; `stiff` gives it the whole 15 %, the most it can be (straight along its walls).
            var stiff = PrintFill(nil)
            stiff.infill = stiff.infill.squareRoot()
            var gyroid = PrintFill(nil)
            (gyroid.uprightInfill, gyroid.infillLines, gyroid.gyroid) = (false, [], true)
            for (name, fill) in [("solid", nil), ("2 walls, 15 %", PrintFill(nil)), ("infill at its stiffest", stiff), ("gyroid", gyroid),
                                 ("Bambu Studio's settings", PrintFill(BambuStudioProcess.read()))] as [(String, PrintFill?)]
            // STRENGTH_FILL=solid: only that one.
            where ProcessInfo.processInfo.environment["STRENGTH_FILL"].map({ name.contains($0) }) ?? true {
                let clock = ContinuousClock(), began = clock.now
                defer { print("PROBE   took \(clock.now - began)") }
                // STRENGTH_UP=0,1,0: every body printed with that way up.
                let way = (ProcessInfo.processInfo.environment["STRENGTH_UP"] ?? "").split(separator: ",").compactMap { Double($0) }
                let ups = way.count == 3 ? Dictionary(uniqueKeysWithValues: bodies.map { ($0.body.id, SIMD3(way[0], way[1], way[2])) }) : [:]
                let o = try StressRun.run(test, document: doc, bodies: bodies, layersUp: ups, fill: fill, onDesk: test.held.isEmpty)
                for p in o.parts {
                    print(String(format: "PROBE %@ | %@ | %@: along %.2f, layers %.2f, up %@, stress where held %.2f MPa", test.name, name, p.name, p.margin, p.layerMargin,
                                 "\(p.layersUp)", p.heldStress))
                }
                guard let k = o.weakestNode, let p = o.part(ofNode: k) else { continue }
                let s = o.result.nodeStress[k]
                print(String(format: "PROBE   weakest at %@, %.2f MPa, across layers %.2f MPa, largest move %.3f mm, %d elements", "\(o.mesh.nodes[k])", p.material.equivalent(s),
                             StressRun.layerDemand(s, up: p.layersUp), o.result.maxDisplacement, o.mesh.elements.count))
                // On the outside alone: what the walls carry, without the infill's own.
                let outside = Set(o.mesh.boundary.flatMap { $0.n.map(Int.init) }).subtracting(o.heldNodes)
                if let w = outside.max(by: { p.material.equivalent(o.result.nodeStress[$0]) < p.material.equivalent(o.result.nodeStress[$1]) }) {
                    print(String(format: "PROBE   most on the outside %.2f MPa at %@", p.material.equivalent(o.result.nodeStress[w]), "\(o.mesh.nodes[w])"))
                }
            }
        }
    }
}
