// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

/// A star made by a six-fold circular pattern whose copies miss each other by a hair: the sketch has twelve regions
/// of a ten-thousandth of a mm² that cannot be clicked, so the extrude of the picked regions has slits through it and
/// is not a valid solid (BRepCheck refuses its top and bottom faces). A chamfer or round of the outline, which
/// touches none of that, used to fail with "produced an invalid solid" at every size.
@Suite struct InvalidBodyChamferTests {
    private static let star = #"""
{"features":[{"id":"6461910e","kind":{"sketch":{"_0":{"plane":{"xy":{}},"sketch":{"constraints":[{"id":"d927fda1","kind":{"pointOnCurve":{"curve":"4cd2b0b2","point":"c4d700c8"}}},{"id":"188568e2","kind":{"pointOnCurve":{"curve":"845eb1f1","point":"c2acbaee"}}},{"id":"103e9db4","kind":{"pointOnCurve":{"curve":"845eb1f1","point":"9aae1104"}}},{"id":"b8e2f737","kind":{"pointOnCurve":{"curve":"4cd2b0b2","point":"df6666d7"}}},{"id":"c053103a","kind":{"pointOnCurve":{"curve":"605afd54","point":"9f36ae4e"}}}],"curves":[{"construction":false,"geometry":{"arc":{"center":"6b74ad9d","end":"9aae1104","start":"9f36ae4e"}},"id":"845eb1f1"},{"construction":false,"geometry":{"arc":{"center":"origin","end":"c4d700c8","start":"df6666d7"}},"id":"4cd2b0b2"},{"construction":false,"geometry":{"line":{"end":"c2acbaee","start":"c4d700c8"}},"id":"605afd54"},{"construction":false,"geometry":{"line":{"end":"df6666d7","start":"9aae1104"}},"id":"1d1327d8"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~1~6b74ad9d","end":"46dceac1~1~9aae1104","start":"46dceac1~1~9f36ae4e"}},"id":"46dceac1~1~845eb1f1"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~1~origin","end":"46dceac1~1~c4d700c8","start":"46dceac1~1~df6666d7"}},"id":"46dceac1~1~4cd2b0b2"},{"construction":false,"geometry":{"line":{"end":"46dceac1~1~c2acbaee","start":"46dceac1~1~c4d700c8"}},"id":"46dceac1~1~605afd54"},{"construction":false,"geometry":{"line":{"end":"46dceac1~1~df6666d7","start":"46dceac1~1~9aae1104"}},"id":"46dceac1~1~1d1327d8"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~2~6b74ad9d","end":"46dceac1~2~9aae1104","start":"46dceac1~2~9f36ae4e"}},"id":"46dceac1~2~845eb1f1"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~2~origin","end":"46dceac1~2~c4d700c8","start":"46dceac1~2~df6666d7"}},"id":"46dceac1~2~4cd2b0b2"},{"construction":false,"geometry":{"line":{"end":"46dceac1~2~c2acbaee","start":"46dceac1~2~c4d700c8"}},"id":"46dceac1~2~605afd54"},{"construction":false,"geometry":{"line":{"end":"46dceac1~2~df6666d7","start":"46dceac1~2~9aae1104"}},"id":"46dceac1~2~1d1327d8"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~3~6b74ad9d","end":"46dceac1~3~9aae1104","start":"46dceac1~3~9f36ae4e"}},"id":"46dceac1~3~845eb1f1"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~3~origin","end":"46dceac1~3~c4d700c8","start":"46dceac1~3~df6666d7"}},"id":"46dceac1~3~4cd2b0b2"},{"construction":false,"geometry":{"line":{"end":"46dceac1~3~c2acbaee","start":"46dceac1~3~c4d700c8"}},"id":"46dceac1~3~605afd54"},{"construction":false,"geometry":{"line":{"end":"46dceac1~3~df6666d7","start":"46dceac1~3~9aae1104"}},"id":"46dceac1~3~1d1327d8"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~4~6b74ad9d","end":"46dceac1~4~9aae1104","start":"46dceac1~4~9f36ae4e"}},"id":"46dceac1~4~845eb1f1"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~4~origin","end":"46dceac1~4~c4d700c8","start":"46dceac1~4~df6666d7"}},"id":"46dceac1~4~4cd2b0b2"},{"construction":false,"geometry":{"line":{"end":"46dceac1~4~c2acbaee","start":"46dceac1~4~c4d700c8"}},"id":"46dceac1~4~605afd54"},{"construction":false,"geometry":{"line":{"end":"46dceac1~4~df6666d7","start":"46dceac1~4~9aae1104"}},"id":"46dceac1~4~1d1327d8"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~5~6b74ad9d","end":"46dceac1~5~9aae1104","start":"46dceac1~5~9f36ae4e"}},"id":"46dceac1~5~845eb1f1"},{"construction":false,"geometry":{"arc":{"center":"46dceac1~5~origin","end":"46dceac1~5~c4d700c8","start":"46dceac1~5~df6666d7"}},"id":"46dceac1~5~4cd2b0b2"},{"construction":false,"geometry":{"line":{"end":"46dceac1~5~c2acbaee","start":"46dceac1~5~c4d700c8"}},"id":"46dceac1~5~605afd54"},{"construction":false,"geometry":{"line":{"end":"46dceac1~5~df6666d7","start":"46dceac1~5~9aae1104"}},"id":"46dceac1~5~1d1327d8"}],"dimensions":[],"patterns":[{"angle":"360 deg","center":"origin","count":"6","countX":"3","countY":"2","id":"46dceac1","kind":"circular","sources":["845eb1f1","4cd2b0b2","605afd54","1d1327d8"],"spacingX":"54 mm","spacingY":"105.5 mm"}],"points":[{"fixed":true,"id":"origin","x":0,"y":0},{"fixed":false,"id":"6b74ad9d","x":-2.160423725615327e-11,"y":69.99999999999997},{"fixed":false,"id":"c4d700c8","x":15.998182942778433,"y":-0.24112762055227896},{"fixed":false,"id":"c2acbaee","x":17.993802015907704,"y":69.52767700507195},{"fixed":false,"id":"9aae1104","x":-17.99254708501083,"y":69.48207201808897},{"fixed":false,"id":"df6666d7","x":-15.999775402826923,"y":-0.08477652443101409},{"fixed":false,"id":"9f36ae4e","x":17.991380759145258,"y":69.44302748839702},{"fixed":true,"id":"46dceac1~1~origin","x":0,"y":0},{"fixed":true,"id":"46dceac1~1~6b74ad9d","x":-60.621778264921474,"y":34.999999999981284},{"fixed":true,"id":"46dceac1~1~c4d700c8","x":8.207914116341586,"y":13.73426903256087},{"fixed":true,"id":"46dceac1~1~c2acbaee","x":-51.21583354455761,"y":50.34692815897969},{"fixed":true,"id":"46dceac1~1~9aae1104","x":-69.16951301775036,"y":19.159033154637463},{"fixed":true,"id":"46dceac1~1~df6666d7","x":-7.926469077611653,"y":-13.898600215909022},{"fixed":true,"id":"46dceac1~1~9f36ae4e","x":-51.14373554108027,"y":50.30250653077687},{"fixed":true,"id":"46dceac1~2~origin","x":0,"y":0},{"fixed":true,"id":"46dceac1~2~6b74ad9d","x":-60.62177826489989,"y":-35.00000000001868},{"fixed":true,"id":"46dceac1~2~c4d700c8","x":-7.790268826436845,"y":13.975396653113153},{"fixed":true,"id":"46dceac1~2~c2acbaee","x":-69.20963556046532,"y":-19.180748846092243},{"fixed":true,"id":"46dceac1~2~9aae1104","x":-51.176965932739535,"y":-50.3230388634515},{"fixed":true,"id":"46dceac1~2~df6666d7","x":8.073306325215269,"y":-13.81382369147801},{"fixed":true,"id":"46dceac1~2~9f36ae4e","x":-69.13511630022553,"y":-19.140520957620144},{"fixed":true,"id":"46dceac1~3~origin","x":0,"y":0},{"fixed":true,"id":"46dceac1~3~6b74ad9d","x":2.1595664728559238e-11,"y":-69.99999999999997},{"fixed":true,"id":"46dceac1~3~c4d700c8","x":-15.998182942778433,"y":0.24112762055228093},{"fixed":true,"id":"46dceac1~3~c2acbaee","x":-17.99380201590771,"y":-69.52767700507195},{"fixed":true,"id":"46dceac1~3~9aae1104","x":17.992547085010823,"y":-69.48207201808897},{"fixed":true,"id":"46dceac1~3~df6666d7","x":15.999775402826923,"y":0.08477652443101213},{"fixed":true,"id":"46dceac1~3~9f36ae4e","x":-17.991380759145265,"y":-69.44302748839702},{"fixed":true,"id":"46dceac1~4~origin","x":0,"y":0},{"fixed":true,"id":"46dceac1~4~6b74ad9d","x":60.62177826492146,"y":-34.999999999981306},{"fixed":true,"id":"46dceac1~4~c4d700c8","x":-8.207914116341591,"y":-13.734269032560867},{"fixed":true,"id":"46dceac1~4~c2acbaee","x":51.21583354455759,"y":-50.346928158979715},{"fixed":true,"id":"46dceac1~4~9aae1104","x":69.16951301775035,"y":-19.15903315463749},{"fixed":true,"id":"46dceac1~4~df6666d7","x":7.926469077611658,"y":13.898600215909019},{"fixed":true,"id":"46dceac1~4~9f36ae4e","x":51.14373554108025,"y":-50.30250653077689},{"fixed":true,"id":"46dceac1~5~origin","x":0,"y":0},{"fixed":true,"id":"46dceac1~5~6b74ad9d","x":60.62177826489991,"y":35.000000000018645},{"fixed":true,"id":"46dceac1~5~c4d700c8","x":7.790268826436837,"y":-13.975396653113158},{"fixed":true,"id":"46dceac1~5~c2acbaee","x":69.20963556046533,"y":19.180748846092204},{"fixed":true,"id":"46dceac1~5~9aae1104","x":51.17696593273958,"y":50.32303886345147},{"fixed":true,"id":"46dceac1~5~df6666d7","x":-8.073306325215261,"y":13.813823691478015},{"fixed":true,"id":"46dceac1~5~9f36ae4e","x":69.13511630022555,"y":19.1405209576201}]},"uprightAxes":true}}},"name":"Sketch1","suppressed":false},{"id":"e4627c46","kind":{"extrude":{"_0":{"extent":{"distance":{"_0":"15 mm"}},"flipped":false,"operation":"New Body","profiles":[{"curves":["1d1327d8","46dceac1~1~605afd54","46dceac1~2~605afd54","46dceac1~5~1d1327d8"],"hintU":-13.689120705940445,"hintV":17.482419902949356},{"curves":["46dceac1~1~4cd2b0b2","46dceac1~2~4cd2b0b2","46dceac1~3~4cd2b0b2","46dceac1~4~4cd2b0b2","4cd2b0b2"],"hintU":2.6419815014586914,"hintV":4.597081310929727},{"curves":["46dceac1~1~605afd54","46dceac1~4~1d1327d8","46dceac1~5~1d1327d8","605afd54"],"hintU":8.295659402611166,"hintV":20.596336238290338},{"curves":["1d1327d8","46dceac1~1~605afd54","46dceac1~5~1d1327d8","605afd54","845eb1f1"],"hintU":-5.6129433232119466,"hintV":56.030220175562384},{"curves":["46dceac1~4~1d1327d8","46dceac1~5~1d1327d8","46dceac1~5~605afd54","46dceac1~5~845eb1f1","605afd54"],"hintU":45.717122390066464,"hintV":32.87606159568494},{"curves":["46dceac1~3~1d1327d8","46dceac1~4~1d1327d8","46dceac1~5~605afd54","605afd54"],"hintU":21.984780108551053,"hintV":3.113916335341582},{"curves":["46dceac1~3~1d1327d8","46dceac1~4~1d1327d8","46dceac1~4~605afd54","46dceac1~4~845eb1f1","46dceac1~5~605afd54"],"hintU":51.33006571327837,"hintV":-23.15415857987742},{"curves":["46dceac1~2~1d1327d8","46dceac1~3~1d1327d8","46dceac1~3~605afd54","46dceac1~3~845eb1f1","46dceac1~4~605afd54"],"hintU":5.6129433232119395,"hintV":-56.030220175562384},{"curves":["46dceac1~2~1d1327d8","46dceac1~3~1d1327d8","46dceac1~4~605afd54","46dceac1~5~605afd54"],"hintU":13.689120705939478,"hintV":-17.482419902949918},{"curves":["46dceac1~2~1d1327d8","46dceac1~3~1d1327d8","46dceac1~5~605afd54","4cd2b0b2","605afd54"],"hintU":14.586710389858089,"hintV":-8.482416519648787},{"curves":["46dceac1~1~4cd2b0b2","46dceac1~1~605afd54","46dceac1~3~1d1327d8","46dceac1~4~1d1327d8","605afd54"],"hintU":14.639343386425672,"hintV":8.391253495439136},{"curves":["46dceac1~1~605afd54","46dceac1~2~4cd2b0b2","46dceac1~2~605afd54","46dceac1~4~1d1327d8","46dceac1~5~1d1327d8"],"hintU":0.05263299656759498,"hintV":16.87367001508791},{"curves":["46dceac1~1~1d1327d8","46dceac1~2~1d1327d8","46dceac1~3~605afd54","46dceac1~4~605afd54"],"hintU":-8.295659402611037,"hintV":-20.596336238290426},{"curves":["46dceac1~1~1d1327d8","46dceac1~2~1d1327d8","46dceac1~4~605afd54","46dceac1~5~605afd54","4cd2b0b2"],"hintU":-0.05263299656758726,"hintV":-16.873670015087914},{"curves":["1d1327d8","46dceac1~1~1d1327d8","46dceac1~3~605afd54","46dceac1~4~605afd54","4cd2b0b2"],"hintU":-14.639343386425674,"hintV":-8.39125349543913},{"curves":["1d1327d8","46dceac1~2~605afd54","46dceac1~3~4cd2b0b2","46dceac1~3~605afd54","46dceac1~5~1d1327d8"],"hintU":-14.586710389858093,"hintV":8.482416519648778},{"curves":["1d1327d8","46dceac1~1~1d1327d8","46dceac1~2~605afd54","46dceac1~3~605afd54"],"hintU":-21.984780108551046,"hintV":-3.113916335341711},{"curves":["46dceac1~1~1d1327d8","46dceac1~2~1d1327d8","46dceac1~2~605afd54","46dceac1~2~845eb1f1","46dceac1~3~605afd54"],"hintU":-45.71712239006644,"hintV":-32.87606159568497},{"curves":["1d1327d8","46dceac1~1~1d1327d8","46dceac1~1~605afd54","46dceac1~1~845eb1f1","46dceac1~2~605afd54"],"hintU":-51.33006571327837,"hintV":23.154158579877404}],"sketch":"6461910e"}}},"name":"Extrude1","suppressed":false}],"hidden":["6461910e"],"parameters":[],"version":1}
"""#

    private func star() throws -> CADDocument {
        try JSONDecoder().decode(CADDocument.self, from: Data(Self.star.utf8))
    }

    private func outline(_ doc: CADDocument) throws -> [String] {
        let body = try #require(Regenerator.regenerate(doc).body("e4627c46"))
        return try body.loopEdges(face: "e4627c46.end", edge: "e4627c46.end|e4627c46.side.845eb1f1")
    }

    @Test func theOutlineCanBeChamferedAlthoughTheBodyHasSlits() throws {
        let doc = try star()
        let edges = try outline(doc)
        #expect(edges.count == 18, "six arcs and twelve sides: \(edges.count)")
        let before = try #require(Regenerator.regenerate(doc).body("e4627c46")).volume
        for size in ["0.5 mm", "2 mm"] {
            var d = doc
            d.features.append(Feature(id: "c", name: "Chamfer1", .chamfer(EdgeFeature(edges: edges.map { EdgeRef(body: "e4627c46", edge: $0) }, size: size))))
            let r = Regenerator.regenerate(d)
            #expect(r.errors.isEmpty, "a \(size) chamfer of the outline: \(r.errors)")
            let after = try #require(r.body("e4627c46")).volume
            let width = size == "0.5 mm" ? 0.5 : 2.0
            let bevel = 830 * width * width / 2  // the outline is about 830 mm long
            #expect(abs((before - after) - bevel) < 0.05 * bevel, "\(size): \(before - after) came off, expected about \(bevel)")
        }
    }

    /// Two blocks joined that meet along one edge only: valid to the kernel, and still named with the step that did it. With 1 mm of
    /// overlap, or lying side against side, there is nothing to say.
    @Test(arguments: [(20.0, false), (19.0, true)]) func aBodyThatOnlyTouchesItselfIsAFlaw(across: Double, sound: Bool) throws {
        var doc = CADDocument()
        func box(_ id: String, _ at: Double, _ op: BodyOperation) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(at) mm", v: "\(at) mm", width: "20 mm", length: "20 mm", height: "8 mm",
                                                                 operation: op, target: op == .join ? "a" : nil)))
        }
        doc.features = [box("a", 0, .newBody), box("b", across, .join)]
        let r = Regenerator.regenerate(doc), body = try #require(r.body("a"))
        #expect(r.errors.isEmpty && r.bodies.count == 1 && body.isValid)
        #expect(body.isSound == sound)
        #expect(Regenerator.flaws(in: doc, built: r) == (sound ? [:] : ["a": "b"]))
    }

    /// Such a body builds without an error, so the step that made it has to be named some other way.
    @Test func theStepThatLeftTheFlawIsFound() throws {
        var doc = try star()
        doc.features.append(Feature(id: "box", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "200 mm"))))
        let r = Regenerator.regenerate(doc)
        #expect(r.errors.isEmpty && Regenerator.flaws(in: doc, built: r) == ["e4627c46": "e4627c46"])
        doc.features.removeFirst(2)
        #expect(Regenerator.flaws(in: doc, built: Regenerator.regenerate(doc)).isEmpty)
    }

    @Test func aRoundOfTheOutlineWorksToo() throws {
        let doc = try star()
        var d = doc
        d.features.append(Feature(id: "f", name: "Fillet1", .fillet(EdgeFeature(edges: try outline(doc).map { EdgeRef(body: "e4627c46", edge: $0) }, size: "2 mm"))))
        let r = Regenerator.regenerate(d)
        #expect(r.errors.isEmpty, "\(r.errors)")
    }
}
