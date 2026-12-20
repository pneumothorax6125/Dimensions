// CalculiX as the referee: given the very mesh, holds and nodal loads Dimensions solves, it must give the same answers.
// Runs only where scripts/build-calculix.sh has built .build-ccx/ccx; CalculiX is never part of the app.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import simd
import CADCore
@testable import CADStress

@Suite struct CalculixRefereeTests {
    static let ccx = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build-ccx/ccx")
    static var hasCalculix: Bool { FileManager.default.isExecutableFile(atPath: ccx.path) }

    struct Answer { var displacement: [SIMD3<Double>]; var gaussVonMises: [Double] }

    /// Runs CalculiX on the model in a fresh folder and reads its .dat.
    static func calculix(_ model: StressModel) throws -> Answer {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ccx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // KEEP_CCX=1 keeps CalculiX's folder (input, output, log) to look into.
        let keep = ProcessInfo.processInfo.environment["KEEP_CCX"] != nil
        defer { if keep { print("CCX folder \(folder.path)") } else { try? FileManager.default.removeItem(at: folder) } }
        let input = CalculixExport.input(model, loads: try StressSolver.nodalForces(model))
        try input.write(to: folder.appendingPathComponent("job.inp"), atomically: true, encoding: .utf8)
        let run = Process()
        run.executableURL = ccx
        run.arguments = ["-i", "job"]
        run.currentDirectoryURL = folder
        FileManager.default.createFile(atPath: folder.appendingPathComponent("ccx.log").path, contents: nil)
        let log = try FileHandle(forWritingTo: folder.appendingPathComponent("ccx.log"))
        run.standardOutput = log
        run.standardError = log
        try run.run()
        run.waitUntilExit()
        let dat = try String(contentsOf: folder.appendingPathComponent("job.dat"), encoding: .utf8)
        return parse(dat, nodes: model.mesh.nodes.count)
    }

    static func parse(_ dat: String, nodes: Int) -> Answer {
        var u = [SIMD3<Double>](repeating: .zero, count: nodes)
        var vm: [Double] = []
        var section = ""
        for line in dat.split(separator: "\n") {
            if line.contains("displacements") { section = "u"; continue }
            if line.contains("stresses") { section = "s"; continue }
            let v = line.split(separator: " ").compactMap { Double($0.replacingOccurrences(of: "D", with: "E")) }
            if section == "u", v.count == 4, Int(v[0]) <= nodes { u[Int(v[0]) - 1] = SIMD3(v[1], v[2], v[3]) }
            if section == "s", v.count == 8 {
                // elem, point, sxx, syy, szz, sxy, sxz, syz
                vm.append(StressTensor(xx: v[2], yy: v[3], zz: v[4], xy: v[5], yz: v[7], zx: v[6]).vonMises)
            }
        }
        return Answer(displacement: u, gaussVonMises: vm)
    }

    /// `tolerance`: how far apart the worst node may be, as a share of the largest displacement (and the stress five times
    /// that). Ties are made differently in each (Dimensions' springs, CalculiX's exact equations), so they get more room.
    static func compare(_ name: String, _ model: StressModel, tolerance: Double = 1e-3) throws {
        let ours = try StressSolver.solve(model)
        let theirs = try calculix(model)
        let largest = ours.maxDisplacement
        let worst = zip(ours.displacement, theirs.displacement).map { simd_distance($0, $1) }.max() ?? .infinity
        let (a, b) = (ours.gaussVonMises.max() ?? 0, theirs.gaussVonMises.max() ?? 0)
        print("REFEREE \(name): largest displacement Dimensions \(largest), CalculiX \(theirs.displacement.map(simd_length).max() ?? 0); "
              + "worst node apart \(worst / largest * 100) %; largest von Mises Dimensions \(a), CalculiX \(b)")
        #expect(theirs.gaussVonMises.count == ours.gaussVonMises.count, "CalculiX answered for every point")
        #expect(worst < tolerance * largest)
        #expect(abs(a - b) < 5 * tolerance * b)
    }

    @Test(.enabled(if: hasCalculix)) func calculixAgreesOnTheCantilever() throws {
        let (surface, names) = TestShapes.box(SIMD3(100, 10, 10))
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 4)
        let face = { (n: String) in UInt32(m.faceNames.firstIndex(of: n)!) }
        try Self.compare("cantilever", StressModel(mesh: m, material: .steelForTests,
                                                   holds: [Hold(nodes: .faces([face("x-")]), axes: .all)],
                                                   pushes: [.force(faces: [face("x+")], total: SIMD3(0, 0, -100))]))
    }

    /// The largest stress away from the hold (what the margin goes by) is CalculiX's too, on the very mesh the app makes:
    /// at the elements' own points, leaving out those that touch the held zone.
    @Test(.enabled(if: hasCalculix)) func calculixAgreesAwayFromTheHold() throws {
        let (model, ours) = try VerificationTests.heldCantilever(size: 2.5)
        let theirs = try Self.calculix(model)
        let zone = model.heldZone()
        let away = model.mesh.elements.indices.filter { !model.mesh.elements[$0].n.contains { zone.contains(Int($0)) } }
        func peak(_ vm: [Double]) -> Double { away.flatMap { e in (0..<4).map { vm[4 * e + $0] } }.max() ?? 0 }
        let (a, b) = (peak(ours.gaussVonMises), peak(theirs.gaussVonMises))
        print("REFEREE cantilever away from the hold: Dimensions \(a) MPa, CalculiX \(b) MPa, beam 60 MPa")
        #expect(abs(a - b) < 0.01 * b)
        #expect(abs(b - 60) < 0.10 * 60)
    }

    @Test(.enabled(if: hasCalculix)) func calculixAgreesOnTheHole() throws {
        let (surface, names) = try TestShapes.plateWithHole()
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 4)
        let pull = TestShapes.faces(of: surface) { $0.x > 100 - 1e-4 }
        let end = TestShapes.faces(of: surface) { $0.x < -100 + 1e-4 }
        try Self.compare("plate with a hole", StressModel(mesh: m, material: .steelForTests,
                                                          holds: [Hold(nodes: .faces(end), axes: .all)],
                                                          pushes: [.pressure(faces: pull, mpa: -10)]))
    }
}
