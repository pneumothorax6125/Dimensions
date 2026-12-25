// The Ray Traced quality's rhythm: the quick Studio picture while the view changes, then path tracing that refines in place.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Decides, frame by frame, what the Render view's Ray Traced quality shows. While anything the picture depends on changes, the
/// view shows the raster picture (Studio's), which keeps orbiting smooth. Once the view has been still for `settle` seconds it path
/// traces, adding samples every frame, until it has `target` samples or has spent `budget` seconds on them, and then rests: it
/// asks for no more frames, so the GPU idles. `Key` is everything the picture depends on; any change starts over.
struct TraceProgress<Key: Equatable> {
    enum Step: Equatable {
        /// Draw the raster picture, and draw again after this many seconds, when the view may have settled.
        case raster(again: Double)
        /// Path trace more samples; `fresh` means the accumulation starts over first.
        case trace(fresh: Bool)
        /// The picture is finished: show what was accumulated and ask for nothing more.
        case done
    }

    /// How long the view must be still before tracing starts, in seconds.
    var settle: Double = 0.15
    /// How many samples per pixel make the finished picture.
    var target = 512
    /// The most time spent refining one picture, in seconds, whatever the sample count by then.
    var budget: Double = 30
    /// How long one frame's tracing may take on the GPU, in seconds: short enough that the view still answers at once.
    var frameBudget: Double = 0.03

    private(set) var key: Key?
    private(set) var changedAt: Double = -.infinity
    private(set) var samples = 0
    private(set) var tracingSince: Double?
    /// The picture was traced to the end elsewhere (`adopt`): finished whatever its count.
    private var adopted = false

    /// What to draw now. A key unlike the last one restarts the count and the wait.
    mutating func step(_ key: Key, now: Double) -> Step {
        if key != self.key {
            self.key = key
            changedAt = now
            samples = 0
            tracingSince = nil
            adopted = false
            return .raster(again: settle)
        }
        if isFinished(now: now) { return .done }
        if samples == 0 {
            let still = now - changedAt
            if still < settle { return .raster(again: settle - still) }
            tracingSince = now
            return .trace(fresh: true)
        }
        return .trace(fresh: false)
    }

    /// Counts the samples a traced frame added.
    mutating func added(_ count: Int) {
        samples += max(count, 0)
    }

    /// Takes over a picture traced elsewhere (an export) for this key, so the view shows it without tracing it again.
    mutating func adopt(_ key: Key, samples: Int, now: Double) {
        self.key = key
        changedAt = now
        tracingSince = now
        self.samples = samples
        adopted = samples > 0
    }

    /// How many samples per pixel the next frame should trace, from what one sample cost last time (nil: not known yet).
    /// The first frame takes a single sample, so the traced picture appears as soon as possible.
    func samplesForNextFrame(secondsPerSample: Double?) -> Int {
        guard let secondsPerSample, secondsPerSample > 0 else { return 1 }
        let left = max(target - samples, 1)
        return min(max(Int(frameBudget / secondsPerSample), 1), 16, left)
    }

    /// Whether the picture is finished: it has its samples, or the time for them ran out.
    var isFinished: Bool { samples > 0 && (samples >= target || adopted) }

    private func isFinished(now: Double) -> Bool {
        guard samples > 0 else { return false }
        if isFinished { return true }
        if let tracingSince, now - tracingSince >= budget { return true }
        return false
    }
}

/// What the Ray Traced quality is doing, for the Render toolbar's indicator.
@MainActor @Observable final class TraceStatus {
    /// The view shows a path traced picture or is waiting to (the quality is Ray Traced).
    var active = false
    /// Samples per pixel in the picture shown (0 while the raster picture stands in), and how many make it finished.
    var samples = 0
    var target = 0
    /// Why no picture will be traced as the view is, however long it stands still (a section, nothing shown); nil when one will.
    var standsStill: String?
    var refining: Bool { active && samples < target }
}
