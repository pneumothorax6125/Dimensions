// Test in the view itself. Strength: a small bar over the picked faces (Fixed here, Push and the weight, or what those faces
// already are), and a marker on every fixed face and every weight, so the test can be set up and read without the panel.
// Motion: a marker where bodies clash (its marks come from MotionTests.swift).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import simd
import SwiftUI

/// A held group or a weight, drawn where it sits on the part.
struct StrengthMark: Identifiable, Equatable {
    enum Kind: Equatable {
        case held
        /// Nothing is fixed: the faces the part is taken to stand on.
        case desk
        /// The weight's index in the test, its words ("2 kg") and how it spreads.
        case push(Int, label: String, spread: StressPush.Spread)
        /// Which way down is in use, when it is not down as drawn or the part's own weight counts: its words.
        case down(label: String)
        /// Two bodies in the same place.
        case clash(label: String, pair: MotionSetup.Pair)
        /// Where the part gives way first: a ring right over the spot, seen through the part when it lies inside.
        case weakest
    }

    var id: String
    var kind: Kind
    var faces: [FaceRef]
    /// The middle of its faces, and their outward normal there.
    var point: SIMD3<Double>
    var normal: SIMD3<Double>
    /// For a weight: the way it pushes (unit length).
    var direction: SIMD3<Double>?
}

extension DocumentModel {
    /// The middle of some faces (by area) and their average outward normal, from the drawn meshes.
    func faceAnchor(_ faces: [FaceRef]) -> (point: SIMD3<Double>, normal: SIMD3<Double>)? {
        if let hit = strengthAnchorCache[faces], hit.revision == sceneRevision { return hit.anchor }
        var sum = SIMD3<Double>.zero, normal = SIMD3<Double>.zero, area = 0.0
        for body in meshes {
            let wanted = Set(faces.filter { $0.body == body.id }.compactMap { body.mesh.faceNames.firstIndex(of: $0.face) }.map(UInt32.init))
            guard !wanted.isEmpty else { continue }
            let m = body.mesh
            func p(_ i: UInt32) -> SIMD3<Double> {
                SIMD3(Double(m.positions[Int(i) * 3]), Double(m.positions[Int(i) * 3 + 1]), Double(m.positions[Int(i) * 3 + 2]))
            }
            for t in 0..<m.triangleFace.count where wanted.contains(m.triangleFace[t]) {
                let (a, b, c) = (p(m.indices[3 * t]), p(m.indices[3 * t + 1]), p(m.indices[3 * t + 2]))
                let n = simd_cross(b - a, c - a), s = simd_length(n) / 2
                sum += (a + b + c) / 3 * s
                normal += n
                area += s
            }
        }
        guard area > 0 else { return nil }
        let anchor = (point: sum / area, normal: simd_length(normal) > 0 ? simd_normalize(normal) : SIMD3(0, 0, 1))
        strengthAnchorCache[faces] = (sceneRevision, anchor)
        return anchor
    }

    /// One body's faces in groups that touch, as drawn: the two halves of a hole are one, two holes apart are two. Faces the body no longer
    /// has are left out.
    func faceGroups(_ faces: [FaceRef]) -> [[FaceRef]] {
        if let hit = strengthGroupCache[faces], hit.revision == sceneRevision { return hit.groups }
        var groups: [(faces: [FaceRef], corners: Set<SIMD3<Int>>)] = []
        for face in faces {
            guard let m = meshes.first(where: { $0.id == face.body })?.mesh, let k = m.faceNames.firstIndex(of: face.face) else { continue }
            var corners = Set<SIMD3<Int>>()
            for t in m.triangleFace.indices where m.triangleFace[t] == UInt32(k) {
                for c in 0..<3 {
                    let i = Int(m.indices[3 * t + c]) * 3
                    corners.insert(SIMD3((0..<3).map { Int((Double(m.positions[i + $0]) * 1000).rounded()) }))
                }
            }
            guard !corners.isEmpty else { continue }
            var group = (faces: [face], corners: corners)
            for other in groups where !other.corners.isDisjoint(with: corners) {
                group.faces = other.faces + group.faces
                group.corners.formUnion(other.corners)
            }
            groups.removeAll { !$0.corners.isDisjoint(with: corners) }
            groups.append(group)
        }
        let out = groups.map(\.faces)
        strengthGroupCache[faces] = (sceneRevision, out)
        return out
    }

    /// The active test's marks: a lock on each place a body is fixed (or "On the desk" where it stands when none are), an arrow
    /// and its weight on each push. On the Motion side, the clashes. None outside Test.
    var strengthMarks: [StrengthMark] {
        if motionOpen { return motionMarks }
        guard strengthOpen, let test = activeStressTest else { return [] }
        var marks: [StrengthMark] = []
        for body in test.bodies {
            // One lock for two holes would sit between them, on nothing.
            for (k, faces) in faceGroups(test.held.filter { $0.body == body }).enumerated() {
                guard let a = faceAnchor(faces) else { continue }
                marks.append(StrengthMark(id: "held-\(body)-\(k)", kind: .held, faces: faces, point: a.point, normal: a.normal))
            }
        }
        let desk = deskFaces(for: test)
        if !desk.isEmpty, let a = faceAnchor(desk) {
            marks.append(StrengthMark(id: "desk", kind: .desk, faces: desk, point: a.point, normal: a.normal))
        }
        for (i, push) in test.pushes.enumerated() {
            guard var a = faceAnchor(push.faces) else { continue }
            let push = (try? push.workedOut(parameterValues)) ?? push
            if push.spread == .spot, let at = push.at { a.point = at }
            let f = push.force(inward: -a.normal, down: test.down.vector)
            let label = StrengthWeight.words(push.amount, push.unit)
            marks.append(StrengthMark(id: "push-\(i)", kind: .push(i, label: label, spread: push.spread), faces: push.faces,
                                      point: a.point, normal: a.normal,
                                      direction: simd_length(f) > 0 ? simd_normalize(f) : SIMD3(0, 0, -1)))
        }
        if let o = stressOutcome, !stressStale, let k = o.weakestNode, o.mesh.nodes.indices.contains(k) {
            let bend = showStressBend ? StressView.bendScale(o) : 0
            marks.append(StrengthMark(id: "weakest", kind: .weakest, faces: [], point: o.mesh.nodes[k] + bend * o.result.displacement[k],
                                      normal: SIMD3(0, 0, 1)))
        }
        if test.down != .minusZ || test.ownWeight, let top = topOfTest(test) {
            let words = test.ownWeight ? "Down · own weight" : "Down"
            marks.append(StrengthMark(id: "down", kind: .down(label: words), faces: [], point: top, normal: -test.down.vector,
                                      direction: test.down.vector))
        }
        return marks
    }

    /// The point of the test's bodies furthest up (against its down), over their middle: where the down arrow sits.
    private func topOfTest(_ test: StressSetup) -> SIMD3<Double>? {
        let ids = Set(test.bodies.isEmpty ? [test.body] : test.bodies)  // with its own weight alone it names no face yet
        guard let (lo, hi) = extent(of: ids) else { return nil }
        let middle = (lo + hi) / 2, d = test.down.vector
        return middle - d * abs(simd_dot(hi - lo, d)) / 2
    }

    /// The box round these bodies, kept until the part changes: the marks are placed again at every frame.
    private func extent(of ids: Set<FeatureID>) -> (SIMD3<Double>, SIMD3<Double>)? {
        if let kept = markExtent, kept.scene == sceneRevision, kept.bodies == ids { return (kept.lo, kept.hi) }
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for body in meshes where ids.contains(body.id) {
            let p = body.mesh.positions
            for i in stride(from: 0, to: p.count - 2, by: 3) {
                let q = SIMD3(Double(p[i]), Double(p[i + 1]), Double(p[i + 2]))
                lo = simd_min(lo, q); hi = simd_max(hi, q)
            }
        }
        guard lo.x <= hi.x else { return nil }
        markExtent = (sceneRevision, ids, lo, hi)
        return (lo, hi)
    }

    /// Picks the faces of a mark, so the bar over them shows what they are and can change it.
    func selectFaces(_ faces: [FaceRef]) { selection = picks(of: faces) }

    /// A mark clicked: what it is about is picked, its faces or the two bodies of a clash.
    func pickMark(_ mark: StrengthMark) {
        switch mark.kind {
        case .clash(_, let pair): selectClash(pair)
        case .weakest: showWeakestSpot()
        case .held, .desk, .push, .down: selectFaces(mark.faces)
        }
    }

    /// The faces as clicks in the view (those still on the part).
    func picks(of faces: [FaceRef]) -> [PickID] {
        var picks: [PickID] = []
        for (k, body) in meshes.enumerated() {
            for ref in faces where ref.body == body.id {
                if let f = body.mesh.faceNames.firstIndex(of: ref.face) { picks.append(PickID(body: k, face: f)) }
            }
        }
        return picks
    }

    /// Lights `faces` (nil: none). With `ifShowing`, only takes away the light of those faces, not another row's.
    func peekStrengthFaces(_ faces: [FaceRef]?, ifShowing shown: [FaceRef]? = nil) {
        if let shown, strengthPeek != shown { return }
        if strengthPeek != faces { strengthPeek = faces }
    }

    /// The faces of the panel row or mark under the pointer, lit like picked ones (in Strength only).
    var strengthPeekHighlight: [UInt32] {
        guard strengthOpen, let peek = strengthPeek, !peek.isEmpty else { return [] }
        let picked = Set(selection.map(\.raw))
        return picks(of: peek).map(\.raw).filter { !picked.contains($0) }
    }
}

/// Where the bar over the picked faces goes.
enum StrengthPlacement {
    /// Above the faces' middle `at` (below it when there is no room above), inside a view of `view`'s size.
    /// Moved the shortest way clear of the `marks` (the locks and weights), so it never hides one.
    static func bar(size s: CGSize, at: CGPoint, in view: CGSize, avoiding marks: [CGRect],
                    panels: (left: CGFloat, right: CGFloat) = (0, 0)) -> CGRect {
        // Between the side panels (at most 45 % of the view each, as the other bars), so its glass doesn't bleed over them.
        let minX = min(panels.left, view.width * 0.45) + 8
        let maxX = max(view.width - min(panels.right, view.width * 0.45) - s.width - 8, minX)
        let maxY = max(view.height - s.height - 8, 8)
        let x = min(max(at.x - s.width / 2, minX), maxX)
        var y = at.y - s.height - 28
        if y < 8 { y = min(at.y + 28, maxY) }
        return ControlPlacement.clear(CGRect(x: x, y: y, width: s.width, height: s.height), of: marks, x: minX...maxX, y: 8...maxY)
    }
}

/// How a weight is said and set.
enum StrengthWeight {
    static func words(_ amount: Double, _ unit: StressPush.Unit) -> String {
        "\(number(amount, digits: 0...(unit == .newtonMeters ? 3 : 2))) \(short(unit))"
    }

    static func short(_ unit: StressPush.Unit) -> String {
        switch unit {
        case .kilograms: "kg"
        case .newtons: "N"
        case .millimeters: "mm"
        case .newtonMeters: "N·m"
        }
    }

    /// The units a push that way can be given in.
    static func units(for d: StressPush.Direction) -> [StressPush.Unit] {
        d == .turn || d == .turnBack ? [.newtonMeters] : [.kilograms, .newtons, .millimeters]
    }

    /// A number as Strength writes it, whatever the language setting: a dot before the decimals and no thousands mark, so
    /// "1000" can't read as "1.000" (one, in many languages) and every number on the screen looks the same.
    static func number(_ x: Double, digits: ClosedRange<Int>) -> String {
        x.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    static func icon(of d: StressPush.Direction) -> String {
        switch d {
        case .down: "arrow.down"
        case .up: "arrow.up"
        case .intoFace: "arrow.down.to.line"
        case .plusX: "arrow.right"
        case .minusX: "arrow.left"
        case .plusY: "arrow.up.right"
        case .minusY: "arrow.down.left"
        case .squeeze: "arrow.right.and.line.vertical.and.arrow.left"
        case .turn: "arrow.counterclockwise"
        case .turnBack: "arrow.clockwise"
        }
    }

    static func icon(of s: StressPush.Spread) -> String {
        switch s {
        case .even: "square.grid.3x3.fill"
        case .stiff: "laptopcomputer"
        case .spot: "smallcircle.filled.circle"
        }
    }
    static func title(of s: StressPush.Spread) -> String {
        switch s {
        case .even: "Evenly"
        case .stiff: "Stiff object"
        case .spot: "At one place"
        }
    }
    static func help(of s: StressPush.Spread) -> String {
        switch s {
        case .even: "Spread evenly over the faces, like water, a bag or a hand"
        case .stiff: "Through one stiff object resting on all the faces, like a laptop or a shelf board: each face takes its own share"
        case .spot: "On one round place of the faces, like something hanging near the end of an arm. Its middle is given as X, Y and Z"
        }
    }
}

/// A weight's amount, unit, direction and spread, in one row.
struct StrengthWeightControls: View {
    @Binding var amount: Double
    @Binding var unit: StressPush.Unit
    @Binding var direction: StressPush.Direction
    @Binding var spread: StressPush.Spread
    /// The amount as typed, for a weight that is on the part already: it can be an expression of the part's parameters.
    var amountText: Binding<String>?

    var body: some View {
        HStack(spacing: DS.Spacing.space2) {
            if let text = amountText {
                ExpressionField(text: text.wrappedValue) { text.wrappedValue = $0 }
                    .frame(width: Double(text.wrappedValue) == nil ? 140 : 60)
                    .help("How heavy, or how hard it pushes. An expression follows the part's parameters")
            } else {
                NumberField(title: "Amount", value: $amount, limit: { max(0, $0) })
                    .frame(width: 52)
                    .multilineTextAlignment(.trailing)
                    .help("How heavy, or how hard it pushes")
            }
            SegmentedPicker(selection: $unit, options: StrengthWeight.units(for: direction), compact: true) { StrengthWeight.short($0) }
                .fixedSize()
                .help(direction == .turn || direction == .turnBack ? "Newton metres: a turning force. 1 N·m is about 1 kg at the end of a 10 cm handle"
                      : "Kilograms (a weight), newtons (a force), or millimetres: how far these faces are pushed, like a clip bent aside")
            Picker("Direction", selection: $direction) {
                ForEach(StressPush.Direction.allCases, id: \.self) { d in
                    Label(StressPanel.title(of: d), systemImage: StrengthWeight.icon(of: d)).tag(d)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Which way it pushes. Down is the way a weight hangs. Squeeze presses each picked face straight in, like a clamp. Turn twists a round face about its axis.")
            if ![.squeeze, .turn, .turnBack].contains(direction) {
                Picker("Spread", selection: $spread) {
                    ForEach(StressPush.Spread.allCases, id: \.self) { s in
                        Label(StrengthWeight.title(of: s), systemImage: StrengthWeight.icon(of: s)).tag(s)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help(StrengthWeight.help(of: spread))
            }
        }
    }
}

extension DocumentModel {
    /// The bar over the picked faces shows its Add button, which has the Return key then. (The panel's Run has it otherwise: with
    /// two buttons asking for it, Return did either.)
    var settingStressPush: Bool {
        guard stressPushOpen, strengthPickedFaces != nil else { return false }
        switch strengthPickedRole {
        case .free, .mixed: return true
        default: return false
        }
    }
}

/// The bar over the picked faces.
struct StrengthFaceBar: View {
    @Bindable var model: DocumentModel
    private var pushing: Bool { model.stressPushOpen }

    var body: some View {
        if let faces = model.strengthPickedFaces {
            VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                HStack(spacing: DS.Spacing.space3) { controls(faces) }
                Text(hint(faces)).font(.caption2).foregroundStyle(.secondary)
            }
            .controlSize(.small)
            .padding(.horizontal, DS.Spacing.space4)
            .padding(.vertical, DS.Spacing.space3)
            .floatingMaterial(in: .rect(cornerRadius: DS.Radius.xl2))
            .fixedSize()
            .id(faces)  // a new pick starts at Fixed here / Push again
        }
    }

    @ViewBuilder private func controls(_ faces: [FaceRef]) -> some View {
        switch model.strengthPickedRole {
        case .held:
            Label("Fixed here", systemImage: "lock.fill").foregroundStyle(StrengthMarkView.heldColor).font(.callout.weight(.semibold))
            free
        case .pushed(let i):
            if let test = model.activeStressTest, test.pushes.indices.contains(i) {
                Image(systemName: "scalemass.fill").foregroundStyle(StrengthMarkView.pushColor)
                StrengthWeightControls(
                    amount: Binding(get: { test.pushes[i].amount }, set: { v in model.editStressPush(i) { $0.amount = max(0, v) } }),
                    unit: Binding(get: { test.pushes[i].unit }, set: { v in model.editStressPush(i) { $0.say(in: v) } }),
                    direction: Binding(get: { test.pushes[i].direction }, set: { v in model.editStressPush(i) { $0.aim(v) } }),
                    spread: Binding(get: { test.pushes[i].spread }, set: { model.spreadStressPush(i, $0) }),
                    amountText: numberText(test, i, .amount))
                    .environment(\.completionModel, model)
                if test.pushes[i].spread == .spot {
                    HStack(spacing: DS.Spacing.space1) {
                        ForEach([StressPush.Size.x, .y, .z, .width], id: \.self) { size in
                            let text = numberText(test, i, size)
                            Text(size == .width ? "Wide" : size.rawValue.uppercased()).foregroundStyle(.secondary)
                            ExpressionField(text: text.wrappedValue) { text.wrappedValue = $0 }
                                .frame(width: Double(text.wrappedValue) == nil ? 120 : 52)
                        }
                        Text("mm").foregroundStyle(.secondary)
                    }
                    .environment(\.completionModel, model)
                    .help("Where the middle of the place is along the part's axes, and how wide it is. An expression follows the part's parameters")
                }
                if test.pushes[i].spread == .stiff {
                    HStack(spacing: DS.Spacing.space1) {
                        Text("Sits").foregroundStyle(.secondary)
                        NumberField(title: "Height", value: Binding(get: { test.pushes[i].height },
                                                                    set: { v in model.editStressPush(i) { $0.height = v } }),
                                    digits: 1, limit: { max(0, $0) })
                            .frame(width: 44)
                            .multilineTextAlignment(.trailing)
                        Text("mm up").foregroundStyle(.secondary)
                    }
                    .help("How far above the faces the object's own middle sits (half a stack of books' height). A sideways push there tips it onto the faces it leans toward.")
                }
                free
            }
        case .free, .mixed:
            if pushing {
                StrengthWeightControls(amount: $model.stressPushAmount,
                                       unit: Binding(get: { model.stressPushUnit }, set: { model.sayNextWeight(in: $0) }),
                                       direction: Binding(get: { model.stressPushDirection }, set: { model.aimNextWeight($0) }), spread: spreadBinding(faces))
                Button {
                    model.pushOnSelectedFaces(amount: model.stressPushAmount, unit: model.stressPushUnit,
                                              direction: model.stressPushDirection, spread: spreadBinding(faces).wrappedValue)
                } label: { Label("Add", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .help("Put this weight on the picked faces")
                Button { model.stressPushOpen = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Back")
                    .accessibilityLabel("Back")
            } else {
                Button { model.holdSelectedFaces() } label: { Label("Fixed here", systemImage: "lock.fill") }
                    .help("Where it is screwed, glued or taped on, and cannot move. (Just standing on the desk needs nothing fixed.)")
                Button { model.stressPushOpen = true } label: { Label("Push", systemImage: "arrow.down.to.line") }
                    .help("A weight or force on these faces")
                if model.strengthPickedRole == .mixed { free }
            }
        }
    }

    /// A number of weight `i` as it was typed.
    private func numberText(_ test: StressSetup, _ i: Int, _ size: StressPush.Size) -> Binding<String> {
        Binding(get: { test.pushes[i].says[size.rawValue] ?? StrengthWeight.number(test.pushes[i][size], digits: 0...3) },
                set: { model.writeStressPush(i, size, $0) })
    }

    private var free: some View {
        Button { model.freeSelectedFaces() } label: { Label("Free", systemImage: "lock.open") }
            .buttonStyle(.borderless)
            .help("Take these faces out of the test: neither fixed nor pushed")
    }

    /// The spread a new weight gets: as set, else through a stiff object when the faces are on several bodies.
    private func spreadBinding(_ faces: [FaceRef]) -> Binding<StressPush.Spread> {
        Binding(get: { model.stressPushSpread ?? (Set(faces.map(\.body)).count > 1 ? .stiff : .even) },
                set: { model.stressPushSpread = $0 })
    }

    private func hint(_ faces: [FaceRef]) -> String { Self.hint(faces, test: model.activeStressTest) }

    /// How many faces are picked; while the test has nothing fixed yet, also which of the two buttons is for what.
    static func hint(_ faces: [FaceRef], test: StressSetup?) -> String {
        let count = faces.count == 1 ? "1 face" : "\(faces.count) faces"
        let bodies = Set(faces.map(\.body)).count
        let line = bodies > 1 ? "\(count) on \(bodies) bodies · ⌘-click to add more" : "\(count) · ⌘-click to add more"
        let free = test.map { t in faces.allSatisfy { f in !t.held.contains(f) && !t.pushes.contains { $0.faces.contains(f) } } } ?? true
        guard free, test?.held.isEmpty ?? true else { return line }
        return line + "\nDoes the weight go here? Push. Is it stuck, taped or screwed here? Fixed here."
    }
}

/// A held group's lock, or a weight's arrow and amount, on the part. Clicking it picks its faces.
struct StrengthMarkView: View {
    static let heldColor = Color(red: 0.25, green: 0.55, blue: 1)
    static let pushColor = Color.orange

    let mark: StrengthMark
    /// The weight's arrow on screen, radians from straight down (0: pointing down).
    var angle: Double = 0
    let pick: () -> Void
    /// The pointer came onto the mark (true) or left it: its faces light up in the view meanwhile.
    var peek: (Bool) -> Void = { _ in }

    var body: some View {
        Button(action: pick) {
            switch mark.kind {
            case .held:
                Image(systemName: "lock.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Self.heldColor, in: .circle)
            case .desk: tag("On the desk", icon: "lock.fill", color: Self.heldColor)
            case .clash(let label, _): tag(label, icon: "burst.fill", color: .red)
            case .weakest:
                Circle().strokeBorder(.white, lineWidth: 4)
                    .overlay { Circle().inset(by: 1).strokeBorder(.red, lineWidth: 2) }
                    .frame(width: 26, height: 26)
                    .contentShape(.circle)
                    .accessibilityLabel("Weakest spot")
            case .push(_, let label, let spread):
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .heavy))
                        .rotationEffect(.radians(angle))
                    Text(label).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    if spread != .even { Image(systemName: StrengthWeight.icon(of: spread)).font(.system(size: 10)) }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Self.pushColor, in: .capsule)
            case .down(let label):
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 12, weight: .heavy))
                        .rotationEffect(.radians(angle))
                    Text(label).font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Color.gray, in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .fixedSize()
        .onHover(perform: peek)
        .help(helpText)
    }

    private func tag(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold))
            Text(text).font(.system(size: 11, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(color, in: .capsule)
    }

    private var helpText: String {
        switch mark.kind {
        case .held: "Fixed here: these faces can't move. Click to pick them"
        case .desk: "Nothing is fixed, so the part is taken to stand on the desk on these faces. Fix other faces if it is held somewhere else"
        case .weakest: "The weakest spot: it gives way here first. It may be inside the part. Click to look closer"
        case .clash: "Two bodies are in the same place here, this deep. Click to pick them"
        case .push(_, let label, let spread): "\(label), \(StrengthWeight.title(of: spread).lowercased()). Click to pick these faces and change it"
        case .down: "The way down when the part is in use: weights hang this way. Change it under Down when in use in the panel"
        }
    }
}
