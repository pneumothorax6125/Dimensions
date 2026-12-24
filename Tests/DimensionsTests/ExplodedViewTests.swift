import AppKit
import CADCore
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct ExplodedViewTests {
    private func box(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> (min: SIMD3<Float>, max: SIMD3<Float>) { (lo, hi) }

    /// Three plates stacked on Z, thick, thin and thick, 100 mm tall in all.
    let stack = [(min: SIMD3<Float>(0, 0, 0), max: SIMD3<Float>(10, 10, 40)),
                 (min: SIMD3<Float>(0, 0, 40), max: SIMD3<Float>(10, 10, 45)),
                 (min: SIMD3<Float>(0, 0, 45), max: SIMD3<Float>(10, 10, 100))]

    @Test func nothingMovesAtZeroOrWithOneBody() {
        #expect(ExplodedView.offsets(boxes: stack, amount: 0, direction: .all).allSatisfy { $0 == .zero })
        #expect(ExplodedView.offsets(boxes: [stack[0]], amount: 1, direction: .all) == [.zero])
    }

    @Test func layersOpenByTheSameDistanceWhateverTheirSize() {
        let o = ExplodedView.offsets(boxes: stack, amount: 0.5, direction: .z)
        // The middle layer stays; the others move one equal step each way (0.5 x 100 mm / 2 gaps = 25 mm).
        #expect(o[1] == .zero)
        #expect(o[0] == SIMD3(0, 0, -25) && o[2] == SIMD3(0, 0, 25))
        #expect(o[1].z - o[0].z == o[2].z - o[1].z)
    }

    @Test func bodiesAtOneLevelMoveTogether() {
        let boxes = [stack[0], stack[2], (min: SIMD3<Float>(20, 0, 0), max: SIMD3<Float>(30, 10, 40)), stack[1]]
        let o = ExplodedView.offsets(boxes: boxes, amount: 1, direction: .z)
        #expect(o[0] == o[2], "two bodies at the bottom share a layer")
        #expect(o[0].z < o[3].z && o[3].z < o[1].z)
    }

    /// Auto, on a stack (a lid over a tray, a pencil stand's insert): the bottom stays on the floor and each layer above lifts
    /// straight up one step more, so it looks like peeking inside; nothing moves sideways, though the middles are not lined up.
    @Test func autoLiftsAStackStraightUp() {
        let offCentre = [stack[0], (min: SIMD3<Float>(1, 0, 40), max: SIMD3<Float>(9, 8, 45)), stack[2]]
        let o = ExplodedView.offsets(boxes: offCentre, amount: 1, direction: .auto)
        #expect(o[0] == .zero, "the bottom stays put: \(o[0])")
        #expect(o[1] == SIMD3(0, 0, 50) && o[2] == SIMD3(0, 0, 100), "each layer one step higher: \(o)")
    }

    /// Auto, on a tray holding parts (the pencil dock: magnets and a plug inside it, the plug sticking out of the top): the tray
    /// is the shell, so it lifts off above everything it holds and clears them, as if taking a peek inside.
    @Test func autoLiftsTheShellOffWhatItHolds() {
        let dock = [box(SIMD3(-4, -1.2, 15), SIMD3(4, 1.2, 21.65)),     // plug metal
                    box(SIMD3(-53, -3, 12.8), SIMD3(-47, 3, 14.8)),     // magnet
                    box(SIMD3(-143, -15, 0), SIMD3(35, 15, 19.8)),      // tray
                    box(SIMD3(-7, -3.5, 0), SIMD3(18, 3.5, 15))]        // adapter
        let o = ExplodedView.offsets(boxes: dock, amount: 0.5, direction: .auto)
        let trayBottom = dock[2].min.z + o[2].z
        for i in [0, 1, 3] { #expect(trayBottom > dock[i].max.z + o[i].z, "the tray clears body \(i): \(o)") }
        #expect(o.allSatisfy { $0.x == 0 && $0.y == 0 })
    }

    /// Auto, on a core with tiles on every face (the NumPy cube): not a stack, so every tile moves out from its own face, as All
    /// does, not only the top ones lifting with the rest.
    @Test func autoSpreadsTilesRoundACore() {
        let lo: Float = 2.15, hi: Float = 51.62, o: Float = 52.97, e: Float = 55.39, i: Float = -1.61, n: Float = 0.8
        let cube = [box(SIMD3(0, 0, 0), SIMD3(53.77, 53.77, 53.77)),   // core
                    box(SIMD3(lo, lo, o), SIMD3(hi, hi, e)),           // top tiles
                    box(SIMD3(lo, lo, i), SIMD3(hi, hi, n)),           // bottom
                    box(SIMD3(o, lo, lo), SIMD3(e, hi, hi)),           // right
                    box(SIMD3(i, lo, lo), SIMD3(n, hi, hi)),           // left
                    box(SIMD3(lo, o, lo), SIMD3(hi, e, hi)),           // back
                    box(SIMD3(lo, i, lo), SIMD3(hi, n, hi))]           // front (the N)
        let auto = ExplodedView.offsets(boxes: cube, amount: 0.5, direction: .auto)
        #expect(auto == ExplodedView.offsets(boxes: cube, amount: 0.5, direction: .all))
        #expect(auto[3].x > 0 && auto[4].x < 0 && auto[5].y > 0 && auto[6].y < 0, "the side tiles come off their faces: \(auto)")
    }

    /// Auto, with bodies side by side (none over another): they spread every way, as All does.
    @Test func autoSpreadsBodiesSideBySide() {
        let row = [box(SIMD3(0, 0, 0), SIMD3(10, 10, 10)), box(SIMD3(20, 0, 0), SIMD3(30, 10, 25))]
        #expect(ExplodedView.offsets(boxes: row, amount: 1, direction: .auto) == ExplodedView.offsets(boxes: row, amount: 1, direction: .all))
    }

    @Test func anAxisKeepsTheOtherDirectionsStill() {
        let o = ExplodedView.offsets(boxes: stack, amount: 1, direction: .x)
        #expect(o.allSatisfy { $0 == .zero }, "all in one layer on X: nothing to open")
        let all = ExplodedView.offsets(boxes: stack, amount: 1, direction: .all)
        #expect(all.allSatisfy { $0.x == 0 && $0.y == 0 })
        #expect(all[0].z < 0 && all[2].z > 0)
    }
}

/// The exploded view as drawn: each body sits where its offset puts it.
@Suite @MainActor struct ExplodedViewRenderTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// The button under the cube's home button: hidden with nothing to pull apart, and a click asks for the view.
    @Test func theCubesButtonTurnsTheViewOnAndOff() {
        let cube = ViewCubeView(frame: NSRect(origin: .zero, size: ViewCubeView.size))
        var clicks = 0
        cube.explode = { clicks += 1 }
        #expect(cube.explodeButton.isHidden)
        cube.explodeAvailable = true
        #expect(!cube.explodeButton.isHidden)
        cube.explodeButton.performClick(nil)
        #expect(clicks == 1)
        cube.exploded = true
        #expect(cube.explodeButton.toolTip == "Put the bodies back together")
    }

    /// The viewport says there is something to pull apart before it has made its cube: the button still shows once the cube is there.
    @Test func theButtonShowsWhenTheCubeIsMadeAfterward() throws {
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 560), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.showExplodeButton(available: true, on: false)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.draw(view.bounds)  // the cube is made on the first draw
        let cube = try #require(view.viewCube)
        #expect(!cube.explodeButton.isHidden)
    }

    /// Turned on, the bodies slide apart over a moment rather than jump; turned off, they slide back together.
    @Test func theBodiesSlideApartAndBackTogether() async throws {
        var d = CADDocument()
        d.features = [
            Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm"))),
            Feature(id: "c", name: "Box2", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "90 mm", width: "20 mm", length: "20 mm", height: "30 mm"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.explodeAmount = 1
        model.explodeDirection = .x
        let full = ExplodedView.offsets(boxes: model.bodyBoxes, amount: 1, direction: .x)
        model.setExplodedView(true)
        let start = model.explodeOffsets.map { abs($0.x) }.max() ?? 0
        #expect(start < abs(full[0].x) * 0.5, "it starts together, not already apart: \(start)")
        await model.explodeSlide?.value  // the slide's end, however busy the machine is
        #expect(model.explodeOffsets == full, "and ends fully apart")
        model.setExplodedView(false)
        #expect(!model.explodeOffsets.isEmpty, "turned off, the bodies are still apart a moment")
        await model.explodeSlide?.value
        #expect(model.explodeOffsets.allSatisfy { $0 == .zero } || model.explodeOffsets.isEmpty, "then back together")
    }

    @Test func bodiesAreDrawnWhereTheirOffsetsPutThem() async throws {
        var d = CADDocument()
        d.features = [
            Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm"))),
            Feature(id: "c", name: "Box2", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "90 mm", width: "20 mm", length: "20 mm", height: "30 mm"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        #expect(model.canExplode)
        model.setExplodedView(true)
        model.explodeAmount = 1
        model.explodeDirection = .x
        await model.explodeSlide?.value  // the bodies slide apart first
        let offsets = model.explodeOffsets
        #expect(offsets.count == 2)
        #expect(offsets[0].x < -1 && offsets[1].x > 1 && offsets[0].y == 0 && offsets[0].z == 0)
        model.explodeOn = false
        #expect(model.explodeOffsets.isEmpty)
        model.explodeOn = true

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 560), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.framebufferOnly = false
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.setScene(model.visibleMeshes, offsets: offsets)
        renderer.showGrid = false
        renderer.showAxes = false
        renderer.camera.orthographic = true
        renderer.camera.target = SIMD3(60, 20, 15)
        renderer.camera.distance = 600
        renderer.camera.yaw = -.pi / 2
        renderer.camera.pitch = 1.2

        var bytes: [UInt8] = [], width = 0
        var last: [UInt8] = []
        for _ in 0..<40 {
            view.draw(view.bounds)
            try await Task.sleep(for: .milliseconds(100))
            guard let texture = view.fullSizeTexture else { continue }
            bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(&bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            width = texture.width
            if bytes == last && !ViewportSnapshot.isBlank(bytes) { break }
            last = bytes
        }
        try #require(width > 0)
        let scale = CGFloat(width) / view.bounds.width
        func pixel(_ p: SIMD3<Float>) -> [UInt8] {
            let q = renderer.camera.project(p, viewSize: view.bounds.size)!
            let i = (Int(q.y * scale) * width + Int(q.x * scale)) * 4
            return Array(bytes[i..<i + 3])
        }
        let background = Array(bytes[0..<3])
        // The middle of each top face, where they are put together: a box is centred on its point (u, v). A place on an
        // edge would be box or background by rounding.
        let first = SIMD3<Float>(0, 0, 30), second = SIMD3<Float>(90, 0, 30)
        #expect(pixel(first + offsets[0]) != background, "the first box is drawn at its shifted place")
        #expect(pixel(second + offsets[1]) != background, "the second box is drawn at its shifted place")
        #expect(pixel(first) == background && pixel(second) == background, "and no longer where they were")
        withExtendedLifetime(window) {}
    }
}
