import SwiftUI
import AppKit

/// Versión chica para la barra de menús: lo mínimo y botones para abrir lo grande.
struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var engine: AudioEngine
    @ObservedObject var head: HeadTracker
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                DotMatrixText(text: "VOID EQ", dot: 2.2, gap: 1)
                Circle().fill(engine.running ? NT.red : NT.faint).frame(width: 6, height: 6)
                Spacer()
                NToggle(on: $model.s.enabled, label: "Procesamiento de audio del sistema")
            }
            HStack {
                Text(engine.running ? engine.deviceName.uppercased() : "BYPASS")
                    .font(NT.mono(8)).tracking(1).foregroundStyle(NT.dim).lineLimit(1)
                Spacer()
                DotMeter(level: model.outLevel)
            }
            Rectangle().fill(NT.line).frame(height: 1)

            row("ECUALIZADOR", $model.s.eqOn)
            FlowLayout(spacing: 5) {
                ForEach(Preset.all) { p in
                    Pill(text: p.name, selected: model.s.preset == p.name) { model.applyPreset(p) }
                }
                ForEach(model.s.savedPresets) { p in
                    Pill(text: p.name, selected: model.s.preset == p.name) { model.applySavedPreset(p) }
                }
            }
            .opacity(model.s.eqOn ? 1 : 0.4)
            Rectangle().fill(NT.line).frame(height: 1)

            row("ESPACIAL", $model.s.spatialOn)
            row("ESCENA 3D · \(model.s.scenePreset)", $model.s.speakerSceneEnabled, dim: !model.s.spatialOn)
            HStack {
                row("HEAD TRACKING", $model.s.headTracking, dim: !model.s.spatialOn)
            }
            if model.s.headTracking {
                HStack {
                    Text(head.connected ? String(format: "YAW %+d°", Int((head.yaw * 180 / .pi).rounded())) : head.status)
                        .font(NT.mono(8)).tracking(1).foregroundStyle(NT.dim).lineLimit(1)
                    Spacer()
                    Pill(text: "RECENTRAR") { head.recenter() }
                        .disabled(!head.connected).opacity(head.connected ? 1 : 0.35)
                }
            }
            Rectangle().fill(NT.line).frame(height: 1)

            HStack(spacing: 8) {
                Pill(text: "ABRIR VOID EQ", selected: true) { open("main") }
                Pill(text: "MAPA 3D") { open("scene-editor") }
                Spacer()
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NT.dim).frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help("Salir de VOID EQ")
            }
        }
        .padding(18)
        .frame(width: 320)
        .background(NT.bg)
        .preferredColorScheme(.dark)
    }

    private func row(_ title: String, _ on: Binding<Bool>, dim: Bool = false) -> some View {
        HStack {
            Text(title).font(NT.mono(9, .medium)).tracking(1.2)
                .foregroundStyle(dim ? NT.dim : .white).lineLimit(1)
            Spacer()
            NToggle(on: on, label: title.capitalized)
        }
    }

    private func open(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}
