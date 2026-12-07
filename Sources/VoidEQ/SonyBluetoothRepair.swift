import Foundation
import IOBluetooth

/// Equivalente al "Repair Tracker" de Sony Head Tracker (MIT, © Nicholas Slattery):
/// reconecta los auriculares Sony y refresca sus servicios SDP para que macOS
/// vuelva a publicar el sensor de cabeza. El lector del sensor es el bridge oficial
/// (ver SonyBridgeClient.swift).
enum SonyBluetoothRepair {
    static func repair(completion: @escaping @Sendable (String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
            let connectedSony = paired.filter { d in
                let n = (d.name ?? "").uppercased()
                return d.isConnected() && ["1000XM", "ULT", "WH-", "WF-", "LINKBUDS"].contains { n.contains($0) }
            }
            guard !connectedSony.isEmpty else { completion("CONECTÁ UN SONY COMPATIBLE"); return }
            guard connectedSony.count == 1, let dev = connectedSony.first else {
                completion("HAY VARIOS SONY CONECTADOS; DEJÁ SOLO UNO")
                return
            }
            if dev.isConnected() {
                dev.closeConnection()
                for _ in 0..<40 where dev.isConnected() { usleep(100_000) }
            }
            dev.openConnection()
            for _ in 0..<80 where !dev.isConnected() { usleep(100_000) }
            guard dev.isConnected() else { completion("NO SE PUDO RECONECTAR"); return }
            dev.performSDPQuery(nil)
            sleep(3)
            completion("RECONECTADO · ESPERANDO SENSOR")
        }
    }
}
