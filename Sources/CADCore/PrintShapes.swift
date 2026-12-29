// Print Shapes: changes to a part that only make sense because it is 3D printed. A pointed roof for a hole on its side, a thin layer to
// bridge the ledge of an upside-down counterbore, grooves to grip, a honeycomb to save plastic, a strip thin enough to bend, a ball and
// its socket, and a pocket that a nut is put in while the printer waits. One kind of step with a style, as they are all alike in the
// timeline: a face, and a few sizes. They are built in CADKernel (PrintShapeBuilder).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct PrintShapeFeature: Codable, Hashable, Sendable, PlacedOnFace {
    public enum Style: String, Codable, CaseIterable, Sendable {
        case teardrop, bridge, grip, honeycomb, lattice, livingHinge, ball, socket, nutPocket
        // Mounts: what holds the part to something bought, or two parts together (PrintMounts.swift).
        case snapClip, dovetailRail, dovetailSlot, keyhole, motor, fan, monitor, tripod, actionCamera, usbPort, boardPosts, boardHolder
        case pegboardHook, honeycombWall, openGrid

        /// The shapes that only change how the part prints or feels, and those that hold it to something.
        public static let shapes = allCases.filter { !$0.isMount }
        public static let mounts = allCases.filter(\.isMount)

        public var title: String {
            switch self {
            case .snapClip: "Snap Clip"
            case .dovetailRail: "Dovetail Rail"
            case .dovetailSlot: "Dovetail Slot"
            case .keyhole: "Keyhole Hanger"
            case .motor: "NEMA 17 Motor"
            case .fan: "Fan"
            case .monitor: "VESA Holes"
            case .tripod: "Tripod Nut"
            case .actionCamera: "Action Camera Mount"
            case .usbPort: "USB-C Opening"
            case .boardPosts: "Raspberry Pi Posts"
            case .boardHolder: "ESP32 Holder"
            case .pegboardHook: "Skådis Hooks"
            case .honeycombWall: "Honeycomb Wall Plug"
            case .openGrid: "openGrid Snap"
            case .teardrop: "Teardrop Hole"
            case .bridge: "Bridge Layer"
            case .grip: "Grip Grooves"
            case .honeycomb: "Honeycomb"
            case .lattice: "Lattice"
            case .livingHinge: "Living Hinge"
            case .ball: "Ball Joint"
            case .socket: "Ball Socket"
            case .nutPocket: "Buried Nut"
            }
        }
    }

    /// One of the sizes a style has, as the inspector and the parameters name it.
    public struct Size: Sendable {
        public var field: Field
        public var title: String
        public var parameter: String
        public var note: String
        init(_ field: Field, _ title: String, _ parameter: String, _ note: String) {
            self.field = field; self.title = title; self.parameter = parameter; self.note = note
        }
    }
    public enum Field: String, Sendable, CaseIterable { case size, depth, gap, margin }

    public var style: Style
    /// The face it is made on: the wall of the hole (teardrop, nutPocket), the ledge (bridge), or the face it goes on.
    public var face: FaceRef
    /// Which way is up when it prints, in the design: three numbers. For the teardrop's point and the nut's way in.
    public var up: [Double]
    /// Where on the face (livingHinge, ball, socket).
    public var u: String
    public var v: String
    public var fromPart: Bool?
    public var size: String
    public var depth: String
    public var gap: String
    public var margin: String
    /// The living hinge goes the other way across the face; a mount is turned a quarter.
    public var turned: Bool
    /// The screw a nut is for.
    public var screw: String?
    /// Which of the ready sizes a mount was given ("60 mm"); nil where there is only one.
    public var variant: String?

    public init(style: Style, face: FaceRef, up: [Double] = [0, 0, 1], u: String = "0 mm", v: String = "0 mm", size: String = "0 mm",
                depth: String = "0 mm", gap: String = "0 mm", margin: String = "0 mm", turned: Bool = false, screw: String? = nil) {
        self.style = style; self.face = face; self.up = up; self.u = u; self.v = v
        self.size = size; self.depth = depth; self.gap = gap; self.margin = margin; self.turned = turned; self.screw = screw
    }

    public subscript(field: Field) -> String {
        get { switch field { case .size: size; case .depth: depth; case .gap: gap; case .margin: margin } }
        set { switch field { case .size: size = newValue; case .depth: depth = newValue; case .gap: gap = newValue; case .margin: margin = newValue } }
    }

    /// Whether it sits at a point of its face.
    public var hasPlace: Bool { style.isMount || [.livingHinge, .ball, .socket].contains(style) }

    /// The sizes this style uses; the others are left alone.
    public static func sizes(of style: Style) -> [Size] {
        switch style {
        case .teardrop: []
        case .bridge: [Size(.depth, "Thickness", "BridgeThickness", "How thick the layer over the hole is: one printed layer. Push the screw or a drill through it after printing")]
        case .grip: [Size(.gap, "From groove to groove", "GripSpacing", "How far apart the grip grooves are"),
                     Size(.depth, "Depth", "GripDepth", "How deep the grip grooves are"),
                     Size(.margin, "Plain edge", "GripEdge", "How much is left smooth at the edges of the grip")]
        case .honeycomb: [Size(.size, "Hole width", "HoneycombHole", "How wide each honeycomb hole is, from flat side to flat side"),
                          Size(.gap, "Wall between", "HoneycombWall", "How thick the walls between the honeycomb holes are"),
                          Size(.margin, "Solid edge", "HoneycombEdge", "How much is left solid round the honeycomb"),
                          Size(.depth, "Depth", "HoneycombDepth", "How deep the honeycomb goes")]
        case .lattice: [Size(.size, "Triangle side", "LatticeHole", "How long the side of each triangular hole is"),
                        Size(.gap, "Strut", "LatticeStrut", "How wide the struts between the triangles are"),
                        Size(.margin, "Solid edge", "LatticeEdge", "How much is left solid round the lattice"),
                        Size(.depth, "Depth", "LatticeDepth", "How deep the lattice goes")]
        case .livingHinge: [Size(.size, "Width of the strip", "BendWidth", "How wide the thin strip is that bends. Wider bends further"),
                            Size(.depth, "Thickness of the strip", "BendThickness", "How thick the strip is that bends: two or three printed layers")]
        case .ball: [Size(.size, "Ball", "BallSize", "How big the ball of the joint is"),
                     Size(.depth, "Neck", "BallNeck", "How long the neck under the ball is. Longer lets it swing further")]
        case .socket: [Size(.size, "Ball", "BallSize", "How big the ball of the joint is"),
                       Size(.gap, "Gap round the ball", "BallGap", "The gap between the ball and its socket. More makes the joint looser"),
                       Size(.depth, "Wall", "SocketWall", "How thick the wall of the socket is. Thinner snaps on more easily")]
        case .nutPocket: [Size(.size, "Pocket width", "NutPocketWidth", "How wide the pocket for the nut is, from flat side to flat side"),
                          Size(.gap, "Pocket height", "NutPocketHeight", "How high the pocket for the nut is"),
                          Size(.depth, "Plastic over the nut", "NutCover", "How much plastic is over the nut")]
        default: mountSizes(of: style)
        }
    }
}
