// Exporting a picture of the view: the app stays usable meanwhile, nothing that moves spoils it, and it can be stopped.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct PictureExportTests {
    private func loaded() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm")))]
        let model = DocumentModel(document: d)
        await model.rebuilt()
        return model
    }

    private func view(_ quality: RenderSettings.Quality, size: NSSize = NSSize(width: 160, height: 112)) async throws -> (Renderer, ViewportMTKView) {
        var settings = RenderSettings.fresh
        settings.apply(quality)
        settings.noise = 0
        let (_, renderer, view) = try await RenderViewTests().render(loaded(), name: "picture-export", settings: settings, size: size,
                                                                     traceSamples: quality == .rayTraced ? 1 : nil)
        renderer.traceExport = nil
        return (renderer, view)
    }

    private func pixels(_ data: Data?) throws -> [UInt8] {
        let made = try #require(data)
        let rep = try #require(NSBitmapImageRep(data: made))
        let bytes = try #require(rep.bitmapData)
        return Array(UnsafeBufferPointer(start: bytes, count: rep.bytesPerRow * rep.pixelsHigh))
    }

    /// Maximum at Ray Traced froze the app: 256 passes were sent at once, and a queue that holds 64 makes the sender wait.
    @Test func aRayTracedExportNeverFillsTheQueue() async throws {
        let (renderer, view) = try await view(.rayTraced)
        _ = try #require(await view.exportImage(.png, transparent: false, frames: RenderSettings.ExportQuality.maximum.frames))
        #expect(renderer.exportedSamples == 2 * Renderer.exportTraceSamples, "traced to the end: \(renderer.exportedSamples)")
        #expect(renderer.mostExportPassesWaiting <= 2, "\(renderer.mostExportPassesWaiting) passes waited at once")
    }

    /// DIM-79: the view turning while a picture was made from several frames smeared it.
    @Test(arguments: [RenderSettings.Quality.studio, .rayTraced]) func aTurningViewDoesNotSmearThePicture(_ quality: RenderSettings.Quality) async throws {
        let (renderer, view) = try await view(quality)
        let still = try pixels(await view.exportImage(.png, transparent: true, frames: 16))
        let yaw = renderer.camera.yaw
        let turning = Task { @MainActor in
            while !Task.isCancelled {
                renderer.camera.yaw += 0.03
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        let turned = try pixels(await view.exportImage(.png, transparent: true, frames: 16))
        turning.cancel()
        #expect(renderer.camera.yaw != yaw, "the view goes on from where it turned to")
        try #require(still.count == turned.count)
        let difference = zip(still, turned).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        #expect(Double(difference) / Double(still.count) < 1, "\(Double(difference) / Double(still.count)) levels apart on average")
    }

    /// DIM-81: once started, an export could not be stopped.
    @Test(arguments: [RenderSettings.Quality.studio, .rayTraced]) func anExportCanBeStopped(_ quality: RenderSettings.Quality) async throws {
        let (_, view) = try await view(quality)
        let task = Task { @MainActor in await view.exportImage(.png, transparent: true, frames: 64) }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        #expect(await task.value == nil, "stopped, there is no picture")
        #expect(await view.exportImage(.png, transparent: false, frames: 1) != nil, "and the next one is made")
    }
}
