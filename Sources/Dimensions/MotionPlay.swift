// Test ▸ Motion's animation: the checked range played as presses, in and back out, drawn smoothly between the steps.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel

/// The presses as they are played. Where the part is goes from 0 (the start of the range) to 1 (its end).
struct MotionPlay: Equatable {
    var presses: Int
    /// Where it comes to rest: after the last press it goes there from the start.
    var end: Double

    /// How long it takes one way, s.
    static let stroke = 0.7

    private var pressing: Double { Double(presses) * 2 * Self.stroke }
    var seconds: Double { pressing + (end > 0 ? Self.stroke : 0) }

    func fraction(at t: Double) -> Double {
        guard t < seconds else { return end }
        func eased(_ x: Double) -> Double { x * x * (3 - 2 * x) }  // slow at both ends, as a finger is
        if t >= pressing { return end * eased((t - pressing) / Self.stroke) }
        let x = (max(t, 0) / Self.stroke).truncatingRemainder(dividingBy: 2)
        return eased(x < 1 ? x : 2 - x)
    }

    /// Which press it is in, from 1.
    func press(at t: Double) -> Int { min(max(Int(t / (2 * Self.stroke)) + 1, 1), presses) }
}

extension DocumentModel {
    /// Plays the presses, then stops at a step of the result.
    func playMotion(endingAt step: Int = 0) {
        endMotionPlay()
        guard motionOpen, !motionStale, let o = motion.outcome, o.steps.count > 1 else { return }
        let play = MotionPlay(presses: max(document.motion.track.cycles, 1), end: o.fraction(of: step))
        motion.playing = play
        motion.press = 1
        motion.player = Task { @MainActor [weak self] in
            let start = ContinuousClock.now
            while !Task.isCancelled, let self {
                // Another workspace, or the part changed under it.
                guard self.motionOpen, !self.motionStale else { self.showMotionStep(nil); return }
                let t = (ContinuousClock.now - start) / .seconds(1)
                guard t < play.seconds else { self.stopMotionPlay(); return }
                let press = play.press(at: t)
                if self.motion.press != press { self.motion.press = press }
                self.showMotionFrame(play.fraction(at: t))
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Ends the animation where it would have come to rest.
    func stopMotionPlay() {
        guard let play = motion.playing, let o = motion.outcome else { return }
        showMotionStep(o.steps.indices.min { abs(o.fraction(of: $0) - play.end) < abs(o.fraction(of: $1) - play.end) })
    }

    /// Ends the animation as it is.
    func endMotionPlay() {
        motion.player?.cancel()
        motion.player = nil
        if motion.playing != nil { motion.playing = nil }
        motion.frame = nil
    }

    /// Draws the part at a place between two steps. The slider and the marks go with the nearer one.
    func showMotionFrame(_ fraction: Double) {
        guard let o = motion.outcome, let next = o.steps.indices.first(where: { o.fraction(of: $0) >= fraction - 1e-9 }) else { return }
        let last = max(next - 1, 0), a = o.steps[last], b = o.steps[next]
        let from = o.fraction(of: last), to = o.fraction(of: next)
        let x = to > from ? min(max((fraction - from) / (to - from), 0), 1) : 1
        let before = Dictionary(motionShownMeshes(a).map { ($0.id, $0.mesh) }, uniquingKeysWith: { a, _ in a })
        motion.frame = motionShownMeshes(b).map { shown in
            guard let was = before[shown.id], let k0 = a.bodies.first(where: { $0.id == shown.id })?.body,
                  k0 !== b.bodies.first(where: { $0.id == shown.id })?.body else { return shown }  // stands still
            var shown = shown
            shown.mesh = was.blended(with: shown.mesh, x)
            return shown
        }
        let nearer = x < 0.5 ? last : next
        if motion.step != nearer { motion.step = nearer; overlayRevision += 1 }
        sceneRevision += 1
    }

    /// After a check: the presses, then the worst clash. (With Reduce Motion, straight there.)
    func showMotionResult(endingAt step: Int) {
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { playMotion(endingAt: step) }
        if motion.playing == nil { showMotionStep(step) }
    }
}

extension MotionOutcome {
    /// Where a step is in the range, 0 to 1.
    func fraction(of step: Int) -> Double {
        guard let a = steps.first?.value, let b = steps.last?.value, a != b, let v = steps[safe: step]?.value else { return 0 }
        return (v - a) / (b - a)
    }
}

extension Mesh {
    /// This shape on its way to `other` (`x` from 0 to 1). A shape that changed its make-up can't be followed: the nearer one.
    func blended(with other: Mesh, _ x: Double) -> Mesh {
        guard x > 0 else { return self }
        guard x < 1 else { return other }
        guard positions.count == other.positions.count, normals.count == other.normals.count, segments.count == other.segments.count,
              indices.count == other.indices.count else { return x < 0.5 ? self : other }
        let t = Float(x)
        func mix(_ a: [Float], _ b: [Float]) -> [Float] {
            [Float](unsafeUninitializedCapacity: a.count) { out, n in
                for i in a.indices { out[i] = a[i] + (b[i] - a[i]) * t }
                n = a.count
            }
        }
        var m = self
        m.positions = mix(positions, other.positions)
        m.normals = mix(normals, other.normals)
        m.segments = mix(segments, other.segments)
        return m
    }
}
