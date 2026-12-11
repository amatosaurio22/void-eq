import Foundation
import CoreAudio

/// `VOIDEQ_DSPTEST=1 VoidEQ`: pasa un seno por el DSP moviendo un parlante cada 20 ms y mide
/// el salto más grande entre muestras (segunda diferencia). Un chasquido se ve como un pico.
enum DSPSelfTest {
    static func run() {
        let sr = 48000.0, block = 256, seconds = 3.0
        func measure(moving: Bool, room: Bool) -> Float {
            let dsp = DSP()
            dsp.setSampleRate(sr)
            var p = DSPParams()
            p.sceneEnabled = true
            p.room.enabled = room
            p.sources = [
                SpatialDSPSource(active: true, azimuth: -0.5, distanceMeters: 1.5),
                SpatialDSPSource(active: true, azimuth: 0.5, distanceMeters: 1.5),
            ]
            dsp.apply(p, reset: true)
            let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            let outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
            var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
            var phase = 0.0, prev1: Float = 0, prev2: Float = 0, worst: Float = 0
            let blocks = Int(seconds * sr) / block
            for b in 0..<blocks {
                if moving && b % 4 == 0 {           // ~cada 21 ms, como un arrastre con el mouse
                    let t = Float(b) / Float(blocks)
                    p.sources[0].azimuth = -0.5 + 1.6 * sinf(t * 9)
                    p.sources[0].distanceMeters = 1.5 + 0.9 * sinf(t * 5)
                    // Como en la app: la sala crece para que entre el parlante.
                    let d = p.sources[0].distanceMeters, az = p.sources[0].azimuth
                    p.room.halfWidth = max(2.5, abs(d * sinf(az)) + 0.6)
                    p.room.halfLength = max(3, abs(d * cosf(az)) + 0.6)
                    dsp.apply(p)
                }
                for i in 0..<block {
                    let x = Float(sin(phase)) * 0.3
                    phase += 2 * .pi * 220 / sr
                    inBuf[i * 2] = x; inBuf[i * 2 + 1] = x
                }
                dsp.process(&inList, &outList)
                for i in 0..<block {
                    let y = outBuf[i * 2]
                    if b > 20 { worst = max(worst, abs(y - 2 * prev1 + prev2)) }
                    prev2 = prev1; prev1 = y
                }
            }
            return worst
        }
        earLevels()
        turnAround()
        for room in [false, true] {
            let still = measure(moving: false, room: room), move = measure(moving: true, room: room)
            print(String(format: "sala=%@  quieto=%.5f  moviendo=%.5f  (×%.1f)", room ? "sí" : "no",
                         still, move, move / max(still, 1e-9)))
        }
    }

    /// Nivel en cada oído (dB) de una fuente sola según el ángulo, en graves (200 Hz) y agudos (6 kHz).
    static func earLevels() {
        let sr = 48000.0, block = 256
        func level(az: Float, freq: Double, strength: Float) -> (Float, Float) {
            let dsp = DSP()
            dsp.setSampleRate(sr)
            var p = DSPParams()
            p.crossfeed = 0
            p.strength = strength
            p.sceneEnabled = true
            p.sources = [SpatialDSPSource(active: true, azimuth: az * .pi / 180, distanceMeters: 1.2)]
            dsp.apply(p, reset: true)
            let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            let outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
            var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
            var phase = 0.0, eL: Double = 0, eR: Double = 0
            for b in 0..<200 {
                for i in 0..<block {
                    let x = Float(sin(phase)) * 0.25; phase += 2 * .pi * freq / sr
                    inBuf[i * 2] = x; inBuf[i * 2 + 1] = x
                }
                dsp.process(&inList, &outList)
                if b > 40 { for i in 0..<block { eL += Double(outBuf[i*2] * outBuf[i*2]); eR += Double(outBuf[i*2+1] * outBuf[i*2+1]) } }
            }
            let ref = 0.25 * 0.25 / 2 * Double(159 * block)
            return (Float(10 * log10(max(1e-12, eL / ref))), Float(10 * log10(max(1e-12, eR / ref))))
        }
        for strength: Float in [1, 2] {
            print(String(format: "INTENSIDAD 3D %.0f%%\nángulo   graves L/R (dB)     agudos L/R (dB)", strength * 100))
            for az: Float in [0, 30, 90, 150, 170, 180, -170] {
                let lo = level(az: az, freq: 200, strength: strength), hi = level(az: az, freq: 6000, strength: strength)
                print(String(format: "%5.0f°   %6.1f / %6.1f     %6.1f / %6.1f", az, lo.0, lo.1, hi.0, hi.1))
            }
        }
    }

    /// Gira la cabeza despacio de 170° a 190° (cruza ±180°, donde el ángulo pasa de +π a −π),
    /// como llega del sensor, y mide el salto máximo entre muestras.
    static func turnAround() {
        let sr = 48000.0, block = 256
        func run(turning: Bool) -> Float {
            let dsp = DSP()
            dsp.setSampleRate(sr)
            var p = DSPParams()
            p.crossfeed = 0
            p.sceneEnabled = true
            p.sources = [SpatialDSPSource(active: true, azimuth: -0.5, distanceMeters: 1.5),
                         SpatialDSPSource(active: true, azimuth: 0.5, distanceMeters: 1.5)]
            dsp.apply(p, reset: true)
            let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            let outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
            var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
            var phase = 0.0, worst: Float = 0, lastBal: Float? = nil
            let blocks = Int(2 * sr) / block
            for b in 0..<blocks {
                if b % 8 == 0 {                       // ~25 lecturas por segundo, como el sensor
                    let deg = turning ? 170 + 20 * Double(b) / Double(blocks) : 170
                    var rad = deg * .pi / 180
                    if rad > .pi { rad -= 2 * .pi }   // el sensor entrega el ángulo envuelto
                    dsp.setHead(Float(rad))
                }
                for i in 0..<block {
                    let x = Float(sin(phase)) * 0.3; phase += 2 * .pi * 4000 / sr
                    inBuf[i * 2] = x; inBuf[i * 2 + 1] = x
                }
                dsp.process(&inList, &outList)
                // Balance L/R del bloque en dB: cuánto cambia de un bloque (5 ms) al siguiente.
                var eL: Float = 1e-12, eR: Float = 1e-12
                for i in 0..<block { eL += outBuf[i*2] * outBuf[i*2]; eR += outBuf[i*2+1] * outBuf[i*2+1] }
                let bal = 10 * log10f(eL / eR)
                if b > 60, let last = lastBal { worst = max(worst, abs(bal - last)) }
                lastBal = bal
            }
            return worst
        }
        let still = run(turning: false), turn = run(turning: true)
        print(String(format: "giro 170°→190° en 2 s: salto máximo de balance L/R entre bloques de 5 ms = %.2f dB (quieto %.2f dB)", turn, still))
    }
}
