// The Render view's load-and-heat meter: the sampler's arithmetic on made-up timings, the heat labels, the setting, and the HUD as VoiceOver reads it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SimplMaker

@Suite(.serialized) @MainActor struct RenderMeterTests {
    /// The GPU time a frame took is smoothed, so the readout does not flicker: the first frame sets it, a jump moves it a fifth of
    /// the way at a time, and a steady load settles on its own value.
    @Test func gpuTimeIsSmoothed() {
        var m = RenderMetrics()
        #expect(m.gpuMilliseconds == nil, "nothing measured yet")
        m.frameFinished(gpuSeconds: 0.010, traced: false, at: 1)
        #expect(abs((m.gpuMilliseconds ?? 0) - 10) < 1e-9, "the first frame sets it")
        m.frameFinished(gpuSeconds: 0.020, traced: false, at: 1.01)
        #expect(abs((m.gpuMilliseconds ?? 0) - 12) < 1e-9, "a jump moves it by the smoothing factor: \(m.gpuMilliseconds ?? -1)")
        for i in 0..<60 { m.frameFinished(gpuSeconds: 0.020, traced: false, at: 1.02 + Double(i) / 60) }
        #expect(abs((m.gpuMilliseconds ?? 0) - 20) < 0.01, "a steady load settles on its value")
    }

    /// A trace pass's GPU time belongs to the frame that shows it: it is added to that frame's time, not counted as a frame.
    @Test func aTracePassCountsTowardsItsFrame() {
        var m = RenderMetrics()
        m.passFinished(gpuSeconds: 0.025, samples: 4, total: 4, at: 1)
        m.frameFinished(gpuSeconds: 0.005, traced: true, at: 1.001)
        #expect(abs((m.gpuMilliseconds ?? 0) - 30) < 1e-9)
        #expect(m.frameCount == 1)
        #expect(m.samplesSoFar == 4)
        // A raster frame (the view moved) shows no traced picture.
        m.frameFinished(gpuSeconds: 0.005, traced: false, at: 1.1)
        #expect(m.samplesSoFar == 0)
    }

    /// 60 frames a second, 8 ms of GPU work each: 60 fps, and the GPU is busy about 48 % of the time. Then nothing for a second:
    /// both fall to nothing.
    @Test func framesPerSecondAndGPUBusyFromSyntheticTimings() {
        var m = RenderMetrics()
        for k in 1...120 { m.frameFinished(gpuSeconds: 0.008, traced: false, at: Double(k) / 60) }
        let now = 2.0
        #expect(abs(m.framesPerSecond(now: now) - 60) < 1.01, "\(m.framesPerSecond(now: now)) fps")
        #expect(abs(m.gpuBusy(now: now) - 0.48) < 0.01, "busy \(m.gpuBusy(now: now))")
        // Work that overlaps (more GPU time than wall time) cannot make it busier than always.
        var full = RenderMetrics()
        for k in 1...60 { full.frameFinished(gpuSeconds: 0.05, traced: false, at: Double(k) / 60) }
        #expect(full.gpuBusy(now: 1) == 1)
        #expect(m.framesPerSecond(now: now + 1.5) == 0 && m.gpuBusy(now: now + 1.5) == 0, "an idle view reads idle")
    }

    /// Samples per second while ray tracing: 30 passes a second of 8 samples each is 240 samples a second.
    @Test func samplesPerSecond() {
        var m = RenderMetrics()
        for k in 1...60 {
            m.passFinished(gpuSeconds: 0.02, samples: 8, total: 8 * k, at: Double(k) / 30)
            m.frameFinished(gpuSeconds: 0.002, traced: true, at: Double(k) / 30 + 0.001)
        }
        #expect(abs(m.samplesPerSecond(now: 2.001) - 240) < 9, "\(m.samplesPerSecond(now: 2.001)) samples/s")
        #expect(m.samplesSoFar == 480)
    }

    /// The readout changes at most four times a second, however often it is asked and however fast frames come.
    @Test func publishesAtMostFourTimesASecond() {
        var m = RenderMetrics()
        var published = 0
        for k in 0..<240 {  // two seconds at 120 Hz
            let t = Double(k) / 120
            m.frameFinished(gpuSeconds: 0.004, traced: false, at: t)
            if m.publishDue(now: t) { published += 1 }
        }
        #expect(published >= 7 && published <= 8, "\(published) publishes in 2 s")

        let meter = RenderMeter()
        meter.start()
        defer { meter.stop() }
        let before = meter.publishCount
        for k in 0..<240 { meter.tick(now: 100 + Double(k) / 120, rayTraced: false) }
        #expect(meter.publishCount - before <= 8, "the meter itself publishes at most 4 Hz: \(meter.publishCount - before)")
    }

    /// The CPU share: seconds of CPU over seconds of wall time, as Activity Monitor counts it (two busy cores read 200 %).
    @Test func cpuPercentFromTimes() {
        #expect(RenderMeter.cpuPercent(cpuSeconds: 0.5, wallSeconds: 1) == 50)
        #expect(RenderMeter.cpuPercent(cpuSeconds: 2, wallSeconds: 1) == 200)
        #expect(RenderMeter.cpuPercent(cpuSeconds: 1, wallSeconds: 0) == nil)
        #expect(ProcessLoad.cpuSeconds() > 0, "this process has used some CPU")
        #expect((ProcessLoad.footprintBytes() ?? 0) > 1_000_000, "and some memory")
    }

    @Test func thermalStateMapsToLabelAndColour() {
        let cases: [(ProcessInfo.ThermalState, String, Color)] = [
            (.nominal, "Nominal", .green), (.fair, "Fair", .yellow), (.serious, "Serious", .orange), (.critical, "Critical", .red),
        ]
        for (state, title, colour) in cases {
            let heat = Heat(state)
            #expect(heat.title == title)
            #expect(heat.color == colour)
        }
        #expect(Heat.help.contains("exact temperatures aren't available to apps"))
    }

    /// The meter is a view setting kept between launches, off for a new user and for settings an older version kept.
    @Test func theSettingPersists() throws {
        #expect(RenderSettings().showMeter == false)
        #expect(RenderSettings.fresh.showMeter == false)
        var s = RenderSettings.fresh
        s.showMeter = true
        let back = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(s))
        #expect(back.showMeter)
        #expect(back.matchingQuality == .studio, "the meter is not part of the quality")
        let old = try JSONDecoder().decode(RenderSettings.self, from: Data(#"{"floor":"sand"}"#.utf8))
        #expect(old.showMeter == false && old.floor == .sand)
    }

    /// VoiceOver reads the HUD as one element: what it is, and every value in one sentence.
    @Test func theHUDReadsAsOneSummary() async throws {
        let readout = RenderMeter.Readout(gpuMilliseconds: 8.26, framesPerSecond: 60, gpuBusy: 0.48, samplesPerSecond: 240, samples: 128,
                                          cpuPercent: 35, memoryBytes: 512_000_000, heat: .fair, lowPower: true)
        #expect(readout.summary.contains("8.3 milliseconds"))
        #expect(readout.summary.contains("60 frames a second"))
        #expect(readout.summary.contains("about 48 percent"))
        #expect(readout.summary.contains("128 samples"))
        #expect(readout.summary.contains("Heat fair"))
        #expect(readout.summary.contains("Low Power Mode on"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: RenderMeterHUD(readout: readout, rayTraced: true))
        window.orderFront(nil)
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        _ = window.contentView?.accessibilityHitTest(.zero)
        try await Task.sleep(for: .milliseconds(300))
        var queue = [window.contentView! as NSObject], found: NSObject?
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if next.value(forKey: "accessibilityLabel") as? String == "Render meter" { found = next; break }
            queue.append(contentsOf: next.value(forKey: "accessibilityChildren") as? [NSObject] ?? [])
        }
        let hud = try #require(found, "VoiceOver finds the meter")
        #expect(hud.value(forKey: "accessibilityValue") as? String == readout.summary,
                "its value is the whole summary (an element without a role has its value left out)")
        #expect(hud.value(forKey: "accessibilityRole") as? NSAccessibility.Role == .staticText, "read as text")
        #expect((hud.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).isEmpty, "one element, not a row of numbers")
    }
}
