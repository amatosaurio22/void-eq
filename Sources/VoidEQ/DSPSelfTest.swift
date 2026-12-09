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
        for room in [false, true] {
            let still = measure(moving: false, room: room), move = measure(moving: true, room: room)
            print(String(format: "sala=%@  quieto=%.5f  moviendo=%.5f  (×%.1f)", room ? "sí" : "no",
                         still, move, move / max(still, 1e-9)))
        }
    }
}
