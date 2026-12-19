// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Testing
import simd
@testable import Dimensions

@Suite struct MotionResolutionTests {
    private let big = CGSize(width: 4000, height: 2800), small = CGSize(width: 2000, height: 1400)
    private func turned(_ a: Float) -> simd_float4x4 { simd_float4x4(simd_quatf(angle: a, axis: SIMD3(0, 0, 1))) }

    @Test func aBigViewDrawsFewerPixelsWhileTheCameraMoves() {
        var m = MotionResolution()
        #expect(m.size(full: big, camera: turned(0), heavy: true, now: 0) == big, "the first picture is full: nothing has moved yet")
        let moving = m.size(full: big, camera: turned(0.1), heavy: true, now: 0.016)
        #expect(moving.width * moving.height <= m.movingPixels + 1)
        #expect(abs(moving.width / moving.height - big.width / big.height) < 0.01, "the same shape, stretched over the view")
        #expect(m.size(full: big, camera: turned(0.2), heavy: true, now: 0.032) == moving)
    }

    @Test func everyPixelComesBackOnceTheCameraIsStill() {
        var m = MotionResolution()
        _ = m.size(full: big, camera: turned(0), heavy: true, now: 0)
        let moving = m.size(full: big, camera: turned(0.1), heavy: true, now: 1)
        #expect(m.restoreIn(full: big, drawn: moving, now: 1).map { abs($0 - m.settle) < 1e-9 } == true, "a frame is asked for then")
        #expect(m.size(full: big, camera: turned(0.1), heavy: true, now: 1.05) == moving, "a short pause is still moving")
        #expect(m.size(full: big, camera: turned(0.1), heavy: true, now: 1 + m.settle) == big)
        #expect(m.restoreIn(full: big, drawn: big, now: 1 + m.settle) == nil)
    }

    @Test func aViewSmallEnoughOrALightLookIsAlwaysFull() {
        var m = MotionResolution()
        _ = m.size(full: small, camera: turned(0), heavy: true, now: 0)
        #expect(m.size(full: small, camera: turned(0.1), heavy: true, now: 0.016) == small, "already within the budget")
        var fast = MotionResolution()
        _ = fast.size(full: big, camera: turned(0), heavy: false, now: 0)
        #expect(fast.size(full: big, camera: turned(0.1), heavy: false, now: 0.016) == big, "Fast and the design view keep every pixel")
    }

    @Test func aResizedWindowIsNotAMove() {
        var m = MotionResolution()
        _ = m.size(full: big, camera: turned(0), heavy: true, now: 0)
        let wider = CGSize(width: 4400, height: 2800)
        #expect(m.size(full: wider, camera: turned(0), heavy: true, now: 0.016) == wider)
    }
}
