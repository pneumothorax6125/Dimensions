// The Render view's load-and-heat meter: GPU time per frame, frames and samples per second, the app's CPU and memory, and macOS's thermal state.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Observation
import SwiftUI

/// A list of the last few events that never grows: once full, each new one takes the place of the oldest. Its storage is made
/// once, so recording an event every frame allocates nothing.
struct EventRing {
    private var times: [Double]
    private var values: [Double]
    private var next = 0
    private(set) var count = 0

    init(capacity: Int) {
        times = Array(repeating: 0, count: capacity)
        values = Array(repeating: 0, count: capacity)
    }

    mutating func append(_ value: Double, at time: Double) {
        times[next] = time
        values[next] = value
        next = (next + 1) % times.count
        count = min(count + 1, times.count)
    }

    /// How many events fall after `start`, and their values added up.
    func since(_ start: Double) -> (count: Int, sum: Double) {
        var n = 0, sum = 0.0
        for i in 0..<count where times[i] > start {
            n += 1
            sum += values[i]
        }
        return (n, sum)
    }

    mutating func removeAll() {
        count = 0
        next = 0
    }
}

/// The meter's arithmetic, apart from any clock or GPU so it can be fed made-up timings. Frames and trace passes are recorded as
/// the GPU finishes them; the readings are over the last `window` seconds, and the GPU time per frame is smoothed.
struct RenderMetrics {
    /// The span the rates and the busy share are worked out over, in seconds.
    static let window: Double = 1
    /// The readout changes at most this often, in seconds (four times a second): numbers that change faster cannot be read, and
    /// each change redraws the HUD.
    static let publishInterval: Double = 0.25
    /// How far a new frame's GPU time moves the smoothed one (1 would show every frame as it is).
    var smoothing = 0.2

    private var frames = EventRing(capacity: 512)
    private var gpuWork = EventRing(capacity: 1024)
    private var traced = EventRing(capacity: 512)
    /// GPU time of trace passes finished since the last frame: added to the frame that shows them.
    private var pendingGPU: Double = 0
    private var smoothedGPU: Double?
    private var firstEvent: Double?
    private var lastPublished = -Double.infinity
    private(set) var frameCount = 0
    /// The last frame's GPU time, its trace passes included (seconds).
    private(set) var lastFrameGPU: Double = 0
    /// Samples per pixel in the traced picture shown (0 while the raster picture stands in).
    private(set) var samplesSoFar = 0

    /// The smoothed GPU time per frame, in milliseconds (nil before the first frame).
    var gpuMilliseconds: Double? { smoothedGPU.map { $0 * 1000 } }

    /// A frame finished on the GPU, taking `gpuSeconds`. `traced`: it shows a traced picture (else the raster picture stands in).
    mutating func frameFinished(gpuSeconds: Double, traced shown: Bool, at time: Double) {
        let gpu = max(gpuSeconds, 0)
        let frame = gpu + pendingGPU
        pendingGPU = 0
        smoothedGPU = smoothedGPU.map { $0 + smoothing * (frame - $0) } ?? frame
        lastFrameGPU = frame
        frameCount += 1
        frames.append(1, at: time)
        gpuWork.append(gpu, at: time)
        if !shown { samplesSoFar = 0 }
        if firstEvent == nil { firstEvent = time }
    }

    /// A pass of `samples` samples per pixel finished on the GPU, taking `gpuSeconds`; the picture has `total` now.
    mutating func passFinished(gpuSeconds: Double, samples: Int, total: Int, at time: Double) {
        let gpu = max(gpuSeconds, 0)
        pendingGPU += gpu
        gpuWork.append(gpu, at: time)
        traced.append(Double(samples), at: time)
        samplesSoFar = total
        if firstEvent == nil { firstEvent = time }
    }

    /// The span the rates are over at `now`: the window, or less while the meter has not been on that long. The first event counts
    /// as covering a frame's time (1/60 s) before it, so 60 frames a second read as 60 from the start, not 61. The rates divide by
    /// at least a quarter of a second, so the first few frames cannot read as hundreds a second.
    private func span(now: Double) -> Double {
        guard let firstEvent else { return 0 }
        return min(Self.window, now - firstEvent + 1 / 60)
    }

    func framesPerSecond(now: Double) -> Double {
        let s = span(now: now)
        return s > 0 ? Double(frames.since(now - Self.window).count) / max(s, 0.25) : 0
    }

    /// How much of the time the GPU was working for this view: its GPU time over the wall time. An estimate, as command buffers
    /// can overlap (and other apps' work is not seen at all); never more than all of it.
    func gpuBusy(now: Double) -> Double {
        let s = span(now: now)
        return s > 0 ? min(gpuWork.since(now - Self.window).sum / max(s, 0.25), 1) : 0
    }

    func samplesPerSecond(now: Double) -> Double {
        let s = span(now: now)
        return s > 0 ? traced.since(now - Self.window).sum / max(s, 0.25) : 0
    }

    /// Whether the readout may change now (at most every `publishInterval`); if so, the time is noted.
    mutating func publishDue(now: Double) -> Bool {
        guard now - lastPublished >= Self.publishInterval - 1e-9 else { return false }
        lastPublished = now
        return true
    }

    /// Forgets everything: the meter was off, and what it saw then is no longer now.
    mutating func reset() { self = RenderMetrics() }
}

/// Where the renderer reports what the GPU finished, from whatever thread the GPU's completion handler runs on. Off, it records
/// nothing (one lock and a flag a frame).
final class RenderMeterFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var metrics = RenderMetrics()
    private var on = false

    var isOn: Bool {
        get { lock.withLock { on } }
        set {
            lock.withLock {
                if newValue && !on { metrics.reset() }
                on = newValue
            }
        }
    }

    func frameFinished(gpuSeconds: Double, traced: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock { if on { metrics.frameFinished(gpuSeconds: gpuSeconds, traced: traced, at: now) } }
    }

    func passFinished(gpuSeconds: Double, samples: Int, total: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock { if on { metrics.passFinished(gpuSeconds: gpuSeconds, samples: samples, total: total, at: now) } }
    }

    /// Reads (or, for the publish clock, changes) the metrics under the lock.
    func read<T>(_ body: (inout RenderMetrics) -> T) -> T { lock.withLock { body(&metrics) } }
}

/// The app's own load, through public calls: the CPU time it has used, and its memory as Activity Monitor's Memory column counts it.
enum ProcessLoad {
    /// CPU seconds this process has used so far, user and system, all threads.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// The process's physical footprint in bytes (what Activity Monitor shows as Memory), nil if it cannot be read.
    static func footprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
}

/// How hot the Mac runs, as macOS tells apps: its thermal state. Apps get no temperatures, only this.
enum Heat: Equatable {
    case nominal, fair, serious, critical

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        // A state a later macOS adds is past the ones known here, so it reads as hot rather than as cool.
        @unknown default: self = .serious
        }
    }

    var title: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }

    var color: Color {
        switch self {
        case .nominal: return .green
        case .fair: return .yellow
        case .serious: return .orange
        case .critical: return .red
        }
    }

    /// The HUD's tooltip: what the reading is, and what it is not.
    static let help = "Heat is macOS's thermal state; exact temperatures aren't available to apps. Nominal is cool, Fair is warm, "
        + "Serious and Critical mean the Mac slows itself down to cool off. GPU busy is an estimate from this view's own GPU time."
}

/// Samples the feed and the process a few times a second while the HUD shows, and publishes what it read. Nothing here runs per
/// frame: the renderer only writes into `feed`.
@MainActor @Observable final class RenderMeter {
    struct Readout: Equatable {
        var gpuMilliseconds: Double?
        var framesPerSecond: Double = 0
        /// 0 to 1.
        var gpuBusy: Double = 0
        var samplesPerSecond: Double = 0
        var samples = 0
        var cpuPercent: Double?
        var memoryBytes: UInt64?
        var heat = Heat.nominal
        var lowPower = false

        var gpuText: String { gpuMilliseconds.map { String(format: "%.1f ms", $0) } ?? "–" }
        var fpsText: String { String(format: "%.0f fps", framesPerSecond) }
        var busyText: String { String(format: "~%.0f %%", gpuBusy * 100) }
        var samplesText: String { "\(samples) spp · " + String(format: "%.0f/s", samplesPerSecond) }
        var cpuText: String { cpuPercent.map { String(format: "%.0f %%", $0) } ?? "–" }
        var memoryText: String {
            guard let memoryBytes else { return "–" }
            let mb = Double(memoryBytes) / 1_000_000
            return mb >= 1000 ? String(format: "%.2f GB", mb / 1000) : String(format: "%.0f MB", mb)
        }

        /// Everything in one sentence, as VoiceOver reads the HUD.
        var summary: String {
            var parts = [gpuMilliseconds.map { String(format: "GPU %.1f milliseconds a frame", $0) } ?? "GPU time not measured yet",
                         String(format: "%.0f frames a second", framesPerSecond),
                         String(format: "GPU busy about %.0f percent, an estimate", gpuBusy * 100)]
            if samples > 0 || samplesPerSecond > 0 {
                parts.append(String(format: "ray traced, %d samples so far, %.0f samples a second", samples, samplesPerSecond))
            }
            parts.append(cpuPercent.map { String(format: "app CPU %.0f percent", $0) } ?? "app CPU not measured yet")
            parts.append("memory \(memoryText.replacingOccurrences(of: "MB", with: "megabytes").replacingOccurrences(of: "GB", with: "gigabytes"))")
            parts.append("Heat \(heat.title.lowercased())")
            parts.append("Low Power Mode \(lowPower ? "on" : "off")")
            return parts.joined(separator: ", ")
        }
    }

    private(set) var readout = Readout()
    @ObservationIgnored let feed = RenderMeterFeed()
    /// How many times the readout was published (for the tests: at most four a second).
    @ObservationIgnored private(set) var publishCount = 0
    @ObservationIgnored private var lastCPU: (cpu: Double, wall: Double)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Starts recording (the HUD is shown). The heat is read at once, and again whenever macOS says it changed.
    func start() {
        guard !feed.isOn else { return }
        feed.isOn = true
        lastCPU = nil
        readout.heat = Heat(ProcessInfo.processInfo.thermalState)
        readout.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let center = NotificationCenter.default
        for name in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.readout.heat = Heat(ProcessInfo.processInfo.thermalState)
                    self?.readout.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                }
            })
        }
    }

    /// Stops recording (the HUD is hidden): the renderer's reports are dropped at once.
    func stop() {
        feed.isOn = false
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
    }

    /// Reads everything and publishes it, unless it was published less than a quarter of a second ago.
    func tick(now: Double = ProcessInfo.processInfo.systemUptime, rayTraced: Bool) {
        guard feed.read({ $0.publishDue(now: now) }) else { return }
        var next = feed.read { m in
            Readout(gpuMilliseconds: m.gpuMilliseconds, framesPerSecond: m.framesPerSecond(now: now), gpuBusy: m.gpuBusy(now: now),
                    samplesPerSecond: rayTraced ? m.samplesPerSecond(now: now) : 0, samples: rayTraced ? m.samplesSoFar : 0)
        }
        let cpu = ProcessLoad.cpuSeconds()
        if let lastCPU { next.cpuPercent = Self.cpuPercent(cpuSeconds: cpu - lastCPU.cpu, wallSeconds: now - lastCPU.wall) ?? readout.cpuPercent }
        lastCPU = (cpu, now)
        next.memoryBytes = ProcessLoad.footprintBytes()
        next.heat = Heat(ProcessInfo.processInfo.thermalState)
        next.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        publishCount += 1
        if next != readout { readout = next }
    }

    /// CPU time over wall time, in percent of one core (as Activity Monitor counts it); nil without wall time to divide by.
    static func cpuPercent(cpuSeconds: Double, wallSeconds: Double) -> Double? {
        guard wallSeconds > 0 else { return nil }
        return max(cpuSeconds, 0) / wallSeconds * 100
    }
}
