import SwiftUI

/// Editor de la escena espacial: mapa 3D + escenas predeterminadas + inspector de parlantes.
struct SpatialSceneEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel
    @ObservedObject var head: HeadTracker
    @State private var selected: UUID?
    @FocusState private var mapFocused: Bool

    private var speakers: [VirtualSpeaker] { model.s.virtualSpeakers }
    private var current: VirtualSpeaker? { speakers.first { $0.id == selected } }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    DotMatrixText(text: "ESCENA 3D", dot: 3.5, gap: 1.5)
                    Circle().fill(model.s.speakerSceneEnabled ? NT.red : NT.faint).frame(width: 7, height: 7)
                    Spacer()
                    Text(model.s.speakerSceneEnabled ? "ACTIVA" : "APAGADA")
                        .font(NT.mono(9)).tracking(1.5).foregroundStyle(NT.dim)
                    NToggle(on: $model.s.speakerSceneEnabled, label: "Escena 3D")
                    Pill(text: "LISTO", selected: true) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .padding(.leading, 6)
                }
                SpatialMap3D(speakers: speakers, selected: selected,
                             headYaw: model.s.headTracking ? head.yaw : 0,
                             headPitch: model.s.headTracking ? head.pitch : 0,
                             headRoll: model.s.headTracking ? head.roll : 0,
                             level: model.outLevel,
                             enabled: model.s.spatialOn && model.s.speakerSceneEnabled,
                             room: model.s.room.enabled ? model.s.room : nil,
                             props: SpatialScenePreset.named(model.s.decor)?.props ?? [],
                             onSelect: { selected = $0; mapFocused = true },
                             onMove: { id, az, dist in
                                 model.updateSpeaker(id) { $0.azimuth = az; $0.distanceMeters = dist }
                             })
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.025)))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(NT.line, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .focusable()
                    .focused($mapFocused)
                    .focusEffectDisabled()
                    .onKeyPress(phases: [.down, .repeat]) { handleKey($0) }
                    .onAppear { mapFocused = true }
                Text(footer)
                    .font(NT.mono(8)).tracking(1).foregroundStyle(Color(white: 0.4))
            }
            .padding(20)

            Rectangle().fill(NT.line).frame(width: 1)

            Group {
                if AppModel.snapshotDir != nil {
                    // ImageRenderer no dibuja ScrollView: para las capturas va sin scroll.
                    sidePanel.frame(maxHeight: .infinity, alignment: .top)
                } else {
                    ScrollView { sidePanel }
                }
            }
            .frame(width: 300)
        }
        .modifier(EditorFrame())
        .background(NT.bg)
        .preferredColorScheme(.dark)
    }

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            scenesSection
            speakersSection
            if let sp = current { inspector(sp) }
            roomSection
            AdvancedOptionsPanel(model: model)
        }
        .padding(20)
    }

    private var footer: String {
        let deg = { (r: Double) in Int((r * 180 / .pi).rounded()) }
        let pose = model.s.headTracking && head.connected
            ? "CABEZA \(deg(head.yaw))° / \(deg(head.pitch))° / \(deg(head.roll))°"
            : "SIN HEAD TRACKING"
        return "\(pose) · ARRASTRÁ EL FONDO PARA ORBITAR · FLECHAS MUEVEN EL PARLANTE (⇧ ×5, ⌥ ALTURA)"
    }

    // MARK: Teclado

    /// ← → ↑ ↓ mueven el parlante elegido 10 cm en planta (↑ = hacia el frente); con ⇧, 50 cm.
    /// ⌥ ↑ ↓ cambia la altura de a 5°. Esc deselecciona.
    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .escape {
            if selected != nil { selected = nil } else { dismiss() }
            return .handled
        }
        let arrows: [KeyEquivalent] = [.leftArrow, .rightArrow, .upArrow, .downArrow]
        guard arrows.contains(press.key), !speakers.isEmpty else { return .ignored }
        guard let id = selected, speakers.contains(where: { $0.id == id }) else {
            selected = speakers.first?.id
            return .handled
        }
        let step: Float = press.modifiers.contains(.shift) ? 0.5 : 0.1
        model.updateSpeaker(id) { sp in
            if press.modifiers.contains(.option) {
                if press.key == .upArrow { sp.elevation += 5 }
                if press.key == .downArrow { sp.elevation -= 5 }
                return
            }
            let el = sp.elevation * .pi / 180
            let h = sp.distanceMeters * cos(el)
            let az = sp.azimuth * .pi / 180
            var x = h * sin(az), z = -h * cos(az)
            switch press.key {
            case .leftArrow: x -= step
            case .rightArrow: x += step
            case .upArrow: z -= step
            default: z += step
            }
            // Ni encima de la cabeza ni fuera del rango del motor (0,5–10 m).
            let nh = max(VirtualSpeaker.minDistance * cos(el), min(VirtualSpeaker.maxDistance * cos(el), hypot(x, z)))
            sp.azimuth = atan2(x, -z) * 180 / .pi
            sp.distanceMeters = nh / max(0.2, cos(el))
        }
        return .handled
    }

    // MARK: Escenas

    private var scenesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("01", "ESCENAS")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(SpatialScenePreset.all) { preset in
                    sceneTile(preset)
                }
            }
            if model.s.scenePreset == SpatialScenePreset.custom {
                Text("ESCENA PERSONALIZADA").font(NT.mono(8)).tracking(1).foregroundStyle(NT.red)
            }
        }
    }

    private func sceneTile(_ preset: SpatialScenePreset) -> some View {
        let on = model.s.scenePreset == preset.name
        return Button {
            model.applyScene(preset)
            selected = nil
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ScenePreviewDots(speakers: preset.speakers, highlight: on)
                    .frame(height: 38)
                Text(preset.name).font(NT.mono(9, .bold)).foregroundStyle(on ? .black : .white)
                Text(preset.detail.uppercased()).font(NT.mono(7)).foregroundStyle(on ? Color(white: 0.25) : NT.dim)
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? Color.white : NT.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Color.white : NT.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Parlantes

    private var speakersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("02", "PARLANTES \(speakers.count)/\(DSP.maxSpatialSources)")
                Spacer()
                Pill(text: "+ AGREGAR") { selected = model.addSpeaker() }
                    .disabled(speakers.count >= DSP.maxSpatialSources)
                    .opacity(speakers.count >= DSP.maxSpatialSources ? 0.35 : 1)
            }
            ForEach(speakers) { sp in
                Button { selected = sp.id; mapFocused = true } label: {
                    HStack(spacing: 8) {
                        Circle().fill(sp.muted ? NT.faint : (sp.id == selected ? NT.red : .white))
                            .frame(width: 6, height: 6)
                        Text(sp.name.uppercased()).font(NT.mono(10, .medium))
                            .foregroundStyle(sp.muted ? NT.dim : .white)
                        Spacer()
                        Text("\(sp.channel.rawValue) · \(sp.band.short) · \(Int(sp.azimuth))°")
                            .font(NT.mono(8)).foregroundStyle(NT.dim)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(sp.id == selected ? Color(white: 0.1) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Inspector

    private func inspector(_ sp: VirtualSpeaker) -> some View {
        let id = sp.id
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle("03", "SELECCIÓN")
            TextField("Nombre", text: Binding(
                get: { sp.name },
                set: { v in model.updateSpeaker(id) { $0.name = String(v.prefix(24)) } }))
                .textFieldStyle(.plain).font(NT.mono(12, .medium))
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).stroke(NT.line))
            label("CANAL")
            HStack(spacing: 6) {
                ForEach(SpeakerChannel.allCases) { ch in
                    Pill(text: ch.rawValue, selected: sp.channel == ch) { model.updateSpeaker(id) { $0.channel = ch } }
                }
            }
            label("BANDA")
            FlowPills(items: SpeakerBand.allCases.map { ($0.short, $0 == sp.band) }) { i in
                model.updateSpeaker(id) { $0.band = SpeakerBand.allCases[i] }
            }
            DotSlider(label: "AZIMUT", value: sp.azimuth, range: -180...180, display: "\(Int(sp.azimuth))°") { v in
                model.updateSpeaker(id) { $0.azimuth = (v / 5).rounded() * 5 }
            }
            DotSlider(label: "ALTURA", value: sp.elevation, range: -60...60, display: "\(Int(sp.elevation))°") { v in
                model.updateSpeaker(id) { $0.elevation = (v / 5).rounded() * 5 }
            }
            DotSlider(label: "DISTANCIA", value: sp.distanceMeters, range: VirtualSpeaker.distanceRange,
                      display: String(format: "%.1f M", sp.distanceMeters)) { v in
                model.updateSpeaker(id) { $0.distanceMeters = v < 3 ? (v * 10).rounded() / 10 : (v * 4).rounded() / 4 }
            }
            DotSlider(label: "ORIENTACIÓN", value: sp.aim, range: -90...90,
                      display: sp.aim == 0 ? "TE APUNTA" : String(format: "%+.0f°", sp.aim),
                      enabled: model.s.directivity) { v in
                model.updateSpeaker(id) { $0.aim = (v / 5).rounded() * 5 }
            }
            DotSlider(label: "GANANCIA", value: sp.gainDB, range: -24...12,
                      display: String(format: "%+.0f DB", sp.gainDB)) { v in
                model.updateSpeaker(id) { $0.gainDB = v.rounded() }
            }
            HStack {
                Text("SILENCIAR").font(NT.mono(9, .medium)).tracking(1.5).foregroundStyle(NT.dim)
                Spacer()
                NToggle(on: Binding(get: { sp.muted }, set: { v in model.updateSpeaker(id) { $0.muted = v } }),
                        label: "Silenciar parlante")
            }
            Pill(text: "ELIMINAR PARLANTE") {
                model.removeSpeaker(id)
                selected = nil
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(NT.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(NT.line, lineWidth: 1))
    }

    // MARK: Acústica de sala

    private var roomSection: some View {
        let r = model.s.room
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle("04", "ACÚSTICA DE SALA")
                Spacer()
                NToggle(on: $model.s.room.enabled, label: "Acústica de sala")
            }
            Group {
                DotSlider(label: "ANCHO", value: r.width, range: RoomAcoustics.widthRange,
                          display: String(format: "%.1f M", r.width)) { v in
                    model.s.room.width = (v * 2).rounded() / 2
                }
                DotSlider(label: "LARGO", value: r.length, range: RoomAcoustics.lengthRange,
                          display: String(format: "%.1f M", r.length)) { v in
                    model.s.room.length = (v * 2).rounded() / 2
                }
                DotSlider(label: "ALTO DE TECHO", value: r.ceilingHeight, range: 2.2...8,
                          display: String(format: "%.1f M", r.ceilingHeight)) { v in
                    model.s.room.ceilingHeight = (v * 10).rounded() / 10
                }
                label("TECHO")
                HStack(spacing: 6) {
                    Pill(text: "PLANO", selected: !r.vaulted) { model.s.room.vaulted = false }
                    Pill(text: "BOMBÉ", selected: r.vaulted) { model.s.room.vaulted = true }
                }
                label("PISO")
                HStack(spacing: 6) {
                    Pill(text: "DURO", selected: !r.carpet) { model.s.room.carpet = false }
                    Pill(text: "ALFOMBRA", selected: r.carpet) { model.s.room.carpet = true }
                }
                label("MOBILIARIO")
                HStack(spacing: 6) {
                    Pill(text: "VACÍO", selected: !r.furnished) { model.s.room.furnished = false }
                    Pill(text: "AMUEBLADO", selected: r.furnished) { model.s.room.furnished = true }
                }
                DotSlider(label: "REBOTE", value: r.reflectivity, range: 0...1,
                          display: r.reflectivity < 0.2 ? "MUERTA" : r.reflectivity > 0.8 ? "MUY VIVA"
                              : "\(Int((r.reflectivity * 100).rounded()))%") { v in
                    model.s.room.reflectivity = (v * 20).rounded() / 20
                }
                DotSlider(label: "MEZCLA SALA", value: r.mixDB, range: -18...(-6),
                          display: String(format: "%.0f DB", r.mixDB)) { v in
                    model.s.room.mixDB = v.rounded()
                }
                let g = RoomGeometry(room: r, speakers: model.s.virtualSpeakers)
                Text(g.grown
                     ? String(format: "LA SALA QUEDA DE %.1f × %.1f M PARA QUE ENTREN LOS PARLANTES", g.halfWidth * 2, g.halfLength * 2)
                     : "6 REFLEXIONES TEMPRANAS + COLA DIFUSA · GIRAN CON LA CABEZA")
                    .font(NT.mono(7)).tracking(1).foregroundStyle(g.grown ? NT.red : NT.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!r.enabled)
            .opacity(r.enabled ? 1 : 0.35)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(NT.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(NT.line, lineWidth: 1))
    }

    private func sectionTitle(_ index: String, _ title: String) -> some View {
        HStack(spacing: 8) {
            Text(index).font(NT.mono(10)).foregroundStyle(NT.red)
            Text(title).font(NT.mono(10, .medium)).tracking(2).foregroundStyle(.white)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(NT.mono(9, .medium)).tracking(1.5).foregroundStyle(NT.dim)
    }
}

/// Fila de pills que se reparte en dos líneas si no entra.
private struct FlowPills: View {
    let items: [(String, Bool)]
    let action: (Int) -> Void
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { i in
                Pill(text: items[i].0, selected: items[i].1) { action(i) }
            }
        }
    }
}

/// Miniatura en planta de una escena: oyente al centro, parlantes como puntos.
private struct ScenePreviewDots: View {
    let speakers: [VirtualSpeaker]
    let highlight: Bool
    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height * 0.62)
            let scale = size.height * 0.2
            let ink: Color = highlight ? .black : .white
            for i in 0..<24 {
                let a = Double(i) / 24 * 2 * .pi
                let p = CGPoint(x: c.x + CGFloat(sin(a)) * scale * 1.5, y: c.y - CGFloat(cos(a)) * scale * 1.5)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 0.7, y: p.y - 0.7, width: 1.4, height: 1.4)),
                         with: .color(ink.opacity(0.25)))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)), with: .color(NT.red))
            for sp in speakers {
                let a = Double(sp.azimuth) * .pi / 180
                let r = CGFloat(0.25 + 0.75 * VirtualSpeaker.radialFraction(Double(sp.distanceMeters))) * scale * 2.2
                let p = CGPoint(x: c.x + CGFloat(sin(a)) * r, y: c.y - CGFloat(cos(a)) * r * 0.75)
                let d: CGFloat = sp.band == .subwoofer ? 5 : 3.5
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)),
                         with: .color(ink))
            }
        }
    }
}

/// Tamaño fijo para las capturas; flexible en la ventana real.
private struct EditorFrame: ViewModifier {
    func body(content: Content) -> some View {
        if AppModel.snapshotDir != nil {
            content.frame(width: 960, height: 1000)
        } else {
            content.frame(minWidth: 820, idealWidth: 1180, maxWidth: .infinity,
                          minHeight: 560, idealHeight: 760, maxHeight: .infinity)
        }
    }
}

/// 05 AVANZADO: opciones que suman realismo a cambio de CPU, con el costo medido en esta Mac.
struct AdvancedOptionsPanel: View {
    @ObservedObject var model: AppModel


    /// Opciones que suman realismo a cambio de CPU; el costo se mide en esta Mac con la escena actual.
    var body: some View {
        let c = model.optionCosts
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                sectionTitle("05", "AVANZADO")
                Spacer()
                Text(String(format: "AHORA %.1f%% CPU", model.dspLoad * 100))
                    .font(NT.mono(8)).tracking(1).foregroundStyle(NT.dim)
            }
            optionRow("HRTF MEDIDAS",
                      HRTFSet.shared == nil ? "NO SE ENCONTRARON LOS DATOS"
                          : "CABEZA Y OREJAS REALES (SADIE II, U. DE YORK) EN VEZ DE LA ESFERA",
                      cost: c?.hrtf, on: $model.s.hrtf)
            optionRow("DIRECTIVIDAD DE PARLANTES",
                      "LOS AGUDOS SALEN HACIA DONDE APUNTA CADA PARLANTE; LOS REBOTES SALEN MÁS OPACOS",
                      cost: c?.directivity, on: $model.s.directivity)
            optionRow("DISTANCIA REAL", "AIRE, CAMPO CERCANO (<1 M) Y MÁS VOLUMEN DE CERCA",
                      cost: c?.distance, on: $model.s.distanceCues)
            optionRow("COLA BINAURAL",
                      model.s.room.enabled ? "GRAVES IGUALES EN LOS DOS OÍDOS, AGUDOS DIFUSOS"
                                           : "NECESITA ACÚSTICA DE SALA PRENDIDA",
                      cost: c?.binauralTail, on: $model.s.binauralTail)
            optionRow("PREDICCIÓN DE GIRO", "ADELANTA EL HEAD TRACKING ~50 MS Y SUAVIZA MENOS",
                      cost: c?.headPredict, on: $model.s.headPredict)
            optionRow("CORRECCIÓN SONY WH-1000XM5",
                      HeadphoneEQ.sony == nil ? "NO SE ENCONTRÓ EL PERFIL"
                          : String(format: "AUTOEQ: APLANA LOS AURICULARES · %.1f DB DE MARGEN", HeadphoneEQ.sony!.preampDB),
                      cost: c?.headphoneEQ, on: $model.s.headphoneEQ)
            HStack(spacing: 8) {
                Text(c.map { String(format: "MEDIDO EN ESTA MAC · ESCENA SIN OPCIONES %.1f%% DE UN NÚCLEO", $0.base) }
                     ?? "MIDIENDO EL CONSUMO EN ESTA MAC…")
                    .font(NT.mono(7)).tracking(1).foregroundStyle(NT.dim)
                Spacer()
                Pill(text: "MEDIR", selected: false) { model.measureOptionCosts() }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(NT.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(NT.line, lineWidth: 1))
        .onAppear { if model.optionCosts == nil { model.measureOptionCosts() } }
    }

    private func optionRow(_ title: String, _ detail: String, cost: Double?, on: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(NT.mono(9, .medium)).tracking(1.5).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).font(NT.mono(7)).tracking(1).foregroundStyle(NT.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Text(costText(cost)).font(NT.mono(8, .medium)).tracking(1)
                    .foregroundStyle((cost ?? 0) >= 1 ? NT.red : Color.white.opacity(0.75))
            }
            Spacer(minLength: 0)
            NToggle(on: on, label: title)
        }
    }

    private func costText(_ cost: Double?) -> String {
        guard let cost else { return "CONSUMO: MIDIENDO…" }
        if cost < 0.05 { return "CONSUMO: ≈ 0% CPU" }
        return String(format: "CONSUMO: +%.1f%% CPU", cost)
    }


    private func sectionTitle(_ index: String, _ title: String) -> some View {
        HStack(spacing: 8) {
            Text(index).font(NT.mono(10)).foregroundStyle(NT.red)
            Text(title).font(NT.mono(10, .medium)).tracking(2).foregroundStyle(.white)
        }
    }
}
