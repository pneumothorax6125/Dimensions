// View ▸ Compare Size With: a well-known thing stood beside the part at its real size, to see how big the part really is. It is
// a body of its own that is there for reference only, so it is never printed or exported, and the move check looks past it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import simd

enum SizeObject: String, CaseIterable, Identifiable {
    case coin, card, battery, can

    /// The body's id in the document.
    var id: FeatureID { Self.prefix + rawValue }
    private static let prefix = "size-object-"
    static func isOne(_ id: FeatureID) -> Bool { id.hasPrefix(prefix) }

    var title: String {
        switch self {
        case .coin: "Coin"
        case .card: "Bank Card"
        case .battery: "AA Battery"
        case .can: "Soda Can (330 ml)"
        }
    }

    var icon: String {
        switch self {
        case .coin: "coin"
        case .card: "bank-card"
        case .battery: "battery"
        case .can: "cylinder"
        }
    }

    /// mm, standing (the card and the coin lie flat).
    var size: SIMD3<Double> {
        switch self {
        case .coin: SIMD3(25, 25, 2)
        case .card: SIMD3(85.6, 53.98, 0.76)
        case .battery: SIMD3(14.5, 14.5, 50.5)
        case .can: SIMD3(66, 66, 115)
        }
    }

    private var isRound: Bool { self != .card }

    var color: BodyColor {
        switch self {
        case .coin: BodyColor(red: UInt8(212), green: 175, blue: 90)
        case .card: BodyColor(red: UInt8(52), green: 92, blue: 160)
        case .battery: BodyColor(red: UInt8(190), green: 130, blue: 60)
        case .can: BodyColor(red: UInt8(200), green: 48, blue: 48)
        }
    }

    func feature(u: Double, v: Double) -> Feature {
        func mm(_ x: Double) -> String { MotionCheck.expression(x, .length) }
        return Feature(id: id, name: title, .primitive(PrimitiveFeature(kind: isRound ? .cylinder : .box, plane: .xy, u: mm(u), v: mm(v), width: mm(size.x),
                                                                        length: mm(size.y), height: mm(size.z), diameter: mm(size.x), operation: .newBody)))
    }
}

extension DocumentModel {
    func showsSizeObject(_ object: SizeObject) -> Bool { document.features.contains { $0.id == object.id } }

    /// Stands it to the right of all that is shown, on the same floor, or takes it away again.
    func setSizeObject(_ object: SizeObject, _ on: Bool) {
        guard on != showsSizeObject(object) else { return }
        let lift = object.id + "-lift"
        guard on else {
            mutate("Remove \(object.title)") { d in
                let gone = d.features.indices.filter { d.features[$0].id == object.id || d.features[$0].id == lift }
                if let r = d.rollback { d.rollback = r - gone.filter { $0 < r }.count }
                d.features.removeAll { $0.id == object.id || $0.id == lift }
                d.referenceBodies.remove(object.id)
                d.bodyNames[object.id] = nil
                d.bodyColors[object.id] = nil
                d.hidden.remove(object.id)
            }
            return
        }
        let boxes = bodies.filter { !isHidden($0.id) }.compactMap(\.body.exactBounds)
        let lo = boxes.map(\.min).reduce(SIMD3(repeating: Double.infinity), simd_min), hi = boxes.map(\.max).reduce(SIMD3(repeating: -Double.infinity), simd_max)
        let gap = boxes.isEmpty ? 0 : max(10, 0.1 * (hi.x - lo.x))
        let u = boxes.isEmpty ? 0 : hi.x + gap + object.size.x / 2, v = boxes.isEmpty ? 0 : (lo.y + hi.y) / 2, floor = boxes.isEmpty ? 0 : lo.z
        mutate("Compare with \(object.title)") { d in
            d.insertAtMarker(object.feature(u: u, v: v))
            if abs(floor) > 1e-3 {
                d.insertAtMarker(Feature(id: lift, name: "Place \(object.title)", .move(MoveFeature(bodies: [object.id], dz: MotionCheck.expression(floor, .length)))))
            }
            d.referenceBodies.insert(object.id)
            d.bodyNames[object.id] = object.title
            d.bodyColors[object.id] = object.color
        }
        regenerate(fit: true)  // fits the view once the object is there, not before
    }
}
