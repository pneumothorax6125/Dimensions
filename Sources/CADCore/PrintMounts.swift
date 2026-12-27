// Mounts: the shapes that hold a part to something bought (a motor, a fan, a board, a wall system) or two parts together (a clip, a
// dovetail). They are Print Shapes like the others; here are their sizes and the ready ones to choose from. The sizes are those of the
// things themselves, from their makers' drawings; the shapes are this app's own.
// openGrid's snap follows the openGrid standard by David D, which is free to use with his name (CC BY 4.0).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension PrintShapeFeature.Style {
    public var isMount: Bool {
        switch self {
        case .teardrop, .bridge, .grip, .honeycomb, .lattice, .livingHinge, .ball, .socket, .nutPocket: false
        default: true
        }
    }

    /// The other half, whose sizes it shares.
    public var mate: Self? {
        switch self {
        case .ball: .socket
        case .socket: .ball
        case .dovetailRail: .dovetailSlot
        case .dovetailSlot: .dovetailRail
        default: nil
        }
    }
}

/// A ready size of a mount.
public struct MountVariant: Equatable, Sendable, Identifiable {
    public var name: String
    public var values: [PrintShapeFeature.Field: Double]
    public var id: String { name }

    init(_ name: String, _ values: [PrintShapeFeature.Field: Double]) { self.name = name; self.values = values }
}

/// A circuit board: its outline and where its holes are, from its middle.
public struct MountBoard: Sendable {
    public var size: SIMD2<Double>
    public var holes: [SIMD2<Double>]

    public static func named(_ name: String?) -> MountBoard {
        func square(_ x: Double, _ y: Double) -> [SIMD2<Double>] { [SIMD2(-x / 2, -y / 2), SIMD2(x / 2, -y / 2), SIMD2(-x / 2, y / 2), SIMD2(x / 2, y / 2)] }
        switch name {
        case "Zero": return MountBoard(size: SIMD2(65, 30), holes: square(58, 23))
        case "Pico": return MountBoard(size: SIMD2(51, 21), holes: square(47, 11.4))
        // The holes are 3.5 mm from three of the edges, so not in the middle of the board.
        default: return MountBoard(size: SIMD2(85, 56), holes: square(58, 49).map { $0 + SIMD2(-10, 0) })
        }
    }
}

extension PrintShapeFeature {
    /// The ready sizes of a style, the usual one first. Each has a number for every size the style has; `gap` nil: the printer's own fit.
    public static func variants(of style: Style) -> [MountVariant] {
        switch style {
        case .snapClip: [.init("Usual", [.size: 12, .depth: 1.5, .gap: 1, .margin: 8])]
        case .dovetailRail: [.init("Usual", [.size: 14, .depth: 4, .margin: 30])]
        case .dovetailSlot: [.init("Usual", [.size: 14, .depth: 4, .margin: 30])]  // its gap is the printer's
        case .keyhole: [.init("4 mm screw", [.size: 9, .gap: 4.8, .depth: 3.6, .margin: 10]), .init("3.5 mm screw", [.size: 8, .gap: 4, .depth: 3.2, .margin: 10]),
                        .init("5 mm screw", [.size: 11, .gap: 5.8, .depth: 4.2, .margin: 10])]
        case .motor: [.init("NEMA 17", [.size: 31, .gap: 3.4, .depth: 22.5])]
        case .fan: [.init("40 mm", [.size: 32, .gap: 3.4, .depth: 38]), .init("30 mm", [.size: 24, .gap: 3.2, .depth: 28]), .init("60 mm", [.size: 50, .gap: 4.4, .depth: 58]),
                    .init("80 mm", [.size: 71.5, .gap: 4.4, .depth: 77]), .init("120 mm", [.size: 105, .gap: 4.4, .depth: 117])]
        case .monitor: [.init("100 mm", [.size: 100, .gap: 5]), .init("75 mm", [.size: 75, .gap: 5])]
        case .tripod: [.init("1/4 inch", [.size: 11.4, .depth: 5.9, .gap: 6.9])]
        case .actionCamera: [.init("Three prongs", [.size: 5.3, .depth: 9.5, .gap: 3.2]), .init("Two prongs", [.size: 5.3, .depth: 9.5, .gap: 3.2])]
        case .usbPort: [.init("Socket on a board", [.size: 9.9, .gap: 4.3]), .init("Whole plug", [.size: 13.9, .gap: 8])]
        case .boardPosts: [.init("Pi 4 and 5", [.size: 5.6, .gap: 2.2, .depth: 5]), .init("Zero", [.size: 5.6, .gap: 2.2, .depth: 5]), .init("Pico", [.size: 4.6, .gap: 1.7, .depth: 5])]
        case .boardHolder: [.init("DevKitC", [.size: 48.3, .margin: 28, .depth: 9]), .init("C3 SuperMini", [.size: 22.5, .margin: 18, .depth: 5])]
        case .pegboardHook: [.init("Two hooks", [.size: 4.5, .gap: 5.5, .depth: 6]), .init("One hook", [.size: 4.5, .gap: 5.5, .depth: 6])]
        case .honeycombWall: [.init("Usual", [.size: 19.7, .depth: 7.5, .gap: 0.5])]
        case .openGrid: [.init("Lite", [.size: 24.8, .depth: 3.4, .gap: 0.4])]
        case .teardrop, .bridge, .grip, .honeycomb, .lattice, .livingHinge, .ball, .socket, .nutPocket: []
        }
    }

    static func mountSizes(of style: Style) -> [Size] {
        switch style {
        case .snapClip: [Size(.size, "Reach", "ClipReach", "How far the clip stands out before its hook: the thickness of what it goes through"),
                         Size(.depth, "Thickness", "ClipThickness", "How thick the arm of the clip is. Thinner bends more easily"),
                         Size(.gap, "Hook", "ClipHook", "How far the hook of the clip sticks out"),
                         Size(.margin, "Width", "ClipWidth", "How wide the clip is")]
        case .dovetailRail: [Size(.size, "Width", "DovetailWidth", "How wide the dovetail is at its widest"),
                             Size(.depth, "Height", "DovetailHeight", "How far the dovetail stands out"),
                             Size(.margin, "Length", "DovetailLength", "How long the dovetail is")]
        case .dovetailSlot: [Size(.size, "Width", "DovetailWidth", "How wide the dovetail is at its widest"),
                             Size(.depth, "Height", "DovetailHeight", "How far the dovetail stands out"),
                             Size(.margin, "Length", "DovetailLength", "How long the dovetail is"),
                             Size(.gap, "Gap", "DovetailGap", "The gap all round the dovetail in its slot. More slides more easily")]
        case .keyhole: [Size(.size, "Hole for the head", "KeyholeHead", "How wide the hole is that the screw's head goes in"),
                        Size(.gap, "Slot", "KeyholeSlot", "How wide the slot is that the screw slides up"),
                        Size(.depth, "Room for the head", "KeyholeRoom", "How deep the room for the screw's head is, behind the 2.4 mm that hold it"),
                        Size(.margin, "Slide", "KeyholeSlide", "How far the part comes down on the screw")]
        case .motor: [Size(.size, "Between the screws", "MotorScrewSpacing", "How far apart the motor's screws are, from middle to middle"),
                      Size(.depth, "Middle hole", "MotorHole", "How wide the hole in the middle is, for the ring round the shaft"),
                      Size(.gap, "Screw holes", "MotorScrewHole", "How wide the holes for the motor's screws are")]
        case .fan: [Size(.size, "Between the screws", "FanScrewSpacing", "How far apart the fan's screws are, from middle to middle"),
                    Size(.depth, "Opening", "FanOpening", "How wide the round opening for the air is"),
                    Size(.gap, "Screw holes", "FanScrewHole", "How wide the holes for the fan's screws are")]
        case .monitor: [Size(.size, "Between the screws", "MonitorScrewSpacing", "How far apart the monitor's screws are, from middle to middle"),
                        Size(.gap, "Screw holes", "MonitorScrewHole", "How wide the holes for the monitor's screws are")]
        case .tripod: [Size(.size, "Pocket width", "TripodNutWidth", "How wide the pocket for the nut is, from flat side to flat side"),
                       Size(.depth, "Pocket depth", "TripodNutDepth", "How deep the pocket for the nut is"),
                       Size(.gap, "Screw hole", "TripodScrewHole", "How wide the hole for the tripod's screw is")]
        case .actionCamera: [Size(.size, "Bolt hole", "CameraBoltHole", "How wide the hole for the bolt is"),
                             Size(.depth, "Bolt height", "CameraBoltHeight", "How high over the part the middle of the bolt is"),
                             Size(.gap, "Between the prongs", "CameraProngGap", "The gap a prong of the other half goes in")]
        case .usbPort: [Size(.size, "Width", "UsbWidth", "How wide the opening is"), Size(.gap, "Height", "UsbHeight", "How high the opening is")]
        case .boardPosts: [Size(.depth, "Height", "PostHeight", "How high the board stands over the part"),
                           Size(.size, "Post width", "PostWidth", "How wide each post is"),
                           Size(.gap, "Screw hole", "PostScrewHole", "How wide the hole in each post is. The screw cuts its own thread")]
        case .boardHolder: [Size(.size, "Board length", "BoardLength", "How long the board is"), Size(.margin, "Board width", "BoardWidth", "How wide the board is"),
                            Size(.depth, "Room under the board", "BoardRoom", "How high the board stands, so that its pins have room"),
                            Size(.gap, "Gap", "BoardGap", "The gap round the board")]
        case .pegboardHook: [Size(.size, "Hook width", "HookWidth", "How wide each hook is. The slots in the board are 5 mm wide"),
                             Size(.gap, "Board", "HookGap", "The room for the board behind the part. The board is 5 mm thick"),
                             Size(.depth, "Drop", "HookDrop", "How far the hooks reach down behind the board")]
        case .honeycombWall: [Size(.size, "Width", "PlugWidth", "How wide the plug is, from flat side to flat side. The holes in the wall are 20 mm"),
                              Size(.depth, "Length", "PlugLength", "How far the plug goes into the wall. The wall is 8 mm thick"),
                              Size(.gap, "Catch", "PlugCatch", "How far the small catches stick out. More holds tighter")]
        case .openGrid: [Size(.size, "Width", "SnapWidth", "How wide the snap is, from flat side to flat side"),
                         Size(.depth, "Depth", "SnapDepth", "How far the snap goes into the board"),
                         Size(.gap, "Catch", "SnapCatch", "How far the small catches stick out. More holds tighter")]
        case .teardrop, .bridge, .grip, .honeycomb, .lattice, .livingHinge, .ball, .socket, .nutPocket: []
        }
    }
}
