import Foundation
import SwiftUI

struct Settings: Codable, Equatable {
    var enabled = true
    var gains: [Float] = Array(repeating: 0, count: DSP.bands)
    var eqOn = true
    var spatialOn = true
    var width: Float = 1
    var crossfeed: Float = 0.3
    var spatialStrength: Float = 1
    var headTracking = false
    var headAmount: Float = 0.6
    var leftSpeakerAzimuth: Float = -30
    var rightSpeakerAzimuth: Float = 30
    var leftSpeakerElevation: Float = 0
    var rightSpeakerElevation: Float = 0
    var speakerSceneEnabled = false
    var virtualSpeakers = VirtualSpeaker.defaults
    var scenePreset = SpatialScenePreset.stereo21.name
    var room = RoomAcoustics()
    var preset = "PLANO"
    var savedPresets: [SavedPreset] = []
    var invertSony = false
    var headCalibration = HeadCalibration()
    // Opciones avanzadas del espacial (apagadas: cada una cuesta algo de CPU)
    var distanceCues = false
    var binauralTail = false
    var headPredict = false
    var hrtf = false
    var headphoneEQ = false
    var directivity = false
    /// Escena de la que vienen los muebles del mapa (se mantiene al editar los parlantes).
    var decor = SpatialScenePreset.stereo21.name

    private enum CodingKeys: String, CodingKey {
        case enabled, gains, eqOn, spatialOn, width, crossfeed, spatialStrength, headTracking, headAmount, preset, savedPresets, invertSony
        case leftSpeakerAzimuth, rightSpeakerAzimuth, leftSpeakerElevation, rightSpeakerElevation
        case speakerSceneEnabled, virtualSpeakers, scenePreset, room, headCalibration
        case distanceCues, binauralTail, headPredict, hrtf, headphoneEQ, directivity, decor
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        eqOn = try c.decodeIfPresent(Bool.self, forKey: .eqOn) ?? true
        spatialOn = try c.decodeIfPresent(Bool.self, forKey: .spatialOn) ?? true
        headTracking = try c.decodeIfPresent(Bool.self, forKey: .headTracking) ?? false
        invertSony = try c.decodeIfPresent(Bool.self, forKey: .invertSony) ?? false
        preset = String((try c.decodeIfPresent(String.self, forKey: .preset) ?? "PLANO").prefix(24))

        let decodedGains = try c.decodeIfPresent([Float].self, forKey: .gains) ?? []
        gains = Self.normalizedGains(decodedGains)
        width = Self.clamp(try c.decodeIfPresent(Float.self, forKey: .width) ?? 1, to: 0...2, fallback: 1)
        crossfeed = Self.clamp(try c.decodeIfPresent(Float.self, forKey: .crossfeed) ?? 0.3, to: 0...1, fallback: 0.3)
        spatialStrength = Self.clamp(try c.decodeIfPresent(Float.self, forKey: .spatialStrength) ?? 1, to: 0...2, fallback: 1)
        headAmount = Self.clamp(try c.decodeIfPresent(Float.self, forKey: .headAmount) ?? 0.6, to: 0...1, fallback: 0.6)
        leftSpeakerAzimuth = Self.clamp(try c.decodeIfPresent(Float.self, forKey: .leftSpeakerAzimuth) ?? -30, to: -180...180, fallback: -30)
        rightSpeakerAzimuth = Self.clamp(try c.decodeIfPresent(Float.self, forKey: .rightSpeakerAzimuth) ?? 30, to: -180...180, fallback: 30)
        leftSpeakerElevation = Self.clamp(try c.decodeIfPresent(Float.self, forKey: .leftSpeakerElevation) ?? 0, to: -60...60, fallback: 0)
        rightSpeakerElevation = Self.clamp(try c.decodeIfPresent(Float.self, forKey: .rightSpeakerElevation) ?? 0, to: -60...60, fallback: 0)
        speakerSceneEnabled = try c.decodeIfPresent(Bool.self, forKey: .speakerSceneEnabled) ?? false
        let decodedSpeakers = try c.decodeIfPresent([VirtualSpeaker].self, forKey: .virtualSpeakers) ?? VirtualSpeaker.defaults
        virtualSpeakers = Self.normalizedSpeakers(decodedSpeakers)
        room = try c.decodeIfPresent(RoomAcoustics.self, forKey: .room) ?? RoomAcoustics()
        headCalibration = (try? c.decodeIfPresent(HeadCalibration.self, forKey: .headCalibration)) ?? HeadCalibration()
        distanceCues = try c.decodeIfPresent(Bool.self, forKey: .distanceCues) ?? false
        binauralTail = try c.decodeIfPresent(Bool.self, forKey: .binauralTail) ?? false
        headPredict = try c.decodeIfPresent(Bool.self, forKey: .headPredict) ?? false
        hrtf = try c.decodeIfPresent(Bool.self, forKey: .hrtf) ?? false
        headphoneEQ = try c.decodeIfPresent(Bool.self, forKey: .headphoneEQ) ?? false
        directivity = try c.decodeIfPresent(Bool.self, forKey: .directivity) ?? false
        // Ajustes de antes de las escenas grandes (no tienen `decor`): CINE 5.1 y ESCENARIO pasan a MINI.
        let saved = String((try c.decodeIfPresent(String.self, forKey: .scenePreset) ?? SpatialScenePreset.custom).prefix(24))
        if let d = try c.decodeIfPresent(String.self, forKey: .decor) {
            scenePreset = saved
            decor = String(d.prefix(24))
        } else {
            scenePreset = SpatialScenePreset.migrate(saved)
            decor = scenePreset
        }
        savedPresets = (try c.decodeIfPresent([SavedPreset].self, forKey: .savedPresets) ?? [])
            .filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { SavedPreset(id: $0.id, name: String($0.name.prefix(24)), gains: Self.normalizedGains($0.gains)) }
    }

    private static func normalizedGains(_ values: [Float]) -> [Float] {
        (0..<DSP.bands).map { index in
            guard values.indices.contains(index) else { return 0 }
            return clamp(values[index], to: -12...12, fallback: 0)
        }
    }

    private static func normalizedSpeakers(_ values: [VirtualSpeaker]) -> [VirtualSpeaker] {
        Array(values.prefix(DSP.maxSpatialSources)).map { source in
            var safe = source
            safe.name = String(safe.name.prefix(24))
            safe.azimuth = clamp(safe.azimuth, to: -180...180, fallback: 0)
            safe.elevation = clamp(safe.elevation, to: -60...60, fallback: 0)
            safe.distanceMeters = clamp(safe.distanceMeters, to: VirtualSpeaker.distanceRange, fallback: 1.2)
            safe.gainDB = clamp(safe.gainDB, to: -24...12, fallback: 0)
            return safe
        }
    }

    private static func clamp(_ value: Float, to range: ClosedRange<Float>, fallback: Float) -> Float {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

struct SavedPreset: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var gains: [Float]

    init(id: UUID = UUID(), name: String, gains: [Float]) {
        self.id = id
        self.name = name
        self.gains = gains
    }
}

struct Preset: Identifiable {
    let name: String
    let gains: [Float]
    var id: String { name }

    static let all: [Preset] = [
        Preset(name: "PLANO",    gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        Preset(name: "GRAVES",   gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        Preset(name: "AGUDOS",   gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        Preset(name: "VOCES",    gains: [-2, -2, -1, 0, 2, 4, 4, 3, 1, 0]),
        Preset(name: "ROCK",     gains: [4, 3, 2, 0, -1, -1, 1, 3, 4, 4]),
        Preset(name: "ELECTRO",  gains: [5, 4, 2, 0, -1, 1, 0, 2, 4, 5]),
        Preset(name: "ACUSTICO", gains: [3, 2, 1, 1, 2, 2, 3, 3, 2, 1]),
        Preset(name: "NOCHE",    gains: [-2, -1, 0, 1, 2, 2, 1, 0, -2, -4]),
    ]
}

@MainActor
final class AppModel: ObservableObject {
    @Published var s: Settings {
        didSet {
            guard s != oldValue else { return }
            save()
            pushDSP()
            if s.gains != oldValue.gains { updateEQResponse() }
            if s.gains != oldValue.gains || s.eqOn != oldValue.eqOn {
                eqPreamp = s.eqOn ? DSP.preamp(for: s.gains, sr: responseSampleRate) : 0
            }
            if Self.snapshotDir != nil { return }
            if s.enabled != oldValue.enabled { s.enabled ? engine.start() : engine.stop() }
            if s.invertSony != oldValue.invertSony { head.invertSony = s.invertSony; head.recenter() }
            if s.headCalibration != oldValue.headCalibration { head.calibration = s.headCalibration }
            if s.headTracking != oldValue.headTracking { s.headTracking ? head.start() : head.stop() }
            if s.headAmount != oldValue.headAmount || s.spatialOn != oldValue.spatialOn {
                pushHead(head.yaw, pitch: head.pitch, roll: head.roll)
            }
        }
    }
    @Published var outLevel: Float = 0
    /// CPU que usa el DSP en vivo (fracción de un núcleo).
    @Published var dspLoad: Float = 0
    /// Costo medido de cada opción avanzada en esta Mac (nil = midiendo).
    @Published var optionCosts: DSPBench.Costs?
    private var costsTask: Task<Void, Never>?
    private var lastRawYaw: Double?
    private var lastYawTime: TimeInterval = 0
    private var yawVelocity: Double = 0
    @Published private(set) var eqPreamp: Float = 0
    @Published private(set) var eqResponse: [Double] = []

    let engine = AudioEngine()
    let head = HeadTracker()
    private var timer: Timer?
    private var responseSampleRate: Double = 48000
    private var lastHeadTrackingAudioLog = Date.distantPast
    private static let key = "voideq.settings.v1"
    /// Modo captura para la documentación: no toca el audio, el head tracking ni las preferencias.
    static let snapshotDir = ProcessInfo.processInfo.environment["VOIDEQ_SNAPSHOT"]

    init() {
        if Self.snapshotDir != nil {
            s = Settings()
        } else if let d = UserDefaults.standard.data(forKey: Self.key),
           let v = try? JSONDecoder().decode(Settings.self, from: d) {
            s = v
        } else {
            s = Settings()
        }
        eqPreamp = s.eqOn ? DSP.preamp(for: s.gains, sr: responseSampleRate) : 0
        updateEQResponse()
        head.onOrientation = { [weak self] yaw, pitch, roll in
            self?.pushHead(yaw, pitch: pitch, roll: roll)
        }
        head.invertSony = s.invertSony
        head.calibration = s.headCalibration
        head.onCalibrated = { [weak self] cal in
            self?.s.headCalibration = cal
            self?.s.headAmount = 1          // calibrado 1:1: la escena queda quieta en la sala
        }
        pushDSP()
        if Self.snapshotDir == nil {
            if s.enabled { engine.start() }
            if s.headTracking { head.start() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let rate = self.engine.sampleRate
                if rate.isFinite && rate > 0 && abs(rate - self.responseSampleRate) > 0.5 {
                    self.responseSampleRate = rate
                    self.updateEQResponse()
                    self.eqPreamp = self.s.eqOn ? DSP.preamp(for: self.s.gains, sr: rate) : 0
                }
                let l = self.engine.running ? self.engine.dsp.outputLevel() : 0
                if abs(l - self.outLevel) > 0.005 { self.outLevel = l }
                let load = self.engine.running ? self.engine.dsp.cpuLoad() : 0
                if abs(load - self.dspLoad) > 0.0005 { self.dspLoad = load }
                let now = Date()
                if self.s.headTracking && now.timeIntervalSince(self.lastHeadTrackingAudioLog) >= 2 {
                    self.lastHeadTrackingAudioLog = now
                    HeadTrackingDiagnostics.record(String(format: "audio output peak while tracking=%.4f; engineRunning=%@",
                                                          l, self.engine.running ? "yes" : "no"))
                }
            }
        }
    }

    func applyPreset(_ p: Preset) {
        s.gains = p.gains
        s.preset = p.name
    }

    func applySavedPreset(_ p: SavedPreset) {
        s.gains = p.gains
        s.preset = p.name
    }

    func canSavePreset(named name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 24 else { return false }
        guard trimmed.caseInsensitiveCompare("CUSTOM") != .orderedSame else { return false }
        return !Preset.all.contains { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    func savePreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSavePreset(named: trimmed) else { return }
        if let index = s.savedPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            s.savedPresets[index].name = trimmed
            s.savedPresets[index].gains = s.gains
            s.preset = trimmed
        } else {
            s.savedPresets.append(SavedPreset(name: trimmed, gains: s.gains))
            s.preset = trimmed
        }
    }

    func deletePreset(_ preset: SavedPreset) {
        s.savedPresets.removeAll { $0.id == preset.id }
        if s.preset == preset.name { s.preset = "CUSTOM" }
    }

    func setGain(_ band: Int, _ g: Float) {
        guard s.gains.indices.contains(band) else { return }
        let value = min(12, max(-12, g.isFinite ? g : 0))
        guard s.gains[band] != value else { return }
        s.gains[band] = value
        s.preset = Preset.all.first(where: { $0.gains == s.gains })?.name ?? "CUSTOM"
    }

    func applyScene(_ preset: SpatialScenePreset) {
        s.virtualSpeakers = preset.speakers
        s.scenePreset = preset.name
        s.decor = preset.name
        var room = preset.room
        room.enabled = s.room.enabled
        s.room = room
        s.speakerSceneEnabled = true
    }

    /// Edita un parlante de la escena; cualquier cambio la vuelve personalizada.
    func updateSpeaker(_ id: UUID, _ change: (inout VirtualSpeaker) -> Void) {
        guard let i = s.virtualSpeakers.firstIndex(where: { $0.id == id }) else { return }
        var copy = s.virtualSpeakers[i]
        change(&copy)
        copy.azimuth = max(-180, min(180, copy.azimuth))
        copy.elevation = max(-60, min(60, copy.elevation))
        copy.distanceMeters = max(VirtualSpeaker.minDistance, min(VirtualSpeaker.maxDistance, copy.distanceMeters))
        copy.gainDB = max(-24, min(12, copy.gainDB))
        guard copy != s.virtualSpeakers[i] else { return }
        var next = s
        next.virtualSpeakers[i] = copy
        next.scenePreset = SpatialScenePreset.custom
        s = next
    }

    func addSpeaker() -> UUID? {
        guard s.virtualSpeakers.count < DSP.maxSpatialSources else { return nil }
        let speaker = VirtualSpeaker(name: "NUEVO \(s.virtualSpeakers.count + 1)", band: .fullRange,
                                     channel: .mix, azimuth: 0, distanceMeters: 1.5)
        var next = s
        next.virtualSpeakers.append(speaker)
        next.scenePreset = SpatialScenePreset.custom
        s = next
        return speaker.id
    }

    func removeSpeaker(_ id: UUID) {
        var next = s
        next.virtualSpeakers.removeAll { $0.id == id }
        next.scenePreset = SpatialScenePreset.custom
        s = next
    }

    func shutdown() { engine.stop(); head.stop() }

    private func save() {
        guard Self.snapshotDir == nil else { return }
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    private func pushDSP() {
        engine.dsp.apply(dspParams())
    }

    /// Parámetros del DSP para los ajustes actuales (también los usa la medición de CPU).
    func dspParams() -> DSPParams {
        let toRad: Float = .pi / 180
        var p = DSPParams()
        p.gains = s.gains
        p.eqOn = s.eqOn
        p.spatialOn = s.spatialOn
        p.width = s.width
        p.crossfeed = s.crossfeed
        p.strength = s.spatialStrength
        p.leftAzimuth = s.leftSpeakerAzimuth * toRad
        p.rightAzimuth = s.rightSpeakerAzimuth * toRad
        p.leftElevation = s.leftSpeakerElevation * toRad
        p.rightElevation = s.rightSpeakerElevation * toRad
        p.sceneEnabled = s.spatialOn && s.speakerSceneEnabled
        p.room = roomParams()
        p.sources = s.virtualSpeakers.map { speaker -> SpatialDSPSource in
            let range = speaker.band.defaultRange
            var src = SpatialDSPSource()
            src.active = !speaker.muted
            src.lowCutHz = range.low
            src.highCutHz = range.high
            src.gain = powf(10, speaker.gainDB / 20)
            src.azimuth = speaker.azimuth * toRad
            src.elevation = speaker.elevation * toRad
            src.distanceMeters = speaker.distanceMeters
            src.isTreble = speaker.band == .tweeter
            src.channel = speaker.channel.dspIndex
            src.aim = speaker.aim * toRad
            src.beam = speaker.beam
            return src
        }
        p.distanceCues = s.distanceCues
        p.binauralTail = s.binauralTail
        p.headPredict = s.headPredict
        p.hrtf = s.hrtf
        p.headphoneEQ = s.headphoneEQ
        p.directivity = s.directivity
        return p
    }

    /// Mide en segundo plano cuánto suma cada opción avanzada con la escena actual.
    func measureOptionCosts() {
        costsTask?.cancel()
        optionCosts = nil
        let p = dspParams()
        costsTask = Task { [weak self] in
            let c = await Task.detached(priority: .utility) { DSPBench.costs(for: p) }.value
            guard !Task.isCancelled else { return }
            self?.optionCosts = c
        }
    }

    private func roomParams() -> RoomDSPParams {
        let g = RoomGeometry(room: s.room, speakers: s.virtualSpeakers)
        return RoomDSPParams(enabled: s.room.enabled, halfWidth: Float(g.halfWidth), halfLength: Float(g.halfLength),
                             floorY: Float(g.floorY), ceilingY: Float(g.ceilingY), vaulted: s.room.vaulted,
                             carpet: s.room.carpet, furnished: s.room.furnished, mixDB: s.room.mixDB,
                             reflectivity: s.room.reflectivity)
    }

    private func updateEQResponse() {
        let upperFrequency = max(20, min(20000, responseSampleRate * 0.49))
        eqResponse = (0...128).map { step in
            let t = Double(step) / 128
            return DSP.responseDB(gains: s.gains, f: 20 * pow(upperFrequency / 20, t), sr: responseSampleRate)
        }
    }

    private func pushHead(_ yaw: Double, pitch: Double, roll: Double) {
        guard s.spatialOn, s.headTracking else { engine.dsp.setHead(0, pitch: 0, roll: 0); return }
        var yaw = yaw
        // Predicción: el sensor llega cada ~40 ms y con algo de demora; se adelanta el giro
        // según su velocidad (máx. ±15°) para que la escena no "llegue tarde".
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastRawYaw, now - lastYawTime > 0.005, now - lastYawTime < 0.3 {
            let v = remainder(yaw - last, 2 * .pi) / (now - lastYawTime)
            yawVelocity += (v - yawVelocity) * 0.5
        } else {
            yawVelocity = 0
        }
        lastRawYaw = yaw; lastYawTime = now
        if s.headPredict {
            let lead = max(-0.26, min(0.26, yawVelocity * 0.05))
            yaw = remainder(yaw + lead, 2 * .pi)
        }
        let a = Double(s.headAmount)
        // Intensidad del giro sin salto en la espalda: θ·a cortaba en ±180° (a 60 %, +180° → +108°
        // y −180° → −108°). θ − (1 − a)·sin θ se parece a θ·a cerca del frente y llega justo a ±180°.
        func amount(_ t: Double) -> Double { a < 0.005 ? 0 : t - (1 - a) * sin(t) }
        let clamped = max(-Double.pi, min(Double.pi, yaw))
        engine.dsp.setHead(Float(amount(clamped)),
                           pitch: Float(max(-Double.pi / 2, min(Double.pi / 2, pitch)) * a),
                           roll: Float(amount(max(-Double.pi, min(Double.pi, roll)))))
    }
}
