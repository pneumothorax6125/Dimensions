// What the user changed on the part's drawing: kept with the part, and only when there is something to keep.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct DrawingSheetTests {
    private let edge = EdgeRef(body: "b", edge: "b.top|b.front")
    private var size: DrawingSize {
        DrawingSize(id: "s", view: .front, kind: .across, from: .init(edge: edge, place: .start), to: .init(edge: edge, place: .end))
    }

    @Test func aPartWithoutChangesIsWrittenAsBefore() throws {
        let doc = CADDocument.demo()
        let json = try #require(String(data: JSONEncoder().encode(doc), encoding: .utf8))
        #expect(!json.contains("\"drawing\""))
        #expect(try JSONDecoder().decode(CADDocument.self, from: Data(json.utf8)).drawing.isEmpty)
    }

    @Test func theChangesComeBack() throws {
        var doc = CADDocument.demo()
        doc.drawing.added = [size]
        doc.drawing.leftOut = ["width", "b/h.wall"]
        doc.drawing.plain = true
        doc.drawing.behindAll = true
        doc.drawing.added[0].page = "b"
        #expect(try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(doc)) == doc)
    }

    @Test func theDrawingBuildsNothing() {
        let before = CADDocument.demo()
        var doc = before
        doc.drawing.added = [size]
        #expect(doc.ignoringPresentation == before.ignoringPresentation)
    }

    @Test func theSameSizeIsKnownFromEitherEnd() {
        var other = size
        other.id = "t"
        (other.from, other.to) = (size.to!, size.from)
        #expect(size.isSame(as: other))
        other.view = .top
        #expect(!size.isSame(as: other))
    }
}
