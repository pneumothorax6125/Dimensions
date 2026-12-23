// What each Render quality costs on this Mac: GPU time per frame, ray tracing speed, CPU, memory and heat, written as a table.
// Runs only when BENCHMARK_DIR is set (it takes minutes and checks nothing):
//   BENCHMARK_DIR=/path/to/dir [SHOWCASE_PART=/path/to/part.dimensions] swift test --filter RenderBenchmarkTests
// Without SHOWCASE_PART it measures the Mac mini stand in ~/Documents. It writes render-benchmark.md and render-benchmark.json.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Metal
import Testing
import simd
@testable import Dimensions

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["BENCHMARK_DIR"] != nil))
@MainActor struct RenderBenchmarkTests {
    /// One measured case: a quality, with or without the printed look, at one view size.
    struct Case: Codable {
        var quality: String
        var printedLook: Bool
        var viewSize: String
        var pixels: String
        /// Raster frames (Fast, Studio, and Ray Traced's stand-in while the view moves): GPU ms per frame.
        var frames: Int
        var gpuMedianMs: Double
        var gpuP95Ms: Double
        /// Ray Traced, once the view is still: GPU ms per sample per pixel, and seconds from the view stopping to 64 and 128
        /// samples and to the tracer resting.
        var msPerSample: Double?
        var samplesPerSecond: Double?
        var secondsTo64: Double?
        var secondsTo128: Double?
        var secondsToStop: Double?
        var samples: Int?
        var cpuPercent: Double
        var memoryPeakMB: Double
        var thermalStart: String
        var thermalEnd: String
    }

    struct Report: Codable {
        var date: String
        var machine: String
        var gpu: String
        var system: String
        var part: String
        var lowPowerMode: Bool
        var beadSegments: Int
        var cases: [Case]
    }

    private static let rasterFrames = 60
    private static let traceCap = 128

    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<4000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "?" }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(Int((Double(sorted.count - 1) * p).rounded()), sorted.count - 1)]
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    private static var heat: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .critical: "Critical"
        case .serious: "Serious"
        @unknown default: "Serious"
        }
    }

    /// CPU seconds this process has used so far, user and system, all threads.
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// The process's memory in bytes, as Activity Monitor shows it; 0 if it cannot be read.
    private static func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    @Test func benchmark() async throws {
        let dir = ProcessInfo.processInfo.environment["BENCHMARK_DIR"]!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = ProcessInfo.processInfo.environment["SHOWCASE_PART"] ?? NSHomeDirectory() + "/Documents/Mac mini Stand.simplmaker"
        let model = DocumentModel(document: try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: path))))
        try await settle(model)
        let bounds = try #require(model.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2
        let count = model.visibleMeshes.count
        let green = SIMD4<Float>(0, Float(0xAE) / 255, Float(0x42) / 255, 1)
        let printLook = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        // The printed look's real beads, sliced once by Bambu Studio (not timed): without it the drawn print look stands in.
        var beads: [PrintedBeads?] = []
        if FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app") {
            beads = try await PrintedRenderTests.slice(model, inside: Set(model.visibleMeshes.map(\.id)))
        }
        let segments = beads.reduce(0) { $0 + ($1?.mesh.outerSegments ?? 0) + ($1?.mesh.innerSegments ?? 0) }

        var cases: [Case] = []
        for printed in [false, true] {
            for size in [NSSize(width: 1000, height: 700), NSSize(width: 2000, height: 1400)] {
                for quality in RenderSettings.Quality.allCases {
                    let result = try await measure(model, quality: quality, printed: printed, size: size, beads: beads, printLook: printLook,
                                                   centre: centre, distance: Float(simd_length(bounds.max - bounds.min) * 1.6),
                                                   count: count, colour: green)
                    Swift.print("BENCHMARK \(result.quality) printed \(printed) \(result.pixels): GPU \(String(format: "%.2f", result.gpuMedianMs)) ms "
                                + "median, \(String(format: "%.2f", result.gpuP95Ms)) p95" + (result.msPerSample.map {
                                    String(format: "; %.2f ms/sample, 128 spp at %.2f s, stop at %.2f s", $0, result.secondsTo128 ?? -1, result.secondsToStop ?? -1)
                                } ?? ""))
                    cases.append(result)
                }
            }
        }

        let formatter = ISO8601DateFormatter()
        let report = Report(date: formatter.string(from: Date()), machine: "\(Self.sysctl("hw.model")), \(Self.sysctl("machdep.cpu.brand_string"))",
                            gpu: MTLCreateSystemDefaultDevice()?.name ?? "?", system: ProcessInfo.processInfo.operatingSystemVersionString,
                            part: URL(fileURLWithPath: path).lastPathComponent, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                            beadSegments: segments, cases: cases)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: URL(fileURLWithPath: dir + "/render-benchmark.json"))
        try Self.markdown(report).write(toFile: dir + "/render-benchmark.md", atomically: true, encoding: .utf8)
    }

    /// Draws one case: a still picture first (so the room, the beads and the acceleration structures are made before the clock
    /// starts), then raster frames with the camera nudged each time, as when orbiting; at Ray Traced, then a stop and the refining.
    private func measure(_ model: DocumentModel, quality: RenderSettings.Quality, printed: Bool, size: NSSize, beads: [PrintedBeads?],
                         printLook: Renderer.PrintLook, centre: SIMD3<Float>, distance: Float, count: Int,
                         colour: SIMD4<Float>) async throws -> Case {
        let thermalStart = Self.heat
        var settings = RenderSettings.fresh
        settings.apply(quality)
        settings.printedLook = printed
        let (_, renderer, view) = try await RenderViewTests().render(
            model, name: "benchmark", settings: settings, grid: false, size: size, yaw: -.pi / 3, pitch: 0.5, orthographic: false,
            distance: distance, materials: Array(repeating: 4, count: count), colors: Array(repeating: colour, count: count),
            roughness: Array(repeating: -1, count: count), target: centre,
            printLook: printLook, sketches: false, printedBeads: printed ? beads : [], traceSamples: quality == .rayTraced ? 8 : nil)
        renderer.traceExport = nil
        renderer.viewTraceTarget = Self.traceCap
        var peak = Self.footprintBytes()
        let cpuStart = Self.cpuSeconds(), wallStart = Self.now

        // Raster frames, each waited for, so its GPU time is its own.
        var times: [Double] = []
        for i in 0..<Self.rasterFrames {
            renderer.camera.yaw += i.isMultiple(of: 2) ? 0.002 : -0.002
            let before = renderer.gpuFrames
            view.draw(view.bounds)
            let deadline = Self.now + 3
            while renderer.gpuFrames == before, Self.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
            times.append(renderer.lastGPUSeconds * 1000)
            peak = max(peak, Self.footprintBytes())
        }

        var result = Case(quality: quality.title, printedLook: printed, viewSize: "\(Int(size.width))×\(Int(size.height))",
                          pixels: "\(Int(view.drawableSize.width))×\(Int(view.drawableSize.height))", frames: times.count,
                          gpuMedianMs: Self.percentile(times, 0.5), gpuP95Ms: Self.percentile(times, 0.95), cpuPercent: 0,
                          memoryPeakMB: 0, thermalStart: thermalStart, thermalEnd: "")

        if quality == .rayTraced, let tracer = renderer.pathTracer {
            // The view stops: from here it refines in place, frame after frame, to the cap.
            renderer.camera.yaw += 0.01
            let stopped = Self.now
            view.draw(view.bounds)
            var perSample: [Double] = [], lastPasses = tracer.passCount
            var at64: Double?, at128: Double?
            while renderer.traceRedrawPending, Self.now - stopped < 60 {
                view.draw(view.bounds)
                tracer.waitUntilDone()
                if tracer.passCount != lastPasses, tracer.lastPassSamples > 0 {
                    perSample.append(tracer.lastPassSeconds / Double(tracer.lastPassSamples))
                    lastPasses = tracer.passCount
                }
                if at64 == nil, tracer.sampleCount >= 64 { at64 = Self.now - stopped }
                if at128 == nil, tracer.sampleCount >= 128 { at128 = Self.now - stopped }
                peak = max(peak, Self.footprintBytes())
                try await Task.sleep(for: .milliseconds(1))
            }
            let median = Self.percentile(perSample, 0.5)
            result.msPerSample = median * 1000
            result.samplesPerSecond = median > 0 ? 1 / median : nil
            result.secondsTo64 = at64
            result.secondsTo128 = at128
            result.secondsToStop = renderer.traceRedrawPending ? nil : Self.now - stopped
            result.samples = tracer.sampleCount
        }
        result.cpuPercent = (Self.cpuSeconds() - cpuStart) / max(Self.now - wallStart, 0.001) * 100
        result.memoryPeakMB = Double(peak) / 1_000_000
        result.thermalEnd = Self.heat
        return result
    }

    private static func markdown(_ r: Report) -> String {
        func f(_ v: Double?, _ format: String = "%.1f") -> String { v.map { String(format: format, $0) } ?? "–" }
        var lines = [
            "# Render benchmark",
            "",
            "\(r.part) on \(r.machine) (\(r.gpu)), \(r.system), \(r.date). Low Power Mode \(r.lowPowerMode ? "on" : "off"). "
                + "Printed look: \(r.beadSegments > 0 ? "\(r.beadSegments) bead segments sliced by Bambu Studio" : "the drawn print look (no Bambu Studio)").",
            "",
            "GPU ms/frame is the raster frame (Fast, Studio, and Ray Traced's Studio stand-in while the view moves), median and 95th "
                + "percentile of \(rasterFrames) frames with the camera nudged each time. Ray tracing starts once the view is still; its times "
                + "count from the moment the view stops (0.15 s settle included), capped at \(traceCap) samples per pixel. CPU is the app's, "
                + "in % of one core, over the whole case. Heat is macOS's thermal state; exact temperatures aren't available to apps.",
            "",
            "| Look | View (px drawn) | Quality | GPU ms/frame (median / p95) | Max fps (GPU) | ms/sample | samples/s | 64 spp | 128 spp | Stops | CPU % | Memory peak | Heat |",
            "|---|---|---|---|---|---|---|---|---|---|---|---|---|",
        ]
        for c in r.cases {
            let heat = c.thermalStart == c.thermalEnd ? c.thermalStart : "\(c.thermalStart) → \(c.thermalEnd)"
            lines.append("| \(c.printedLook ? "Printed" : "Plain") | \(c.viewSize) (\(c.pixels)) | \(c.quality) | "
                         + "\(f(c.gpuMedianMs, "%.2f")) / \(f(c.gpuP95Ms, "%.2f")) | \(f(c.gpuMedianMs > 0 ? 1000 / c.gpuMedianMs : nil, "%.0f")) | "
                         + "\(f(c.msPerSample, "%.2f")) | \(f(c.samplesPerSecond, "%.0f")) | \(f(c.secondsTo64, "%.2f s")) | "
                         + "\(f(c.secondsTo128, "%.2f s")) | \(f(c.secondsToStop, "%.2f s")) | \(f(c.cpuPercent, "%.0f")) | "
                         + "\(f(c.memoryPeakMB, "%.0f MB")) | \(heat) |")
        }
        lines += ["", "## What this means", ""] + plainEnglish(r).map { "- " + $0 }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A few lines a person can act on, worked out from the numbers.
    private static func plainEnglish(_ r: Report) -> [String] {
        func find(_ quality: String, _ printed: Bool, large: Bool) -> Case? {
            r.cases.first { $0.quality == quality && $0.printedLook == printed && $0.viewSize.hasPrefix(large ? "2000" : "1000") }
        }
        var out: [String] = []
        for large in [false, true] {
            guard let fast = find("Fast", false, large: large), let studio = find("Studio", false, large: large) else { continue }
            // A 60 Hz display gives a frame 16.7 ms; past about 12 ms of GPU the rest of the frame's work no longer fits.
            let verdict = studio.gpuMedianMs < 12 ? "both fit easily in the 16.7 ms a 60 Hz display allows, so orbiting is smooth"
                : "Studio is close to or over the 16.7 ms a 60 Hz display allows, so orbiting may drop frames"
            out.append(String(format: "At %@ pixels Fast takes %.1f ms of GPU a frame and Studio %.1f ms (%.1f× Fast); %@.", fast.pixels,
                              fast.gpuMedianMs, studio.gpuMedianMs, studio.gpuMedianMs / max(fast.gpuMedianMs, 0.01), verdict))
        }
        for printed in [false, true] {
            let small = find("Ray Traced", printed, large: false), large = find("Ray Traced", printed, large: true)
            if let small, let large, let s = small.secondsTo128, let l = large.secondsTo128 {
                out.append(String(format: "Ray Traced (%@): while you orbit it costs what Studio does; once still it traces about %.0f samples/s "
                                  + "at %@ and %.0f at %@, so a %d-sample picture takes %.1f s and %.1f s. The view's own target is %d samples, "
                                  + "about %.0f s and %.0f s at that pace (it stops after 30 s regardless); then the GPU rests.",
                                  printed ? "printed" : "plain", small.samplesPerSecond ?? 0, small.pixels, large.samplesPerSecond ?? 0, large.pixels,
                                  traceCap, s, l, Renderer.viewTraceSamples, s * Double(Renderer.viewTraceSamples) / Double(traceCap),
                                  l * Double(Renderer.viewTraceSamples) / Double(traceCap)))
            }
        }
        if let plain = find("Studio", false, large: true), let printed = find("Studio", true, large: true) {
            out.append(String(format: "The printed look's beads raise Studio's frame at %@ from %.1f ms to %.1f ms, and memory from %.0f MB to %.0f MB.",
                              plain.pixels, plain.gpuMedianMs, printed.gpuMedianMs, plain.memoryPeakMB, printed.memoryPeakMB))
        }
        let heats = Set(r.cases.flatMap { [$0.thermalStart, $0.thermalEnd] })
        out.append(heats == ["Nominal"] ? "The Mac stayed at Nominal heat through the whole run: none of the qualities made it throttle."
                   : "Heat during the run: \(heats.sorted().joined(separator: ", ")). Fair is warm; Serious or Critical means macOS slowed the Mac down, and the later rows are slower for it.")
        return out
    }
}
