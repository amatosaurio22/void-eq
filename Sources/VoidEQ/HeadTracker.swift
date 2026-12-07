import Foundation
import CoreMotion
import Darwin
import AppKit

/// Head tracking desde dos fuentes:
/// - AirPods (Pro / Max / 3ra gen+) vía CMHeadphoneMotionManager.
/// - Auriculares Sony (WH-1000XM5, etc.) mediante el bridge oficial sony-head-tracker.
@MainActor
final class HeadTracker: NSObject, ObservableObject, CMHeadphoneMotionManagerDelegate {
    enum Source: Equatable { case none, airpods, sony(String) }

    @Published private(set) var yaw: Double = 0          // radianes, relativo al centro; + = giro a la izquierda
    @Published private(set) var pitch: Double = 0        // radianes, relativo al centro
    @Published private(set) var roll: Double = 0         // radianes, relativo al centro
    @Published private(set) var connected = false
    @Published private(set) var active = false
    @Published private(set) var status = "APAGADO"
    @Published private(set) var source: Source = .none

    var onYaw: ((Double) -> Void)?
    var onOrientation: ((Double, Double, Double) -> Void)?
    /// Invierte el sentido de giro de la fuente Sony.
    var invertSony = false
    /// Sentido y factor de cada eje, medidos con el asistente CALIBRAR.
    var calibration = HeadCalibration()
    var onCalibrated: ((HeadCalibration) -> Void)?
    @Published private(set) var calSession: CalibrationSession?
    private var lastAbs: (yaw: Double, pitch: Double, roll: Double)?

    private let mgr = CMHeadphoneMotionManager()
    private var motionAvailable = false
    private var ref: (yaw: Double, pitch: Double, roll: Double)?
    private let sony = SonyBridgeClient()
    private var sonyState: SonyBridgeClient.State = .idle
    @Published private(set) var repairing = false

    var needsInputMonitoring: Bool {
        if case .noPermission = sonyState { return true }
        return false
    }

    var canRepairSony: Bool {
        switch sonyState {
        case .waitingForSamples, .failed: return true
        default: return false
        }
    }

    var canRetrySonySensor: Bool {
        switch sonyState {
        case .waitingForSamples, .failed: return true
        default: return false
        }
    }

    private static func wrap(_ a: Double) -> Double {
        var x = a
        while x > .pi { x -= 2 * .pi }
        while x < -.pi { x += 2 * .pi }
        return x
    }

    func start() {
        mgr.delegate = self
        active = true
        resetPose()
        HeadTrackingDiagnostics.record("head tracking enabled; bundle=\(Bundle.main.bundleIdentifier ?? "unknown")")

        motionAvailable = mgr.isDeviceMotionAvailable
        if motionAvailable {
            mgr.startDeviceMotionUpdates(to: .main) { [weak self] motion, err in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let err {
                        NSLog("VOID EQ head tracking: %@", err.localizedDescription)
                        if self.source == .airpods { self.lost() }
                        return
                    }
                    guard let motion else { return }
                    self.handle(motion.attitude.yaw, pitch: motion.attitude.pitch,
                                roll: motion.attitude.roll, from: .airpods)
                }
            }
        }

        sony.onOrientation = { [weak self] name, y, p, r in
            guard let self, self.active else { return }
            self.handle(y * (self.invertSony ? -1 : 1), pitch: p, roll: r, from: .sony(name))
        }
        sony.onState = { [weak self] st in
            guard let self else { return }
            self.sonyState = st
            HeadTrackingDiagnostics.record("Sony bridge state=\(String(describing: st))")
            if case .tracking(let name) = st {
                if !self.connected { self.status = "SONY: SENSOR ACTIVO · " + name.uppercased() }
                return
            }
            if case .waitingForSamples(let name) = st {
                if !self.connected { self.status = "SONY: ESPERANDO MUESTRAS · " + name.uppercased() }
                return
            }
            if case .sony = self.source { self.lost() } else { self.updateIdleStatus() }
        }
        sony.start()
        updateIdleStatus()
    }

    func stop() {
        HeadTrackingDiagnostics.record("head tracking stopped")
        mgr.stopDeviceMotionUpdates()
        sony.stop()
        active = false
        resetPose()
        status = "APAGADO"
    }

    func recenter() { ref = nil }

    /// Empieza el asistente: frente, izquierda, derecha, arriba y abajo.
    func startCalibration() {
        guard connected else { calSession = nil; return }
        HeadTrackingDiagnostics.record("calibration started")
        calSession = CalibrationSession()
    }

    func cancelCalibration() {
        if calSession?.result == nil, calSession != nil { HeadTrackingDiagnostics.record("calibration cancelled") }
        calSession = nil
    }

    /// Igual que "Repair Tracker": reconecta los Sony y refresca sus servicios Bluetooth.
    func repairSony() {
        guard !repairing else { return }
        guard !needsInputMonitoring else { openInputMonitoringSettings(); return }
        HeadTrackingDiagnostics.record("user started Bluetooth Sony repair")
        repairing = true
        updateIdleStatus()
        let wasActive = active
        sony.stop {
            SonyBluetoothRepair.repair { msg in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.repairing = false
                        HeadTrackingDiagnostics.record("Bluetooth Sony repair finished: \(msg)")
                        if wasActive && self.active { self.sony.start() }
                        guard !self.connected else { return }
                        switch self.sonyState {
                        case .noPermission:
                            self.status = "SONY: REVISÁ INPUT MONITORING"
                        case .failed(let error):
                            self.status = "SONY: " + error
                        default:
                            self.status = "SONY: " + msg
                        }
                    }
                }
            }
        }
    }

    /// Reinicia solo el proceso bridge; mantiene conectados los auriculares.
    func retrySonySensor() {
        guard active, !connected, canRetrySonySensor else { return }
        HeadTrackingDiagnostics.record("user requested Sony bridge retry; Bluetooth connection retained")
        sony.restart()
    }

    func openInputMonitoringSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else { return }
        NSWorkspace.shared.open(url)
    }

    func copyDiagnostics() {
        HeadTrackingDiagnostics.record("user copied diagnostics")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(HeadTrackingDiagnostics.snapshot(), forType: .string)
        status = "LOG COPIADO · PEGALO ACÁ"
    }

    private func resetPose() {
        connected = false
        source = .none
        ref = nil
        yaw = 0
        pitch = 0
        roll = 0
        onYaw?(0)
        onOrientation?(0, 0, 0)
    }

    private func lost() {
        resetPose()
        updateIdleStatus()
    }

    private func updateIdleStatus() {
        guard active, !connected else { return }
        if repairing { status = "REPARANDO SONY…"; return }
        switch sonyState {
        case .noPermission: status = "SONY: REVISÁ INPUT MONITORING"
        case .failed(let msg): status = "SONY: " + msg
        case .searchingCollection: status = "SONY: BUSCANDO SENSOR"
        case .waitingForSamples(let name): status = "SONY: ESPERANDO MUESTRAS · " + name.uppercased()
        case .tracking(let name): status = "SONY: SENSOR ACTIVO · " + name.uppercased()
        default: status = "ESPERANDO AURICULARES"
        }
    }

    private func handle(_ y: Double, pitch p: Double = 0, roll r: Double = 0, from src: Source) {
        if src != source {
            source = src
            ref = nil
        }
        connected = true
        switch src {
        case .airpods: status = "SIGUIENDO · AIRPODS"
        case .sony(let name): status = "SIGUIENDO · " + (name.isEmpty ? "SONY" : name.uppercased())
        case .none: break
        }
        guard let center = ref else {
            ref = (y, p, r)
            yaw = 0; pitch = 0; roll = 0
            onYaw?(0); onOrientation?(0, 0, 0)
            return
        }
        lastAbs = (y, p, r)
        let relYaw = Self.wrap(y - center.yaw)
        let relPitch = Self.wrap(p - center.pitch)
        let relRoll = Self.wrap(r - center.roll)
        if var session = calSession, session.result == nil {
            session.feed(yaw: relYaw * 180 / .pi, pitch: relPitch * 180 / .pi,
                         time: ProcessInfo.processInfo.systemUptime)
            if session.centerReady { ref = (y, p, r) }          // el paso FRENTE fija el centro
            if let result = session.result {
                calibration = result
                onCalibrated?(result)
                HeadTrackingDiagnostics.record(String(format: "calibration done; measured L=%.1f° R=%.1f° up=%.1f° down=%.1f°; factors L=%.2f R=%.2f up=%.2f down=%.2f; yawSign=%.0f pitchSign=%.0f",
                    result.measured[0], result.measured[1], result.measured[2], result.measured[3],
                    result.yawLeft, result.yawRight, result.pitchUp, result.pitchDown, result.yawSign, result.pitchSign))
            }
            calSession = session
        }
        let cal = calibration.apply(yaw: relYaw, pitch: relPitch)
        yaw = cal.yaw
        pitch = cal.pitch
        roll = relRoll
        onYaw?(cal.yaw)
        onOrientation?(cal.yaw, cal.pitch, relRoll)
    }

    nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in if self.source == .airpods { self.ref = nil } }
    }

    nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in if self.source == .airpods { self.lost() } }
    }
}
