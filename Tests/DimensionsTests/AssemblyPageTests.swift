// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import PDFKit
import Testing
@testable import Dimensions

@MainActor @Suite struct AssemblyPageTests {
    /// A box with a lid on it and a bolt through both.
    private func part() async throws -> DocumentModel {
        var d = CADDocument()
        var bolt = BoltFeature(face: FaceRef(body: "lid", face: "lid.top"), u: "20 mm", v: "20 mm")
        bolt.hold = .plastic
        d.features = [
            Feature(id: "a", name: "Box", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "20 mm"))),
            Feature(id: "p", name: "p", .plane(PlaneFeature(base: .xy, offset: "20 mm"))),
            Feature(id: "lid", name: "Lid", .primitive(PrimitiveFeature(kind: .box, plane: .plane("p"), width: "40 mm", length: "40 mm", height: "4 mm"))),
            Feature(id: "s", name: "Bolt", .bolt(bolt)),
        ]
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        return model
    }

    @Test func thePageShowsThePartsAndWhatToBuy() async throws {
        let model = try await part()
        #expect(model.hardware.map(\.count) == [1])
        let data = try #require(await model.assemblyPage())
        if let folder = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] { try data.write(to: URL(filePath: folder).appending(path: "assembly.pdf")) }
        let page = try #require(PDFDocument(data: data)?.page(at: 0)), text = page.string ?? ""
        #expect(text.contains("To print") && text.contains("To buy") && text.contains("socket head screw"), "\(text)")
        let size = page.bounds(for: .mediaBox).size
        #expect(size.width > size.height, "on its side, like the drawing")
    }

    @Test func aLongListIsCutShort() throws {
        let c = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let page = AssemblyPage(title: "T", date: "", picture: try #require(c.makeImage()), parts: (0..<60).map { .init(name: "B\($0)", detail: "PLA") }, hardware: [])
        #expect(page.rows.count == AssemblyPage.mostRows && page.rows.last?.text == "and 34 more")
    }

    @Test func theListIsOneMessage() {
        let text = DocumentModel.hardwareText([.init(kind: .screw, name: "M3 × 12 mm socket head screw", count: 4)], part: "Box")
        #expect(text == "To buy for Box:\n4 × M3 × 12 mm socket head screw")
    }
}
