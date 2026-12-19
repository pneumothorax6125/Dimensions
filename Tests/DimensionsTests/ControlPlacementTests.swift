import Foundation
import Testing
@testable import Dimensions

struct ControlPlacementTests {
    private let x: ClosedRange<CGFloat> = 0...800, y: ClosedRange<CGFloat> = 0...600

    @Test func staysPutWhenNothingIsInTheWay() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 40)
        #expect(ControlPlacement.clear(rect, of: [CGRect(x: 500, y: 500, width: 20, height: 20)], x: x, y: y) == rect)
    }

    /// A wide bar over a gizmo: the nearest side of one handle lands on the next, so it has to go past both.
    @Test func clearsEveryHandleOfACluster() {
        let zones = [CGRect(x: 300, y: 200, width: 24, height: 80), CGRect(x: 360, y: 220, width: 60, height: 30),
                     CGRect(x: 340, y: 285, width: 120, height: 30), CGRect(x: 180, y: 130, width: 24, height: 24)]
        let bar = CGRect(x: 220, y: 215, width: 460, height: 60)
        let placed = ControlPlacement.clear(bar, of: zones, x: x, y: y)
        #expect(!zones.contains { $0.intersects(placed) })
        #expect(placed.size == bar.size)
        #expect(x.contains(placed.minX) && y.contains(placed.minY))
    }

    @Test func prefersBelowThenRightBetweenEquallyNearPlaces() {
        let rect = CGRect(x: 100, y: 100, width: 40, height: 40)
        let placed = ControlPlacement.clear(rect, of: [rect.insetBy(dx: 10, dy: 10)], x: x, y: y)
        #expect(placed.origin == CGPoint(x: 100, y: 136))
    }

    @Test func givesBackTheRectWhenThereIsNoRoom() {
        let rect = CGRect(x: 10, y: 10, width: 100, height: 40)
        #expect(ControlPlacement.clear(rect, of: [CGRect(x: -100, y: -100, width: 2000, height: 2000)], x: x, y: y) == rect)
    }
}
