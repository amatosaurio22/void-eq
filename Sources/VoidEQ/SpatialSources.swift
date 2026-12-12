import Foundation

enum SpatialMath {
    /// Convierte una posición fija del mundo a ángulos locales de la cabeza.
    /// Ejes: +X derecha, +Y arriba, -Z frente; los ángulos se expresan en radianes.
    /// Convención de la cabeza (CoreMotion / Android Head Tracker, regla de la mano derecha):
    /// yaw + = girar a la izquierda, pitch + = mirar arriba. Para pasar del mundo a la
    /// cabeza se aplica la rotación inversa, por eso los ángulos entran negados.
    @inline(__always) static func localAngles(azimuth: Float, elevation: Float,
                                              yaw headYaw: Float, pitch headPitch: Float, roll headRoll: Float)
        -> (azimuth: Float, elevation: Float) {
        let yaw = -headYaw, pitch = -headPitch, roll = -headRoll
        let x = sinf(azimuth) * cosf(elevation)
        let y = sinf(elevation)
        let z = -cosf(azimuth) * cosf(elevation)
        let cy = cosf(yaw), sy = sinf(yaw)
        let cp = cosf(pitch), sp = sinf(pitch)
        let cr = cosf(roll), sr = sinf(roll)
        let xYaw = cy * x + sy * z
        let zYaw = -sy * x + cy * z
        let yPitch = cp * y - sp * zYaw
        let zPitch = sp * y + cp * zYaw
        let xLocal = cr * xYaw - sr * yPitch
        let yLocal = sr * xYaw + cr * yPitch
        return (atan2f(xLocal, -zPitch), asinf(max(-1, min(1, yLocal))))
    }
}

enum SpeakerBand: String, Codable, CaseIterable, Identifiable {
    case fullRange = "Completo"
    case subwoofer = "Subwoofer"
    case woofer = "Woofer"
    case midrange = "Medios"
    case tweeter = "Agudos"

    var id: String { rawValue }
    var short: String {
        switch self {
        case .fullRange: return "FULL"
        case .subwoofer: return "SUB"
        case .woofer: return "LOW"
        case .midrange: return "MID"
        case .tweeter: return "TOP"
        }
    }
    var defaultRange: (low: Float, high: Float) {
        switch self {
        case .fullRange: return (100, 20000)
        case .subwoofer: return (20, 100)
        case .woofer: return (100, 500)
        case .midrange: return (500, 3000)
        case .tweeter: return (3000, 20000)
        }
    }
    /// Tamaño del gabinete en el mapa 3D (metros).
    var cabinetSize: Double {
        switch self {
        case .subwoofer: return 0.34
        case .woofer: return 0.26
        case .fullRange: return 0.24
        case .midrange: return 0.2
        case .tweeter: return 0.15
        }
    }
}

/// Qué parte de la mezcla estéreo reproduce cada parlante virtual.
enum SpeakerChannel: String, Codable, CaseIterable, Identifiable {
    case left = "L"
    case mix = "L+R"
    case right = "R"
    var id: String { rawValue }
    var dspIndex: Int { self == .left ? 1 : self == .right ? 2 : 0 }
}

struct VirtualSpeaker: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var band: SpeakerBand
    var channel: SpeakerChannel
    var azimuth: Float
    var elevation: Float
    var distanceMeters: Float
    var gainDB: Float
    var muted: Bool
    /// Orientación en grados respecto de apuntar al oyente (+ = gira hacia la derecha del oyente).
    var aim: Float = 0

    private enum CodingKeys: String, CodingKey {
        case id, name, band, channel, azimuth, elevation, distanceMeters, gainDB, muted, aim
    }

    /// Qué tanto concentra los agudos hacia adelante (exponente del patrón de directividad).
    var beam: Float {
        switch band {
        case .subwoofer, .woofer: return 0
        case .midrange: return 0.6
        case .fullRange: return 1.2
        case .tweeter: return 1.6
        }
    }

    init(id: UUID = UUID(), name: String, band: SpeakerBand, channel: SpeakerChannel = .mix,
         azimuth: Float, elevation: Float = 0, distanceMeters: Float = 1.2,
         gainDB: Float = 0, muted: Bool = false) {
        self.id = id
        self.name = name
        self.band = band
        self.channel = channel
        self.azimuth = azimuth
        self.elevation = elevation
        self.distanceMeters = distanceMeters
        self.gainDB = gainDB
        self.muted = muted
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let band = try c.decodeIfPresent(SpeakerBand.self, forKey: .band) ?? .midrange
        self.init(id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? band.rawValue,
                  band: band,
                  channel: try c.decodeIfPresent(SpeakerChannel.self, forKey: .channel) ?? .mix,
                  azimuth: try c.decodeIfPresent(Float.self, forKey: .azimuth) ?? 0,
                  elevation: try c.decodeIfPresent(Float.self, forKey: .elevation) ?? 0,
                  distanceMeters: try c.decodeIfPresent(Float.self, forKey: .distanceMeters) ?? 1.2,
                  gainDB: try c.decodeIfPresent(Float.self, forKey: .gainDB) ?? 0,
                  muted: try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false)
        let a = try c.decodeIfPresent(Float.self, forKey: .aim) ?? 0
        aim = a.isFinite ? max(-90, min(90, a)) : 0
    }

    static var defaults: [VirtualSpeaker] { SpatialScenePreset.stereo21.speakers }

    static let minDistance: Float = 0.5
    static let maxDistance: Float = 10
    static let distanceRange: ClosedRange<Float> = minDistance...maxDistance

    /// Distancia → 0…1 en escala logarítmica, para dibujar de 0.5 a 10 m sin aplastar lo cercano.
    static func radialFraction(_ d: Double) -> Double {
        let lo = Double(minDistance), hi = Double(maxDistance)
        return log(max(lo, min(hi, d)) / lo) / log(hi / lo)
    }
}

/// Escenas predeterminadas del mapa 3D.
struct SpatialScenePreset: Identifiable {
    let name: String
    let detail: String
    let speakers: [VirtualSpeaker]
    var id: String { name }

    static let custom = "PERSONALIZADA"

    private typealias S = VirtualSpeaker

    static let stereo21 = SpatialScenePreset(name: "ESTÉREO 2.1", detail: "Dos monitores + sub", speakers: [
        S(name: "L", band: .fullRange, channel: .left, azimuth: -30),
        S(name: "R", band: .fullRange, channel: .right, azimuth: 30),
        S(name: "SUB", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -20, distanceMeters: 1.5),
    ])

    static let all: [SpatialScenePreset] = [
        stereo21,
        SpatialScenePreset(name: "ESTUDIO", detail: "Campo cercano, seco", speakers: [
            S(name: "L", band: .fullRange, channel: .left, azimuth: -30, distanceMeters: 0.8),
            S(name: "R", band: .fullRange, channel: .right, azimuth: 30, distanceMeters: 0.8),
            S(name: "SUB", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -15, distanceMeters: 1.0, gainDB: -3),
        ]),
        SpatialScenePreset(name: "CINE 5.1", detail: "Frente, centro y surround", speakers: [
            S(name: "FL", band: .fullRange, channel: .left, azimuth: -30),
            S(name: "C", band: .fullRange, channel: .mix, azimuth: 0, gainDB: -3),
            S(name: "FR", band: .fullRange, channel: .right, azimuth: 30),
            S(name: "SL", band: .fullRange, channel: .left, azimuth: -110, elevation: 10, gainDB: -3),
            S(name: "SR", band: .fullRange, channel: .right, azimuth: 110, elevation: 10, gainDB: -3),
            S(name: "LFE", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -20, distanceMeters: 1.6),
        ]),
        SpatialScenePreset(name: "ENVOLVENTE 7.1", detail: "Rodeado de parlantes", speakers: [
            S(name: "FL", band: .fullRange, channel: .left, azimuth: -30),
            S(name: "C", band: .fullRange, channel: .mix, azimuth: 0, gainDB: -3),
            S(name: "FR", band: .fullRange, channel: .right, azimuth: 30),
            S(name: "SL", band: .fullRange, channel: .left, azimuth: -90, elevation: 8, gainDB: -4),
            S(name: "SR", band: .fullRange, channel: .right, azimuth: 90, elevation: 8, gainDB: -4),
            S(name: "BL", band: .fullRange, channel: .left, azimuth: -150, elevation: 12, gainDB: -6),
            S(name: "BR", band: .fullRange, channel: .right, azimuth: 150, elevation: 12, gainDB: -6),
            S(name: "LFE", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -20, distanceMeters: 1.6),
        ]),
        SpatialScenePreset(name: "CLUB", detail: "Torres de 3 vías + subs", speakers: [
            S(name: "TOP L", band: .tweeter, channel: .left, azimuth: -40, elevation: 28, distanceMeters: 2.6),
            S(name: "TOP R", band: .tweeter, channel: .right, azimuth: 40, elevation: 28, distanceMeters: 2.6),
            S(name: "MID L", band: .midrange, channel: .left, azimuth: -40, elevation: 10, distanceMeters: 2.6),
            S(name: "MID R", band: .midrange, channel: .right, azimuth: 40, elevation: 10, distanceMeters: 2.6),
            S(name: "LOW L", band: .woofer, channel: .left, azimuth: -40, elevation: -8, distanceMeters: 2.6),
            S(name: "LOW R", band: .woofer, channel: .right, azimuth: 40, elevation: -8, distanceMeters: 2.6),
            S(name: "SUB L", band: .subwoofer, channel: .mix, azimuth: -18, elevation: -25, distanceMeters: 2.0),
            S(name: "SUB R", band: .subwoofer, channel: .mix, azimuth: 18, elevation: -25, distanceMeters: 2.0),
        ]),
        SpatialScenePreset(name: "ESCENARIO", detail: "En vivo, con ambiente", speakers: [
            S(name: "PA L", band: .fullRange, channel: .left, azimuth: -45, elevation: 12, distanceMeters: 3),
            S(name: "VOZ", band: .midrange, channel: .mix, azimuth: 0, elevation: 4, distanceMeters: 2.6),
            S(name: "PA R", band: .fullRange, channel: .right, azimuth: 45, elevation: 12, distanceMeters: 3),
            S(name: "SUB", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -22, distanceMeters: 2.8),
            S(name: "SALA L", band: .fullRange, channel: .left, azimuth: -135, elevation: 30, distanceMeters: 3, gainDB: -9),
            S(name: "SALA R", band: .fullRange, channel: .right, azimuth: 135, elevation: 30, distanceMeters: 3, gainDB: -9),
        ]),
    ]
}

/// Acústica de la sala virtual donde están los parlantes de la escena.
struct RoomAcoustics: Codable, Equatable {
    var enabled = true
    var ceilingHeight: Float = 2.7      // metros, 2.2 … 4.5
    var vaulted = false                 // techo bombé / abovedado
    var carpet = true                   // piso con alfombra
    var furnished = true                // sala amueblada
    var mixDB: Float = -14              // reflexiones respecto del sonido directo, -18 … -6
    var width: Float = 5                // metros, 3 … 16 (crece si un parlante queda afuera)
    var length: Float = 6               // metros, 3 … 20
    var reflectivity: Float = 0.5       // rebote de las superficies: 0 = muerta, 1 = muy viva

    static let widthRange: ClosedRange<Float> = 3...16
    static let lengthRange: ClosedRange<Float> = 3...20

    private enum CodingKeys: String, CodingKey {
        case enabled, ceilingHeight, vaulted, carpet, furnished, mixDB, width, length, reflectivity
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let h = try c.decodeIfPresent(Float.self, forKey: .ceilingHeight) ?? 2.7
        ceilingHeight = h.isFinite ? max(2.2, min(4.5, h)) : 2.7
        vaulted = try c.decodeIfPresent(Bool.self, forKey: .vaulted) ?? false
        carpet = try c.decodeIfPresent(Bool.self, forKey: .carpet) ?? true
        furnished = try c.decodeIfPresent(Bool.self, forKey: .furnished) ?? true
        let m = try c.decodeIfPresent(Float.self, forKey: .mixDB) ?? -14
        mixDB = m.isFinite ? max(-18, min(-6, m)) : -14
        let w = try c.decodeIfPresent(Float.self, forKey: .width) ?? 5
        width = w.isFinite ? max(Self.widthRange.lowerBound, min(Self.widthRange.upperBound, w)) : 5
        let l = try c.decodeIfPresent(Float.self, forKey: .length) ?? 6
        length = l.isFinite ? max(Self.lengthRange.lowerBound, min(Self.lengthRange.upperBound, l)) : 6
        let r = try c.decodeIfPresent(Float.self, forKey: .reflectivity) ?? 0.5
        reflectivity = r.isFinite ? max(0, min(1, r)) : 0.5
    }
}

/// Geometría de la sala en coordenadas del oyente (oído en el origen; +X der, +Y arriba, -Z frente).
struct RoomGeometry {
    static let earHeight: Double = 1.1
    let halfWidth: Double      // paredes en x = ±halfWidth
    let halfLength: Double     // paredes en z = ±halfLength
    let floorY: Double         // = -earHeight
    let ceilingY: Double       // techo sobre el oído

    /// La sala mide lo que se eligió (ancho × largo) y crece si algún parlante quedaría afuera.
    let grown: Bool

    init(room: RoomAcoustics, speakers: [VirtualSpeaker]) {
        var maxX = Double(room.width) / 2, maxZ = Double(room.length) / 2
        let asked = (maxX, maxZ)
        for sp in speakers {
            let az = Double(sp.azimuth) * .pi / 180, el = Double(sp.elevation) * .pi / 180
            let d = Double(sp.distanceMeters)
            maxX = max(maxX, abs(d * sin(az) * cos(el)) + 0.6)
            maxZ = max(maxZ, abs(d * cos(az) * cos(el)) + 0.6)
        }
        halfWidth = maxX
        halfLength = maxZ
        grown = maxX > asked.0 + 0.01 || maxZ > asked.1 + 0.01
        floorY = -Self.earHeight
        ceilingY = Double(room.ceilingHeight) - Self.earHeight
    }
}
