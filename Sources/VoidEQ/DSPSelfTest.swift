import Foundation
import CoreAudio

/// `VOIDEQ_DSPTEST=1 VoidEQ`: pasa un seno por el DSP moviendo un parlante cada 20 ms y mide
/// el salto más grande entre muestras (segunda diferencia). Un chasquido se ve como un pico.
enum DSPSelfTest {
    static func run() {
        let sr = 48000.0, block = 256, seconds = 3.0
        func measure(moving: Bool, room: Bool, opts: Bool = false) -> Float {
            let dsp = DSP()
            dsp.setSampleRate(sr)
            var p = DSPParams()
            p.sceneEnabled = true
            p.room.enabled = room
            p.distanceCues = opts; p.binauralTail = opts; p.hrtf = opts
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
        options()
        hrtfCheck()
        loudness()
        directivityCheck()
        roomSizes()
        farSpeakers()
        if ProcessInfo.processInfo.environment["VOIDEQ_CSV"] != nil { curves() }
        for (room, opts) in [(false, false), (true, false), (false, true), (true, true)] {
            let still = measure(moving: false, room: room, opts: opts), move = measure(moving: true, room: room, opts: opts)
            print(String(format: "opciones=%@ sala=%@  quieto=%.5f  moviendo=%.5f  (×%.1f)", opts ? "sí" : "no", room ? "sí" : "no",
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

    /// Costo de CPU y efecto medido de cada opción avanzada, con 8 parlantes y sala.
    static func options() {
        var p = DSPParams()
        p.sceneEnabled = true
        p.room.enabled = true
        p.sources = (0..<8).map { i in
            SpatialDSPSource(active: true, azimuth: Float(i) / 8 * 2 * .pi - .pi,
                             distanceMeters: i % 2 == 0 ? 0.6 : 2.6, channel: i % 2 + 1)
        }
        let c = DSPBench.costs(for: p)
        print(String(format: "CPU (8 parlantes + sala, %% de un núcleo): base %.2f · distancia +%.2f · cola +%.2f · predicción +%.2f",
                     c.base, c.distance, c.binauralTail, c.headPredict))
        // Efecto: nivel por oído de una fuente a 90° a 0.6 m y a 2.6 m, con y sin DISTANCIA REAL.
        func ears(_ dist: Float, _ on: Bool, freq: Double) -> (Float, Float) {
            var q = DSPParams(); q.sceneEnabled = true; q.crossfeed = 0; q.distanceCues = on
            q.sources = [SpatialDSPSource(active: true, azimuth: .pi / 2, distanceMeters: dist)]
            return measure(q, freq: freq)
        }
        for d: Float in [0.6, 2.6] {
            let a = ears(d, false, freq: 200), b = ears(d, true, freq: 200)
            let ah = ears(d, false, freq: 8000), bh = ears(d, true, freq: 8000)
            print(String(format: "a %.1f m, 90°: graves L/R %.1f/%.1f → %.1f/%.1f dB · 8 kHz L/R %.1f/%.1f → %.1f/%.1f dB",
                         d, a.0, a.1, b.0, b.1, ah.0, ah.1, bh.0, bh.1))
        }
        // Cola binaural: correlación L/R de la cola en graves (<300 Hz) y agudos (>2 kHz).
        for on in [false, true] {
            var q = DSPParams(); q.sceneEnabled = true; q.crossfeed = 0; q.room.enabled = true; q.binauralTail = on
            q.sources = [SpatialDSPSource(active: true, azimuth: 0, distanceMeters: 1.5)]
            let (lo, hi) = tailCoherence(q)
            print(String(format: "cola %@: correlación L/R graves %.2f · agudos %.2f", on ? "binaural" : "normal  ", lo, hi))
        }
    }

    /// Nivel RMS en dB por oído para un seno de `freq`, después de que se estabiliza.
    static func measure(_ p: DSPParams, freq: Double) -> (Float, Float) {
        let sr = 48000.0, block = 512
        let dsp = DSP(); dsp.setSampleRate(sr); dsp.apply(p, reset: true)
        let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
        let outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
        defer { inBuf.deallocate(); outBuf.deallocate() }
        var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
        var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
        var ph = 0.0, eL: Double = 0, eR: Double = 0, cnt = 0
        for b in 0..<60 {
            for i in 0..<block { let x = Float(sin(ph)) * 0.25; ph += 2 * .pi * freq / sr; inBuf[2*i] = x; inBuf[2*i+1] = x }
            dsp.process(&inList, &outList)
            if b >= 30 { for i in 0..<block { eL += Double(outBuf[2*i] * outBuf[2*i]); eR += Double(outBuf[2*i+1] * outBuf[2*i+1]); cnt += 1 } }
        }
        let ref = 0.25 * 0.25 / 2
        return (Float(10 * log10(eL / Double(cnt) / ref + 1e-12)), Float(10 * log10(eR / Double(cnt) / ref + 1e-12)))
    }

    /// Correlación entre oídos de la cola sola (después de cortar un ruido), en dos bandas.
    static func tailCoherence(_ p: DSPParams) -> (Float, Float) {
        let sr = 48000.0, block = 512
        let dsp = DSP(); dsp.setSampleRate(sr); dsp.apply(p, reset: true)
        let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
        let outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
        defer { inBuf.deallocate(); outBuf.deallocate() }
        var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
        var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
        var seed: UInt32 = 7
        var L: [Float] = [], Rr: [Float] = []
        for b in 0..<200 {
            for i in 0..<block {
                seed = seed &* 1664525 &+ 1013904223
                let x: Float = b < 100 ? (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.5 : 0
                inBuf[2*i] = x; inBuf[2*i+1] = x
            }
            dsp.process(&inList, &outList)
            // Se mide la cola sola: de 20 a 420 ms después de cortar el ruido.
            if b >= 102 && b < 140 { for i in 0..<block { L.append(outBuf[2*i]); Rr.append(outBuf[2*i+1]) } }
        }
        func corr(_ a: [Float], _ b: [Float]) -> Float {
            var ab: Float = 0, aa: Float = 0, bb: Float = 0
            for i in 0..<a.count { ab += a[i] * b[i]; aa += a[i] * a[i]; bb += b[i] * b[i] }
            return ab / max(1e-12, sqrtf(aa * bb))
        }
        func lp(_ x: [Float], _ fc: Float) -> [Float] { let k = 1 - expf(-2 * .pi * fc / 48000); var y: Float = 0; return x.map { y += k * ($0 - y); return y } }
        func hp(_ x: [Float], _ fc: Float) -> [Float] { let l = lp(x, fc); return zip(x, l).map { $0 - $1 } }
        return (corr(lp(lp(L, 300), 300), lp(lp(Rr, 300), 300)), corr(hp(hp(L, 2000), 2000), hp(hp(Rr, 2000), 2000)))
    }

    /// HRTF medidas: niveles por ángulo (escena y estéreo), comparados con el modelo de esfera, y CPU.
    static func hrtfCheck() {
        print("HRTF cargadas:", HRTFSet.shared != nil, "· corrección XM5:", HeadphoneEQ.sony?.filters.count ?? 0, "filtros")
        for hrtf in [false, true] {
            print(hrtf ? "HRTF SADIE II" : "ESFERA", "— ángulo: graves L/R · agudos L/R (dB)")
            for az: Float in [0, 30, 90, 150, 180] {
                var q = DSPParams(); q.sceneEnabled = true; q.crossfeed = 0; q.hrtf = hrtf
                q.sources = [SpatialDSPSource(active: true, azimuth: az * .pi / 180, distanceMeters: 1.2)]
                let lo = measure(q, freq: 200), hi = measure(q, freq: 6000)
                print(String(format: "  %4.0f°  %5.1f/%5.1f · %5.1f/%5.1f", az, lo.0, lo.1, hi.0, hi.1))
            }
            var st = DSPParams(); st.crossfeed = 0; st.hrtf = hrtf
            let lo = measure(st, freq: 200), hi = measure(st, freq: 1000)
            print(String(format: "  estéreo (L=R): 200 Hz %5.1f/%5.1f · 1 kHz %5.1f/%5.1f", lo.0, lo.1, hi.0, hi.1))
        }
        var p = DSPParams()
        p.sceneEnabled = true; p.room.enabled = true
        p.sources = (0..<8).map { i in SpatialDSPSource(active: true, azimuth: Float(i) / 8 * 2 * .pi - .pi, distanceMeters: 1.5) }
        let base = DSPBench.percent(p)
        var h = p; h.hrtf = true
        var e = p; e.headphoneEQ = true
        print(String(format: "CPU 8 parlantes + sala: %.2f%% · con HRTF %.2f%% · con corrección XM5 %.2f%%", base, DSPBench.percent(h), DSPBench.percent(e)))
        var eqp = DSPParams(); eqp.spatialOn = false; eqp.headphoneEQ = true
        for f in [100.0, 1000, 2450, 3000, 10000] {
            let v = measure(eqp, freq: f)
            var off = DSPParams(); off.spatialOn = false
            let o = measure(off, freq: f)
            print(String(format: "  XM5 %5.0f Hz: %+.1f dB", f, v.0 - o.0))
        }
    }

    /// Escena CINE 5.1 sin sala, música simulada (ruido grave fuerte, L/R correlacionado a −1 dBFS):
    /// pico y RMS de salida con y sin cada opción. Muestra cuántas muestras pasan el soft clip (0.85).
    static func loudness() {
        func scene() -> DSPParams {
            var p = DSPParams(); p.sceneEnabled = true; p.width = 1.33; p.crossfeed = 0
            let defs: [(Float, Float, Float, Int, Float, Float)] = [   // az°, dB, dist, canal, lowcut, highcut
                (-30, 0, 1.2, 1, 20, 20000), (0, -3, 1.2, 0, 20, 20000), (30, 0, 1.2, 2, 20, 20000),
                (-110, -3, 1.2, 1, 20, 20000), (110, -3, 1.2, 2, 20, 20000), (0, 0, 1.6, 0, 20, 120)]
            p.sources = defs.map { SpatialDSPSource(active: true, lowCutHz: $0.4, highCutHz: $0.5, gain: powf(10, $0.1 / 20),
                                                    azimuth: $0.0 * .pi / 180, distanceMeters: $0.2, channel: $0.3) }
            return p
        }
        func run(_ p: DSPParams) -> (Float, Float, Int) {
            let sr = 48000.0, block = 512
            let dsp = DSP(); dsp.setSampleRate(sr); dsp.apply(p, reset: true)
            let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            let outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            defer { inBuf.deallocate(); outBuf.deallocate() }
            var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
            var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
            var seed: UInt32 = 3, lp: Float = 0, peak: Float = 0, e: Double = 0, cnt = 0, over = 0
            var ph = 0.0
            for b in 0..<200 {
                for i in 0..<block {
                    seed = seed &* 1664525 &+ 1013904223
                    let n = Float(seed >> 8) / Float(1 << 24) - 0.5
                    lp += 0.05 * (n - lp)
                    let x = max(-0.89, min(0.89, Float(sin(ph)) * 0.45 + lp * 3 + n * 0.25)); ph += 2 * .pi * 55 / sr
                    inBuf[2*i] = x; inBuf[2*i+1] = x * 0.9
                }
                dsp.process(&inList, &outList)
                if b > 20 { for i in 0..<(block * 2) { let y = abs(outBuf[i]); peak = max(peak, y); e += Double(y * y); cnt += 1; if y > 0.85 { over += 1 } } }
            }
            return (peak, Float(10 * log10(e / Double(cnt))), over)
        }
        var base = scene()
        let r0 = run(base)
        print(String(format: "sin opciones: pico %.2f  rms %.1f dB  muestras saturando %d", r0.0, r0.1, r0.2))
        for (name, f) in [("distancia", { (p: inout DSPParams) in p.distanceCues = true }),
                          ("cola", { (p: inout DSPParams) in p.binauralTail = true }),
                          ("prediccion", { (p: inout DSPParams) in p.headPredict = true }),
                          ("hrtf", { (p: inout DSPParams) in p.hrtf = true }),
                          ("xm5", { (p: inout DSPParams) in p.headphoneEQ = true })] {
            var q = base; f(&q)
            let r = run(q)
            print(String(format: "%@: pico %.2f  rms %.1f dB  muestras saturando %d", name, r.0, r.1, r.2))
        }
        base.spatialOn = false
        let r1 = run(base)
        print(String(format: "espacial apagado: pico %.2f  rms %.1f dB  saturando %d", r1.0, r1.1, r1.2))
    }

    /// Directividad: parlante completo a 30°, girado 0/45/90°, con y sin sala (dB en el oído derecho).
    static func directivityCheck() {
        for room in [false, true] {
            var line = room ? "directividad con sala:" : "directividad sin sala:"
            for aimDeg: Float in [0, 45, 90] {
                var q = DSPParams(); q.sceneEnabled = true; q.crossfeed = 0; q.directivity = true; q.room.enabled = room
                q.sources = [SpatialDSPSource(active: true, azimuth: 30 * .pi / 180, distanceMeters: 1.5,
                                              aim: aimDeg * .pi / 180, beam: 1.2)]
                let lo = measure(q, freq: 200).1, hi = measure(q, freq: 8000).1
                line += String(format: "  %2.0f° → 200 Hz %.1f / 8 kHz %.1f dB", aimDeg, lo, hi)
            }
            print(line)
        }
        // Clics: girar el parlante de −90° a 90° en 1 s.
        let sr = 48000.0, block = 256
        func worst(_ turning: Bool) -> Float {
            let dsp = DSP(); dsp.setSampleRate(sr)
            var q = DSPParams(); q.sceneEnabled = true; q.crossfeed = 0; q.directivity = true; q.room.enabled = true
            q.sources = [SpatialDSPSource(active: true, azimuth: 0.5, distanceMeters: 1.5, aim: -1.5, beam: 1.6)]
            dsp.apply(q, reset: true)
            let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2), outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            defer { inBuf.deallocate(); outBuf.deallocate() }
            var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
            var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
            var ph = 0.0, p1: Float = 0, p2: Float = 0, w: Float = 0
            let blocks = Int(sr) / block
            for b in 0..<blocks {
                if turning && b % 4 == 0 { q.sources[0].aim = -1.5 + 3 * Float(b) / Float(blocks); dsp.apply(q) }
                for i in 0..<block { let x = Float(sin(ph)) * 0.3; ph += 2 * .pi * 3000 / sr; inBuf[2*i] = x; inBuf[2*i+1] = x }
                dsp.process(&inList, &outList)
                for i in 0..<block { let y = outBuf[2*i]; if b > 40 { w = max(w, abs(y - 2 * p1 + p2)) }; p2 = p1; p1 = y }
            }
            return w
        }
        let a = worst(false), b = worst(true)
        print(String(format: "girando el parlante: quieto=%.4f girando=%.4f (×%.2f)", a, b, b / a))
    }

    /// Curvas para los gráficos del README: agudos (6 kHz) por oído de 0° a 180° en 3 modos.
    static func curves() {
        for (name, hrtf, st) in [("esfera100", false, Float(1)), ("esfera200", false, Float(2)), ("hrtf", true, Float(1))] {
            for deg in stride(from: 0, through: 180, by: 10) {
                var q = DSPParams(); q.sceneEnabled = true; q.crossfeed = 0; q.hrtf = hrtf; q.strength = st
                q.sources = [SpatialDSPSource(active: true, azimuth: Float(deg) * .pi / 180, distanceMeters: 1.2)]
                let hi = measure(q, freq: 6000)
                print(String(format: "CSV,%@,%d,%.2f,%.2f", name, deg, hi.0, hi.1))
            }
        }
    }

    /// Tamaño y rebote: tiempo en caer 30 dB después de cortar un ruido (×2 = RT60 aprox.) y nivel de la sala.
    static func roomSizes() {
        let sr = 48000.0, block = 256
        for (w, l, r) in [(Float(4), Float(5), Float(0)), (5, 6, 0.5), (5, 6, 1), (16, 20, 0.5), (16, 20, 1)] {
            var q = DSPParams(); q.sceneEnabled = true; q.crossfeed = 0
            q.room.enabled = true; q.room.halfWidth = w / 2; q.room.halfLength = l / 2; q.room.reflectivity = r
            q.sources = [SpatialDSPSource(active: true, azimuth: 0.5, distanceMeters: 1.5)]
            let dsp = DSP(); dsp.setSampleRate(sr); dsp.apply(q, reset: true)
            let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2), outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            defer { inBuf.deallocate(); outBuf.deallocate() }
            var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
            var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
            var seed: UInt32 = 9, env: [Float] = []
            for b in 0..<1200 {
                for i in 0..<block {
                    seed = seed &* 1664525 &+ 1013904223
                    let x: Float = b < 400 ? (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.4 : 0
                    inBuf[2*i] = x; inBuf[2*i+1] = x
                }
                dsp.process(&inList, &outList)
                var e: Float = 0
                for i in 0..<(block * 2) { e += outBuf[i] * outBuf[i] }
                env.append(e)
            }
            // T20 de la cola sola: de −5 a −25 dB respecto de donde arranca la cola, × 3 = RT60.
            let ref = env[401..<404].reduce(0, +) / 3
            func level(_ b: Int) -> Float { 10 * log10f(env[b] / ref + 1e-15) }
            let b5 = (401..<env.count).first { level($0) < -5 } ?? 401
            let b25 = (b5..<env.count).first { level($0) < -25 } ?? env.count
            let rt = Double(b25 - b5) * Double(block) / sr * 3
            let roomDB = 10 * log10f(env[380..<400].reduce(0, +) / 20)
            print(String(format: "sala %2.0f×%2.0f m, rebote %3.0f%%: RT60 ≈ %.2f s · nivel total %.1f dB", w, l, r * 100, rt, roomDB))
        }
    }

    /// Parlantes lejos: toda la escena a 8 m no se vuelve inaudible; uno solo lejos baja como 1/d.
    static func farSpeakers() {
        func two(_ a: Float, _ b: Float, room: Bool) -> (Float, Float) {
            var q = DSPParams(); q.sceneEnabled = true; q.crossfeed = 0; q.room.enabled = room
            q.room.halfWidth = 8; q.room.halfLength = 10
            q.sources = [SpatialDSPSource(active: true, azimuth: -0.5, distanceMeters: a, channel: 1),
                         SpatialDSPSource(active: true, azimuth: 0.5, distanceMeters: b, channel: 2)]
            return measure(q, freq: 1000)
        }
        for room in [false, true] {
            let near = two(1.2, 1.2, room: room), far = two(8, 8, room: room), mixed = two(1.2, 8, room: room)
            print(String(format: "sala %@ · L/R 1 kHz (dB): ambos 1.2 m %.1f/%.1f · ambos 8 m %.1f/%.1f · 1.2 y 8 m %.1f/%.1f",
                         room ? "sí" : "no", near.0, near.1, far.0, far.1, mixed.0, mixed.1))
        }
    }
}
