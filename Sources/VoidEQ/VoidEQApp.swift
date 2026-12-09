import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let dir = AppModel.snapshotDir {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { Snapshots.render(to: dir) }
                exit(0)
            }
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.shutdown() }
    }

    /// Al cerrar la ventana sigue funcionando desde la barra de menús.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct VoidEQApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    init() {
        // Antes de crear el modelo, para no arrancar el motor de audio.
        if ProcessInfo.processInfo.environment["VOIDEQ_DSPTEST"] != nil { DSPSelfTest.run(); exit(0) }
    }

    var body: some Scene {
        Window("VOID EQ", id: "main") {
            ContentView(model: model, engine: model.engine, head: model.head)
                .onAppear { delegate.model = model }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarView(model: model, engine: model.engine, head: model.head)
                .onAppear { delegate.model = model }
        } label: {
            Image(systemName: model.s.enabled ? "waveform.circle.fill" : "waveform.circle")
        }
        .menuBarExtraStyle(.window)

        // El editor 3D va en su propia ventana, redimensionable: el mapa usa todo el espacio.
        Window("ESCENA 3D", id: "scene-editor") {
            SpatialSceneEditorView(model: model, head: model.head)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1180, height: 760)
    }
}
