import SwiftUI
import AppKit

/// Genera las imágenes del README: `VOIDEQ_SNAPSHOT=docs/img .build/release/VoidEQ`.
@MainActor
enum Snapshots {
    static func render(to dir: String) {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let model = AppModel()
        model.s.gains = [4, 3, 2, 0, -1, -1, 1, 3, 4, 4]
        model.s.preset = "ROCK"
        model.s.spatialOn = true
        if let cine = SpatialScenePreset.named("MINI CINE 5.1") { model.applyScene(cine) }

        write(ContentView(model: model, engine: model.engine, head: model.head)
                .fixedSize(), to: url.appendingPathComponent("main.png"))
        write(SpatialSceneEditorView(model: model, head: model.head),
              to: url.appendingPathComponent("scene-editor.png"))
        write(MenuBarView(model: model, engine: model.engine, head: model.head).fixedSize(),
              to: url.appendingPathComponent("menubar.png"))

        model.s.room.vaulted = true
        model.s.room.carpet = false
        model.s.room.ceilingHeight = 4.0
        if let club = SpatialScenePreset.all.first(where: { $0.name == "CLUB" }) { model.applyScene(club) }
        write(SpatialSceneEditorView(model: model, head: model.head),
              to: url.appendingPathComponent("scene-club-vaulted.png"))

        renderBounces(to: url)
        // Panel de opciones avanzadas con el consumo medido en esta máquina.
        model.s.room.enabled = true
        model.s.hrtf = true; model.s.directivity = true; model.s.binauralTail = true
        model.optionCosts = DSPBench.costs(for: model.dspParams())
        write(AdvancedOptionsPanel(model: model).frame(width: 340).padding(16).background(NT.bg),
              to: url.appendingPathComponent("advanced.png"))
        write(CalibrationPreview.screen(step: .left, live: 64, hold: 0.55), to: url.appendingPathComponent("calibration.png"))
        for (name, preset) in [("map-stereo", "ESTÉREO 2.1"), ("map-71", "ENVOLVENTE 7.1"), ("map-stage", "MINI ESCENARIO"),
                               ("map-studio", "ESTUDIO"), ("map-cinema", "CINE"), ("map-arena", "ESCENARIO"), ("map-club", "CLUB")] {
            guard let p = SpatialScenePreset.all.first(where: { $0.name == preset }) else { continue }
            write(SpatialMap3D(speakers: p.speakers, selected: nil, headYaw: 0.35, headPitch: 0, headRoll: 0,
                               level: 0.4, enabled: true, room: p.room, props: p.props, onSelect: { _ in }, onMove: { _, _, _ in })
                    .frame(width: 620, height: 460).background(NT.bg),
                  to: url.appendingPathComponent("\(name).png"))
        }
    }

    static func renderBounces(to url: URL) {
        guard let p = SpatialScenePreset.all.first(where: { $0.name == "ESTÉREO 2.1" }) else { return }
        var room = RoomAcoustics()
        room.vaulted = true
        write(SpatialMap3D(speakers: p.speakers, selected: p.speakers[1].id, headYaw: 0, headPitch: 0, headRoll: 0,
                           level: 0, enabled: true, room: room, onSelect: { _ in }, onMove: { _, _, _ in })
                .frame(width: 620, height: 460).background(NT.bg),
              to: url.appendingPathComponent("map-bounces.png"))
    }

    private static func write<V: View>(_ view: V, to file: URL) {
        let r = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        r.scale = 2
        guard let cg = r.cgImage else { print("sin imagen: \(file.lastPathComponent)"); return }
        let rep = NSBitmapImageRep(cgImage: cg)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
        print("ok \(file.lastPathComponent) \(cg.width)x\(cg.height)")
    }
}
