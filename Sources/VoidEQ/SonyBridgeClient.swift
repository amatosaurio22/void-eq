import Foundation
import Network
import Darwin

/// Adapta el bridge oficial de Sony Head Tracker al flujo de yaw de VOID EQ.
/// El proceso oficial es el único que abre IOHID; VOID EQ recibe su JSON por loopback.
@MainActor
final class SonyBridgeClient {
    enum State: Equatable {
        case idle
        case searchingCollection
        case waitingForSamples(String)
        case tracking(String)
        case noPermission
        case failed(String)
    }

    var onYaw: ((String, Double) -> Void)?
    var onOrientation: ((String, Double, Double, Double) -> Void)?
    var onState: ((State) -> Void)?

    private static let basePort: UInt16 = 14242
    private static let jsonPort: UInt16 = basePort + 1
    private static let helperName = "sony-head-tracker-macos"

    private let queue = DispatchQueue(label: "local.voideq.sony-bridge", qos: .userInteractive)
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var process: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var watchdog: Timer?
    private var sessionID: UUID?
    private var isStopping = false
    private var restartAfterStop = false
    private var stopCompletion: (() -> Void)?
    private var startedAt = Date.distantPast
    private var lastSampleAt = Date.distantPast
    private var hasReceivedSample = false
    private var lastReportedDevice = "SONY"
    private var sampleCount = 0
    private var lastSampleLog = Date.distantPast
    private var lastProcessOutput = ""

    private(set) var state: State = .idle {
        didSet {
            if state != oldValue { onState?(state) }
        }
    }

    func start() {
        if isStopping {
            restartAfterStop = true
            HeadTrackingDiagnostics.record("Sony bridge start queued until prior process exits")
            return
        }
        guard process == nil, listener == nil else { return }

        let session = UUID()
        sessionID = session
        startedAt = Date()
        lastSampleAt = .distantPast
        hasReceivedSample = false
        lastReportedDevice = "SONY"
        lastProcessOutput = ""
        sampleCount = 0
        state = .searchingCollection
        HeadTrackingDiagnostics.record("Sony bridge starting; base UDP=\(Self.basePort), JSON UDP=127.0.0.1:\(Self.jsonPort)")

        do {
            let parameters = NWParameters.udp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: "127.0.0.1",
                port: NWEndpoint.Port(rawValue: Self.jsonPort)!
            )

            let newListener = try NWListener(using: parameters)
            newListener.stateUpdateHandler = { [weak self] update in
                switch update {
                case .ready:
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.launchBridge(session: session) }
                    }
                case .failed(let error):
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.sessionID == session else { return }
                            HeadTrackingDiagnostics.record("Sony bridge UDP listener failed: \(error)")
                            self.finishWithError("NO SE PUDO ABRIR UDP 127.0.0.1:\(Self.jsonPort)")
                        }
                    }
                default:
                    break
                }
            }
            let receiveQueue = queue
            newListener.newConnectionHandler = { [weak self, receiveQueue] connection in
                connection.start(queue: receiveQueue)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.sessionID == session else { connection.cancel(); return }
                        self.connections.append(connection)
                    }
                }
                self?.receiveNext(on: connection, session: session)
            }
            listener = newListener
            newListener.start(queue: queue)
            startWatchdog(session: session)
        } catch {
            finishWithError("NO SE PUDO CREAR EL RECEPTOR UDP: \(error.localizedDescription)")
        }
    }

    /// Para un retry manual, espera a que el lector anterior haya salido antes de abrir otro.
    func restart() {
        stop(restartAfterStop: true)
    }

    func stop(restartAfterStop shouldRestart: Bool = false, completion: (() -> Void)? = nil) {
        restartAfterStop = shouldRestart
        stopCompletion = completion
        watchdog?.invalidate()
        watchdog = nil

        listener?.cancel()
        listener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()

        guard let oldProcess = process else {
            sessionID = nil
            state = .idle
            let callback = stopCompletion
            stopCompletion = nil
            let shouldRestartNow = restartAfterStop
            restartAfterStop = false
            callback?()
            if shouldRestartNow { start() }
            return
        }

        guard oldProcess.isRunning else {
            process = nil
            closePipes()
            sessionID = nil
            state = .idle
            let callback = stopCompletion
            stopCompletion = nil
            let shouldRestartNow = restartAfterStop
            restartAfterStop = false
            callback?()
            if shouldRestartNow { start() }
            return
        }

        isStopping = true
        let oldSession = sessionID
        oldProcess.terminationHandler = { [weak self] child in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.completeStop(child, session: oldSession) }
            }
        }
        HeadTrackingDiagnostics.record("Sony bridge stopping process pid=\(oldProcess.processIdentifier)")
        oldProcess.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak oldProcess] in
            guard let self, let oldProcess, self.isStopping, oldProcess.isRunning else { return }
            HeadTrackingDiagnostics.record("Sony bridge ignored SIGTERM; sending SIGINT")
            oldProcess.interrupt()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak oldProcess] in
                guard let self, let oldProcess, self.isStopping, oldProcess.isRunning else { return }
                HeadTrackingDiagnostics.record("Sony bridge ignored SIGINT; forcing process exit")
                kill(oldProcess.processIdentifier, SIGKILL)
            }
        }
        watchdog?.invalidate()
        watchdog = nil
        sessionID = nil
        state = .idle
    }

    private func completeStop(_ child: Process, session: UUID?) {
        guard isStopping else { return }
        if process === child { process = nil }
        closePipes()
        isStopping = false
        HeadTrackingDiagnostics.record("Sony bridge process stopped; status=\(child.terminationStatus)")

        let callback = stopCompletion
        stopCompletion = nil
        let shouldRestartNow = restartAfterStop
        restartAfterStop = false
        callback?()
        if shouldRestartNow { start() }
    }

    private func launchBridge(session: UUID) {
        guard sessionID == session, process == nil else { return }
        guard let executable = helperURL() else {
            finishWithError("FALTA \(Self.helperName) EN Contents/Helpers")
            return
        }

        let child = Process()
        child.executableURL = executable
        child.arguments = ["bridge", "--port", String(Self.basePort)]
        child.currentDirectoryURL = executable.deletingLastPathComponent()
        let out = Pipe()
        let err = Pipe()
        child.standardOutput = out
        child.standardError = err
        stdoutPipe = out
        stderrPipe = err
        process = child

        installReader(out, channel: "stdout", session: session)
        installReader(err, channel: "stderr", session: session)
        child.terminationHandler = { [weak self] terminated in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.bridgeTerminated(terminated, session: session) }
            }
        }

        do {
            try child.run()
            HeadTrackingDiagnostics.record("Sony bridge process started; pid=\(child.processIdentifier); helper=\(executable.path)")
        } catch {
            process = nil
            closePipes()
            finishWithError("NO SE PUDO INICIAR SONY BRIDGE: \(error.localizedDescription)")
        }
    }

    private func helperURL() -> URL? {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/\(Self.helperName)")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }

        // Fallback para una instalación local de desarrollo; la Beta lleva una copia embebida.
        let downloaded = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads/sony-head-tracker-v2.2.0/unzipped/sony-head-tracker-v2.2.0-macos-universal/\(Self.helperName)")
        return FileManager.default.isExecutableFile(atPath: downloaded.path) ? downloaded : nil
    }

    private func installReader(_ pipe: Pipe, channel: String, session: UUID) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let output = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.consumeOutput(output, channel: channel, session: session) }
            }
        }
    }

    private func consumeOutput(_ output: String, channel: String, session: UUID) {
        guard sessionID == session else { return }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastProcessOutput = String((lastProcessOutput + " " + trimmed).suffix(2000))
        // El bridge imprime una línea "YPR …" por muestra (~25/s); ya se resume una vez por segundo
        // en consumeDatagram, así que acá sólo se registran los mensajes que no son muestras.
        let meaningful = trimmed.split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("YPR") }
            .joined(separator: " | ")
        if !meaningful.isEmpty {
            HeadTrackingDiagnostics.record("Sony bridge \(channel): \(String(meaningful.prefix(1200)))")
        }

        let upper = lastProcessOutput.uppercased()
        for candidate in ["WH-1000XM5", "WF-1000XM5", "WH-1000XM6", "WF-1000XM6", "WH-ULT900N", "ULT WEAR"] {
            if upper.contains(candidate) {
                lastReportedDevice = candidate
                if !hasReceivedSample { state = .waitingForSamples(candidate) }
                break
            }
        }

        if Self.looksLikePermissionError(lastProcessOutput) {
            state = .noPermission
        }
    }

    nonisolated private func receiveNext(on connection: NWConnection, session: UUID) {
        connection.receiveMessage { [weak self] data, _, _, error in
            if let data, !data.isEmpty {
                Task { @MainActor [weak self] in self?.consumeDatagram(data, session: session) }
            }
            if error == nil {
                self?.receiveNext(on: connection, session: session)
            } else {
                connection.cancel()
            }
        }
    }

    private func consumeDatagram(_ data: Data, session: UUID) {
        guard sessionID == session else { return }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let angles = object["yprDegrees"] as? [NSNumber], angles.count >= 3 else {
            HeadTrackingDiagnostics.record("Sony bridge received malformed JSON datagram (\(data.count) bytes)")
            return
        }

        let yawDegrees = angles[0].doubleValue
        let pitchDegrees = angles[1].doubleValue
        let rollDegrees = angles[2].doubleValue
        guard yawDegrees.isFinite, pitchDegrees.isFinite, rollDegrees.isFinite else { return }
        let name = (object["device"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? lastReportedDevice
        lastReportedDevice = name
        sampleCount += 1
        hasReceivedSample = true
        lastSampleAt = Date()
        state = .tracking(name)

        if sampleCount == 1 || Date().timeIntervalSince(lastSampleLog) >= 1 {
            lastSampleLog = Date()
            let rate = object["packetsPerSecond"] as? NSNumber
            HeadTrackingDiagnostics.record(String(format: "Sony bridge sample #%d; device=%@; yaw=%.2f°; pitch=%.2f°; roll=%.2f°; rate=%.1f pps",
                                                  sampleCount, name, yawDegrees, pitchDegrees, rollDegrees,
                                                  rate?.doubleValue ?? 0))
        }
        onYaw?(name, yawDegrees * .pi / 180)
        onOrientation?(name,
                       yawDegrees * .pi / 180,
                       pitchDegrees * .pi / 180,
                       rollDegrees * .pi / 180)
    }

    private func startWatchdog(session: UUID) {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkWatchdog(session: session)
            }
        }
    }

    private func checkWatchdog(session: UUID) {
        guard sessionID == session else { return }
        let now = Date()
        if hasReceivedSample, now.timeIntervalSince(lastSampleAt) > 2 {
            HeadTrackingDiagnostics.record("Sony bridge sample timeout; waiting for new orientation")
            state = .waitingForSamples(lastReportedDevice)
        } else if !hasReceivedSample, now.timeIntervalSince(startedAt) >= 5,
                  state == .searchingCollection {
            state = .waitingForSamples(lastReportedDevice)
            HeadTrackingDiagnostics.record("Sony bridge active but no JSON samples after 5 seconds")
        }
    }

    private func bridgeTerminated(_ child: Process, session: UUID) {
        guard sessionID == session, process === child, !isStopping else { return }
        process = nil
        watchdog?.invalidate()
        watchdog = nil
        listener?.cancel()
        listener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        closePipes()
        let permissionFailure = Self.looksLikePermissionError(lastProcessOutput)
        let message = "SONY BRIDGE SALIÓ (\(child.terminationStatus))"
        HeadTrackingDiagnostics.record("Sony bridge process exited; status=\(child.terminationStatus); reason=\(child.terminationReason.rawValue)")
        state = permissionFailure ? .noPermission : .failed(message)
    }

    private func finishWithError(_ message: String) {
        watchdog?.invalidate()
        watchdog = nil
        listener?.cancel()
        listener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        sessionID = nil
        HeadTrackingDiagnostics.record("Sony bridge error: \(message)")
        state = .failed(message)
        if let child = process, child.isRunning {
            isStopping = true
            child.terminationHandler = { [weak self] terminated in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.process === terminated else { return }
                        self.process = nil
                        self.closePipes()
                        self.isStopping = false
                        if self.restartAfterStop {
                            self.restartAfterStop = false
                            self.start()
                        }
                    }
                }
            }
            child.terminate()
        } else {
            process = nil
            closePipes()
        }
    }

    private static func looksLikePermissionError(_ text: String) -> Bool {
        let lower = text.lowercased()
        let mentionsPermission = lower.contains("input monitoring") || lower.contains("permission")
            || lower.contains("listen event") || lower.contains("operation not permitted")
        let denied = lower.contains("denied") || lower.contains("not granted") || lower.contains("not permitted")
            || lower.contains("unauthorized") || lower.contains("operation not permitted")
        return mentionsPermission && denied
    }

    private func closePipes() {
        [stdoutPipe, stderrPipe].compactMap { $0 }.forEach { pipe in
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
        }
        stdoutPipe = nil
        stderrPipe = nil
    }
}
