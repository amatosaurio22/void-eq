import Foundation

/// Archivos que vienen en Resources/ (en la app) o en la carpeta del repo (al probar con swift build).
enum ResourceFiles {
    static func url(_ name: String, _ ext: String) -> URL? {
        if let u = Bundle.main.url(forResource: name, withExtension: ext) { return u }
        let file = "\(name).\(ext)"
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["VOIDEQ_RESOURCES"] {
            candidates.append(URL(fileURLWithPath: env).appendingPathComponent(file))
        }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        candidates.append(exe.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/\(file)"))
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/\(file)"))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// HRTF medidas (SADIE II, University of York, Apache 2.0) en una grilla regular:
/// azimut cada 5° (+ = derecha), elevación −90…90 cada 10°, 160 coeficientes por oído a 48 kHz,
/// con ecualización de campo difuso. Ver Resources/README-HRTF.md.
final class HRTFSet: @unchecked Sendable {
    static let shared: HRTFSet? = HRTFSet.load()

    let taps: Int
    let nAz: Int, nEl: Int
    let azStep: Float, elMin: Float, elStep: Float
    /// [el][az][oído][coef] con los coeficientes al revés (para un producto punto con la historia).
    private let data: UnsafeMutablePointer<Float>
    /// Filtro de frente (0°, 0°), también al revés: base para INTENSIDAD 3D por debajo de 100 %.
    let front: UnsafeMutablePointer<Float>

    private init(taps: Int, nAz: Int, nEl: Int, azStep: Float, elMin: Float, elStep: Float,
                 data: UnsafeMutablePointer<Float>) {
        self.taps = taps; self.nAz = nAz; self.nEl = nEl
        self.azStep = azStep; self.elMin = elMin; self.elStep = elStep
        self.data = data
        front = .allocate(capacity: 2 * taps)
        front.initialize(repeating: 0, count: 2 * taps)
        fill(azimuth: 0, elevation: 0, into: front)
    }

    deinit { data.deallocate(); front.deallocate() }

    private static func load() -> HRTFSet? {
        guard let url = ResourceFiles.url("hrtf-sadie-d2", "bin"),
              let d = try? Data(contentsOf: url), d.count > 32 else { return nil }
        return d.withUnsafeBytes { raw -> HRTFSet? in
            guard raw.load(fromByteOffset: 0, as: UInt32.self) == 0x5248_5156 else { return nil }   // "VQHR"
            let u = { (o: Int) in Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))) }
            let f = { (o: Int) in Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))) }
            guard u(4) == 1 else { return nil }
            let taps = u(8), nAz = u(12), nEl = u(16)
            let count = nEl * nAz * 2 * taps
            guard taps % 8 == 0, taps <= 256, d.count >= 32 + count * 2 else { return nil }
            let buf = UnsafeMutablePointer<Float>.allocate(capacity: count)
            for filter in 0..<(nEl * nAz * 2) {
                for k in 0..<taps {
                    let bits = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 32 + (filter * taps + k) * 2, as: UInt16.self))
                    buf[filter * taps + (taps - 1 - k)] = Float(Float16(bitPattern: bits))
                }
            }
            return HRTFSet(taps: taps, nAz: nAz, nEl: nEl, azStep: f(20), elMin: f(24), elStep: f(28), data: buf)
        }
    }

    /// Filtro de los dos oídos para una dirección local (radianes), interpolando las 4 más cercanas.
    /// Escribe 2·taps valores (izquierdo y después derecho), al revés.
    func fill(azimuth: Float, elevation: Float, into out: UnsafeMutablePointer<Float>) {
        var az = azimuth * 180 / .pi
        az = az.truncatingRemainder(dividingBy: 360); if az < 0 { az += 360 }
        let el = max(elMin, min(elMin + elStep * Float(nEl - 1), elevation * 180 / .pi))
        let fa = az / azStep, fe = (el - elMin) / elStep
        let a0 = Int(fa) % nAz, a1 = (a0 + 1) % nAz
        let e0 = min(nEl - 1, Int(fe)), e1 = min(nEl - 1, e0 + 1)
        let ta = fa - Float(Int(fa)), te = fe - Float(e0)
        let w00 = (1 - ta) * (1 - te), w01 = ta * (1 - te), w10 = (1 - ta) * te, w11 = ta * te
        let n = 2 * taps
        let p00 = data + (e0 * nAz + a0) * n, p01 = data + (e0 * nAz + a1) * n
        let p10 = data + (e1 * nAz + a0) * n, p11 = data + (e1 * nAz + a1) * n
        for k in 0..<n { out[k] = w00 * p00[k] + w01 * p01[k] + w10 * p10[k] + w11 * p11[k] }
    }

    @inline(__always) static func dot(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ n: Int) -> Float {
        var acc = SIMD8<Float>(repeating: 0)
        let ra = UnsafeRawPointer(a), rb = UnsafeRawPointer(b)
        var i = 0
        while i < n {
            acc += ra.loadUnaligned(fromByteOffset: i * 4, as: SIMD8<Float>.self)
                 * rb.loadUnaligned(fromByteOffset: i * 4, as: SIMD8<Float>.self)
            i += 8
        }
        return acc.sum()
    }
}

/// Corrección de auriculares de AutoEq (MIT): preamp + filtros PK/LSC/HSC del archivo ParametricEQ.
enum HeadphoneEQ {
    struct Filter { var type: String; var fc: Double; var gain: Double; var q: Double }
    static let sony: (preampDB: Double, filters: [Filter])? = parse("autoeq-sony-wh-1000xm5")

    static func parse(_ name: String) -> (Double, [Filter])? {
        guard let url = ResourceFiles.url(name, "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var pre = 0.0, out: [Filter] = []
        for line in text.split(separator: "\n") {
            let t = line.split(separator: " ").map(String.init)
            if t.first == "Preamp:", t.count >= 2 { pre = Double(t[1]) ?? 0; continue }
            guard t.count >= 12, t[2] == "ON", let i = t.firstIndex(of: "Fc"),
                  let fc = Double(t[i + 1]), let g = t.firstIndex(of: "Gain"), let gain = Double(t[g + 1]),
                  let qi = t.firstIndex(of: "Q"), let q = Double(t[qi + 1]) else { continue }
            out.append(Filter(type: t[3], fc: fc, gain: gain, q: q))
        }
        return out.isEmpty ? nil : (pre, out)
    }

    /// Biquads RBJ (Audio EQ Cookbook) normalizados.
    static func coeffs(_ f: Filter, sr: Double) -> BQ {
        let A = pow(10, f.gain / 40), w0 = 2 * Double.pi * min(f.fc, sr * 0.45) / sr
        let alpha = sin(w0) / (2 * f.q), c = cos(w0)
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch f.type {
        case "LSC":
            let s = 2 * sqrt(A) * alpha
            b0 = A * ((A + 1) - (A - 1) * c + s); b1 = 2 * A * ((A - 1) - (A + 1) * c); b2 = A * ((A + 1) - (A - 1) * c - s)
            a0 = (A + 1) + (A - 1) * c + s; a1 = -2 * ((A - 1) + (A + 1) * c); a2 = (A + 1) + (A - 1) * c - s
        case "HSC":
            let s = 2 * sqrt(A) * alpha
            b0 = A * ((A + 1) + (A - 1) * c + s); b1 = -2 * A * ((A - 1) + (A + 1) * c); b2 = A * ((A + 1) + (A - 1) * c - s)
            a0 = (A + 1) - (A - 1) * c + s; a1 = 2 * ((A - 1) - (A + 1) * c); a2 = (A + 1) - (A - 1) * c - s
        default: // PK
            b0 = 1 + alpha * A; b1 = -2 * c; b2 = 1 - alpha * A
            a0 = 1 + alpha / A; a1 = -2 * c; a2 = 1 - alpha / A
        }
        return BQ(b0: Float(b0 / a0), b1: Float(b1 / a0), b2: Float(b2 / a0), a1: Float(a1 / a0), a2: Float(a2 / a0))
    }
}
