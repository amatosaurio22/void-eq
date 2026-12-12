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

/// Objeto decorativo del mapa 3D (no suena): coordenadas del mundo en metros, oyente en el origen,
/// piso en y = −1.1, frente hacia −z.
enum SceneProp: Equatable {
    case box(SIMD3<Double>, SIMD3<Double>)                 // mueble: aristas
    case panel(SIMD3<Double>, SIMD3<Double>)               // pantalla / monitor: superficie llena
    case keys(SIMD3<Double>, SIMD3<Double>)                // teclado de órgano/piano (teclas a lo largo del lado mayor)
    case faders(SIMD3<Double>, SIMD3<Double>)              // superficie de consola: grilla de controles
    case line(SIMD3<Double>, SIMD3<Double>)                // truss, pie de micrófono, cables
}

/// Escenas predeterminadas del mapa 3D: parlantes, sala y decorado.
struct SpatialScenePreset: Identifiable {
    let name: String
    let detail: String
    let speakers: [VirtualSpeaker]
    var room: RoomAcoustics = RoomAcoustics()
    var props: [SceneProp] = []
    var id: String { name }

    static let custom = "PERSONALIZADA"

    private typealias S = VirtualSpeaker
    private typealias V = SIMD3<Double>
    private static let F = -1.1                     // piso

    static func named(_ name: String) -> SpatialScenePreset? { all.first { $0.name == name } }

    /// Nombres viejos (antes de que hubiera versiones grandes).
    static func migrate(_ name: String) -> String {
        switch name {
        case "CINE 5.1": return "MINI CINE 5.1"
        case "ESCENARIO": return "MINI ESCENARIO"
        default: return name
        }
    }

    private static func room(_ w: Float, _ l: Float, _ h: Float, vaulted: Bool = false, carpet: Bool = true,
                             furnished: Bool = true, reflect: Float = 0.5, mix: Float = -14) -> RoomAcoustics {
        var r = RoomAcoustics()
        r.width = w; r.length = l; r.ceilingHeight = h; r.vaulted = vaulted
        r.carpet = carpet; r.furnished = furnished; r.reflectivity = reflect; r.mixDB = mix
        return r
    }

    // MARK: Decorados

    /// Sillón detrás del oyente.
    private static func couch(z: Double = 0.45, w: Double = 0.95) -> [SceneProp] {
        [.box(V(-w, F, z), V(w, F + 0.45, z + 0.8)), .box(V(-w, F + 0.45, z + 0.6), V(w, F + 0.9, z + 0.8))]
    }

    /// Mueble bajo con TV contra la pared de enfrente.
    private static func tv(z: Double, w: Double = 0.65) -> [SceneProp] {
        [.box(V(-w - 0.3, F, z - 0.45), V(w + 0.3, F + 0.5, z)),
         .panel(V(-w, F + 0.75, z - 0.2), V(w, F + 0.75 + w * 1.1, z - 0.2))]
    }

    private static let livingProps: [SceneProp] = couch() + tv(z: -2.1) + [
        .box(V(-0.45, F, -0.95), V(0.45, F + 0.4, -0.45)),                 // mesa ratona
        .box(V(2.0, F, -1.2), V(2.2, F + 1.9, 0.4)),                       // biblioteca
    ]

    private static let studioProps: [SceneProp] = [
        .box(V(-0.9, F, -0.95), V(0.9, F + 0.75, -0.25)),                  // escritorio
        .faders(V(-0.5, F + 0.75, -0.62), V(0.5, F + 0.82, -0.3)),         // consola
        .box(V(-0.5, F + 0.75, -0.62), V(0.5, F + 0.82, -0.3)),
        .panel(V(-0.32, F + 0.95, -0.88), V(0.32, F + 1.3, -0.88)),        // monitor de PC
        .line(V(0, F + 0.75, -0.9), V(0, F + 0.95, -0.9)),
        .box(V(-0.36, F + 0.75, -0.93), V(0.36, F + 0.77, -0.84)),
        .box(V(-1.35, F, -0.65), V(-1.0, F + 0.78, 0.65)),                 // órgano de costado
        .keys(V(-1.3, F + 0.78, -0.6), V(-1.05, F + 0.82, 0.6)),
        .box(V(-1.35, F + 0.82, -0.65), V(-1.3, F + 1.15, 0.65)),          // atril
        .box(V(1.05, F, -0.4), V(1.5, F + 1.2, 0.2)),                      // rack
        .faders(V(1.08, F + 0.5, -0.38), V(1.08, F + 1.1, 0.18)),
        .box(V(-0.3, F, 0.05), V(0.3, F + 0.48, 0.55)),                    // silla
        .box(V(-0.3, F + 0.48, 0.45), V(0.3, F + 1.0, 0.55)),
    ]

    private static let miniCinemaProps: [SceneProp] = couch() + [
        .box(V(-1.3, F, -2.75), V(1.3, F + 0.45, -2.4)),
        .panel(V(-1.15, F + 0.7, -2.6), V(1.15, F + 2.0, -2.6)),           // TV grande
        .box(V(-0.45, F, -0.95), V(0.45, F + 0.4, -0.45)),
    ]

    private static var cinemaProps: [SceneProp] {
        var p: [SceneProp] = [.panel(V(-5.2, F + 1.4, -9.7), V(5.2, F + 5.8, -9.7))]          // pantalla
        p.append(.box(V(-6.8, F, -9.9), V(6.8, F + 0.9, -8.4)))                               // escenario bajo
        var z = -6.0
        while z <= 8.0 {                                                                       // filas de butacas
            let rise = max(0, (z + 2) * 0.12)
            p.append(.box(V(-5.5, F + rise, z), V(5.5, F + rise + 0.45, z + 0.55)))
            p.append(.box(V(-5.5, F + rise + 0.45, z + 0.5), V(5.5, F + rise + 1.0, z + 0.6)))
            z += 1.1
        }
        p.append(.box(V(-0.8, F + 2.8, 8.9), V(0.8, F + 3.6, 9.9)))                          // cabina de proyección
        return p
    }

    private static let clubProps: [SceneProp] = [
        .box(V(-1.4, F, -3.3), V(1.4, F + 1.05, -2.6)),                    // cabina del DJ
        .faders(V(-0.4, F + 1.05, -3.2), V(0.4, F + 1.1, -2.75)),
        .panel(V(-1.3, F + 1.06, -3.15), V(-0.6, F + 1.06, -2.7)),         // bandejas
        .panel(V(0.6, F + 1.06, -3.15), V(1.3, F + 1.06, -2.7)),
        .box(V(-4.2, F, 4.6), V(4.2, F + 1.1, 5.4)),                       // barra
        .line(V(-4.8, F + 3.6, -3.5), V(4.8, F + 3.6, -3.5)),              // truss de luces
        .line(V(-4.8, F + 3.6, 3.5), V(4.8, F + 3.6, 3.5)),
    ]

    private static let miniStageProps: [SceneProp] = [
        .box(V(-3.0, F, -4.6), V(3.0, F + 0.6, -2.0)),                     // tarima
        .line(V(0, F + 0.6, -2.4), V(0, F + 2.1, -2.4)),                   // pie de micrófono
        .box(V(-1.2, F + 0.6, -4.2), V(-0.2, F + 1.0, -3.4)),              // batería
        .line(V(-3.8, F + 4.0, -3.0), V(3.8, F + 4.0, -3.0)),
    ]

    private static let stageProps: [SceneProp] = [
        .box(V(-7.0, F, -9.8), V(7.0, F + 1.2, -4.4)),                     // escenario
        .box(V(-2.0, F + 1.2, -8.8), V(2.0, F + 1.7, -6.8)),               // tarima de batería
        .line(V(0, F + 1.2, -5.0), V(0, F + 2.8, -5.0)),                   // micrófono
        .line(V(-7.5, F, -4.4), V(-7.5, F + 7.0, -4.4)),                   // torres y truss
        .line(V(7.5, F, -4.4), V(7.5, F + 7.0, -4.4)),
        .line(V(-7.5, F + 7.0, -4.4), V(7.5, F + 7.0, -4.4)),
        .line(V(-7.5, F + 7.0, -9.6), V(7.5, F + 7.0, -9.6)),
        .panel(V(-4.5, F + 3.2, -9.85), V(4.5, F + 6.2, -9.85)),           // pantalla LED
        .box(V(-1.6, F, 6.0), V(1.6, F + 1.1, 7.6)),                       // mesa de sonido
        .faders(V(-1.4, F + 1.1, 6.2), V(1.4, F + 1.15, 7.4)),
    ]

    // MARK: Escenas

    static let stereo21 = SpatialScenePreset(name: "ESTÉREO 2.1", detail: "Living · 4.5 × 5.5 m", speakers: [
        S(name: "L", band: .fullRange, channel: .left, azimuth: -30),
        S(name: "R", band: .fullRange, channel: .right, azimuth: 30),
        S(name: "SUB", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -20, distanceMeters: 1.5),
    ], room: room(4.5, 5.5, 2.6), props: livingProps)

    static let all: [SpatialScenePreset] = [
        stereo21,
        SpatialScenePreset(name: "ESTUDIO", detail: "Pieza chica · 3.2 × 3.8 m", speakers: [
            S(name: "L", band: .fullRange, channel: .left, azimuth: -30, distanceMeters: 0.8),
            S(name: "R", band: .fullRange, channel: .right, azimuth: 30, distanceMeters: 0.8),
            S(name: "SUB", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -15, distanceMeters: 1.0, gainDB: -3),
        ], room: room(3.2, 3.8, 2.5, reflect: 0.3, mix: -16), props: studioProps),
        SpatialScenePreset(name: "MINI CINE 5.1", detail: "Home theater · 5 × 6 m", speakers: [
            S(name: "FL", band: .fullRange, channel: .left, azimuth: -30),
            S(name: "C", band: .fullRange, channel: .mix, azimuth: 0, gainDB: -3),
            S(name: "FR", band: .fullRange, channel: .right, azimuth: 30),
            S(name: "SL", band: .fullRange, channel: .left, azimuth: -110, elevation: 10, gainDB: -3),
            S(name: "SR", band: .fullRange, channel: .right, azimuth: 110, elevation: 10, gainDB: -3),
            S(name: "LFE", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -20, distanceMeters: 1.6),
        ], room: room(5, 6, 2.7), props: miniCinemaProps),
        SpatialScenePreset(name: "CINE", detail: "Sala grande 7.1 · 14 × 20 m", speakers: [
            S(name: "FL", band: .fullRange, channel: .left, azimuth: -22, elevation: 6, distanceMeters: 8),
            S(name: "C", band: .fullRange, channel: .mix, azimuth: 0, elevation: 8, distanceMeters: 8, gainDB: -3),
            S(name: "FR", band: .fullRange, channel: .right, azimuth: 22, elevation: 6, distanceMeters: 8),
            S(name: "SL", band: .fullRange, channel: .left, azimuth: -95, elevation: 25, distanceMeters: 6, gainDB: -4),
            S(name: "SR", band: .fullRange, channel: .right, azimuth: 95, elevation: 25, distanceMeters: 6, gainDB: -4),
            S(name: "BL", band: .fullRange, channel: .left, azimuth: -145, elevation: 25, distanceMeters: 7, gainDB: -5),
            S(name: "BR", band: .fullRange, channel: .right, azimuth: 145, elevation: 25, distanceMeters: 7, gainDB: -5),
            S(name: "LFE", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -5, distanceMeters: 8),
        ], room: room(14, 20, 7, carpet: false, reflect: 0.35, mix: -15), props: cinemaProps),
        SpatialScenePreset(name: "ENVOLVENTE 7.1", detail: "Rodeado · 6 × 7 m", speakers: [
            S(name: "FL", band: .fullRange, channel: .left, azimuth: -30),
            S(name: "C", band: .fullRange, channel: .mix, azimuth: 0, gainDB: -3),
            S(name: "FR", band: .fullRange, channel: .right, azimuth: 30),
            S(name: "SL", band: .fullRange, channel: .left, azimuth: -90, elevation: 8, gainDB: -4),
            S(name: "SR", band: .fullRange, channel: .right, azimuth: 90, elevation: 8, gainDB: -4),
            S(name: "BL", band: .fullRange, channel: .left, azimuth: -150, elevation: 12, gainDB: -6),
            S(name: "BR", band: .fullRange, channel: .right, azimuth: 150, elevation: 12, gainDB: -6),
            S(name: "LFE", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -20, distanceMeters: 1.6),
        ], room: room(6, 7, 2.8), props: couch() + tv(z: -2.9, w: 0.9)),
        SpatialScenePreset(name: "CLUB", detail: "Pista · 10 × 12 m", speakers: [
            S(name: "TOP L", band: .tweeter, channel: .left, azimuth: -40, elevation: 28, distanceMeters: 2.6),
            S(name: "TOP R", band: .tweeter, channel: .right, azimuth: 40, elevation: 28, distanceMeters: 2.6),
            S(name: "MID L", band: .midrange, channel: .left, azimuth: -40, elevation: 10, distanceMeters: 2.6),
            S(name: "MID R", band: .midrange, channel: .right, azimuth: 40, elevation: 10, distanceMeters: 2.6),
            S(name: "LOW L", band: .woofer, channel: .left, azimuth: -40, elevation: -8, distanceMeters: 2.6),
            S(name: "LOW R", band: .woofer, channel: .right, azimuth: 40, elevation: -8, distanceMeters: 2.6),
            S(name: "SUB L", band: .subwoofer, channel: .mix, azimuth: -18, elevation: -25, distanceMeters: 2.0),
            S(name: "SUB R", band: .subwoofer, channel: .mix, azimuth: 18, elevation: -25, distanceMeters: 2.0),
        ], room: room(10, 12, 4, carpet: false, furnished: false, reflect: 0.65, mix: -13), props: clubProps),
        SpatialScenePreset(name: "MINI ESCENARIO", detail: "Bar en vivo · 8 × 10 m", speakers: [
            S(name: "PA L", band: .fullRange, channel: .left, azimuth: -45, elevation: 12, distanceMeters: 3),
            S(name: "VOZ", band: .midrange, channel: .mix, azimuth: 0, elevation: 4, distanceMeters: 2.6),
            S(name: "PA R", band: .fullRange, channel: .right, azimuth: 45, elevation: 12, distanceMeters: 3),
            S(name: "SUB", band: .subwoofer, channel: .mix, azimuth: 0, elevation: -22, distanceMeters: 2.8),
            S(name: "SALA L", band: .fullRange, channel: .left, azimuth: -135, elevation: 30, distanceMeters: 3, gainDB: -9),
            S(name: "SALA R", band: .fullRange, channel: .right, azimuth: 135, elevation: 30, distanceMeters: 3, gainDB: -9),
        ], room: room(8, 10, 4.5, vaulted: true, carpet: false, furnished: false, reflect: 0.6, mix: -12), props: miniStageProps),
        SpatialScenePreset(name: "ESCENARIO", detail: "Estadio cubierto · 16 × 20 m", speakers: [
            S(name: "PA L", band: .fullRange, channel: .left, azimuth: -38, elevation: 18, distanceMeters: 9),
            S(name: "VOZ", band: .midrange, channel: .mix, azimuth: 0, elevation: 6, distanceMeters: 7),
            S(name: "PA R", band: .fullRange, channel: .right, azimuth: 38, elevation: 18, distanceMeters: 9),
            S(name: "SUB L", band: .subwoofer, channel: .mix, azimuth: -12, elevation: -6, distanceMeters: 7.5),
            S(name: "SUB R", band: .subwoofer, channel: .mix, azimuth: 12, elevation: -6, distanceMeters: 7.5),
            S(name: "DELAY L", band: .fullRange, channel: .left, azimuth: -70, elevation: 30, distanceMeters: 5, gainDB: -6),
            S(name: "DELAY R", band: .fullRange, channel: .right, azimuth: 70, elevation: 30, distanceMeters: 5, gainDB: -6),
            S(name: "PÚBLICO", band: .fullRange, channel: .mix, azimuth: 180, elevation: 20, distanceMeters: 6, gainDB: -12),
        ], room: room(16, 20, 8, vaulted: true, carpet: false, furnished: false, reflect: 0.7, mix: -11), props: stageProps),
    ]
}

/// Acústica de la sala virtual donde están los parlantes de la escena.
struct RoomAcoustics: Codable, Equatable {
    var enabled = true
    var ceilingHeight: Float = 2.7      // metros, 2.2 … 8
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
        ceilingHeight = h.isFinite ? max(2.2, min(8, h)) : 2.7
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
