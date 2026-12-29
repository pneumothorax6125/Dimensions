// The formwork for a plaster slip-casting mold (MoldSetup.kind == .plaster). The inverse of a printed mold: instead of a block with a
// cavity, each half gets a tray (a flat plate on the far side of the parting plane, with the body's half and the pour spare standing on
// it) and both share one pair of walls that clamp around the tray. Plaster poured in gives one half of the mold; the other tray gives
// the other. Natches are half balls: a bump on one tray and a dimple on the other, so the plaster halves register.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

/// What a plaster mold build came to, besides the pieces to print.
public struct PlasterMold: Sendable {
    /// The two plaster halves as they come out of the formwork, where they stand around the body (behind the plane first). Not printed.
    public var blocks: [BodyResult] = []
    /// The formwork as it is assembled for each pour, plate on the floor and centred: the tray, then the two walls.
    public var pours: [[BodyResult]] = []
    /// The plaster each half takes (mm³), behind the plane first.
    public var volumes: [Double] = []
    /// The way the walls come apart, in the assembled view (unit length), and how far they are drawn apart when fully open.
    public var wallAxis = SIMD3<Double>(1, 0, 0)
    public var wallTravel = 0.0
    /// How much bigger than the body the mold is made, for the clay to shrink back.
    public var scale = 1.0

    /// Pottery plaster at 70 parts water to 100 plaster by weight: grams of each per cm³ of mold.
    public static let plasterPerCm3 = 0.94, waterPerCm3 = 0.66
    public var plasterGrams: [Double] { volumes.map { $0 / 1000 * Self.plasterPerCm3 } }
    public var waterGrams: [Double] { volumes.map { $0 / 1000 * Self.waterPerCm3 } }
}

extension MoldBuilder {
    static let tongue = 1.2            // how far the plate's ridge reaches into the walls' groove
    static let flangeThickness = 3.0   // each flange where the walls meet: two of them under a binder clip
    static let flangeWidth = 8.0
    static let spareFlare = 1.35       // the pour hole is this much wider at the outside than at the body
    static let spareDraft = 1.15       // and the other way round where the plaster lifts off along it
    static let thinPlaster = 20.0      // plaster thinner than this cracks easily

    /// A box between two opposite corners.
    static func box(_ a: SIMD3<Double>, _ b: SIMD3<Double>) throws -> KBody {
        try makeBlock(centre: (a + b) / 2, size: abs(b - a))
    }

    static func buildPlaster(_ setup: MoldSetup, part: KBody, in r: RegenResult, into out: inout MoldResult) throws {
        let thickness = try length(setup.wall, "plaster thickness", in: r, min: 5)
        let spareDiameter = try length(setup.gateDiameter, "pour hole diameter", in: r, min: 2)
        let shell = max(try length(setup.shell, "printed wall thickness", in: r, min: 1), tongue + 1.5)
        let keyDiameter = setup.keys ? try length(setup.keyDiameter, "key size", in: r) : 0
        let clearance = try length(setup.keyClearance, "fit clearance", in: r, allowZero: true)
        let offset: Double, shrinkage: Double
        do { offset = try r.parameters.value(of: setup.partingOffset, kind: .length) } catch {
            throw MoldError(message: "The parting offset \"\(setup.partingOffset)\" is not a length.")
        }
        do { shrinkage = try r.parameters.value(of: setup.shrinkage, kind: .none) } catch {
            throw MoldError(message: "The shrinkage \"\(setup.shrinkage)\" is not a number (per cent).")
        }
        guard shrinkage >= 0, shrinkage <= 30 else { throw MoldError(message: "The shrinkage must be between 0 and 30 per cent.") }

        guard part.isValid else {
            throw MoldError(message: "The body is not a valid solid (an imported mesh with gaps, for one). Repair it in Design first.")
        }
        guard let bounds = part.exactBounds, part.volume > 1e-6 else { throw MoldError(message: "The body is empty.") }
        let centre = (bounds.min + bounds.max) / 2
        out.bodyVolume = part.volume

        // The parting plane, on the body as it is.
        var normal: SIMD3<Double>
        var point: SIMD3<Double>
        switch setup.parting {
        case .middle(let axis):
            normal = axis.vector; point = centre
        case .plane(let ref):
            let frame: Frame
            do { frame = try Regenerator.resolvePlane(ref, r) } catch { throw MoldError(message: "The parting plane is missing: \(error)") }
            guard let axis = MoldAxis.allCases.first(where: { abs(simd_dot(frame.normal, $0.vector)) > 1 - 1e-6 }) else {
                throw MoldError(message: "The parting plane leans. Only planes square to X, Y or Z can part a mold so far.")
            }
            normal = axis.vector * (simd_dot(frame.normal, axis.vector) > 0 ? 1 : -1)
            point = frame.origin
        }
        point += normal * offset
        let partingAxis = MoldResult.axis(of: normal)
        let k = partingAxis.index
        guard point[k] > bounds.min[k] + 0.2, point[k] < bounds.max[k] - 0.2 else {
            throw MoldError(message: "The seam does not cut through the body.")
        }
        // From here on the normal points up its axis, so "behind" is the low side whatever way a picked plane faces.
        let n = partingAxis.vector
        out.partingNormal = n
        var origin = centre
        origin[k] = point[k]
        out.partingPoint = origin

        // Undercuts: plaster is as rigid as the printed body, so a face that leans back against the pull locks the two together.
        let diagonal = simd_length(bounds.max - bounds.min)
        if let mesh = try? part.tessellate(linearDeflection: max(0.05, diagonal * 0.002)) {
            let analysis = MoldAnalysis.analyse(mesh, partingPoint: origin, normal: n)
            out.analysis = analysis
            if analysis.hasUndercuts {
                let count = analysis.undercutFaces.count
                throw MoldError(message: "\(count) face\(count == 1 ? "" : "s") (\(String(format: "%.0f%%", analysis.undercutShare * 100)) of the surface) can not be released with this seam: the plaster would be locked onto the formwork. Choose another seam or change the body. Show Where It Catches shows the place.")
            }
            if analysis.noDraftShare > 0.25 {
                out.warnings.append("\(String(format: "%.0f%%", analysis.noDraftShare * 100)) of the surface is straight sides (no draft), which plaster drags on. Lean those faces 2° to 3° with Draft in Design.")
            }
        }

        // Bigger by the shrinkage, about a point on the parting plane, so the plane stays where it cuts the body.
        let scale = 1 / (1 - shrinkage / 100)
        let body = scale > 1 + 1e-9 ? try part.scaled(by: scale, about: origin) : part
        guard let big = body.exactBounds else { throw MoldError(message: "The body could not be scaled.") }
        let ext = big.max - big.min
        let mesh = try? body.tessellate(linearDeflection: max(0.05, diagonal * scale * 0.002))

        // The block: the plaster around the body, and the same depth on both sides of the plane so that one pair of walls serves both.
        if thickness < thinPlaster { out.warnings.append("Plaster thinner than \(Int(thinPlaster)) mm cracks easily when it is taken out.") }
        let depth = max(big.max[k] - origin[k], origin[k] - big.min[k]) + thickness
        var low = big.min - SIMD3(repeating: thickness), high = big.max + SIMD3(repeating: thickness)
        low[k] = origin[k] - depth
        high[k] = origin[k] + depth
        out.blockSize = high - low
        let plane = MoldAxis.allCases.filter { $0 != partingAxis }

        // The natches: half balls in the corners, one bigger so the halves only go together one way (they must fit beside the body).
        var keyRadius = keyDiameter / 2
        let fits = (thickness / 2 - 1) / bigKeyShare
        if setup.keys, keyRadius > fits {
            keyRadius = max(fits, 1)
            out.warnings.append("The keys are made smaller (\(String(format: "%.1f", keyRadius * 2)) mm) to fit the plaster: a thicker mold takes bigger ones.")
        }
        let plate = max(shell, keyRadius * bigKeyShare + 1.5)

        // The pour spare: a cone from the body's highest point out to the face of the block, on the parting plane where it can be.
        let up = setup.up.vector
        let upIndex = setup.up.axis.index
        let acrossUp = upIndex != k
        let spot = gateSpot(of: body, mesh: mesh, along: up, bounds: big, ext: ext, radius: spareDiameter / 2,
                            plane: acrossUp ? (k, origin[k]) : nil)
        var gate = spot.point
        if let hand = setup.gatePoint?.vector {
            gate = origin + (hand - origin) * scale
            // Across the seam the hole is shared by both halves: off the seam, one tray would get an overhang that locks the plaster on.
            if acrossUp { gate[k] = origin[k] }
        }
        out.gatePoint = origin + (gate - origin) / scale
        out.gateDiameter = spareDiameter
        if setup.gatePoint == nil {
            // Just off the exact top: on the pole of a round face the kernel's booleans go wrong (see the printed mold).
            for (axis, shift) in zip(MoldAxis.allCases.filter { $0.index != upIndex }, [0.0137, 0.0071]) where !(acrossUp && axis.index == k) {
                gate[axis.index] += shift
            }
        }
        // Where the plaster lifts off sideways to the spare, it widens outwards like a funnel. Where it lifts off along the spare (the seam
        // lies across the pour direction), a funnel would lock it on: there the spare narrows towards the plaster's face.
        var rBody = spareDiameter / 2 * (acrossUp ? 1 : spareDraft)
        var rMouth = spareDiameter / 2 * (acrossUp ? spareFlare : 1)
        /// The cone starts as far under the top as the body's surface has fallen at its rim, so no thin lip of plaster is left around it.
        func startPoint(rim: Double) -> SIMD3<Double> {
            var sink = gateDepth
            if let mesh {
                let top = simd_dot(gate, up), normals = mesh.normals
                for i in stride(from: 0, to: min(mesh.positions.count, normals.count) - 2, by: 3) {
                    let v = SIMD3(Double(mesh.positions[i]), Double(mesh.positions[i + 1]), Double(mesh.positions[i + 2]))
                    let facing = simd_dot(SIMD3(Double(normals[i]), Double(normals[i + 1]), Double(normals[i + 2])), up)
                    let d = v - gate
                    guard facing > 0.2, simd_length(d - up * simd_dot(d, up)) <= rim else { continue }
                    sink = max(sink, min(top - simd_dot(v, up) + 0.2, spareDiameter))
                }
            }
            return gate - up * sink
        }
        var start = startPoint(rim: rBody)
        if !acrossUp {
            // Along the pull, a spare wider than the top of the body overhangs it, and the plaster under that edge is caught: it is
            // made smaller until the whole of its foot stands in the body.
            func stands() throws -> Bool {
                let foot = try rod(from: start, dir: up, diameter: rBody * 2, length: 0.05, id: "foot")
                return try foot.boolean(body, SK_COMMON).volume > foot.volume * 0.98
            }
            var shrunk = false
            while try !stands() {
                shrunk = true
                rBody *= 0.85
                guard rBody >= 2 else {
                    throw MoldError(message: "The top of the body is too narrow for a pour hole when the seam lies across the pour direction. Pour from a side that lies in the seam, or part the mold another way.")
                }
                start = startPoint(rim: rBody)
            }
            rMouth = rBody / spareDraft
            if shrunk { out.warnings.append("The pour hole is made smaller (\(String(format: "%.1f", rMouth * 2)) mm) to stand on the top of the body.") }
        }
        let face = acrossUp ? (up[upIndex] > 0 ? high[upIndex] : -low[upIndex])
            : simd_dot(origin, up) + depth
        let reach = face - simd_dot(start, up)
        guard reach > 0.5 else { throw MoldError(message: "The pour hole is outside the mold. Reset it, or pour from another side.") }
        let spare = try cone(base: start, dir: up, r0: rBody, r1: rMouth, h: reach, id: "spare")
        if setup.gatePoint != nil, let gap = try? body.distance(.body, to: spare, .body), gap.distance > 1e-3 {
            out.warnings.append("The pour hole does not reach the body (\(String(format: "%.1f", gap.distance)) mm away).")
        }

        /// Where the natches stand on the parting plane, with the radius of each.
        func spots(at coordinate: Double) -> [(centre: SIMD3<Double>, radius: Double)] {
            guard setup.keys, keyRadius > 0 else { return [] }
            let (u, w) = (plane[0].index, plane[1].index)
            var list: [(SIMD3<Double>, Double)] = []
            for (i, corner) in [(0, 0), (1, 0), (0, 1), (1, 1)].enumerated() {
                var p = origin
                p[k] = coordinate
                p[u] = corner.0 == 0 ? low[u] + thickness / 2 : high[u] - thickness / 2
                p[w] = corner.1 == 0 ? low[w] + thickness / 2 : high[w] - thickness / 2
                let radius = keyRadius * (i == 3 ? bigKeyShare : 1)
                // One that would sit in the pour hole is left out.
                let d = p - gate
                if acrossUp, simd_dot(d, up) > 0, simd_length(d - up * simd_dot(d, up)) < spareDiameter / 2 * spareFlare + radius + 1 { continue }
                list.append((p, radius))
            }
            return list
        }

        // The trays and the plaster halves, with the plane moved a hair when it lands on a seam of a round face.
        var trays: [KBody] = [], blocks: [KBody] = []
        var shifted = 0.0
        var cavity = 0.0
        search: for shift in [0.0] + nudges {
            let at = origin[k] + shift
            trays = []; blocks = []; cavity = 0
            let model = try body.boolean(spare, SK_FUSE)
            guard model.isValid, model.volume >= body.volume * 0.999 else { continue }
            for side in [-1.0, 1.0] {
                var a = low, b = high
                a[k] = min(at, at + side * depth); b[k] = max(at, at + side * depth)
                let slab = try box(a, b)
                let positive = try model.boolean(slab, SK_COMMON)
                guard positive.isValid, !positive.isEmpty, positive.volume > 1e-3 else { continue search }

                var plateLow = low, plateHigh = high
                plateLow[k] = min(at, at - side * plate); plateHigh[k] = max(at, at - side * plate)
                var tray = try box(plateLow, plateHigh)
                // The ridge round the plate, at half its height, that seats in the walls' groove and holds the tray down under the plaster.
                var ridgeLow = low - SIMD3(repeating: tongue), ridgeHigh = high + SIMD3(repeating: tongue)
                let middle = at - side * plate / 2, ridge = min(2, plate - 1) / 2
                ridgeLow[k] = middle - ridge; ridgeHigh[k] = middle + ridge
                tray = try tray.boolean(try box(ridgeLow, ridgeHigh), SK_FUSE)
                tray = try tray.boolean(positive, SK_FUSE)
                var block = try slab.boolean(model, SK_CUT)
                // The block in front of the plane has the bumps, so its tray (behind the plane) has the dimples; the other way round behind.
                for (i, key) in spots(at: at).enumerated() {
                    let ball = try KBody.primitive(.sphere(diameter: key.radius * 2),
                                                   on: Frame(origin: key.centre, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "natch\(i)")
                    tray = try tray.boolean(ball, side > 0 ? SK_CUT : SK_FUSE)
                    block = try block.boolean(ball, side > 0 ? SK_FUSE : SK_CUT)
                }
                // Volumes are checked, not only validity: the kernel can hand back a valid solid with a part of the work undone.
                let plateVolume = (plateHigh - plateLow).x * (plateHigh - plateLow).y * (plateHigh - plateLow).z
                let slabVolume = (b - a).x * (b - a).y * (b - a).z
                let keys = spots(at: at).reduce(0) { $0 + 4.0 / 3 * .pi * pow($1.radius, 3) }
                guard tray.isValid, block.isValid, tray.volume >= plateVolume + positive.volume - keys - 1,
                      abs(slabVolume - positive.volume - block.volume) <= keys + slabVolume * 0.002 else { continue search }
                trays.append(tray); blocks.append(block)
                cavity += positive.volume
            }
            shifted = shift
            break
        }
        guard trays.count == 2 else {
            throw MoldError(message: "The formwork could not be made with this seam. Move it a little, or choose another.")
        }
        if shifted != 0 { out.warnings.append("The seam was moved\(String(format: "%.2f", abs(shifted))) mm: exactly there it gave a broken split.") }
        let at = origin[k] + shifted

        // The walls, built for the pour in front of the plane (the other pour uses the same pair): a tube around the plate that rises to
        // the depth of the plaster, a groove for the ridge, cut in two across the longer side, a flange beside each cut for a clip.
        let long = plane.max { out.blockSize[$0.index] < out.blockSize[$1.index] }!.index
        let other = plane.first { $0.index != long }!.index
        var inLow = low, inHigh = high
        inLow -= SIMD3(repeating: clearance); inHigh += SIMD3(repeating: clearance)
        inLow[k] = at - plate - 1; inHigh[k] = at + depth + 1
        var outLow = low - SIMD3(repeating: clearance + shell), outHigh = high + SIMD3(repeating: clearance + shell)
        outLow[k] = at - plate; outHigh[k] = at + depth
        var tube = try box(outLow, outHigh).boolean(try box(inLow, inHigh), SK_CUT)
        var grooveLow = low - SIMD3(repeating: tongue + clearance), grooveHigh = high + SIMD3(repeating: tongue + clearance)
        let ridge = min(2, plate - 1) / 2
        grooveLow[k] = at - plate / 2 - ridge - clearance; grooveHigh[k] = at - plate / 2 + ridge + clearance
        tube = try tube.boolean(try box(grooveLow, grooveHigh), SK_CUT)
        let mid = (low[long] + high[long]) / 2
        var walls: [KBody] = []
        for side in [-1.0, 1.0] {
            var a = outLow - SIMD3(repeating: 1), b = outHigh + SIMD3(repeating: 1)
            if side < 0 { b[long] = mid } else { a[long] = mid }
            var half = try tube.boolean(try box(a, b), SK_COMMON)
            for edge in [(outLow[other] - flangeWidth, outLow[other] + 0.5), (outHigh[other] - 0.5, outHigh[other] + flangeWidth)] {
                var fa = outLow, fb = outHigh
                fa[long] = min(mid, mid + side * flangeThickness); fb[long] = max(mid, mid + side * flangeThickness)
                fa[other] = edge.0; fb[other] = edge.1
                half = try half.boolean(try box(fa, fb), SK_FUSE)
            }
            guard half.isValid, !half.isEmpty else { throw MoldError(message: "The walls could not be made. Try another plaster thickness.") }
            walls.append(half)
        }

        let ids = setup.pieceIDs
        let names = halfNames(axis: partingAxis)
        out.pieces = [
            MoldPiece(id: ids[0], name: "\(setup.name) \(names.behind) tray", body: trays[0], side: -1, crossSide: 0, printUp: -n),
            MoldPiece(id: ids[1], name: "\(setup.name) \(names.front) tray", body: trays[1], side: 1, crossSide: 0, printUp: n),
            MoldPiece(id: ids[2], name: "\(setup.name) wall 1", body: walls[0], side: 0, crossSide: 0, printUp: n),
            MoldPiece(id: ids[3], name: "\(setup.name) wall 2", body: walls[1], side: 0, crossSide: 0, printUp: n),
        ]
        out.partingPoint[k] = at
        out.cavityVolume = cavity

        // The views: the formwork as it stands on the table for each pour. The second tray is first turned half way round the walls'
        // split axis, so that both stand in the same walls.
        var plaster = PlasterMold()
        plaster.scale = scale
        plaster.volumes = blocks.map(\.volume)
        var table = origin
        table[k] = at
        func stand(_ piece: KBody, flipped: Bool) throws -> KBody {
            var b = piece
            if flipped {
                var axis = SIMD3<Double>.zero
                axis[long] = 1
                b = try b.rotated(about: table, axis: axis, angle: .pi)
            }
            b = try b.translated(-table)
            b = try turned(b, from: n, to: SIMD3(0, 0, 1))
            return try b.translated(SIMD3(0, 0, plate))
        }
        for side in 0..<2 {
            var set = [BodyResult(id: ids[side], name: out.pieces[side].name, body: try stand(trays[side], flipped: side == 0))]
            for i in 2..<4 { set.append(BodyResult(id: ids[i], name: out.pieces[i].name, body: try stand(walls[i - 2], flipped: false))) }
            plaster.pours.append(set)
        }
        plaster.blocks = [
            BodyResult(id: "mold~\(setup.id)~plaster~behind", name: "\(setup.name) plaster \(names.behind)", body: blocks[0]),
            BodyResult(id: "mold~\(setup.id)~plaster~front", name: "\(setup.name) plaster \(names.front)", body: blocks[1]),
        ]
        // Where the walls' split axis points once they stand on the table: the centres of the two walls, one minus the other.
        if let a = plaster.pours[0][1].body.bounds, let b = plaster.pours[0][2].body.bounds {
            let d = (b.min + b.max) / 2 - (a.min + a.max) / 2
            if simd_length(d) > 1e-6 { plaster.wallAxis = simd_normalize(d) }
        }
        plaster.wallTravel = out.blockSize[long] * 0.6
        out.plaster = plaster
    }
}
