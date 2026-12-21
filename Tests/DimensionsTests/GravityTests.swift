// "Down when in use", the part's own weight, and Split/Mold axes in plain words (DIM-5).
import CADCore
import CADKernel
import CADStress
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct DownWhenInUseTests {
    /// A key holder modelled flat but hung on a wall: its weights hang toward the front (−Y), not −Z.
    @Test func aWeightHangsTheWayTheTestSaysIsDown() {
        let push = StressPush(faces: [], amount: 1, unit: .kilograms, direction: .down)
        let f = push.force(inward: .zero, down: StressSetup.Down.minusY.vector)
        #expect(simd_distance(f, SIMD3(0, -StressPush.gravity, 0)) < 1e-9)
        let up = StressPush(faces: [], amount: 1, unit: .kilograms, direction: .up)
        #expect(simd_distance(up.force(inward: .zero, down: StressSetup.Down.minusY.vector), SIMD3(0, StressPush.gravity, 0)) < 1e-9)
    }

    @Test func downAsModelledIsMinusZ() {
        let push = StressPush(faces: [], amount: 2, unit: .newtons, direction: .down)
        #expect(push.force(inward: .zero) == SIMD3(0, 0, -2))
    }

    @Test func downAndOwnWeightSurviveAFileAndOldFilesKeepTheOldWay() throws {
        var setup = StressSetup(body: "b")
        setup.down = .minusY
        setup.ownWeight = true
        let back = try JSONDecoder().decode(StressSetup.self, from: JSONEncoder().encode(setup))
        #expect(back.down == .minusY && back.ownWeight)
        let old = #"{"id":"t","name":"Test 1","body":"b","held":[],"pushes":[],"size":"normal"}"#
        let decoded = try JSONDecoder().decode(StressSetup.self, from: Data(old.utf8))
        #expect(decoded.down == .minusZ && !decoded.ownWeight)
    }

    @Test func everyDownHasPlainWords() {
        #expect(StressPanel.title(of: StressSetup.Down.minusZ) == "Down, as drawn")
        #expect(StressPanel.title(of: StressSetup.Down.minusY) == "Toward the front")
        #expect(Set(StressSetup.Down.allCases.map { StressPanel.title(of: $0) }).count == StressSetup.Down.allCases.count)
    }
}

@Suite(.serialized) struct OwnWeightRunTests {
    /// A 20 × 20 × 100 mm PLA post held at its foot and weighed down by nothing but itself: the foot carries its weight.
    @Test func thePartsOwnWeightIsCarriedByItsHold() throws {
        let body = try KBody.primitive(.box(width: 20, length: 20, height: 100), on: .xy, featureID: "post")
        let m = try body.tessellate()
        let foot = (0..<m.triangleFace.count).first { t in
            (0..<3).allSatisfy { k in abs(Double(m.positions[Int(m.indices[3 * t + k]) * 3 + 2])) < 1e-4 }
        }!
        var setup = StressSetup(body: "post", held: [FaceRef(body: "post", face: m.faceNames[Int(m.triangleFace[foot])])])
        setup.ownWeight = true
        setup.size = .coarse
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
        let carried = try #require(o.parts[0].carried)
        let volume = 20.0 * 20 * 100, area = 2 * (20.0 * 20) + 4 * (20.0 * 100)
        let grams = FilamentEstimate.grams(volume: volume, area: area, density: FilamentEstimate.plaDensity,
                                           infill: OwnWeight.infill, walls: OwnWeight.walls)
        let newtons = grams / 1000 * StressPush.gravity
        print("VERIFY own weight: carried \(carried) N against \(newtons) N (\(grams) g)")
        #expect(abs(carried.z - newtons) < 0.01 * newtons)
        #expect(abs(carried.x) < 1e-6 * newtons && abs(carried.y) < 1e-6 * newtons)
    }
}

@Suite struct PlainAxisWordsTests {
    @Test func splitAndMoldSayWhichWayNotWhichAxis() {
        #expect(MoldAxis.x.piecesWords == "left to right")
        #expect(MoldAxis.y.piecesWords == "front to back")
        #expect(MoldAxis.z.piecesWords == "bottom to top")
        #expect(MoldAxis.x.halvesWords == "left and right halves")
        #expect(MoldAxis.z.halvesWords == "top and bottom halves")
    }
}
