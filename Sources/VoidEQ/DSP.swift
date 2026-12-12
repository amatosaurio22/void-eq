import Foundation
import simd
import CoreAudio
import os

struct BQ: Equatable {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
}

struct SpatialDSPSource: Equatable {
    var active = false
    var lowCutHz: Float = 20
    var highCutHz: Float = 20000
    var gain: Float = 1
    var azimuth: Float = 0
    var elevation: Float = 0
    var distanceMeters: Float = 1.2
    var isTreble = false
    var channel = 0            // 0 = L+R, 1 = L, 2 = R
    /// Hacia dónde apunta el parlante, en radianes respecto de apuntar al oyente (+ = a su derecha).
    var aim: Float = 0
    /// Cuánto concentra los agudos hacia adelante (0 = omni, sub; ~1.6 = tweeter).
    var beam: Float = 0
}

private struct PreparedSpatialSource {
    var active = false
    var lowCutHz: Float = 20
    var highCutHz: Float = 20000
    var lowPass: BQ = BQ()
    var highPass: BQ = BQ()
    var gain: Float = 1
    var azimuth: Float = 0
    var elevation: Float = 0
    var distanceMeters: Float = 1.2
    var isTreble = false
    var channel = 0
    /// Filtro de aire (pasabajos de un polo): 1 = sin filtro. Solo con DISTANCIA REAL.
    var airA: Float = 1
    /// Campo cercano 0…1 (parlante a menos de 1 m): agranda la diferencia entre oídos.
    var nearField: Float = 0
    /// Directividad: agudos del sonido directo (1 = en eje) y datos para los rebotes.
    var dirAlpha: Float = 1
    var aim: Float = 0
    var beam: Float = 0
}

private struct EarFeeds {
    let left: Float
    let right: Float
    let delayLeft: Float
    let delayRight: Float
    /// Ganancia de agudos de cada oído (sombra de la cabeza, Brown–Duda): 1 = sin cambio.
    var shelfLeft: Float = 1
    var shelfRight: Float = 1
}

/// Modelo de cabeza esférica (Brown y Duda, 1998) + pabellón de la oreja.
/// - Sombra: cada oído es un estante de primer orden que deja pasar los graves y multiplica
///   los agudos por α(θ), con θ el ángulo entre la fuente y ese oído:
///   α(θ) = (1 + α_min/2) + (1 − α_min/2)·cos(θ/θ_min · π), α_min = 0.1, θ_min = 150°
///   (−20 dB de agudos en la sombra; normalizado para que el frente no cambie, tope +6 dB).
/// - ITD de Woodworth: (a/c)(φ + sin φ), con φ el ángulo lateral y a = 8.75 cm.
/// - Espalda: la oreja tapa los agudos que llegan de atrás (hasta −6 dB) y el nivel baja ~1.5 dB.
private enum HeadModel {
    static let radius: Float = 0.0875
    static let alphaMin: Float = 0.1
    static let thetaMin: Float = 150 * .pi / 180

    @inline(__always) static func rawAlpha(_ theta: Float) -> Float {
        (1 + alphaMin / 2) + (1 - alphaMin / 2) * cosf(theta / thetaMin * .pi)
    }
    /// Normalizado para que una fuente de frente (θ = 90° en cada oído) quede igual que sin modelo;
    /// el oído del lado de la fuente gana como mucho +6 dB de agudos.
    static let frontAlpha = rawAlpha(.pi / 2)
    @inline(__always) static func alpha(_ theta: Float) -> Float { min(2, rawAlpha(theta) / frontAlpha) }

    /// Cuánto del modelo físico se aplica al 100 %: los cambios de tono por ángulo se suavizan
    /// (en dB, 70 % del modelo) y arriba de 100 % se exageran (200 % = 1.4× el modelo).
    static let softness: Float = 0.7

    /// Ganancias, demoras y estantes de cada oído para una dirección local de la cabeza.
    /// `strength` escala la sombra y la espalda en dB (exponente) y la ITD linealmente.
    @inline(__always) static func feeds(azimuth: Float, elevation: Float, heightCue: Float,
                                        maxITD: Float, strength: Float = 1) -> EarFeeds {
        let x = sinf(azimuth) * cosf(elevation)           // + = derecha
        let z = -cosf(azimuth) * cosf(elevation)          // + = atrás
        let cx = max(-1, min(1, x))
        let back = max(0, z)
        let pinna = 1 - 0.5 * back
        let k = softness * max(0, strength)
        let level = 0.7071 * powf(1 - 0.16 * back, k) * heightCue
        let lateral = asinf(cx)
        let itd = (lateral + sinf(lateral)) / (.pi / 2 + 1) * maxITD * max(0, strength)
        @inline(__always) func scaled(_ a: Float) -> Float { max(0.03, min(4, powf(a, k))) }
        return EarFeeds(left: level, right: level,
                        delayLeft: max(0, itd), delayRight: max(0, -itd),
                        shelfLeft: scaled(alpha(acosf(-cx)) * pinna),
                        shelfRight: scaled(alpha(acosf(cx)) * pinna))
    }

    /// Para las reflexiones (sin filtro propio): energía media del estante, entre graves y agudos.
    @inline(__always) static func broadband(_ a: Float) -> Float { sqrtf((1 + a * a) * 0.5) }
}

private struct VirtualSpeakerMix {
    let left: EarFeeds
    let right: EarFeeds
}

struct DSPParams: Equatable {
    var gains: [Float] = Array(repeating: 0, count: DSP.bands)
    var eqOn = true
    var spatialOn = true
    var width: Float = 1        // 0 = mono, 1 = normal, 2 = extra ancho
    var crossfeed: Float = 0    // 0...1
    var strength: Float = 1     // intensidad 3D: 0 = sin efecto de cabeza, 1 = suave, 2 = exagerado
    var leftAzimuth: Float = -.pi / 6
    var rightAzimuth: Float = .pi / 6
    var leftElevation: Float = 0
    var rightElevation: Float = 0
    var sceneEnabled = false
    var sources: [SpatialDSPSource] = []
    var room = RoomDSPParams()
    // Opciones avanzadas (apagadas por defecto)
    var distanceCues = false    // aire + campo cercano + más volumen de cerca
    var binauralTail = false    // cola con coherencia entre oídos de una cabeza real
    var headPredict = false     // predicción del giro: suavizado más corto
    var hrtf = false            // HRTF medidas (SADIE II) en vez del modelo de esfera
    var headphoneEQ = false     // corrección AutoEq del Sony WH-1000XM5
    var directivity = false     // los parlantes concentran los agudos hacia donde apuntan
}

/// Sala virtual: reflexiones tempranas por fuentes imagen (6 superficies) + cola difusa corta.
struct RoomDSPParams: Equatable {
    var enabled = false
    var halfWidth: Float = 2.5
    var halfLength: Float = 3
    var floorY: Float = -1.1
    var ceilingY: Float = 1.6
    var vaulted = false
    var carpet = true
    var furnished = true
    var mixDB: Float = -14
    var reflectivity: Float = 0.5   // 0 = muerta, 0.5 = normal, 1 = muy viva
}

private struct RoomTap {
    var active = false
    var delay: Float = 0        // muestras respecto del sonido directo
    var gain: Float = 0
    var lpA: Float = 0          // coeficiente del pasabajos de absorción (1 polo)
    var azimuth: Float = 0      // dirección de llegada, fija en el mundo
    var elevation: Float = 0
}

/// Procesamiento en tiempo real: EQ de 10 bandas + crossfeed + ancho + rotación por head tracking.
/// El hilo de audio nunca bloquea: toma parámetros nuevos con trylock.
final class DSP {
    static let bands = 10
    static let freqs: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let labels = ["31", "62", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    static let q: Double = 1.41
    static let maxSpatialSources = 8
    static let maxDistance: Float = 10

    // MARK: Diseño de filtros (RBJ cookbook)

    static func coeffs(band: Int, gain: Double, sr: Double) -> BQ {
        if abs(gain) < 0.01 { return BQ() }
        let f = min(freqs[band], sr * 0.45)
        let A = pow(10, gain / 40)
        let w0 = 2 * Double.pi * f / sr
        let cw = cos(w0), sw = sin(w0)
        var b0, b1, b2, a0, a1, a2: Double
        if band == 0 || band == bands - 1 {
            let alpha = sw / 2 * sqrt(2.0)
            let sA = 2 * sqrt(A) * alpha
            if band == 0 { // low shelf
                b0 = A * ((A + 1) - (A - 1) * cw + sA)
                b1 = 2 * A * ((A - 1) - (A + 1) * cw)
                b2 = A * ((A + 1) - (A - 1) * cw - sA)
                a0 = (A + 1) + (A - 1) * cw + sA
                a1 = -2 * ((A - 1) + (A + 1) * cw)
                a2 = (A + 1) + (A - 1) * cw - sA
            } else { // high shelf
                b0 = A * ((A + 1) + (A - 1) * cw + sA)
                b1 = -2 * A * ((A - 1) + (A + 1) * cw)
                b2 = A * ((A + 1) + (A - 1) * cw - sA)
                a0 = (A + 1) - (A - 1) * cw + sA
                a1 = 2 * ((A - 1) - (A + 1) * cw)
                a2 = (A + 1) - (A - 1) * cw - sA
            }
        } else { // peaking
            let alpha = sw / (2 * q)
            b0 = 1 + alpha * A
            b1 = -2 * cw
            b2 = 1 - alpha * A
            a0 = 1 + alpha / A
            a1 = -2 * cw
            a2 = 1 - alpha / A
        }
        return BQ(b0: Float(b0 / a0), b1: Float(b1 / a0), b2: Float(b2 / a0),
                  a1: Float(a1 / a0), a2: Float(a2 / a0))
    }

    private static func crossoverCoeffs(frequency: Float, sampleRate: Double, highPass: Bool) -> BQ {
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48000
        let f = max(20, min(Double(frequency), rate * 0.45))
        let w0 = 2 * Double.pi * f / rate
        let c = cos(w0), s = sin(w0), alpha = s / (2 * sqrt(0.5))
        let invA0 = 1 / (1 + alpha)
        if highPass {
            return BQ(b0: Float((1 + c) * 0.5 * invA0), b1: Float(-(1 + c) * invA0),
                      b2: Float((1 + c) * 0.5 * invA0), a1: Float(-2 * c * invA0),
                      a2: Float((1 - alpha) * invA0))
        }
        return BQ(b0: Float((1 - c) * 0.5 * invA0), b1: Float((1 - c) * invA0),
                  b2: Float((1 - c) * 0.5 * invA0), a1: Float(-2 * c * invA0),
                  a2: Float((1 - alpha) * invA0))
    }

    /// Respuesta total del EQ en dB a la frecuencia f (para dibujar la curva).
    static func responseDB(gains: [Float], f: Double, sr: Double = 48000) -> Double {
        var total = 0.0
        for b in 0..<bands {
            let gain = gains.indices.contains(b) ? Double(gains[b]) : 0
            total += filterResponseDB(coeffs(band: b, gain: gain, sr: sr), f: f, sr: sr)
        }
        return total
    }

    private static func filterResponseDB(_ k: BQ, f: Double, sr: Double) -> Double {
        let w = 2 * Double.pi * min(f, sr * 0.499) / sr
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr = Double(k.b0) + Double(k.b1) * c1 + Double(k.b2) * c2
        let ni = -(Double(k.b1) * s1 + Double(k.b2) * s2)
        let dr = 1 + Double(k.a1) * c1 + Double(k.a2) * c2
        let di = -(Double(k.a1) * s1 + Double(k.a2) * s2)
        let mag2 = (nr * nr + ni * ni) / max(1e-12, dr * dr + di * di)
        return 10 * log10(max(mag2, 1e-12))
    }

    static func preamp(for gains: [Float], sr: Double = 48000) -> Float {
        let rate = sr.isFinite && sr > 0 ? sr : 48000
        let upperFrequency = max(20, min(20000, rate * 0.49))
        let filters = (0..<bands).map { band in
            coeffs(band: band, gain: gains.indices.contains(band) ? Double(gains[band]) : 0, sr: rate)
        }
        var peak = 0.0
        for step in 0...128 {
            let t = Double(step) / 128
            let frequency = 20 * pow(upperFrequency / 20, t)
            let response = filters.reduce(0.0) { $0 + filterResponseDB($1, f: frequency, sr: rate) }
            peak = max(peak, response)
        }
        return -Float(max(0, peak))
    }

    // MARK: Estado compartido

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let pend: UnsafeMutablePointer<BQ>
    private let cur: UnsafeMutablePointer<BQ>
    private let z: UnsafeMutablePointer<Float>
    private let spatialPend: UnsafeMutablePointer<PreparedSpatialSource>
    private let spatialCur: UnsafeMutablePointer<PreparedSpatialSource>
    private let spatialState: UnsafeMutablePointer<Float>
    /// Estado de los estantes de sombra: por fuente (x1, y1) × 2 oídos; los 8 últimos, parlantes estéreo.
    private let shelfState: UnsafeMutablePointer<Float>
    private var shelfTK: Float = 1, shelfInv: Float = 0.5, shelfA1: Float = 0
    private let spatialMix0: UnsafeMutablePointer<EarFeeds>
    private let spatialMix1: UnsafeMutablePointer<EarFeeds>
    private let spatialDelayLeft: UnsafeMutablePointer<Float>
    private let spatialDelayRight: UnsafeMutablePointer<Float>
    private var spatialDelayWrite = Array(repeating: 0, count: DSP.maxSpatialSources)
    // Posición y nivel suavizados de cada fuente (hilo de audio): al mover un parlante
    // el sonido se desliza en ~50 ms en vez de saltar (eso hacía los chasquidos).
    private let srcAz: UnsafeMutablePointer<Float>, srcEl: UnsafeMutablePointer<Float>
    private let srcG0: UnsafeMutablePointer<Float>, srcG1: UnsafeMutablePointer<Float>
    private let srcReady: UnsafeMutablePointer<Bool>
    private let spatialDelaySize = 128

    // Sala
    static let roomTapsPerSource = 8           // piso, techo, 4 paredes + 2 micro-rebotes de techo bombé
    private static let roomRingSize = 8192
    private static let fdnSize = 8192
    private let roomTapPend: UnsafeMutablePointer<RoomTap>
    private let roomTapCur: UnsafeMutablePointer<RoomTap>
    private let roomMix0: UnsafeMutablePointer<EarFeeds>
    private let roomMix1: UnsafeMutablePointer<EarFeeds>
    private let roomLP: UnsafeMutablePointer<Float>
    private let roomRing: UnsafeMutablePointer<Float>
    private let roomScratch: UnsafeMutablePointer<Float>
    // Demora, nivel y dirección suavizados de cada reflexión.
    private let tapD0: UnsafeMutablePointer<Float>, tapD1: UnsafeMutablePointer<Float>
    private let tapG0: UnsafeMutablePointer<Float>, tapG1: UnsafeMutablePointer<Float>
    private let tapAz: UnsafeMutablePointer<Float>, tapEl: UnsafeMutablePointer<Float>
    private let tapReady: UnsafeMutablePointer<Bool>
    private var roomWrite = 0
    private let fdnLines: UnsafeMutablePointer<Float>
    private var fdnWrite = 0
    private var fdnDelay = (0, 0, 0, 0), pFdnDelay = (1, 1, 1, 1)
    private var fdnG = SIMD4<Float>(repeating: 0), pFdnG = SIMD4<Float>(repeating: 0)
    private var fdnZ = SIMD4<Float>(repeating: 0)
    // Demoras y realimentación actuales de la cola, que se deslizan hacia fdnDelay/fdnG:
    // la sala crece con los parlantes, así que moverlos cambia el largo de las líneas.
    private var fdnDCur = SIMD4<Float>(repeating: 1), fdnGCur = SIMD4<Float>(repeating: 0)
    private var fdnFresh = true
    private var fdnA: Float = 0.5, pFdnA: Float = 0.5
    private var tailGain: Float = 0, pTailGain: Float = 0
    private var roomOn = false, pRoomOn = false
    private var pPre: Float = 1, pWidth: Float = 1, pCross: Float = 0, pStrength: Float = 1
    private var pHead: Float = 0, pHeadPitch: Float = 0, pHeadRoll: Float = 0
    private var pLeftAzimuth: Float = -.pi / 6, pRightAzimuth: Float = .pi / 6
    private var pLeftElevation: Float = 0, pRightElevation: Float = 0
    private var pSceneEnabled = false
    private var pBinTail = false, pHeadSmooth: Float = 0.09
    private var pHRTF = false, pHP = false, pHPPre: Float = 1, pHPCount = 0
    private let hpPend: UnsafeMutablePointer<BQ>
    private var pEQ = true, pSpatial = true, dirty = true, pReset = false, pSpatialReset = false

    // solo hilo de audio
    private var pre: Float = 1, width: Float = 1, cross: Float = 0, strength: Float = 1
    private var eqOn = true, spatialOn = true
    private var headTarget: Float = 0, headCur: Float = 0
    private var pitchTarget: Float = 0, pitchCur: Float = 0
    private var rollTarget: Float = 0, rollCur: Float = 0
    private var leftAzimuth: Float = -.pi / 6, rightAzimuth: Float = .pi / 6
    private var leftElevation: Float = 0, rightElevation: Float = 0
    private var sceneEnabled = false
    private var binTail = false, headSmooth: Float = 0.09
    // HRTF medidas: 8 fuentes + 2 parlantes estéreo. Historia duplicada de 256 (ventana contigua)
    // y filtro actual/anterior por voz (se funden a lo largo del bloque cuando cambia la dirección).
    private let hrtfSet = HRTFSet.shared
    private static let hrVoices = DSP.maxSpatialSources + 2
    private var hrtfOn = false
    private let hrHist: UnsafeMutablePointer<Float>, hrCur: UnsafeMutablePointer<Float>, hrPrev: UnsafeMutablePointer<Float>
    private let hrAz: UnsafeMutablePointer<Float>, hrEl: UnsafeMutablePointer<Float>, hrS: UnsafeMutablePointer<Float>
    private let hrFade: UnsafeMutablePointer<Bool>, hrReady: UnsafeMutablePointer<Bool>
    private var hrW = Array(repeating: 0, count: DSP.maxSpatialSources + 2)
    // Corrección de auriculares
    private var hpOn = false, hpPre: Float = 1, hpCount = 0
    private let hpCur: UnsafeMutablePointer<BQ>, hpState: UnsafeMutablePointer<Float>
    // Cola binaural: pasabajos de medio y lado + 4 allpass de Schroeder (2 por canal).
    private var tailMLP: Float = 0, tailSLP: Float = 0, tailLowA: Float = 0.06
    private let apBuf: UnsafeMutablePointer<Float>
    private var apIdx = (0, 0, 0, 0), apLen = (211, 467, 293, 571)
    private let airState: UnsafeMutablePointer<Float>
    // Campo cercano y filtro de aire suavizados (si saltan entre bloques, al mover hacen clic).
    private let srcNF: UnsafeMutablePointer<Float>, srcAir: UnsafeMutablePointer<Float>
    private let srcDir: UnsafeMutablePointer<Float>
    // Carga del DSP: tiempo de proceso / duración del bloque, promediado.
    private var loadEMA: Float = 0
    // Limitador de salida: ataque instantáneo, liberación ~150 ms, techo −1 dBFS (L y R enlazados).
    private var limEnv: Float = 0, limRelease: Float = 0.9999
    private let tickToNs: Double
    private var lpL: Float = 0, lpR: Float = 0
    private let ringSize = 1024
    private var mask: Int { ringSize - 1 }
    private let cfL: UnsafeMutablePointer<Float>, cfR: UnsafeMutablePointer<Float>
    private let rgL: UnsafeMutablePointer<Float>, rgR: UnsafeMutablePointer<Float>
    private var w = 0

    private(set) var sampleRate: Double = 48000
    private var params = DSPParams()
    private var preampDB: Float = 0
    private var preampSampleRate: Double = 48000
    private var meterIn: Float = 0
    private var meterOut: Float = 0

    /// Buffers de entrada del dispositivo de salida que hay que saltear (los del tap vienen después).
    var skipInputBuffers = 0

    // Los buffers son punteros crudos (sin ARC en el hilo de audio): se liberan acá.
    // Importa para las instancias que se crean para medir el costo de cada opción.
    deinit {
        airState.deallocate()
        srcNF.deallocate()
        srcDir.deallocate()
        hrHist.deallocate(); hrCur.deallocate(); hrPrev.deallocate()
        hrAz.deallocate(); hrEl.deallocate(); hrS.deallocate(); hrFade.deallocate(); hrReady.deallocate()
        hpPend.deallocate(); hpCur.deallocate(); hpState.deallocate()
        srcAir.deallocate()
        apBuf.deallocate()
        cfL.deallocate()
        cfR.deallocate()
        cur.deallocate()
        fdnLines.deallocate()
        lock.deallocate()
        pend.deallocate()
        rgL.deallocate()
        rgR.deallocate()
        roomLP.deallocate()
        roomMix0.deallocate()
        roomMix1.deallocate()
        roomRing.deallocate()
        roomScratch.deallocate()
        roomTapCur.deallocate()
        roomTapPend.deallocate()
        shelfState.deallocate()
        spatialCur.deallocate()
        spatialDelayLeft.deallocate()
        spatialDelayRight.deallocate()
        spatialMix0.deallocate()
        spatialMix1.deallocate()
        spatialPend.deallocate()
        spatialState.deallocate()
        srcAz.deallocate()
        srcEl.deallocate()
        srcG0.deallocate()
        srcG1.deallocate()
        srcReady.deallocate()
        tapAz.deallocate()
        tapD0.deallocate()
        tapD1.deallocate()
        tapEl.deallocate()
        tapG0.deallocate()
        tapG1.deallocate()
        tapReady.deallocate()
        z.deallocate()
    }

    /// Fracción de un núcleo que usa el DSP (0.02 = 2 %).
    func cpuLoad() -> Float {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return loadEMA
    }

    func outputLevel() -> Float {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return meterOut
    }

    init() {
        lock = .allocate(capacity: 1); lock.initialize(to: os_unfair_lock())
        pend = .allocate(capacity: DSP.bands); pend.initialize(repeating: BQ(), count: DSP.bands)
        cur = .allocate(capacity: DSP.bands); cur.initialize(repeating: BQ(), count: DSP.bands)
        z = .allocate(capacity: DSP.bands * 4); z.initialize(repeating: 0, count: DSP.bands * 4)
        spatialPend = .allocate(capacity: DSP.maxSpatialSources)
        spatialPend.initialize(repeating: PreparedSpatialSource(), count: DSP.maxSpatialSources)
        spatialCur = .allocate(capacity: DSP.maxSpatialSources)
        spatialCur.initialize(repeating: PreparedSpatialSource(), count: DSP.maxSpatialSources)
        spatialState = .allocate(capacity: DSP.maxSpatialSources * 8)
        spatialState.initialize(repeating: 0, count: DSP.maxSpatialSources * 8)
        shelfState = .allocate(capacity: DSP.maxSpatialSources * 4 + 8)
        shelfState.initialize(repeating: 0, count: DSP.maxSpatialSources * 4 + 8)
        spatialMix0 = .allocate(capacity: DSP.maxSpatialSources)
        spatialMix0.initialize(repeating: EarFeeds(left: 0.707, right: 0.707, delayLeft: 0, delayRight: 0), count: DSP.maxSpatialSources)
        spatialMix1 = .allocate(capacity: DSP.maxSpatialSources)
        spatialMix1.initialize(repeating: EarFeeds(left: 0.707, right: 0.707, delayLeft: 0, delayRight: 0), count: DSP.maxSpatialSources)
        spatialDelayLeft = .allocate(capacity: DSP.maxSpatialSources * spatialDelaySize)
        spatialDelayLeft.initialize(repeating: 0, count: DSP.maxSpatialSources * spatialDelaySize)
        spatialDelayRight = .allocate(capacity: DSP.maxSpatialSources * spatialDelaySize)
        spatialDelayRight.initialize(repeating: 0, count: DSP.maxSpatialSources * spatialDelaySize)
        let ns = DSP.maxSpatialSources
        apBuf = .allocate(capacity: 4 * 1024); apBuf.initialize(repeating: 0, count: 4 * 1024)
        airState = .allocate(capacity: ns); airState.initialize(repeating: 0, count: ns)
        srcNF = .allocate(capacity: ns); srcNF.initialize(repeating: 0, count: ns)
        srcDir = .allocate(capacity: ns); srcDir.initialize(repeating: 1, count: ns)
        let hv = DSP.hrVoices
        hrHist = .allocate(capacity: hv * 512); hrHist.initialize(repeating: 0, count: hv * 512)
        hrCur = .allocate(capacity: hv * 512); hrCur.initialize(repeating: 0, count: hv * 512)
        hrPrev = .allocate(capacity: hv * 512); hrPrev.initialize(repeating: 0, count: hv * 512)
        hrAz = .allocate(capacity: hv); hrAz.initialize(repeating: 0, count: hv)
        hrEl = .allocate(capacity: hv); hrEl.initialize(repeating: 0, count: hv)
        hrS = .allocate(capacity: hv); hrS.initialize(repeating: 0, count: hv)
        hrFade = .allocate(capacity: hv); hrFade.initialize(repeating: false, count: hv)
        hrReady = .allocate(capacity: hv); hrReady.initialize(repeating: false, count: hv)
        hpPend = .allocate(capacity: 16); hpPend.initialize(repeating: BQ(), count: 16)
        hpCur = .allocate(capacity: 16); hpCur.initialize(repeating: BQ(), count: 16)
        hpState = .allocate(capacity: 16 * 4); hpState.initialize(repeating: 0, count: 16 * 4)
        srcAir = .allocate(capacity: ns); srcAir.initialize(repeating: 1, count: ns)
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        tickToNs = Double(tb.numer) / Double(max(1, tb.denom))
        srcAz = .allocate(capacity: ns); srcAz.initialize(repeating: 0, count: ns)
        srcEl = .allocate(capacity: ns); srcEl.initialize(repeating: 0, count: ns)
        srcG0 = .allocate(capacity: ns); srcG0.initialize(repeating: 0, count: ns)
        srcG1 = .allocate(capacity: ns); srcG1.initialize(repeating: 0, count: ns)
        srcReady = .allocate(capacity: ns); srcReady.initialize(repeating: false, count: ns)
        let taps = DSP.maxSpatialSources * DSP.roomTapsPerSource
        tapD0 = .allocate(capacity: taps); tapD0.initialize(repeating: 0, count: taps)
        tapD1 = .allocate(capacity: taps); tapD1.initialize(repeating: 0, count: taps)
        tapG0 = .allocate(capacity: taps); tapG0.initialize(repeating: 0, count: taps)
        tapG1 = .allocate(capacity: taps); tapG1.initialize(repeating: 0, count: taps)
        tapAz = .allocate(capacity: taps); tapAz.initialize(repeating: 0, count: taps)
        tapEl = .allocate(capacity: taps); tapEl.initialize(repeating: 0, count: taps)
        tapReady = .allocate(capacity: taps); tapReady.initialize(repeating: false, count: taps)
        roomTapPend = .allocate(capacity: taps); roomTapPend.initialize(repeating: RoomTap(), count: taps)
        roomTapCur = .allocate(capacity: taps); roomTapCur.initialize(repeating: RoomTap(), count: taps)
        let quiet = EarFeeds(left: 0, right: 0, delayLeft: 0, delayRight: 0)
        roomMix0 = .allocate(capacity: taps); roomMix0.initialize(repeating: quiet, count: taps)
        roomMix1 = .allocate(capacity: taps); roomMix1.initialize(repeating: quiet, count: taps)
        roomLP = .allocate(capacity: taps * 2); roomLP.initialize(repeating: 0, count: taps * 2)
        roomRing = .allocate(capacity: DSP.maxSpatialSources * DSP.roomRingSize)
        roomRing.initialize(repeating: 0, count: DSP.maxSpatialSources * DSP.roomRingSize)
        roomScratch = .allocate(capacity: DSP.maxSpatialSources)
        roomScratch.initialize(repeating: 0, count: DSP.maxSpatialSources)
        fdnLines = .allocate(capacity: 4 * DSP.fdnSize); fdnLines.initialize(repeating: 0, count: 4 * DSP.fdnSize)
        cfL = .allocate(capacity: ringSize); cfL.initialize(repeating: 0, count: ringSize)
        cfR = .allocate(capacity: ringSize); cfR.initialize(repeating: 0, count: ringSize)
        rgL = .allocate(capacity: ringSize); rgL.initialize(repeating: 0, count: ringSize)
        rgR = .allocate(capacity: ringSize); rgR.initialize(repeating: 0, count: ringSize)
    }

    func setSampleRate(_ sr: Double) {
        sampleRate = sr > 0 ? sr : 48000
        apply(params, reset: true)
    }

    func apply(_ p: DSPParams, reset: Bool = false) {
        // Sólo se limpian filtros y demoras si cambia la estructura de la escena; mover un
        // parlante o cambiar su nivel no corta el audio.
        func layout(_ ss: [SpatialDSPSource]) -> [Int] { ss.map { ($0.active ? 1 : 0) + $0.channel * 2 } }
        let resetSpatial = p.sceneEnabled != params.sceneEnabled || layout(p.sources) != layout(params.sources)
        if p.gains != params.gains || p.eqOn != params.eqOn || preampSampleRate != sampleRate {
            preampDB = p.eqOn ? DSP.preamp(for: p.gains, sr: sampleRate) : 0
            preampSampleRate = sampleRate
        }
        params = p
        var tmp = [BQ]()
        for b in 0..<DSP.bands {
            let gain = p.gains.indices.contains(b) ? Double(p.gains[b]) : 0
            tmp.append(DSP.coeffs(band: b, gain: gain, sr: sampleRate))
        }
        var sourceTmp = Array(repeating: PreparedSpatialSource(), count: DSP.maxSpatialSources)
        // Nivel por distancia (1/d) relativo al parlante más cercano (mínimo 1.2 m): alejar toda la
        // escena no la vuelve inaudible; lo que cambia es la proporción entre parlantes y con la sala.
        let refDistance = max(1.2, p.sources.prefix(DSP.maxSpatialSources)
            .filter { $0.active && $0.distanceMeters.isFinite }
            .map { max(0.5, min(DSP.maxDistance, $0.distanceMeters)) }.min() ?? 1.2)
        for i in 0..<min(p.sources.count, DSP.maxSpatialSources) {
            let source = p.sources[i]
            let d: Float = source.distanceMeters.isFinite ? max(0.5, min(DSP.maxDistance, source.distanceMeters)) : 1.2
            // Aire: más lejos, menos agudos (exagerado hasta 3 m, más suave después).
            let airFc = d <= 3 ? 24000 / d : 8000 * sqrtf(3 / d)
            let airA: Float = !p.distanceCues || airFc >= Float(sampleRate) * 0.4
                ? 1 : 1 - expf(-2 * .pi * airFc / Float(sampleRate))
            let low = max(20, min(source.lowCutHz, Float(sampleRate * 0.45)))
            let high = max(low + 1, min(source.highCutHz, Float(sampleRate * 0.45)))
            sourceTmp[i] = PreparedSpatialSource(
                active: source.active,
                lowCutHz: low,
                highCutHz: high,
                lowPass: Self.crossoverCoeffs(frequency: high, sampleRate: sampleRate, highPass: false),
                highPass: Self.crossoverCoeffs(frequency: low, sampleRate: sampleRate, highPass: true),
                gain: (source.gain.isFinite ? max(0, min(4, source.gain)) : 1)
                    * (d >= refDistance ? refDistance / d : (p.distanceCues ? min(1.6, 1.2 / d) : 1)),
                azimuth: source.azimuth.isFinite ? max(-Float.pi, min(Float.pi, source.azimuth)) : 0,
                elevation: source.elevation.isFinite ? max(-Float.pi / 3, min(Float.pi / 3, source.elevation)) : 0,
                distanceMeters: d,
                isTreble: source.isTreble,
                channel: max(0, min(2, source.channel)),
                airA: airA,
                nearField: p.distanceCues ? max(0, min(1, (1 - d) / 0.5)) : 0,
                dirAlpha: 1,
                aim: p.directivity && source.aim.isFinite ? max(-Float.pi, min(Float.pi, source.aim)) : 0,
                beam: p.directivity && source.beam.isFinite ? max(0, min(3, source.beam)) : 0
            )
            if p.directivity {
                // Ángulo fuera de eje del sonido directo: entre el eje del parlante y la recta al oyente.
                let az = max(-Float.pi, min(Float.pi, sourceTmp[i].azimuth * (p.spatialOn ? p.width : 1)))
                let toListener = DSP.speakerAxis(azimuth: az, elevation: sourceTmp[i].elevation, aim: 0)
                let axis = DSP.speakerAxis(azimuth: az, elevation: sourceTmp[i].elevation, aim: sourceTmp[i].aim)
                sourceTmp[i].dirAlpha = DSP.directivity(cosTheta: simd_dot(axis, toListener), beam: sourceTmp[i].beam)
            }
        }
        // Normaliza la energía: varias fuentes que reproducen el mismo canal y banda se suman.
        // Se pondera cada fuente por la fracción del espectro (en octavas) que cubre.
        var energyL: Float = 0, energyR: Float = 0
        let fullOctaves = log2f(20000 / 20)
        for src in sourceTmp where src.active {
            let fraction = log2f(src.highCutHz / src.lowCutHz) / fullOctaves
            let e = src.gain * src.gain * fraction
            if src.channel != 2 { energyL += src.channel == 0 ? e * 0.5 : e }
            if src.channel != 1 { energyR += src.channel == 0 ? e * 0.5 : e }
        }
        // Con música, todos los parlantes reproducen casi lo mismo (sobre todo en graves) y en cada
        // oído se suman en fase, no en energía: 6 parlantes de 5.1 daban +6…9 dB y saturaban.
        // Se limita también por la suma coherente en graves y medios: cada fuente llega a cada oído
        // con ~0.707, así que Σg·0.707 ≤ 1 deja la escena al nivel del audio sin procesar.
        var ampLow: Float = 0, ampMid: Float = 0
        for src in sourceTmp where src.active {
            if src.lowCutHz < 150 && src.highCutHz > 40 { ampLow += src.gain }
            if src.lowCutHz < 2000 && src.highCutHz > 500 { ampMid += src.gain }
        }
        let coherentNorm = 1.414 / max(1.414, max(ampLow, ampMid))
        let norm = min(1 / sqrtf(max(1, max(energyL, energyR))), coherentNorm)
        for i in 0..<sourceTmp.count { sourceTmp[i].gain *= norm }
        let room = DSP.prepareRoom(p.room, sources: sourceTmp, width: p.spatialOn ? p.width : 1,
                                   sampleRate: sampleRate)
        os_unfair_lock_lock(lock)
        for b in 0..<DSP.bands { pend[b] = tmp[b] }
        for i in 0..<DSP.maxSpatialSources { spatialPend[i] = sourceTmp[i] }
        pPre = powf(10, preampDB / 20)
        pEQ = p.eqOn
        pSpatial = p.spatialOn
        pWidth = p.spatialOn ? p.width : 1
        pStrength = p.strength.isFinite ? max(0, min(2, p.strength)) : 1
        pCross = p.spatialOn ? p.crossfeed : 0
        pLeftAzimuth = p.leftAzimuth.isFinite ? max(-Float.pi, min(Float.pi, p.leftAzimuth)) : -.pi / 6
        pRightAzimuth = p.rightAzimuth.isFinite ? max(-Float.pi, min(Float.pi, p.rightAzimuth)) : .pi / 6
        pLeftElevation = p.leftElevation.isFinite ? max(-Float.pi / 3, min(Float.pi / 3, p.leftElevation)) : 0
        pRightElevation = p.rightElevation.isFinite ? max(-Float.pi / 3, min(Float.pi / 3, p.rightElevation)) : 0
        pSceneEnabled = p.sceneEnabled
        pBinTail = p.binauralTail
        pHRTF = p.hrtf && hrtfSet != nil
        pHP = false; pHPCount = 0; pHPPre = 1
        if p.headphoneEQ, let eq = HeadphoneEQ.sony {
            pHP = true
            pHPPre = powf(10, Float(eq.preampDB) / 20)
            pHPCount = min(16, eq.filters.count)
            for i in 0..<pHPCount { hpPend[i] = HeadphoneEQ.coeffs(eq.filters[i], sr: sampleRate) }
        }
        pHeadSmooth = p.headPredict ? 0.045 : 0.09
        for i in 0..<room.taps.count { roomTapPend[i] = room.taps[i] }
        pRoomOn = p.sceneEnabled && p.room.enabled
        pFdnDelay = room.fdnDelay; pFdnG = room.fdnG; pFdnA = room.fdnA; pTailGain = room.tailGain
        if reset { pReset = true }
        if resetSpatial { pSpatialReset = true }
        dirty = true
        os_unfair_lock_unlock(lock)
    }

    /// Eje del parlante (vector unitario): apunta al oyente y gira `aim` en planta.
    static func speakerAxis(azimuth az: Float, elevation el: Float, aim: Float) -> SIMD3<Float> {
        SIMD3(-sinf(az + aim) * cosf(el), -sinf(el), cosf(az + aim) * cosf(el))
    }

    /// Ganancia de agudos fuera de eje: patrón ((1 + cos θ)/2)^beam (cardioide para agudos),
    /// como un pistón que se vuelve más directivo cuanto más chico es el largo de onda.
    static func directivity(cosTheta: Float, beam: Float) -> Float {
        guard beam > 0 else { return 1 }
        return max(0.06, powf(max(0, (1 + max(-1, min(1, cosTheta))) / 2), beam))
    }

    /// Calcula las reflexiones tempranas de cada fuente con el método de fuentes imagen.
    /// Se ejecuta fuera del hilo de audio, sólo cuando cambia la escena o la sala.
    private static func prepareRoom(_ room: RoomDSPParams, sources: [PreparedSpatialSource], width: Float,
                                    sampleRate: Double)
        -> (taps: [RoomTap], fdnDelay: (Int, Int, Int, Int), fdnG: SIMD4<Float>, fdnA: Float, tailGain: Float) {
        let sr = Float(sampleRate > 0 ? sampleRate : 48000)
        var taps = Array(repeating: RoomTap(), count: maxSpatialSources * roomTapsPerSource)
        // mixDB es el nivel total aproximado de las reflexiones respecto del directo: las superficies
        // ya absorben entre 3 y 8 dB, así que se compensa para que -14 dB suene a -14 dB.
        let mix = powf(10, room.mixDB / 20) * 2.6
        let c: Float = 343
        let W = max(1, room.halfWidth), L = max(1, room.halfLength)
        let floorY = min(-0.3, room.floorY), ceilY = max(0.4, room.ceilingY)
        func lpA(_ fc: Float) -> Float { expf(-2 * .pi * min(fc, sr * 0.45) / sr) }
        let maxDelay = Float(roomRingSize - 8)

        for (i, src) in sources.enumerated() where src.active && i < maxSpatialSources {
            let az = max(-Float.pi, min(Float.pi, src.azimuth * width))
            let el = src.elevation, d = src.distanceMeters
            var sx = d * sinf(az) * cosf(el), sy = d * sinf(el), sz = -d * cosf(az) * cosf(el)
            sx = max(-W + 0.05, min(W - 0.05, sx))
            sz = max(-L + 0.05, min(L - 0.05, sz))
            sy = max(floorY + 0.05, min(ceilY - 0.05, sy))
            let direct = max(0.3, sqrtf(sx * sx + sy * sy + sz * sz))
            // Lejos, los rebotes llegan casi con el mismo nivel que el directo (más sala, como en la
            // realidad), pero el directo se normaliza al parlante más cercano: sin esto la escena
            // subía ~4 dB al alejarla. Se compensa a medias para conservar la sensación de distancia.
            let farComp = sqrtf(min(1, 2.5 / direct))

            // (imagen, ganancia de la superficie, corte de absorción, demora extra en s, desvío de azimut)
            let ceilingPlane = room.vaulted ? ceilY + 0.6 : ceilY
            // REBOTE: escala cuánto devuelve cada superficie (0.3× … 1.7×) y qué tan brillante es.
            let refl = max(0, min(1, room.reflectivity))
            let rg: Float = 0.3 + 1.4 * refl, rf: Float = 0.6 + 0.8 * refl
            let wallGain: Float = 0.62, wallFc: Float = 9000
            let sideGain = room.furnished ? wallGain * 0.63 : wallGain       // −4 dB con muebles
            let sideFc: Float = room.furnished ? 3500 : wallFc
            let ceilGain: Float = room.vaulted ? 0.5 : 0.6, ceilFc: Float = room.vaulted ? 6000 : 8000
            let axis = speakerAxis(azimuth: az, elevation: el, aim: src.aim)
            // Espejo del eje en cada superficie (mismo orden que las imágenes).
            let mirror: [SIMD3<Float>] = [SIMD3(1, -1, 1), SIMD3(1, -1, 1), SIMD3(-1, 1, 1), SIMD3(-1, 1, 1),
                                          SIMD3(1, 1, -1), SIMD3(1, 1, -1), SIMD3(1, -1, 1), SIMD3(1, -1, 1)]
            var images: [(x: Float, y: Float, z: Float, g: Float, fc: Float, extra: Float, dAz: Float)] = [
                (sx, 2 * floorY - sy, sz, room.carpet ? 0.42 : 0.7, room.carpet ? 1400 : 11000, 0, 0),  // piso
                (sx, 2 * ceilingPlane - sy, sz, ceilGain, ceilFc, 0, 0),                                 // techo
                (-2 * W - sx, sy, sz, sideGain, sideFc, 0, 0),                                           // pared izq
                (2 * W - sx, sy, sz, sideGain, sideFc, 0, 0),                                            // pared der
                (sx, sy, -2 * L - sz, room.furnished ? wallGain * 0.89 : wallGain, room.furnished ? 6000 : wallFc, 0, 0), // frente
                (sx, sy, 2 * L - sz, sideGain, sideFc, 0, 0),                                            // atrás
            ]
            if room.vaulted {
                // Techo bombé: el rebote se reparte en micro-rebotes escalonados y abiertos en L/R,
                // en vez de un foco único (que en la realidad colorea mucho).
                images.append((sx, 2 * ceilingPlane - sy, sz, ceilGain * 0.6, 5000, 0.0023, 0.44))
                images.append((sx, 2 * ceilingPlane - sy, sz, ceilGain * 0.4, 4000, 0.0047, -0.44))
            }
            for (k, im) in images.enumerated() where k < roomTapsPerSource {
                let dist = sqrtf(im.x * im.x + im.y * im.y + im.z * im.z)
                let delay = min(maxDelay, max(1, ((dist - direct) / c + im.extra) * sr))
                let surfaceGain = min(0.95, im.g * rg)
                // Directividad: el rebote sale del parlante en otra dirección que el directo
                // (en el espacio imagen: eje espejado contra la recta imagen → oyente).
                var dirGain: Float = 1, fc = min(sr * 0.45, im.fc * rf)
                if src.beam > 0 {
                    let toListener = -SIMD3(im.x, im.y, im.z) / max(0.001, dist)
                    let a = directivity(cosTheta: simd_dot(axis * mirror[k], toListener), beam: src.beam)
                    dirGain = HeadModel.broadband(a)
                    fc = min(fc, 1500 + 18000 * a)
                }
                taps[i * roomTapsPerSource + k] = RoomTap(
                    active: true, delay: delay,
                    gain: mix * surfaceGain * direct / max(direct, dist) * dirGain * farComp,
                    lpA: lpA(fc),
                    azimuth: atan2f(im.x, -im.z) + im.dAz,
                    elevation: asinf(max(-1, min(1, im.y / max(0.001, dist)))))
            }
        }

        // Cola difusa: FDN de 4 líneas (Householder) con RT60 según la sala.
        let area = (2 * W) * (2 * L)
        var rt60: Float = 0.42 + 0.09 * (ceilY - floorY - 2.7)
        if room.vaulted { rt60 += 0.12 }
        if room.carpet { rt60 -= 0.08 }
        if room.furnished { rt60 -= 0.14 }
        rt60 += (area / 30 - 1) * 0.1
        rt60 *= 0.4 + 1.2 * max(0, min(1, room.reflectivity))    // REBOTE: 0.4× … 1.6×
        rt60 = max(0.15, min(2.5, rt60))
        let scale = sqrtf(max(0.6, area / 30))
        let baseMs: [Float] = [29.7, 37.1, 41.1, 43.7]
        let delays = baseMs.map { min(Float(fdnSize - 8), max(64, $0 * scale * sr / 1000)) }
        let g = SIMD4<Float>(delays.map { powf(10, -3 * $0 / (rt60 * sr)) })
        let damp: Float = (room.furnished ? 3500 : 6000) * (room.carpet ? 0.8 : 1)
            * (0.6 + 0.8 * max(0, min(1, room.reflectivity)))
        return (taps, (Int(delays[0]), Int(delays[1]), Int(delays[2]), Int(delays[3])), g, lpA(damp), mix * 0.35)
    }

    /// Orientación de cabeza en radianes; cero mira al frente.
    func setHead(_ yaw: Float, pitch: Float = 0, roll: Float = 0) {
        os_unfair_lock_lock(lock)
        pHead = yaw.isFinite ? max(-Float.pi, min(Float.pi, yaw)) : 0
        pHeadPitch = pitch.isFinite ? max(-Float.pi / 2, min(Float.pi / 2, pitch)) : 0
        pHeadRoll = roll.isFinite ? max(-Float.pi, min(Float.pi, roll)) : 0
        os_unfair_lock_unlock(lock)
    }

    private func virtualSpeakerMix(yaw: Float, pitch: Float, roll: Float,
                                   leftAzimuth: Float, rightAzimuth: Float,
                                   leftElevation: Float, rightElevation: Float,
                                   width: Float, maxITD: Float) -> VirtualSpeakerMix {
        func feeds(_ azimuth: Float, _ elevation: Float) -> EarFeeds {
            let local = SpatialMath.localAngles(azimuth: azimuth, elevation: elevation,
                                                yaw: yaw, pitch: pitch, roll: roll)
            return HeadModel.feeds(azimuth: local.azimuth, elevation: local.elevation,
                                   heightCue: 1, maxITD: maxITD, strength: strength)
        }

        let left = feeds(leftAzimuth * width, leftElevation)
        let right = feeds(rightAzimuth * width, rightElevation)
        let sumLeft = max(0.001, left.left + right.left)
        let sumRight = max(0.001, left.right + right.right)
        return VirtualSpeakerMix(
            left: EarFeeds(left: left.left / sumLeft, right: left.right / sumRight,
                           delayLeft: left.delayLeft, delayRight: left.delayRight,
                           shelfLeft: left.shelfLeft, shelfRight: left.shelfRight),
            right: EarFeeds(left: right.left / sumLeft, right: right.right / sumRight,
                            delayLeft: right.delayLeft, delayRight: right.delayRight,
                            shelfLeft: right.shelfLeft, shelfRight: right.shelfRight)
        )
    }

    /// Las reflexiones no llevan filtro propio: la sombra se aplica como ganancia media.
    @inline(__always) private static func folded(_ f: EarFeeds) -> EarFeeds {
        EarFeeds(left: f.left * HeadModel.broadband(f.shelfLeft), right: f.right * HeadModel.broadband(f.shelfRight),
                 delayLeft: f.delayLeft, delayRight: f.delayRight)
    }

    private func spatialSourceMix(_ source: PreparedSpatialSource,
                                  yaw: Float, pitch: Float, roll: Float,
                                  width: Float, maxITD: Float) -> EarFeeds {
        let azimuth = max(-Float.pi, min(Float.pi, source.azimuth * width))
        let local = SpatialMath.localAngles(azimuth: azimuth, elevation: source.elevation,
                                            yaw: yaw, pitch: pitch, roll: roll)
        let heightCue: Float = source.isTreble ? 1 + 0.18 * sinf(local.elevation) : 1
        let f: EarFeeds
        if hrtfOn {
            // Con HRTF medidas el filtro ya trae nivel, demora y oreja. Arriba de 100 % se suma
            // la sombra del modelo de esfera para exagerar; acá solo quedan esos estantes.
            let extra = HeadModel.feeds(azimuth: local.azimuth, elevation: local.elevation,
                                        heightCue: 1, maxITD: 0, strength: max(0, strength - 1))
            f = EarFeeds(left: DSP.hrtfGain * heightCue, right: DSP.hrtfGain * heightCue,
                         delayLeft: 0, delayRight: 0,
                         shelfLeft: strength > 1 ? extra.shelfLeft : 1,
                         shelfRight: strength > 1 ? extra.shelfRight : 1)
        } else {
            f = HeadModel.feeds(azimuth: local.azimuth, elevation: local.elevation,
                                heightCue: heightCue, maxITD: maxITD, strength: strength)
        }
        guard source.nearField > 0 || source.dirAlpha < 0.9999 else { return f }
        let da = source.dirAlpha
        guard source.nearField > 0 else {
            return EarFeeds(left: f.left, right: f.right, delayLeft: f.delayLeft, delayRight: f.delayRight,
                            shelfLeft: f.shelfLeft * da, shelfRight: f.shelfRight * da)
        }
        // Campo cercano: con el parlante a menos de 1 m el oído de ese lado recibe bastante más
        // que el otro (la cabeza tapa más y la distancia a cada oído cambia mucho).
        let x = sinf(local.azimuth) * cosf(local.elevation)       // + = derecha
        let nf = source.nearField * abs(x) * min(1.5, strength)
        let near: Float = 1 + 0.4 * nf, far: Float = max(0.2, 1 - 0.35 * nf)
        return EarFeeds(left: f.left * (x < 0 ? near : far), right: f.right * (x > 0 ? near : far),
                        delayLeft: f.delayLeft, delayRight: f.delayRight,
                        shelfLeft: f.shelfLeft * da, shelfRight: f.shelfRight * da)
    }

    @inline(__always) private func readSpatialDelay(_ buffer: UnsafeMutablePointer<Float>,
                                                     base: Int, write: Int, delay: Float) -> Float {
        let bounded = max(0, min(Float(spatialDelaySize - 2), delay))
        let whole = Int(bounded)
        let fraction = bounded - Float(whole)
        var a = write - whole
        if a < 0 { a += spatialDelaySize }
        var b = a - 1
        if b < 0 { b += spatialDelaySize }
        let sample = buffer[base + a]
        return sample + (buffer[base + b] - sample) * fraction
    }

    /// Estante de primer orden H(s) = (1 + ατs)/(1 + τs), τ = a/(2c), por transformada bilineal.
    @inline(__always) private func shelf(_ x: Float, _ alpha: Float, _ o: Int) -> Float {
        let b0 = (1 + alpha * shelfTK) * shelfInv
        let b1 = (1 - alpha * shelfTK) * shelfInv
        let y = b0 * x + b1 * shelfState[o] - shelfA1 * shelfState[o + 1]
        shelfState[o] = x
        shelfState[o + 1] = y
        return y
    }

    @inline(__always) private func runSpatialBiquad(_ input: Float, _ c: BQ,
                                                     _ stateOffset: Int) -> Float {
        let y = c.b0 * input + spatialState[stateOffset]
        spatialState[stateOffset] = c.b1 * input - c.a1 * y + spatialState[stateOffset + 1]
        spatialState[stateOffset + 1] = c.b2 * input - c.a2 * y
        return y
    }

    /// Reflexiones tempranas + cola difusa de una muestra (hilo de audio, sin reservar memoria).
    @inline(__always) private func processRoom(_ t: Float) -> (Float, Float) {
        let ringSize = DSP.roomRingSize, ringMask = ringSize - 1
        let w = roomWrite
        var tailIn: Float = 0
        for si in 0..<DSP.maxSpatialSources {
            let x = roomScratch[si]
            roomRing[si * ringSize + w] = x
            tailIn += x
        }
        @inline(__always) func read(_ base: Int, _ delay: Float) -> Float {
            let d = Int(delay)
            let frac = delay - Float(d)
            let a = roomRing[base + ((w - d) & ringMask)]
            let b = roomRing[base + ((w - d - 1) & ringMask)]
            return a + (b - a) * frac
        }
        var outL: Float = 0, outR: Float = 0
        for tap in 0..<(DSP.maxSpatialSources * DSP.roomTapsPerSource) {
            let rt = roomTapCur[tap]
            guard rt.active else { continue }
            let base = (tap / DSP.roomTapsPerSource) * ringSize
            let m0 = roomMix0[tap], m1 = roomMix1[tap]
            let delay = tapD0[tap] + (tapD1[tap] - tapD0[tap]) * t
            let gain = tapG0[tap] + (tapG1[tap] - tapG0[tap]) * t
            let xl = read(base, delay + m0.delayLeft + (m1.delayLeft - m0.delayLeft) * t)
            let xr = read(base, delay + m0.delayRight + (m1.delayRight - m0.delayRight) * t)
            let k = 1 - rt.lpA
            roomLP[tap * 2] += k * (xl - roomLP[tap * 2])
            roomLP[tap * 2 + 1] += k * (xr - roomLP[tap * 2 + 1])
            outL += roomLP[tap * 2] * gain * (m0.left + (m1.left - m0.left) * t)
            outR += roomLP[tap * 2 + 1] * gain * (m0.right + (m1.right - m0.right) * t)
        }
        roomWrite = (w + 1) & ringMask

        // FDN 4×4 con matriz de Householder y amortiguación de agudos por línea.
        let fs = DSP.fdnSize, fMask = fs - 1, fw = fdnWrite
        @inline(__always) func line(_ j: Int) -> Float {
            let dj = fdnDCur[j], di = Int(dj), fr = dj - Float(di)
            let a = fdnLines[j * fs + ((fw - di) & fMask)], b = fdnLines[j * fs + ((fw - di - 1) & fMask)]
            return a + (b - a) * fr
        }
        var o = SIMD4<Float>(line(0), line(1), line(2), line(3))
        fdnZ += (1 - fdnA) * (o - fdnZ)
        o = fdnZ
        let half = (o[0] + o[1] + o[2] + o[3]) * 0.5
        let input = tailIn * 0.5
        let fb = (o - SIMD4<Float>(repeating: half)) * fdnGCur
        fdnLines[fw] = input + fb[0]
        fdnLines[fs + fw] = -input + fb[1]
        fdnLines[2 * fs + fw] = input + fb[2]
        fdnLines[3 * fs + fw] = -input + fb[3]
        fdnWrite = (fw + 1) & fMask
        var tl = (o[0] + o[2]) * tailGain, tr = (o[1] + o[3]) * tailGain
        if binTail {
            // Coherencia entre oídos como en una cabeza real: los graves (< ~500 Hz) llegan casi
            // iguales a los dos oídos y los agudos independientes; los allpass la vuelven más densa.
            let m = (tl + tr) * 0.5, sd = (tl - tr) * 0.5
            tailMLP += tailLowA * (m - tailMLP)
            tailSLP += tailLowA * (sd - tailSLP)
            let mm = allpass(allpass(m + 0.4142 * tailMLP, 0, apLen.0), 1024, apLen.1)
            let ss = allpass(allpass(sd - tailSLP, 2048, apLen.2), 3072, apLen.3)
            tl = mm + ss; tr = mm - ss
        }
        outL += tl
        outR += tr
        return (outL, outR)
    }

    /// Nivel de las HRTF respecto del modelo de esfera (para que prender la opción no cambie el volumen).
    static let hrtfGain: Float = 0.82
    static let hrtfStereoGain: Float = 0.55

    /// Deja listo el filtro HRTF de una voz para el final del bloque.
    @inline(__always) private func hrtfTarget(_ v: Int, azimuth: Float, elevation: Float, _ set: HRTFSet) {
        let n = 2 * set.taps
        let cur = hrCur + v * 512, prev = hrPrev + v * 512
        if hrReady[v] && abs(remainderf(azimuth - hrAz[v], 2 * .pi)) < 1e-4
            && abs(elevation - hrEl[v]) < 1e-4 && strength == hrS[v] {
            hrFade[v] = false
            return
        }
        if hrReady[v] { for k in 0..<n { prev[k] = cur[k] } }
        hrFade[v] = hrReady[v]
        set.fill(azimuth: azimuth, elevation: elevation, into: cur)
        let s = min(1, strength)
        if s < 0.999 { for k in 0..<n { cur[k] = set.front[k] + (cur[k] - set.front[k]) * s } }
        hrAz[v] = azimuth; hrEl[v] = elevation; hrS[v] = strength; hrReady[v] = true
    }

    /// Convolución de una muestra con el filtro de la voz (fundido con el anterior si cambió).
    @inline(__always) private func hrtfRun(_ v: Int, _ x: Float, _ t: Float, _ taps: Int) -> (Float, Float) {
        let h = hrHist + v * 512
        let wi = hrW[v]
        h[wi] = x; h[wi + 256] = x
        let win = UnsafePointer(h + (wi + 257 - taps))
        let cur = hrCur + v * 512
        var l = HRTFSet.dot(win, cur, taps), r = HRTFSet.dot(win, cur + taps, taps)
        if hrFade[v] {
            let prev = hrPrev + v * 512
            let pl = HRTFSet.dot(win, prev, taps), pr = HRTFSet.dot(win, prev + taps, taps)
            l = pl + (l - pl) * t; r = pr + (r - pr) * t
        }
        hrW[v] = (wi + 1) & 255
        return (l, r)
    }

    /// Allpass de Schroeder (g = 0.6) sobre un tramo de 1024 de apBuf.
    @inline(__always) private func allpass(_ x: Float, _ base: Int, _ len: Int) -> Float {
        let slot = base / 1024
        var i: Int
        switch slot { case 0: i = apIdx.0; case 1: i = apIdx.1; case 2: i = apIdx.2; default: i = apIdx.3 }
        let delayed = apBuf[base + i]
        let v = x + 0.6 * delayed
        apBuf[base + i] = v
        i += 1; if i >= len { i = 0 }
        switch slot { case 0: apIdx.0 = i; case 1: apIdx.1 = i; case 2: apIdx.2 = i; default: apIdx.3 = i }
        return delayed - 0.6 * v
    }

    @inline(__always) private func softClip(_ x: Float) -> Float {
        let a = abs(x)
        if a <= 0.85 { return x }
        let y = 0.85 + 0.15 * tanhf((a - 0.85) / 0.15)
        return x < 0 ? -y : y
    }

    @inline(__always) private func readFrac(_ buf: UnsafeMutablePointer<Float>, _ delay: Float) -> Float {
        let d = Int(delay)
        let frac = delay - Float(d)
        let a = buf[(w - d) & mask]
        let b = buf[(w - d - 1) & mask]
        return a + (b - a) * frac
    }

    // MARK: Hilo de audio

    func process(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        let outs = UnsafeMutableAudioBufferListPointer(output)
        for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        guard outs.count > 0 else { return }

        if os_unfair_lock_trylock(lock) {
            if dirty {
                for b in 0..<DSP.bands { cur[b] = pend[b] }
                for i in 0..<DSP.maxSpatialSources { spatialCur[i] = spatialPend[i] }
                pre = pPre; width = pWidth; cross = pCross; eqOn = pEQ; spatialOn = pSpatial
                strength = pStrength
                if binTail != pBinTail {
                    for i in 0..<(4 * 1024) { apBuf[i] = 0 }
                    tailMLP = 0; tailSLP = 0
                }
                binTail = pBinTail; headSmooth = pHeadSmooth
                if hrtfOn != pHRTF {
                    for i in 0..<(DSP.hrVoices * 512) { hrHist[i] = 0 }
                    for v in 0..<DSP.hrVoices { hrReady[v] = false; hrFade[v] = false }
                }
                hrtfOn = pHRTF
                if hpOn != pHP || hpCount != pHPCount { for i in 0..<(16 * 4) { hpState[i] = 0 } }
                hpOn = pHP; hpPre = pHPPre; hpCount = pHPCount
                for i in 0..<pHPCount { hpCur[i] = hpPend[i] }
                sceneEnabled = pSceneEnabled
                for i in 0..<(DSP.maxSpatialSources * DSP.roomTapsPerSource) { roomTapCur[i] = roomTapPend[i] }
                if !roomOn && pRoomOn {
                    for i in 0..<(DSP.maxSpatialSources * DSP.roomTapsPerSource) { tapReady[i] = false }
                    for i in 0..<(DSP.maxSpatialSources * DSP.roomTapsPerSource * 2) { roomLP[i] = 0 }
                    for i in 0..<(4 * DSP.fdnSize) { fdnLines[i] = 0 }
                    fdnZ = SIMD4<Float>(repeating: 0)
                    fdnFresh = true
                }
                roomOn = pRoomOn
                fdnDelay = pFdnDelay; fdnG = pFdnG; fdnA = pFdnA; tailGain = pTailGain
                if pReset {
                    for i in 0..<(DSP.bands * 4) { z[i] = 0 }
                    pReset = false
                }
                if pSpatialReset {
                    for i in 0..<(DSP.maxSpatialSources * 8) { spatialState[i] = 0 }
                    for i in 0..<(DSP.maxSpatialSources * 4 + 8) { shelfState[i] = 0 }
                    for i in 0..<(DSP.maxSpatialSources * spatialDelaySize) {
                        spatialDelayLeft[i] = 0
                        spatialDelayRight[i] = 0
                    }
                    for i in 0..<DSP.maxSpatialSources { spatialDelayWrite[i] = 0; srcReady[i] = false; airState[i] = 0 }
                    for i in 0..<(DSP.maxSpatialSources * DSP.roomTapsPerSource) { tapReady[i] = false }
                    pSpatialReset = false
                }
                dirty = false
            }
            headTarget = spatialOn ? pHead : 0
            pitchTarget = spatialOn ? pHeadPitch : 0
            rollTarget = spatialOn ? pHeadRoll : 0
            leftAzimuth = pLeftAzimuth; rightAzimuth = pRightAzimuth
            leftElevation = pLeftElevation; rightElevation = pRightElevation
            os_unfair_lock_unlock(lock)
        }

        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let s = skipInputBuffers
        guard ins.count > s, let in0 = ins[s].mData?.assumingMemoryBound(to: Float.self) else { return }
        let inCh = Int(max(1, ins[s].mNumberChannels))
        var inFrames = Int(ins[s].mDataByteSize) / (4 * inCh)
        let lIn = in0
        var rIn = in0
        let inStride = inCh
        if inCh >= 2 {
            rIn = in0 + 1
        } else if ins.count > s + 1, let in1 = ins[s + 1].mData?.assumingMemoryBound(to: Float.self) {
            rIn = in1
            inFrames = min(inFrames, Int(ins[s + 1].mDataByteSize) / 4)
        }

        guard let o0 = outs[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let outCh = Int(max(1, outs[0].mNumberChannels))
        var outFrames = Int(outs[0].mDataByteSize) / (4 * outCh)
        let lOut = o0
        var rOut: UnsafeMutablePointer<Float>? = nil
        let outStride = outCh
        if outCh >= 2 {
            rOut = o0 + 1
        } else if outs.count > 1, let o1 = outs[1].mData?.assumingMemoryBound(to: Float.self) {
            rOut = o1
            outFrames = min(outFrames, Int(outs[1].mDataByteSize) / 4)
        }

        let n = min(inFrames, outFrames)
        guard n > 0 else { return }
        let tick0 = mach_absolute_time()
        defer {
            let used = Double(mach_absolute_time() &- tick0) * tickToNs * 1e-9
            let load = Float(used / (Double(n) / sampleRate))
            if os_unfair_lock_trylock(lock) {
                loadEMA += (load - loadEMA) * 0.05
                os_unfair_lock_unlock(lock)
            }
        }

        let sr = Float(sampleRate)
        let cfA = 1 - expf(-2 * Float.pi * 700 / sr)
        let cfDelay = max(1, Int(0.0003 * sr))
        let maxITD = HeadModel.radius / 343 * (.pi / 2 + 1) * sr      // Woodworth a 90°: ~0.66 ms
        shelfTK = HeadModel.radius / (2 * 343) * 2 * sr
        shelfInv = 1 / (1 + shelfTK)
        shelfA1 = (1 - shelfTK) * shelfInv
        tailLowA = 1 - expf(-2 * .pi * 500 / sr)
        limRelease = expf(-1 / (0.15 * sr))
        let apScale = sr / 48000
        apLen = (min(1023, Int(211 * apScale)), min(1023, Int(467 * apScale)),
                 min(1023, Int(293 * apScale)), min(1023, Int(571 * apScale)))

        // Los dos canales pasan a ser parlantes virtuales fijos en el espacio.
        let h0 = headCur
        // Giro de cabeza suavizado (~90 ms, ~45 ms con predicción): el sensor manda ~25 muestras por segundo.
        let k = min(1, Float(n) / (headSmooth * sr))
        // Por el camino corto: de +179° a −179° son 2°, no 358° (eso hacía un barrido en la espalda).
        let h1 = remainderf(h0 + remainderf(headTarget - h0, 2 * .pi) * k, 2 * .pi)
        headCur = h1
        let p0 = pitchCur
        let p1 = p0 + (pitchTarget - p0) * k
        pitchCur = p1
        let r0 = rollCur
        let r1 = remainderf(r0 + remainderf(rollTarget - r0, 2 * .pi) * k, 2 * .pi)
        rollCur = r1
        let speakerWidth = max(0, min(2, width))
        let mix0 = virtualSpeakerMix(yaw: h0, pitch: p0, roll: r0,
                                     leftAzimuth: leftAzimuth, rightAzimuth: rightAzimuth,
                                     leftElevation: leftElevation, rightElevation: rightElevation,
                                     width: speakerWidth, maxITD: maxITD)
        let mix1 = virtualSpeakerMix(yaw: h1, pitch: p1, roll: r1,
                                     leftAzimuth: leftAzimuth, rightAzimuth: rightAzimuth,
                                     leftElevation: leftElevation, rightElevation: rightElevation,
                                     width: speakerWidth, maxITD: maxITD)
        let ks = min(1, Float(n) / (0.05 * sr))
        @inline(__always) func glideAngle(_ from: Float, _ to: Float) -> Float {
            from + remainderf(to - from, 2 * .pi) * ks
        }
        for sourceIndex in 0..<DSP.maxSpatialSources {
            let source = spatialCur[sourceIndex]
            guard source.active else { srcReady[sourceIndex] = false; continue }
            if !srcReady[sourceIndex] {
                srcAz[sourceIndex] = source.azimuth; srcEl[sourceIndex] = source.elevation
                srcG1[sourceIndex] = source.gain; srcReady[sourceIndex] = true
                srcNF[sourceIndex] = source.nearField; srcAir[sourceIndex] = source.airA
                srcDir[sourceIndex] = source.dirAlpha
            }
            var from = source, to = source
            from.azimuth = srcAz[sourceIndex]; from.elevation = srcEl[sourceIndex]
            from.nearField = srcNF[sourceIndex]
            from.dirAlpha = srcDir[sourceIndex]
            to.dirAlpha = from.dirAlpha + (source.dirAlpha - from.dirAlpha) * ks
            srcDir[sourceIndex] = to.dirAlpha
            to.nearField = from.nearField + (source.nearField - from.nearField) * ks
            srcNF[sourceIndex] = to.nearField
            srcAir[sourceIndex] += (source.airA - srcAir[sourceIndex]) * ks
            to.azimuth = remainderf(glideAngle(from.azimuth, source.azimuth), 2 * .pi)
            to.elevation = from.elevation + (source.elevation - from.elevation) * ks
            srcAz[sourceIndex] = to.azimuth; srcEl[sourceIndex] = to.elevation
            srcG0[sourceIndex] = srcG1[sourceIndex]
            srcG1[sourceIndex] += (source.gain - srcG1[sourceIndex]) * ks
            spatialMix0[sourceIndex] = spatialSourceMix(from, yaw: h0, pitch: p0, roll: r0,
                                                        width: speakerWidth, maxITD: maxITD)
            spatialMix1[sourceIndex] = spatialSourceMix(to, yaw: h1, pitch: p1, roll: r1,
                                                        width: speakerWidth, maxITD: maxITD)
            if hrtfOn, let set = hrtfSet {
                let loc = SpatialMath.localAngles(azimuth: max(-Float.pi, min(Float.pi, to.azimuth * speakerWidth)),
                                                  elevation: to.elevation, yaw: h1, pitch: p1, roll: r1)
                hrtfTarget(sourceIndex, azimuth: loc.azimuth, elevation: loc.elevation, set)
            }
        }
        // Parlantes estéreo con HRTF (modo sin escena): voces 8 y 9, más la exageración arriba de 100 %.
        var stereoShelf = (Float(1), Float(1), Float(1), Float(1))
        if hrtfOn && !sceneEnabled, let set = hrtfSet {
            let ll = SpatialMath.localAngles(azimuth: max(-Float.pi, min(Float.pi, leftAzimuth * speakerWidth)),
                                             elevation: leftElevation, yaw: h1, pitch: p1, roll: r1)
            let rl = SpatialMath.localAngles(azimuth: max(-Float.pi, min(Float.pi, rightAzimuth * speakerWidth)),
                                             elevation: rightElevation, yaw: h1, pitch: p1, roll: r1)
            hrtfTarget(DSP.maxSpatialSources, azimuth: ll.azimuth, elevation: ll.elevation, set)
            hrtfTarget(DSP.maxSpatialSources + 1, azimuth: rl.azimuth, elevation: rl.elevation, set)
            if strength > 1 {
                let a = HeadModel.feeds(azimuth: ll.azimuth, elevation: ll.elevation, heightCue: 1, maxITD: 0, strength: strength - 1)
                let b = HeadModel.feeds(azimuth: rl.azimuth, elevation: rl.elevation, heightCue: 1, maxITD: 0, strength: strength - 1)
                stereoShelf = (a.shelfLeft, a.shelfRight, b.shelfLeft, b.shelfRight)
            }
        }
        let hrTaps = hrtfSet?.taps ?? 0
        if sceneEnabled && roomOn {
            let target = SIMD4<Float>(Float(fdnDelay.0), Float(fdnDelay.1), Float(fdnDelay.2), Float(fdnDelay.3))
            if fdnFresh { fdnDCur = target; fdnGCur = fdnG; fdnFresh = false }
            // La cola es difusa: se adapta más lento (~300 ms) para no ensuciar la realimentación.
            let kt = min(1, Float(n) / (0.3 * sr))
            fdnDCur += (target - fdnDCur) * kt
            fdnGCur += (fdnG - fdnGCur) * kt
            for tap in 0..<(DSP.maxSpatialSources * DSP.roomTapsPerSource) {
                let rt = roomTapCur[tap]
                guard rt.active else { tapReady[tap] = false; continue }
                if !tapReady[tap] {
                    tapD1[tap] = rt.delay; tapG1[tap] = rt.gain
                    tapAz[tap] = rt.azimuth; tapEl[tap] = rt.elevation; tapReady[tap] = true
                }
                tapD0[tap] = tapD1[tap]; tapD1[tap] += (rt.delay - tapD1[tap]) * ks
                tapG0[tap] = tapG1[tap]; tapG1[tap] += (rt.gain - tapG1[tap]) * ks
                let az0 = tapAz[tap], el0 = tapEl[tap]
                let az1 = remainderf(glideAngle(az0, rt.azimuth), 2 * .pi)
                let el1 = el0 + (rt.elevation - el0) * ks
                tapAz[tap] = az1; tapEl[tap] = el1
                let probe0 = PreparedSpatialSource(active: true, azimuth: az0, elevation: el0)
                let probe1 = PreparedSpatialSource(active: true, azimuth: az1, elevation: el1)
                roomMix0[tap] = Self.folded(spatialSourceMix(probe0, yaw: h0, pitch: p0, roll: r0, width: 1, maxITD: maxITD))
                roomMix1[tap] = Self.folded(spatialSourceMix(probe1, yaw: h1, pitch: p1, roll: r1, width: 1, maxITD: maxITD))
            }
        }
        let invN = 1 / Float(n)

        var peakIn: Float = 0, peakOut: Float = 0
        for i in 0..<n {
            var l = lIn[i * inStride]
            var r = rIn[i * inStride]
            peakIn = max(peakIn, max(abs(l), abs(r)))
            l *= pre; r *= pre

            if eqOn {
                for b in 0..<DSP.bands {
                    let c = cur[b]
                    let zi = b * 4
                    let yl = c.b0 * l + z[zi]
                    z[zi] = c.b1 * l - c.a1 * yl + z[zi + 1]
                    z[zi + 1] = c.b2 * l - c.a2 * yl
                    l = yl
                    let yr = c.b0 * r + z[zi + 2]
                    z[zi + 2] = c.b1 * r - c.a1 * yr + z[zi + 3]
                    z[zi + 3] = c.b2 * r - c.a2 * yr
                    r = yr
                }
            }

            if spatialOn {
                // crossfeed: el oído opuesto recibe una versión filtrada y retrasada (como parlantes)
                lpL += cfA * (l - lpL); lpR += cfA * (r - lpR)
                cfL[w] = lpL; cfR[w] = lpR
                if cross > 0.001 {
                    let rd = (w - cfDelay) & mask
                    let norm = 1 / (1 + cross * 0.5)
                    let nl = (l + cross * cfR[rd]) * norm
                    let nr = (r + cross * cfL[rd]) * norm
                    l = nl; r = nr
                }
                // ancho estéreo (mid/side)
                let m = (l + r) * 0.5
                let sd = (l - r) * 0.5 * width
                l = m + sd; r = m - sd
                let t = Float(i) * invN
                // Mantener caliente el anillo también en modo escena, para que
                // volver al renderer estéreo no lea muestras viejas.
                rgL[w] = l; rgR[w] = r
                if sceneEnabled {
                    let mono = (l + r) * 0.5
                    let inL = l, inR = r
                    var sceneL: Float = 0
                    var sceneR: Float = 0
                    for sourceIndex in 0..<DSP.maxSpatialSources {
                        let source = spatialCur[sourceIndex]
                        roomScratch[sourceIndex] = 0
                        guard source.active else { continue }
                        let stateOffset = sourceIndex * 8
                        var band = source.channel == 1 ? inL : (source.channel == 2 ? inR : mono)
                        if source.lowCutHz > 20.5 {
                            band = runSpatialBiquad(band, source.highPass, stateOffset)
                            band = runSpatialBiquad(band, source.highPass, stateOffset + 2)
                        }
                        if source.highCutHz < sr * 0.44 {
                            band = runSpatialBiquad(band, source.lowPass, stateOffset + 4)
                            band = runSpatialBiquad(band, source.lowPass, stateOffset + 6)
                        }
                        let air = srcAir[sourceIndex]
                        if air < 0.9999 {
                            airState[sourceIndex] += air * (band - airState[sourceIndex])
                            band = airState[sourceIndex]
                        } else {
                            airState[sourceIndex] = band
                        }
                        let startMix = spatialMix0[sourceIndex]
                        let targetMix = spatialMix1[sourceIndex]
                        let leftGain = startMix.left + (targetMix.left - startMix.left) * t
                        let rightGain = startMix.right + (targetMix.right - startMix.right) * t
                        if hrtfOn && hrTaps > 0 {
                            let (hl, hr) = hrtfRun(sourceIndex, band, t, hrTaps)
                            let g = srcG0[sourceIndex] + (srcG1[sourceIndex] - srcG0[sourceIndex]) * t
                            let aL = startMix.shelfLeft + (targetMix.shelfLeft - startMix.shelfLeft) * t
                            let aR = startMix.shelfRight + (targetMix.shelfRight - startMix.shelfRight) * t
                            let so = sourceIndex * 4
                            sceneL += shelf(hl, aL, so) * g * leftGain
                            sceneR += shelf(hr, aR, so + 2) * g * rightGain
                            roomScratch[sourceIndex] = band * g
                            continue
                        }
                        let leftDelay = startMix.delayLeft + (targetMix.delayLeft - startMix.delayLeft) * t
                        let rightDelay = startMix.delayRight + (targetMix.delayRight - startMix.delayRight) * t
                        let write = spatialDelayWrite[sourceIndex]
                        let delayBase = sourceIndex * spatialDelaySize
                        spatialDelayLeft[delayBase + write] = band
                        spatialDelayRight[delayBase + write] = band
                        let delayedLeft = readSpatialDelay(spatialDelayLeft, base: delayBase,
                                                           write: write, delay: leftDelay)
                        let delayedRight = readSpatialDelay(spatialDelayRight, base: delayBase,
                                                            write: write, delay: rightDelay)
                        spatialDelayWrite[sourceIndex] = (write + 1) % spatialDelaySize
                        let g = srcG0[sourceIndex] + (srcG1[sourceIndex] - srcG0[sourceIndex]) * t
                        let aL = startMix.shelfLeft + (targetMix.shelfLeft - startMix.shelfLeft) * t
                        let aR = startMix.shelfRight + (targetMix.shelfRight - startMix.shelfRight) * t
                        let so = sourceIndex * 4
                        sceneL += shelf(delayedLeft, aL, so) * g * leftGain
                        sceneR += shelf(delayedRight, aR, so + 2) * g * rightGain
                        roomScratch[sourceIndex] = band * g
                    }
                    if roomOn {
                        let (roomL, roomR) = processRoom(t)
                        sceneL += roomL
                        sceneR += roomR
                    }
                    l = sceneL
                    r = sceneR
                } else if hrtfOn && hrTaps > 0 {
                    // Parlantes estéreo con HRTF medidas.
                    let (al, ar) = hrtfRun(DSP.maxSpatialSources, rgL[w], t, hrTaps)
                    let (bl, br) = hrtfRun(DSP.maxSpatialSources + 1, rgR[w], t, hrTaps)
                    let vo = DSP.maxSpatialSources * 4
                    l = (shelf(al, stereoShelf.0, vo) + shelf(bl, stereoShelf.2, vo + 4)) * DSP.hrtfStereoGain
                    r = (shelf(ar, stereoShelf.1, vo + 2) + shelf(br, stereoShelf.3, vo + 6)) * DSP.hrtfStereoGain
                } else {
                    // Simula los parlantes estéreo existentes con nivel y demora interaural.
                    let leftSpeaker = readFrac(rgL, mix0.left.delayLeft + (mix1.left.delayLeft - mix0.left.delayLeft) * t)
                    let leftSpeakerFar = readFrac(rgL, mix0.left.delayRight + (mix1.left.delayRight - mix0.left.delayRight) * t)
                    let rightSpeaker = readFrac(rgR, mix0.right.delayLeft + (mix1.right.delayLeft - mix0.right.delayLeft) * t)
                    let rightSpeakerFar = readFrac(rgR, mix0.right.delayRight + (mix1.right.delayRight - mix0.right.delayRight) * t)
                    let leftToLeft = mix0.left.left + (mix1.left.left - mix0.left.left) * t
                    let leftToRight = mix0.left.right + (mix1.left.right - mix0.left.right) * t
                    let rightToLeft = mix0.right.left + (mix1.right.left - mix0.right.left) * t
                    let rightToRight = mix0.right.right + (mix1.right.right - mix0.right.right) * t
                    let vo = DSP.maxSpatialSources * 4
                    let sLL = shelf(leftSpeaker, mix0.left.shelfLeft + (mix1.left.shelfLeft - mix0.left.shelfLeft) * t, vo)
                    let sLR = shelf(leftSpeakerFar, mix0.left.shelfRight + (mix1.left.shelfRight - mix0.left.shelfRight) * t, vo + 2)
                    let sRL = shelf(rightSpeaker, mix0.right.shelfLeft + (mix1.right.shelfLeft - mix0.right.shelfLeft) * t, vo + 4)
                    let sRR = shelf(rightSpeakerFar, mix0.right.shelfRight + (mix1.right.shelfRight - mix0.right.shelfRight) * t, vo + 6)
                    l = sLL * leftToLeft + sRL * rightToLeft
                    r = sLR * leftToRight + sRR * rightToRight
                }
            }
            w = (w + 1) & mask

            if hpOn {
                l *= hpPre; r *= hpPre
                for f in 0..<hpCount {
                    let c = hpCur[f], o = f * 4
                    let yl = c.b0 * l + hpState[o]
                    hpState[o] = c.b1 * l - c.a1 * yl + hpState[o + 1]
                    hpState[o + 1] = c.b2 * l - c.a2 * yl
                    let yr = c.b0 * r + hpState[o + 2]
                    hpState[o + 2] = c.b1 * r - c.a1 * yr + hpState[o + 3]
                    hpState[o + 3] = c.b2 * r - c.a2 * yr
                    l = yl; r = yr
                }
            }
            let pk = max(abs(l), abs(r))
            limEnv = pk > limEnv ? pk : limEnv * limRelease + pk * (1 - limRelease)
            if limEnv > 0.89 { let g = 0.89 / limEnv; l *= g; r *= g }
            l = softClip(l); r = softClip(r)
            peakOut = max(peakOut, max(abs(l), abs(r)))
            if let rOut {
                lOut[i * outStride] = l
                rOut[i * outStride] = r
            } else {
                lOut[i * outStride] = (l + r) * 0.5
            }
        }
        if os_unfair_lock_trylock(lock) {
            meterIn = max(peakIn, meterIn * 0.85)
            meterOut = max(peakOut, meterOut * 0.85)
            os_unfair_lock_unlock(lock)
        }
    }
}
