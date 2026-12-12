import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var engine: AudioEngine
    @ObservedObject var head: HeadTracker
    @State private var showSavePreset = false
    @Environment(\.openWindow) private var openWindow
    @State private var showCalibration = false
    @State private var showSonyRepairConfirmation = false
    @State private var presetName = ""

    var body: some View {
        ZStack {
            NT.bg.ignoresSafeArea()
            DotGrid().ignoresSafeArea().opacity(0.6)
            // Tamaño fijo: ecualizador y espacial arriba, presets y head tracking abajo.
            VStack(spacing: 18) {
                header
                Grid(horizontalSpacing: 18, verticalSpacing: 18) {
                    GridRow {
                        eqCard.frame(width: 520)
                        spatialCard.frame(width: 300)
                    }
                    GridRow {
                        presetsCard.frame(width: 520)
                        headCard.frame(width: 300)
                    }
                }
                footer
            }
            .padding(.horizontal, 26)
            .padding(.top, 34)
            .padding(.bottom, 20)
            .fixedSize()
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSavePreset) { presetSheet }
        .confirmationDialog("¿Reconectar auriculares Sony?", isPresented: $showSonyRepairConfirmation,
                            titleVisibility: .visible) {
            Button("Reconectar Sony") { head.repairSony() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se pausará el audio unos segundos. Solo se intenta si macOS muestra exactamente un Sony compatible conectado.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            DotMatrixText(text: "VOID EQ", dot: 4.5, gap: 2)
            Circle().fill(engine.running ? NT.red : NT.faint).frame(width: 8, height: 8)
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(engine.deviceName.uppercased())
                    .font(NT.mono(11, .medium)).tracking(1.5).foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 10) {
                    Text(statusText).font(NT.mono(9)).tracking(1.5)
                        .foregroundStyle(engine.error != nil ? NT.red : NT.dim)
                    DotMeter(level: model.outLevel)
                }
            }
            NToggle(on: $model.s.enabled, label: "Procesamiento de audio del sistema")
        }
    }

    private var statusText: String {
        if let e = engine.error { return e }
        return engine.running ? "ACTIVO" : "BYPASS"
    }

    // MARK: EQ

    private var eqCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            CardHeader(index: "01", title: "ECUALIZADOR") {
                Text(String(format: "PRE %.1f DB", model.eqPreamp))
                    .font(NT.mono(9)).foregroundStyle(NT.dim)
                NToggle(on: $model.s.eqOn, label: "Ecualizador")
            }
            ResponseCurve(response: model.eqResponse, enabled: model.s.eqOn)
                .frame(height: 64)
            HStack {
                ForEach(["20", "100", "1K", "10K", "20K"], id: \.self) { mark in
                    Text(mark).font(NT.mono(7)).foregroundStyle(Color(white: 0.4))
                    if mark != "20K" { Spacer(minLength: 0) }
                }
            }
            .padding(.top, -12)
            HStack(spacing: 0) {
                ForEach(0..<DSP.bands, id: \.self) { b in
                    EQColumn(gain: model.s.gains[b], label: DSP.labels[b], enabled: model.s.eqOn, pitch: 13) { g in
                        model.setGain(b, g)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .fillCard()
    }

    private var presetsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(index: "03", title: "PRESETS") {
                Pill(text: "+ GUARDAR", selected: false) { beginSavePreset() }
            }
            FlowLayout(spacing: 6) {
                ForEach(Preset.all) { p in
                    Pill(text: p.name, selected: model.s.preset == p.name) { model.applyPreset(p) }
                }
                if model.s.preset == "CUSTOM" {
                    Pill(text: "CUSTOM", selected: true) {}
                }
            }
            if !model.s.savedPresets.isEmpty {
                Text("TUS PRESETS").font(NT.mono(7, .medium)).tracking(1).foregroundStyle(NT.dim)
                FlowLayout(spacing: 6) {
                    ForEach(model.s.savedPresets) { p in
                        Pill(text: p.name, selected: model.s.preset == p.name) {
                            model.applySavedPreset(p)
                        }
                        .contextMenu {
                            Button(role: .destructive) { model.deletePreset(p) } label: {
                                Label("Eliminar preset", systemImage: "trash")
                            }
                        }
                    }
                }
                Text("CLIC DERECHO EN UN PRESET PROPIO PARA ELIMINARLO")
                    .font(NT.mono(7)).tracking(0.8).foregroundStyle(Color(white: 0.34))
            }
        }
        .fillCard()
    }

    private var presetSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("GUARDAR PRESET")
                    .font(NT.mono(12, .medium)).tracking(1.5).foregroundStyle(.white)
                Spacer()
                Button { showSavePreset = false } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NT.dim).frame(width: 26, height: 26)
                        .background(Circle().fill(NT.card))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cerrar")
            }
            Text("Guardá la curva actual para volver a usarla cuando quieras.")
                .font(.system(size: 12)).foregroundStyle(NT.dim)
            TextField("Nombre del preset", text: $presetName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(savePreset)
            HStack {
                Text(presetHint)
                    .font(NT.mono(8)).tracking(0.7)
                    .foregroundStyle(model.canSavePreset(named: presetName) ? Color(white: 0.4) : NT.red)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer()
                Button("CANCELAR", role: .cancel) { showSavePreset = false }
                    .keyboardShortcut(.cancelAction)
                Button("GUARDAR", action: savePreset)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSavePreset(named: presetName))
                    .tint(NT.red)
            }
        }
        .padding(24)
        .frame(width: 390)
        .background(NT.bg)
        .preferredColorScheme(.dark)
    }

    private var presetHint: String {
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "HASTA 24 CARACTERES" }
        if trimmed.count > 24 { return "RECORTÁ EL NOMBRE A 24 CARACTERES" }
        if !model.canSavePreset(named: trimmed) { return "ESE NOMBRE ESTÁ RESERVADO" }
        if model.s.savedPresets.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return "SE ACTUALIZARÁ EL PRESET GUARDADO"
        }
        return "GUARDADO EN TU BIBLIOTECA"
    }

    private func beginSavePreset() {
        presetName = model.s.savedPresets.first(where: { $0.name == model.s.preset })?.name ?? ""
        showSavePreset = true
    }

    private func savePreset() {
        model.savePreset(named: presetName)
        showSavePreset = false
    }

    // MARK: Espacial

    private var spatialCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            CardHeader(index: "02", title: "ESPACIAL") {
                NToggle(on: $model.s.spatialOn, label: "Audio espacial")
            }
            ZStack {
                SpatialStage(yaw: model.s.headTracking ? head.yaw : 0,
                             width: model.s.width,
                             leftAzimuth: model.s.leftSpeakerAzimuth,
                             rightAzimuth: model.s.rightSpeakerAzimuth,
                             leftElevation: model.s.leftSpeakerElevation,
                             rightElevation: model.s.rightSpeakerElevation,
                             sources: model.s.virtualSpeakers,
                             sceneEnabled: model.s.speakerSceneEnabled,
                             crossfeed: model.s.crossfeed,
                             enabled: model.s.spatialOn,
                             level: model.outLevel)
                    .frame(width: 190, height: 190)
                    .animation(.linear(duration: 0.08), value: head.yaw)
            }
            .frame(maxWidth: .infinity)
            HStack {
                Spacer()
                DotMatrixText(text: yawText, dot: 3, gap: 1.2,
                              color: model.s.headTracking && head.connected ? .white : NT.dim)
                Spacer()
            }
            if model.s.headTracking {
                HStack {
                    Spacer()
                    Text(orientationText)
                        .font(NT.mono(7)).tracking(0.7)
                        .foregroundStyle(head.connected ? NT.dim : Color(white: 0.3))
                    Spacer()
                }
                .padding(.top, -10)
            }
            DotSlider(label: "INTENSIDAD 3D", value: model.s.spatialStrength, range: 0...2,
                      display: "\(Int((model.s.spatialStrength * 100).rounded()))%", enabled: model.s.spatialOn) {
                model.s.spatialStrength = $0
            }
            DotSlider(label: "ANCHO", value: model.s.width, range: 0...2,
                      display: "\(Int((model.s.width * 100).rounded()))%", enabled: model.s.spatialOn) {
                model.s.width = $0
            }
            HStack {
                Text("FUENTES 3D").font(NT.mono(7, .medium)).tracking(1).foregroundStyle(NT.dim)
                Spacer()
                NToggle(on: $model.s.speakerSceneEnabled, label: "Escena 3D")
            }
            Pill(text: "MAPA 3D · \(model.s.scenePreset)") { openWindow(id: "scene-editor") }
            DotSlider(label: "CROSSFEED", value: model.s.crossfeed, range: 0...1,
                      display: "\(Int((model.s.crossfeed * 100).rounded()))%", enabled: model.s.spatialOn) {
                model.s.crossfeed = $0
            }
        }
        .fillCard()
    }

    private var headCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("HEAD TRACKING").font(NT.mono(9, .medium)).tracking(1.5).foregroundStyle(.white)
                    Text(head.status).font(NT.mono(8)).tracking(1).foregroundStyle(NT.dim)
                }
                Spacer()
                NToggle(on: $model.s.headTracking, label: "Seguimiento de cabeza")
            }
            if model.s.headTracking && !head.connected && (head.needsInputMonitoring || head.canRepairSony || head.canRetrySonySensor) {
                HStack {
                    Text(head.needsInputMonitoring ? "PERMISO DEL HELPER SONY" : "SONY BRIDGE")
                        .font(NT.mono(7)).tracking(0.5).foregroundStyle(Color(white: 0.4))
                    Spacer()
                    if head.needsInputMonitoring {
                        Pill(text: "ABRIR AJUSTES") { head.openInputMonitoringSettings() }
                    } else if head.canRetrySonySensor {
                        Pill(text: "REINTENTAR SENSOR") { head.retrySonySensor() }
                    }
                }
            }
            if model.s.headTracking && !head.connected && head.needsInputMonitoring {
                Text("AUTORIZÁ VOID EQ Y SONY-HEAD-TRACKER-MACOS EN MONITOREO DE ENTRADA")
                    .font(NT.mono(6)).tracking(0.3).foregroundStyle(NT.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.s.headTracking && !head.connected && head.canRepairSony && !head.needsInputMonitoring {
                HStack {
                    Spacer()
                    Pill(text: head.repairing ? "REPARANDO…" : "REPARAR BLUETOOTH") {
                        showSonyRepairConfirmation = true
                    }
                    .disabled(head.repairing)
                }
            }
            if model.s.headTracking && !head.connected {
                HStack {
                    Spacer()
                    Pill(text: "COPIAR LOG") { head.copyDiagnostics() }
                }
            }
            if case .sony = head.source {
                HStack {
                    Text("INVERTIR GIRO").font(NT.mono(9, .medium)).tracking(1.5).foregroundStyle(NT.dim)
                    Spacer()
                    NToggle(on: $model.s.invertSony, label: "Invertir giro Sony")
                }
            }
            DotSlider(label: "INTENSIDAD GIRO", value: model.s.headAmount, range: 0...1,
                      display: "\(Int((model.s.headAmount * 100).rounded()))%",
                      enabled: model.s.spatialOn && model.s.headTracking && head.connected) {
                model.s.headAmount = $0
            }
            HStack(spacing: 8) {
                Pill(text: "RECENTRAR") { head.recenter() }
                Pill(text: model.s.headCalibration.isCalibrated ? "RECALIBRAR" : "CALIBRAR") { showCalibration = true }
            }
            .opacity(model.s.headTracking && head.connected ? 1 : 0.35)
            .disabled(!model.s.headTracking || !head.connected)
            .sheet(isPresented: $showCalibration) {
                CalibrationView(head: head) { showCalibration = false }
            }
        }
        .fillCard()
    }

    private var yawText: String {
        guard model.s.headTracking, head.connected else { return "--°" }
        let deg = Int((head.yaw * 180 / .pi).rounded())
        return deg == 0 ? "0°" : String(format: "%+d°", deg)
    }

    private var orientationText: String {
        guard head.connected else { return "YAW  --°   PITCH  --°   ROLL  --°" }
        return String(format: "YAW %+d°   PITCH %+d°   ROLL %+d°",
                      Int((head.yaw * 180 / .pi).rounded()),
                      Int((head.pitch * 180 / .pi).rounded()),
                      Int((head.roll * 180 / .pi).rounded()))
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Text(String(format: "%.1f KHZ · AUDIO DEL SISTEMA · 32 BIT FLOAT", engine.sampleRate / 1000))
            Spacer()
            Text("SI NO SE OYE: AJUSTES › PRIVACIDAD › GRABACIÓN DE AUDIO DEL SISTEMA")
        }
        .font(NT.mono(8)).tracking(1).foregroundStyle(Color(white: 0.35))
    }
}

/// Curva de respuesta del EQ dibujada con puntos.
struct ResponseCurve: View {
    let response: [Double]
    let enabled: Bool

    var body: some View {
        Canvas { ctx, size in
            let n = max(2, Int(size.width / 5))
            let mid = size.height / 2
            for step in [-1.0, 0.0, 1.0] {
                let y = mid - CGFloat(step) * (mid - 3)
                for i in 0..<n where i % 4 == 0 {
                    let x = CGFloat(i) / CGFloat(n - 1) * size.width
                    let dot = step == 0 ? 1.4 : 0.8
                    ctx.fill(Path(ellipseIn: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot)),
                             with: .color(step == 0 ? Color(white: 0.36) : NT.faint))
                }
            }
            for i in 0..<n {
                let t = Double(i) / Double(n - 1)
                let db: Double
                if enabled && !response.isEmpty {
                    let index = min(response.count - 1, Int((t * Double(response.count - 1)).rounded()))
                    db = response[index]
                } else {
                    db = 0
                }
                let y = mid - CGFloat(max(-12, min(12, db)) / 12) * (mid - 3)
                let x = CGFloat(t) * size.width
                let c: Color = !enabled ? NT.dim : (abs(db) > 6 ? NT.red : .white)
                ctx.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)), with: .color(c))
            }
        }
        .accessibilityLabel("Curva de respuesta del ecualizador")
        .accessibilityValue(enabled ? "Ecualizador activo" : "Ecualizador desactivado")
    }
}

/// Escena espacial: cabeza en el centro, parlantes virtuales que se mantienen fijos en el espacio.
struct SpatialStage: View {
    let yaw: Double
    let width: Float
    let leftAzimuth: Float
    let rightAzimuth: Float
    let leftElevation: Float
    let rightElevation: Float
    let sources: [VirtualSpeaker]
    let sceneEnabled: Bool
    let crossfeed: Float
    let enabled: Bool
    let level: Float

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let R = min(size.width, size.height) / 2 - 6
            func pt(_ deg: Double, _ r: CGFloat) -> CGPoint {
                let a = deg * .pi / 180
                return CGPoint(x: c.x + CGFloat(sin(a)) * r, y: c.y - CGFloat(cos(a)) * r)
            }
            func dot(_ p: CGPoint, _ d: CGFloat, _ col: Color) {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(col))
            }

            let yawDeg = yaw * 180 / .pi
            let lvl = CGFloat(min(1, max(0, (20 * log10(max(Double(level), 1e-5)) + 48) / 48)))

            // anillo exterior
            let ringN = 60
            for i in 0..<ringN {
                let deg = Double(i) * 360 / Double(ringN)
                var rel = deg - yawDeg
                while rel > 180 { rel -= 360 }
                while rel < -180 { rel += 360 }
                let inStage = enabled && abs(rel) <= 90 * Double(width)
                dot(pt(deg, R), inStage ? 3.5 : 2.5, inStage ? Color.white.opacity(0.35 + 0.6 * Double(lvl)) : NT.faint)
            }
            // anillo interior (crossfeed)
            if enabled && crossfeed > 0.01 {
                let n = 40
                for i in 0..<n {
                    let deg = Double(i) * 360 / Double(n)
                    dot(pt(deg, R * 0.62), 2, Color.white.opacity(0.08 + 0.35 * Double(crossfeed)))
                }
            }
            // Parlantes del mundo, dibujados desde la orientación actual de la cabeza.
            let nodes: [(Double, Double, Double, Color, Bool)] = sceneEnabled
                ? sources.map { source in
                    let color: Color = switch source.band {
                    case .subwoofer: NT.red
                    case .fullRange, .woofer: .white
                    case .midrange: Color(white: 0.8)
                    case .tweeter: Color(white: 0.65)
                    }
                    return (Double(source.azimuth), Double(source.elevation), Double(source.distanceMeters), color, source.muted)
                }
                : [(Double(leftAzimuth), Double(leftElevation), 1.2, NT.red, false),
                   (Double(rightAzimuth), Double(rightElevation), 1.2, NT.red, false)]
            for (azimuth, elevation, distance, nodeColor, muted) in nodes {
                let radialScale = 0.55 + VirtualSpeaker.radialFraction(distance) * 0.45
                let p = pt(azimuth * Double(width) + yawDeg,
                           (R - 16 - CGFloat(elevation / 60) * 13) * CGFloat(radialScale))
                let col = !enabled || muted ? NT.dim : nodeColor
                var beam = Path()
                beam.move(to: pt(azimuth * Double(width) + yawDeg, 26))
                beam.addLine(to: p)
                ctx.stroke(beam, with: .color(col.opacity(0.18)), lineWidth: 1)
                for dx in -1...1 { for dy in -1...1 {
                    dot(CGPoint(x: p.x + CGFloat(dx) * 5, y: p.y + CGFloat(dy) * 5), 3.5, col)
                } }
            }
            // cabeza
            let hr: CGFloat = 20
            for i in 0..<24 {
                dot(pt(Double(i) * 15, hr), 2.5, .white)
            }
            dot(pt(0, hr + 8), 4, .white)        // nariz
            dot(pt(-90, hr + 6), 4, Color(white: 0.6))
            dot(pt(90, hr + 6), 4, Color(white: 0.6))
        }
    }
}
