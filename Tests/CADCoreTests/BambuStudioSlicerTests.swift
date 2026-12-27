// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import Foundation
import Testing
@testable import CADCore

/// Slicing with the user's own Bambu Studio: its presets flattened into the files its command line wants, and the real slicer
/// run on a small box when it is installed.
@Suite struct BambuStudioSlicerTests {
    static let bambuInstalled = FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app")

    /// Print shows the reason in its panel: Bambu Studio's sentence, not the log line it stands in.
    @Test func aRefusalIsSaidInItsOwnWordsWithoutTheLog() {
        let log = "There are some incorrect slicing parameters in the 3mf.\n"
            + "[2026-12-27 01:15:30.260571] [0x00000001ef4f3f80] [error]   [BambuStudio.cpp:8031 run] got error when validate: The spiral vase mode does not work when an object contains more than one materials."
        #expect(BambuStudioSlicerError.failed(status: 205, message: log).localizedDescription
            == "Bambu Studio could not slice the part: The spiral vase mode does not work when an object contains more than one materials.")
        #expect(BambuStudioSlicerError.failed(status: 156, message: "Failed slicing the model.").localizedDescription
            == "Bambu Studio could not slice the part (exit 156). Failed slicing the model.")
    }

    /// A box of the given size with one corner at the origin, as a binary STL.
    static func boxSTL(_ w: Float, _ d: Float, _ h: Float) -> Data {
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x * w, y * d, z * h) }
        var triangles: [[SIMD3<Float>]] = []
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ e: SIMD3<Float>) {
            triangles.append([a, b, c]); triangles.append([a, c, e])
        }
        quad(p(0, 0, 0), p(0, 1, 0), p(1, 1, 0), p(1, 0, 0))
        quad(p(0, 0, 1), p(1, 0, 1), p(1, 1, 1), p(0, 1, 1))
        quad(p(0, 0, 0), p(1, 0, 0), p(1, 0, 1), p(0, 0, 1))
        quad(p(0, 1, 0), p(0, 1, 1), p(1, 1, 1), p(1, 1, 0))
        quad(p(0, 0, 0), p(0, 0, 1), p(0, 1, 1), p(0, 1, 0))
        quad(p(1, 0, 0), p(1, 1, 0), p(1, 1, 1), p(1, 0, 1))
        var data = Data(count: 80)
        withUnsafeBytes(of: UInt32(triangles.count).littleEndian) { data.append(contentsOf: $0) }
        for t in triangles {
            // The normal is left at zero: slicers work it out from the corners' order.
            for v in [SIMD3<Float>()] + t { for f in [v.x, v.y, v.z] { withUnsafeBytes(of: f.bitPattern.littleEndian) { data.append(contentsOf: $0) } } }
            data.append(contentsOf: [0, 0])
        }
        return data
    }

    private func write(_ object: Any, _ path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    @Test func thePickedPresetsAreRead() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bambu-\(UUID().uuidString)")
        try write(["presets": ["machine": "M", "process": "P", "filaments": ["F1", "F2"]]], "BambuStudio.conf", in: root)
        #expect(BambuStudioSlicer.selectedPresets(in: root) == .init(machine: "M", process: "P", filaments: ["F1", "F2"]))
    }

    @Test func aProfileIsFlattenedThroughItsParentsAndIncludes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bambu-\(UUID().uuidString)")
        try write(["name": "base", "line_width": "0.42", "wall_loops": "2", "top_shell_layers": "3"], "system/BBL/process/base.json", in: root)
        try write(["name": "tmpl", "top_shell_layers": "5"], "system/BBL/process/sub/tmpl.json", in: root)
        try write(["name": "0.20mm", "inherits": "base", "include": ["tmpl"], "wall_loops": "3"], "system/BBL/process/0.20mm.json", in: root)
        try write(["name": "Mine", "inherits": "0.20mm", "from": "User", "line_width": "0.45"], "user/123/process/Mine.json", in: root)
        let p = try BambuStudioSlicer.resolvedProfile(.process, named: "Mine", in: root)
        #expect(p["name"] as? String == "Mine")
        #expect(p["inherits"] == nil && p["include"] == nil)
        #expect(p["line_width"] as? String == "0.45")
        #expect(p["wall_loops"] as? String == "3")
        #expect(p["top_shell_layers"] as? String == "5")
        #expect(throws: BambuStudioSlicerError.profileNotFound(kind: "process", name: "Nope")) {
            try BambuStudioSlicer.resolvedProfile(.process, named: "Nope", in: root)
        }
    }

    @Test func aMissingBambuStudioIsAClearError() async throws {
        let stl = FileManager.default.temporaryDirectory.appendingPathComponent("box-\(UUID().uuidString).stl")
        try Self.boxSTL(10, 10, 10).write(to: stl)
        let app = URL(fileURLWithPath: "/nowhere/BambuStudio.app")
        await #expect(throws: BambuStudioSlicerError.notInstalled(app.path)) {
            _ = try await BambuStudioSlicer.slice(stl: stl, app: app)
        }
    }

    @Test(.enabled(if: bambuInstalled)) func slicesABoxWithTheRealBambuStudio() async throws {
        let stl = FileManager.default.temporaryDirectory.appendingPathComponent("box-\(UUID().uuidString).stl")
        try Self.boxSTL(20, 20, 10).write(to: stl)
        defer { try? FileManager.default.removeItem(at: stl) }
        let out = try await BambuStudioSlicer.slice(stl: stl)
        defer { try? FileManager.default.removeItem(at: out.folder) }
        let t = try GCodeToolpaths(contentsOf: out.gcode)
        // The most common bead height is the layer height; a bridge is laid thicker and says so with its own height.
        var tally: [Float: Int] = [:]
        for h in t.heights { tally[h, default: 0] += 1 }
        let layerHeight = tally.max { $0.value < $1.value }?.key ?? 0
        #expect(layerHeight > 0.05)
        // 10 mm at the picked process's layer height, give or take a first layer of its own height.
        #expect(abs(Double(t.layerCount) - 10 / Double(layerHeight)) <= 1)
        #expect(t.features.contains(.outerWall))
        #expect(t.features.contains(.topSurface))
        let topZ = (0..<t.count).filter { t.features[$0] == .topSurface }.map { t[$0].end.z }.max() ?? 0
        #expect(abs(topZ - 10) < 0.01)
        let outer = (0..<t.count).filter { t.features[$0] == .outerWall }
        let xs = outer.map { t[$0].end.x }
        // The outer wall's centreline sits half a line inside the 20 mm sides (above the first layer, whose lines are wider).
        #expect(abs((xs.max()! - xs.min()!) - (20 - t.widths[outer.last!])) < 0.05)
        #expect(t.seams().count >= t.layerCount)
    }

    @Test(.enabled(if: bambuInstalled)) func aSliceThatRunsOverTimeIsStopped() async throws {
        let stl = FileManager.default.temporaryDirectory.appendingPathComponent("box-\(UUID().uuidString).stl")
        try Self.boxSTL(20, 20, 10).write(to: stl)
        defer { try? FileManager.default.removeItem(at: stl) }
        await #expect(throws: BambuStudioSlicerError.timedOut(seconds: 0.001)) {
            _ = try await BambuStudioSlicer.slice(stl: stl, timeout: .milliseconds(1))
        }
    }

    /// The time limit holds while every task thread is busy (meshing, the kernel, other work that blocks): the timer was a
    /// task of its own, which only began once a thread came free, by when the slice had finished and the timer was dropped.
    @Test(.enabled(if: bambuInstalled)) func aSliceIsStoppedOnTimeWhileEveryTaskThreadIsBusy() async throws {
        let stl = FileManager.default.temporaryDirectory.appendingPathComponent("box-\(UUID().uuidString).stl")
        try Self.boxSTL(20, 20, 10).write(to: stl)
        defer { try? FileManager.default.removeItem(at: stl) }
        let slicing = Task.detached { try await BambuStudioSlicer.slice(stl: stl, timeout: .milliseconds(1)) }
        // Every task thread blocked for longer than the slice takes, from just after the slice began.
        let blockers = (0..<ProcessInfo.processInfo.activeProcessorCount * 2).map { _ in
            Task.detached { usleep(8_000_000) }
        }
        let result = await slicing.result
        for b in blockers { await b.value }
        #expect(throws: BambuStudioSlicerError.timedOut(seconds: 0.001)) { try result.get() }
    }

    /// The part is put on the middle of the bed before slicing, so Bambu Studio need not arrange (and turn) it.
    @Test func aPartThatFitsIsMovedToTheMiddleOfTheBed() throws {
        let bed = ["0x0", "180x0", "180x180", "0x180"]
        let moved = try #require(BambuStudioSlicer.centred(stl: Self.boxSTL(20, 30, 10), onBed: bed))
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        moved.withUnsafeBytes { raw in
            for t in 0..<12 {
                for k in 0..<3 {
                    let at = 84 + 50 * t + 12 + 12 * k
                    let p = SIMD3((0..<3).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at + 4 * $0, as: UInt32.self))) })
                    lo = pointwiseMin(lo, p)
                    hi = pointwiseMax(hi, p)
                }
            }
        }
        let wantLo = SIMD3<Float>(80, 75, 0), wantHi = SIMD3<Float>(100, 105, 10)
        #expect(((lo - wantLo) * (lo - wantLo)).sum() < 1e-6 && ((hi - wantHi) * (hi - wantHi)).sum() < 1e-6, "\(lo) to \(hi)")
        // Too long for the bed as it stands, or not a binary STL: left for Bambu Studio to arrange.
        #expect(BambuStudioSlicer.centred(stl: Self.boxSTL(200, 30, 10), onBed: bed) == nil)
        #expect(BambuStudioSlicer.centred(stl: Data("solid box".utf8), onBed: bed) == nil)
    }

    /// Times a real slice of the STL in SLICE_MEASURE_STL; it runs only when that is set.
    @Test(.enabled(if: bambuInstalled && ProcessInfo.processInfo.environment["SLICE_MEASURE_STL"] != nil))
    func measure() async throws {
        let stl = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SLICE_MEASURE_STL"]!)
        let out = try await BambuStudioSlicer.slice(stl: stl)
        defer { try? FileManager.default.removeItem(at: out.folder) }
        let start = Date()
        let t = try GCodeToolpaths(contentsOf: out.gcode)
        let parse = Date().timeIntervalSince(start)
        let size = (try? FileManager.default.attributesOfItem(atPath: out.gcode.path)[.size] as? Int) ?? 0
        let v = t.visible
        var perFeature: [GCodeToolpaths.Feature: Int] = [:]
        for f in t.features { perFeature[f, default: 0] += 1 }
        print("MEASURE slice \(String(format: "%.1f", out.seconds)) s, G-code \(size / 1024) KB, parse \(String(format: "%.3f", parse)) s, "
              + "\(t.layerCount) layers, \(t.count) segments, \(v.count) visible, \(t.seams().count) seams")
        print("MEASURE per feature \(perFeature.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
        #expect(t.count > 0)
    }
}
#endif
