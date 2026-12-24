// Test ▸ Motion ▸ Make It Move: click a piece, say which way it goes and how far. One undo step adds what the move needs: a size that is
// 0 in the design, and a Move step that follows it. Nothing in the design shifts; Motion changes the size to try the move.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

/// The move being set up in Motion's panel.
struct MoveInMaking: Equatable {
    enum Way: String, CaseIterable, Identifiable {
        case up = "Up", down = "Down", left = "To the left", right = "To the right", back = "Toward the back", front = "Toward the front"
        var id: String { rawValue }
    }

    var body: FeatureID?
    var way = Way.down
    var distance = "10"
}

extension DocumentModel {
    /// Starts asking for the piece; one that is already picked is it.
    func startMakingMove() {
        if pendingTool != nil { cancelTool() }
        let picked = selection.first { $0.isWholeBody || $0.isFace }.flatMap { meshes[safe: $0.body]?.id }
        makingMove = MoveInMaking(body: picked ?? (ownBodies.count == 1 ? ownBodies[0].id : nil))
        showPieceInMaking()
    }

    func endMakingMove() {
        guard makingMove != nil else { return }
        makingMove = nil
        selection = []
        overlayRevision += 1
    }

    /// What the hint line says while a move is being made.
    var makingMovePrompt: String { makingMove?.body == nil ? "Click the piece that should move" : "Choose which way and how far in the panel, or click another piece" }

    func pickPieceToMove(_ pick: PickID?) {
        guard let pick, let id = meshes[safe: pick.body]?.id else { return }
        makingMove?.body = id
        showPieceInMaking()
    }

    private func showPieceInMaking() {
        selection = []
        if let id = makingMove?.body { selectBodies([id], replacing: []) }
        overlayRevision += 1
    }

    /// Why the move can't be made yet; nil when it can.
    var makingMoveMissing: String? {
        guard let making = makingMove else { return nil }
        guard let id = making.body, bodies.contains(where: { $0.id == id }) else { return "Click the piece that should move." }
        guard let d = try? ParameterEvaluator.evaluate(document.parameters).value(of: making.distance, kind: .length), d > 0 else {
            return "Type how far it goes, more than 0 mm."
        }
        return nil
    }

    /// Adds the size and the step, and sets Motion to try them.
    func makeItMove() {
        guard let making = makingMove, makingMoveMissing == nil, let id = making.body, let body = bodies.first(where: { $0.id == id }) else { return }
        let piece = Self.shortName(body.name), name = Self.moveParameterName(for: piece, taken: document.parameters.map(\.name))
        var move = MoveFeature(bodies: [id])
        switch making.way {
        case .up: move.dz = name; move.arrow = .z
        case .down: move.dz = "-\(name)"; move.arrow = .z
        case .right: move.dx = name; move.arrow = .x
        case .left: move.dx = "-\(name)"; move.arrow = .x
        case .back: move.dy = name; move.arrow = .y
        case .front: move.dy = "-\(name)"; move.arrow = .y
        }
        let used = motionSetup
        endMakingMove()
        mutate("Make It Move") { d in
            d.parameters.append(Parameter(name, "0 mm", comment: "How far \(piece) has moved. Keep it at 0 here; Test changes it to try the move."))
            d.addFeature(Feature(name: d.nextName("Move"), .move(move)))
            d.motion = used
            d.motion.parameter = name
            d.motion.from = "0"
            d.motion.to = making.distance
        }
        motion.message = nil
        showMotionStep(nil)
    }

    /// "ButtonCapMoved" for "Button cap": letters and numbers only, and not a name already there.
    static func moveParameterName(for piece: String, taken: [String]) -> String {
        let words = piece.split { !($0.isLetter || $0.isNumber) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        var base = words.joined() + "Moved"
        if base.first?.isLetter != true { base = "Piece" + base }
        let used = Set(taken.map { $0.lowercased() })
        var name = base, n = 2
        while used.contains(name.lowercased()) { name = "\(base)\(n)"; n += 1 }
        return name
    }
}
