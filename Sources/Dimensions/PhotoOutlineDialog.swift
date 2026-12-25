// The Outline From Photo window: the photo with the sheet and the outline drawn over it, and beside it what can be set. The sheet's corners
// can be dragged, a click on an object leaves it out.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import simd
import SwiftUI
import UniformTypeIdentifiers

struct PhotoOutlineDialog: View {
    @Bindable var model: DocumentModel
    @Bindable var session: PhotoOutlineSession
    @State private var dropTargeted = false
    @State private var notAPicture = false

    private var units: MeasureUnits { MeasureUnits(us: Preferences.unitSystemSetting.isUS) }
    /// A length to a tenth of a millimetre: more would promise more than a photo can tell.
    private func rough(_ mm: Double) -> String { units.us ? String(format: "%.2f in", mm / 25.4) : units.length((mm * 10).rounded() / 10) }

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let photo = session.photo {
                    PhotoSheetView(session: session, photo: photo)
                        .padding(DS.Spacing.space6)
                } else {
                    start
                }
                if session.working {
                    ProgressView().controlSize(.small)
                        .padding(DS.Spacing.space4)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.lg))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(DS.Spacing.space4)
                }
                if dropTargeted { FileDropHighlight() }
            }
            .frame(width: 640)
            .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { drop($0) }
            Divider()
            side.frame(width: 320)
        }
        .frame(height: 700)
    }

    private var start: some View {
        VStack(spacing: DS.Spacing.space6) {
            Icon("camera", size: 40).foregroundStyle(.secondary)
            Text("Drop a photo here, or choose one.")
            Button("Choose Photo…", action: choose)
        }
    }

    // MARK: the settings

    private var side: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("Outline From Photo").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.space6) {
                    if notAPicture { PanelMessage("That file isn't a picture Dimensions can read. Choose a JPEG, HEIC, PNG or TIFF file.") }
                    if session.photo == nil { advice } else { settings }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if session.photo != nil { Button("Other Photo…", action: choose) }
                Spacer()
                Button("Cancel", role: .cancel) { model.showPhotoOutline = false }
                    .keyboardShortcut(.cancelAction)
                Button("Insert") { if model.insertPhotoOutline() { model.showPhotoOutline = false } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.working || session.problem != nil || (session.outcome?.curves.count ?? 0) == 0)
            }
        }
        .padding(DS.Spacing.windowMargin)
    }

    private var advice: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            Text("Makes a sketch in the real size of a flat object, to cut a holder or a tool tray from. The sheet of paper tells the size.")
            Text("How to take the photo").fontWeight(.semibold)
            Text("1. Lay the object flat on a white A4 or US Letter sheet, on a table that is darker than the paper.")
            Text("2. Photograph it from straight above, with the whole sheet in the picture. Stand well back, about a metre, and zoom in.")
            Text("3. Use soft light: no flash, no lamp or sun that throws a hard shadow.")
            Text("Expect it to be about 1 mm off. A thick object comes out too large, because its top is nearer to the camera than the paper. The further away the camera, the less.")
                .foregroundStyle(.secondary)
            Text("The photo stays on this Mac.").foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var settings: some View {
        if let problem = session.problem {
            PanelMessage(problem.words)
        } else if let outcome = session.outcome {
            VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                let sizes = outcome.sizes
                Text(sizes.count == 1 ? "Object" : "\(sizes.count) objects").fontWeight(.semibold)
                ForEach(sizes.prefix(4).indices, id: \.self) { Text("\(rough(sizes[$0].x)) × \(rough(sizes[$0].y))") }
                note("About 1 mm off. Measure the real one with a ruler to be sure.")
                if outcome.taken.count > 1 { note("Click an object in the photo to leave it out or take it back.") }
                note("\(outcome.curves.count) lines and curves, at most \(rough(max(outcome.curves.error, 0.1))) from the edge seen in the photo.")
            }
            if outcome.soft {
                PanelMessage("Part of the edge is soft, so a shadow may be taken along. Compare the outline with the photo, move the slider to Less, or take the photo again in softer light.")
            }
            if outcome.found.overEdge > 0 { PanelMessage("Something else touches the edge of the sheet and is left out.") }
        }

        VStack(alignment: .leading, spacing: DS.Spacing.space3) {
            Text("Sheet").fontWeight(.semibold)
            SegmentedPicker(selection: $session.sheet, label: "Sheet") { $0.title }
            if session.view != nil { note("Drag a blue corner if it isn't exactly on the corner of the paper.") }
            HStack {
                Button("Turn Sheet") { session.turnSheet() }
                    .help("Swap the long and the short side, if the size comes out wrong because the sheet lies the other way")
                    .disabled(session.view == nil)
                Button("Find Again") { Task { await session.lookForSheet() } }
                    .help("Forget the corners put by hand and look for the sheet in the photo")
                    .disabled(!session.cornersChanged)
            }
            .controlSize(.small)
        }

        if session.view != nil {
            VStack(alignment: .leading, spacing: DS.Spacing.space3) {
                HStack {
                    Text("Taken as object").fontWeight(.semibold)
                    Spacer()
                    if session.settings.level != nil { Button("Automatic") { session.settings.level = nil }.controlSize(.small) }
                }
                Slider(value: sensitivity, in: 0...1) { EmptyView() } minimumValueLabel: { Text("Less").font(.callout) } maximumValueLabel: { Text("More").font(.callout) }
                    .accessibilityLabel("Taken as object")
                note("Less if a shadow is taken along, More if a pale or shiny part is missing.")
                Toggle("Take the holes in it too", isOn: $session.settings.takesHoles)
            }
            thickness
            clearance
        }
    }

    /// The level as the slider shows it: more is taken the lower it is.
    private var sensitivity: Binding<Double> {
        let lowest = 0.05, highest = 0.75
        return Binding {
            1 - log((session.settings.level ?? session.outcome?.level ?? 0.2) / lowest) / log(highest / lowest)
        } set: { session.settings.level = lowest * pow(highest / lowest, 1 - $0) }
    }

    private var thickness: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space3) {
            field("Thickness of the object", session.settings.thickness) { session.settings.thickness = $0 }
                .disabled(session.camera == nil)
            if let camera = session.camera {
                let t = session.settings.thickness
                let words = "The camera was about \(units.us ? "\(Int((camera.height / 25.4).rounded())) in" : "\(Int((camera.height / 10).rounded())) cm") above the paper."
                if t > 0 {
                    note("\(words) The outline is made smaller for a top edge \(rough(t)) above it. Give the height of its widest part, and check the size with a ruler.")
                } else if let e = session.excess(thickness: 10) {
                    note("\(words) From there each 10 mm of thickness makes the outline up to \(rough(e)) too large on one side. Type the thickness to correct it, or photograph from further away.")
                }
            } else {
                note("This photo doesn't say how it was taken, so a thick object can't be corrected: it comes out a little too large. Photos sent by AirDrop keep it, most chat apps remove it.")
            }
        }
    }

    private var clearance: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space3) {
            field("Clearance all round", session.settings.clearance) { session.settings.clearance = $0 }
            note("Room for the object in its holder. It starts at your fit clearance (\(rough(model.photoOutlineClearance - PhotoOutlineSession.photoAllowance))) and \(rough(PhotoOutlineSession.photoAllowance)) for what the photo can be off. 0 gives the object itself. To change it later, open this window again: the photo is kept until you close the part.")
        }
    }

    private func field(_ title: String, _ value: Double, _ set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).fontWeight(.semibold)
            Spacer()
            ExpressionField(text: formatDimension(value, kind: .length), completes: false) { text in
                guard let v = try? model.parameterValues.value(of: text, kind: .length), v >= 0, v <= 100 else { return }
                set(v)
            }
            .frame(width: 90)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: taking a photo

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Choose"
        panel.message = "Choose a photo of a flat object lying on a sheet of paper."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await take(try? Data(contentsOf: url)) }
    }

    /// A file from Finder, or a picture from Photos or a web page.
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        Task { @MainActor in
            @MainActor func data(_ type: UTType) async -> Data? {
                await withCheckedContinuation { done in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in done.resume(returning: data) }
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let url = await data(.fileURL).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }) {
                await take(try? Data(contentsOf: url))
            } else {
                await take(await data(.image))
            }
        }
        return true
    }

    private func take(_ data: Data?) async {
        guard let data else { notAPicture = true; return }
        notAPicture = !(await session.load(data))
    }
}

/// The photo with the sheet, its corners to drag, and the outlines.
private struct PhotoSheetView: View {
    let session: PhotoOutlineSession
    let photo: ObjectPhoto
    /// The corner being dragged, and where it is.
    @State private var dragged: (corner: Int, at: SIMD2<Double>)?

    var body: some View {
        GeometryReader { room in
            let scale = min(room.size.width / Double(photo.width), room.size.height / Double(photo.height))
            let size = CGSize(width: Double(photo.width) * scale, height: Double(photo.height) * scale)
            ZStack(alignment: .topLeading) {
                Image(decorative: photo.preview, scale: 1)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                Canvas { context, _ in draw(context, scale) }
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { session.toggleObject(at: SIMD2(Double($0.x), Double($0.y)) / scale) }
                    .accessibilityLabel("Photo with the outline")
                ForEach(session.corners.indices, id: \.self) { k in handle(k, scale) }
                if let dragged { loupe(dragged.at, scale, size) }
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: "photo")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func corner(_ k: Int) -> SIMD2<Double> { dragged?.corner == k ? dragged!.at : session.corners[k] }

    private func draw(_ context: GraphicsContext, _ scale: Double) {
        func path(_ points: [SIMD2<Double>]) -> Path {
            var path = Path()
            path.addLines(points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) })
            path.closeSubpath()
            return path
        }
        if session.corners.count == 4 {
            context.stroke(path((0..<4).map(corner)), with: .color(.blue), lineWidth: 1.5)
        }
        // While a corner moves the outlines belong to where it was.
        guard dragged == nil, let view = session.view, let outcome = session.outcome else { return }
        func onPhoto(_ points: [SIMD2<Double>]) -> Path { path(points.map(view.pixel)) }
        for (object, taken) in zip(outcome.found.objects, outcome.taken) where !taken {
            context.stroke(onPhoto(object.outer.points), with: .color(.gray), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
        if session.settings.clearance > 0 {
            for loop in outcome.own { context.stroke(onPhoto(loop.points), with: .color(.white.opacity(0.9)), lineWidth: 1) }
        }
        for line in outcome.curves.polylines() {
            context.stroke(onPhoto(line), with: .color(.black.opacity(0.45)), lineWidth: 3.5)
            context.stroke(onPhoto(line), with: .color(.orange), lineWidth: 2)
        }
    }

    private func handle(_ k: Int, _ scale: Double) -> some View {
        let p = corner(k)
        return Circle()
            .strokeBorder(.blue, lineWidth: 2)
            .background(Circle().fill(.white.opacity(0.25)))
            .frame(width: 18, height: 18)
            .padding(DS.Spacing.space3)
            .contentShape(Rectangle())
            .position(x: p.x * scale, y: p.y * scale)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("photo"))
                .onChanged { g in
                    // From where the corner was, by as much as the pointer moved: it doesn't jump to the pointer when taken hold of.
                    let to = session.corners[k] + SIMD2(Double(g.translation.width), Double(g.translation.height)) / scale
                    dragged = (k, simd_min(simd_max(to, .zero), photo.size))
                }
                .onEnded { _ in
                    if let dragged { session.setCorner(k, to: dragged.at) }
                    dragged = nil
                })
            .accessibilityLabel("Corner \(k + 1) of the sheet")
    }

    /// The photo's own pixels round the corner being dragged, enlarged, with a cross where it will be put.
    @ViewBuilder private func loupe(_ at: SIMD2<Double>, _ scale: Double, _ size: CGSize) -> some View {
        let span = 90.0, wide = 150.0
        let x = at.x * scale, y = at.y * scale
        ZStack {
            Color.black
            // Drawn whole and shifted, so that it also works at the photo's edge.
            Canvas { context, _ in
                let from = CGRect(x: (at.x - span / 2).rounded(.down), y: (at.y - span / 2).rounded(.down), width: span + 1, height: span + 1)
                    .intersection(CGRect(origin: .zero, size: CGSize(width: photo.width, height: photo.height)))
                guard !from.isEmpty, let piece = photo.image.cropping(to: from) else { return }
                let z = wide / span
                context.draw(Image(decorative: piece, scale: 1), in: CGRect(x: (from.minX - at.x) * z + wide / 2, y: (from.minY - at.y) * z + wide / 2,
                                                                            width: from.width * z, height: from.height * z))
            }
            Path { p in
                p.move(to: CGPoint(x: wide / 2, y: 0)); p.addLine(to: CGPoint(x: wide / 2, y: wide))
                p.move(to: CGPoint(x: 0, y: wide / 2)); p.addLine(to: CGPoint(x: wide, y: wide / 2))
            }
            .stroke(.blue, lineWidth: 1)
        }
        .frame(width: wide, height: wide)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
        // Beside the corner, towards the middle of the photo.
        .position(x: x + (x < size.width / 2 ? 110 : -110), y: y + (y < size.height / 2 ? 110 : -110))
        .allowsHitTesting(false)
    }
}
