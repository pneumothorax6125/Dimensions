// While the camera moves, the Render view's Studio, Ray Traced and printed look draw fewer pixels, so orbiting a big window stays smooth; once
// the view is still they draw every pixel again. The window stretches the smaller picture over the view meanwhile.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import simd

struct MotionResolution {
    /// The most pixels a moving picture draws: 2000×1400, where Studio's frame fits a 60 Hz display (about 13 ms on an M4;
    /// 4000×2800 took 41 ms, the printed look 59 ms).
    var movingPixels: Double = 2000 * 1400
    /// How long the camera must stay put before every pixel is drawn again, in seconds (a pause between two drags of an orbit
    /// is shorter than this, so the picture doesn't flick between the two sizes).
    var settle: Double = 0.12

    private var camera: simd_float4x4?
    private(set) var movedAt: Double = -.infinity

    /// The size to draw at now. `full` is the view's size in pixels; `camera` is what it sees (view and projection), and a change
    /// of it counts as moving; `heavy` is whether the look is one that needs it (Studio, Ray Traced or the printed look in the
    /// Render view).
    mutating func size(full: CGSize, camera: simd_float4x4, heavy: Bool, now: Double) -> CGSize {
        if let last = self.camera, last != camera { movedAt = now }
        self.camera = camera
        let pixels = Double(full.width * full.height)
        guard heavy, now - movedAt < settle, pixels > movingPixels else { return full }
        let k = (movingPixels / pixels).squareRoot()
        return CGSize(width: max((Double(full.width) * k).rounded(.down), 1), height: max((Double(full.height) * k).rounded(.down), 1))
    }

    /// Seconds from `now` until the picture is due to be drawn in full again; nil when it already is.
    func restoreIn(full: CGSize, drawn: CGSize, now: Double) -> Double? {
        drawn == full ? nil : max(movedAt + settle - now, 0)
    }
}
