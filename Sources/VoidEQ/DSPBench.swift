import Foundation
import CoreAudio

/// Mide cuánto CPU usa el DSP con una escena dada, procesando audio de prueba
/// en una instancia aparte (no toca la que suena).
enum DSPBench {
    /// Porcentaje de un núcleo para procesar en tiempo real (2.0 = 2 %).
    static func percent(_ p: DSPParams, seconds: Double = 1.0, sampleRate: Double = 48000) -> Double {
        let block = 512
        let dsp = DSP()
        dsp.setSampleRate(sampleRate)
        dsp.apply(p, reset: true)
        let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
        let outBuf = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
        defer { inBuf.deallocate(); outBuf.deallocate() }
        var seed: UInt32 = 1
        for i in 0..<(block * 2) {
            seed = seed &* 1664525 &+ 1013904223
            inBuf[i] = (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.5
        }
        var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: inBuf))
        var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: outBuf))
        let blocks = max(1, Int(seconds * sampleRate) / block)
        for _ in 0..<20 { dsp.process(&inList, &outList) }        // calentamiento
        // Mejor de 3 pasadas: lo que cuesta de verdad, sin ruido de otros procesos.
        var best = Double.infinity
        for _ in 0..<3 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<blocks { dsp.process(&inList, &outList) }
            let used = Double(DispatchTime.now().uptimeNanoseconds - t0) * 1e-9
            best = min(best, used)
        }
        return best / (Double(blocks * block) / sampleRate) * 100
    }

    struct Costs: Equatable {
        var base: Double
        var distance: Double
        var binauralTail: Double
        var headPredict: Double
        var hrtf: Double
        var headphoneEQ: Double
        var directivity: Double
    }

    /// Costo extra de cada opción sobre la escena actual (sin opciones).
    static func costs(for p: DSPParams) -> Costs {
        var plain = p
        plain.distanceCues = false; plain.binauralTail = false; plain.headPredict = false
        plain.hrtf = false; plain.headphoneEQ = false; plain.directivity = false
        var room = plain
        room.sceneEnabled = true; room.spatialOn = true
        let base = percent(room)
        var d = room; d.distanceCues = true
        var b = room; b.binauralTail = true
        var h = room; h.headPredict = true
        var hr = room; hr.hrtf = true
        var eq = room; eq.headphoneEQ = true
        var dv = room; dv.directivity = true
        return Costs(base: base,
                     distance: max(0, percent(d) - base),
                     binauralTail: max(0, percent(b) - base),
                     headPredict: max(0, percent(h) - base),
                     hrtf: max(0, percent(hr) - base),
                     headphoneEQ: max(0, percent(eq) - base),
                     directivity: max(0, percent(dv) - base))
    }
}
