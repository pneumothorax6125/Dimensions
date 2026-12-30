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
                (id: b.id, entry: StressJointFinder.Entry(body: b.body, surface: try StressRun.surface(of: b.body), bought: doc.isReference(b.id),
                                                             bearing: doc.isBearing(b.id, named: b.name), pivot: doc.turningBolt(b.id)))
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
                for f in o.forces {
                    print("PROBE   force \(f.part) \(f.onto.map { "on \($0)" } ?? "where fixed"): \(f.newtons.map { String(format: "%.2f", $0) }.joined(separator: ", ")) N")
                }
                for p in o.parts {
                    print(String(format: "PROBE   %@ moves at most %.3f mm", p.name, p.nodes.reduce(0) { max($0, simd_length(o.result.displacement[$1])) }))
                }
                if o.byFriction { print("PROBE   held by a little friction") }
                // STRENGTH_AT="98,0,120;…": the stress tensor at the node nearest to each place, and how far it moves.
                for place in (ProcessInfo.processInfo.environment["STRENGTH_AT"] ?? "").split(separator: ";") {
                    let c = place.split(separator: ",").compactMap { Double($0) }
                    guard c.count == 3, let n = o.mesh.nodes.indices.min(by: { simd_distance(o.mesh.nodes[$0], SIMD3(c[0], c[1], c[2])) < simd_distance(o.mesh.nodes[$1], SIMD3(c[0], c[1], c[2])) })
                    else { continue }
                    let s = o.result.nodeStress[n]
                    print(String(format: "PROBE   at %@ (%@): von Mises %.3f, xx %.3f yy %.3f zz %.3f xy %.3f yz %.3f zx %.3f, moves %@", "\(place)", "\(o.mesh.nodes[n])", s.vonMises, s.xx, s.yy, s.zz, s.xy, s.yz, s.zx,
                                 "\(o.result.displacement[n])"))
                    // What the joints push with within 1 mm of there.
                    for (t, forces) in o.result.tieForces.enumerated() {
                        for (m, f) in forces.sorted(by: { $0.key < $1.key }) where simd_length(f) > 0.05 && simd_distance(o.mesh.nodes[Int(m)], o.mesh.nodes[n]) < 1 {
                            print(String(format: "PROBE     joint %d at %@: %.2f %.2f %.2f N", t, "\(o.mesh.nodes[Int(m)])", f.x, f.y, f.z))
                        }
                    }
                }
                guard let k = o.weakestNode, let p = o.part(ofNode: k) else { continue }
                let s = o.result.nodeStress[k]
                print(String(format: "PROBE   weakest at %@, %.2f MPa, across layers %.2f MPa, largest move %.3f mm, %d elements", "\(o.mesh.nodes[k])", p.material.equivalent(s),
                             StressRun.layerDemand(s, up: p.layersUp), o.result.maxDisplacement, o.mesh.elements.count))
                // STRENGTH_NEAR=4: the nodes that near the weakest one, the most worked first, and the elements round each.
                if let r = ProcessInfo.processInfo.environment["STRENGTH_NEAR"].flatMap(Double.init) {
                    let near = o.mesh.nodes.indices.filter { simd_distance(o.mesh.nodes[$0], o.mesh.nodes[k]) < r }
                        .sorted { p.material.equivalent(o.result.nodeStress[$0]) > p.material.equivalent(o.result.nodeStress[$1]) }
                    for n in near.prefix(12) {
                        let round = o.mesh.elements.filter { $0.n.contains(UInt32(n)) }.map { e in
                            let q = (0..<4).map { o.mesh.nodes[Int(e.n[$0])] }
                            let volume = simd_dot(q[1] - q[0], simd_cross(q[2] - q[0], q[3] - q[0])) / 6
                            let longest = (0..<4).flatMap { i in (0..<i).map { simd_distance(q[i], q[$0]) } }.max()!
                            return String(format: "%.4f/%.3f", volume, 8.485 * volume / (longest * longest * longest))
                        }
                        print("NEAR \(o.mesh.nodes[n]) \(p.material.equivalent(o.result.nodeStress[n])) moved \(o.result.displacement[n]) elements (volume/shape) \(round.prefix(14))")
                    }
                }
                // On the outside alone: what the walls carry, without the infill's own.
                let outside = Set(o.mesh.boundary.flatMap { $0.n.map(Int.init) }).subtracting(o.heldNodes)
                if let w = outside.max(by: { p.material.equivalent(o.result.nodeStress[$0]) < p.material.equivalent(o.result.nodeStress[$1]) }) {
                    print(String(format: "PROBE   most on the outside %.2f MPa at %@", p.material.equivalent(o.result.nodeStress[w]), "\(o.mesh.nodes[w])"))
                }
            }
        }
    }
}
