import SwiftUI

/// Calibración del head tracking: sentido de cada eje y factor por lado,
/// medidos girando la cabeza a ángulos conocidos (rango normal de un cuello).
struct HeadCalibration: Codable, Equatable {
    var yawSign: Double = 1          // +1 si el sensor da yaw positivo al girar a la izquierda
    var pitchSign: Double = 1        // +1 si el sensor da pitch positivo al mirar arriba
    var yawLeft: Double = 1          // factor para giros a la izquierda
    var yawRight: Double = 1
    var pitchUp: Double = 1
    var pitchDown: Double = 1
    var measured: [Double] = []      // grados medidos: izquierda, derecha, arriba, abajo

    static let targetLeft = 90.0, targetRight = 90.0, targetUp = 60.0, targetDown = 50.0

    var isCalibrated: Bool { measured.count == 4 }

    /// Convierte yaw/pitch crudos (relativos al centro, en radianes) a la convención de VOID EQ:
    /// yaw + = izquierda, pitch + = arriba, con el factor de cada lado.
    /// El factor del yaw vale hasta 90°; de ahí a 180° se acomoda para llegar justo a ±180°,
    /// así girar por la espalda (+180° ↔ −180°) no salta aunque cada lado tenga otro factor.
    func apply(yaw: Double, pitch: Double) -> (yaw: Double, pitch: Double) {
        let y = yaw * yawSign, p = pitch * pitchSign
        return (Self.taper(y, y >= 0 ? yawLeft : yawRight), p * (p >= 0 ? pitchUp : pitchDown))
    }

    static func taper(_ y: Double, _ factor: Double) -> Double {
        let half = Double.pi / 2
        let m = min(0.9 * .pi, half / factor)          // ángulo del sensor que equivale a 90°
        let a = abs(y)
        let out = a <= m ? a * factor : half + (min(a, .pi) - m) * half / (.pi - m)
        return y < 0 ? -out : out
    }

    private enum CodingKeys: String, CodingKey { case yawSign, pitchSign, yawLeft, yawRight, pitchUp, pitchDown, measured }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func factor(_ k: CodingKeys) -> Double {
            let v = (try? c.decodeIfPresent(Double.self, forKey: k)) ?? 1
            return v.isFinite ? max(0.4, min(2.5, v)) : 1
        }
        yawSign = ((try? c.decodeIfPresent(Double.self, forKey: .yawSign)) ?? 1) < 0 ? -1 : 1
        pitchSign = ((try? c.decodeIfPresent(Double.self, forKey: .pitchSign)) ?? 1) < 0 ? -1 : 1
        yawLeft = factor(.yawLeft); yawRight = factor(.yawRight)
        pitchUp = factor(.pitchUp); pitchDown = factor(.pitchDown)
        measured = (try? c.decodeIfPresent([Double].self, forKey: .measured)) ?? []
    }
}

/// Pasos del asistente de calibración.
enum CalibrationStep: Int, CaseIterable {
    case center, left, right, up, down

    var title: String {
        switch self {
        case .center: return "FRENTE"
        case .left: return "IZQUIERDA"
        case .right: return "DERECHA"
        case .up: return "ARRIBA"
        case .down: return "ABAJO"
        }
    }

    var instruction: String {
        switch self {
        case .center: return "MIRÁ AL FRENTE Y QUEDATE QUIETO"
        case .left: return "GIRÁ LA CABEZA A LA IZQUIERDA ~90° Y SOSTENÉ"
        case .right: return "GIRÁ LA CABEZA A LA DERECHA ~90° Y SOSTENÉ"
        case .up: return "MIRÁ HACIA ARRIBA ~60° Y SOSTENÉ"
        case .down: return "MIRÁ HACIA ABAJO ~50° Y SOSTENÉ"
        }
    }

    var target: Double {
        switch self {
        case .center: return 0
        case .left: return HeadCalibration.targetLeft
        case .right: return HeadCalibration.targetRight
        case .up: return HeadCalibration.targetUp
        case .down: return HeadCalibration.targetDown
        }
    }

    var isYaw: Bool { self == .left || self == .right }
}

/// Lógica del asistente, independiente de la UI para poder probarla.
struct CalibrationSession {
    private(set) var step: CalibrationStep = .center
    private(set) var hold: Double = 0             // 0…1 progreso de "sostené"
    private(set) var live: Double = 0             // grados en el eje del paso (magnitud)
    private(set) var note = ""
    private(set) var result: HeadCalibration?
    private(set) var centerReady = false           // el paso FRENTE terminó: hay que fijar el centro

    private var anchor: (yaw: Double, pitch: Double)?
    private var holdStart: Double?
    private var captured: [CalibrationStep: Double] = [:]
    private var passedCenter = false               // volvió al frente después del paso anterior

    static let centerHold = 1.5, directionHold = 1.2
    static let minYaw = 25.0, minPitch = 18.0, stillTolerance = 3.0

    /// yaw/pitch en grados, crudos y relativos al centro actual. `time` en segundos.
    mutating func feed(yaw: Double, pitch: Double, time: Double) {
        guard result == nil else { return }
        centerReady = false
        let axis = step.isYaw ? yaw : pitch
        live = step == .center ? max(abs(yaw), abs(pitch)) : abs(axis)

        // ¿Está en una posición válida para este paso?
        var valid = true
        switch step {
        case .center:
            valid = true
        case .left, .up:
            valid = abs(axis) >= (step.isYaw ? Self.minYaw : Self.minPitch)
        case .right, .down:
            let first = captured[step == .right ? .left : .up] ?? 0
            let far = abs(axis) >= (step.isYaw ? Self.minYaw : Self.minPitch)
            // Tiene que ir para el lado contrario del primer giro de ese eje.
            valid = far && axis * first < 0
            if !far { passedCenter = true }
            note = far && axis * first > 0 && passedCenter ? "ESE ES EL OTRO LADO" : ""
        }
        guard valid else { reset(); return }

        // ¿Está quieto?
        if let a = anchor, abs(yaw - a.yaw) <= Self.stillTolerance, abs(pitch - a.pitch) <= Self.stillTolerance {
            let needed = step == .center ? Self.centerHold : Self.directionHold
            hold = min(1, (time - (holdStart ?? time)) / needed)
            if hold >= 1 { complete(axis: axis) }
        } else {
            anchor = (yaw, pitch)
            holdStart = time
            hold = 0
        }
    }

    private mutating func reset() {
        anchor = nil; holdStart = nil; hold = 0
    }

    private mutating func complete(axis: Double) {
        note = ""
        if step == .center {
            centerReady = true
        } else {
            captured[step] = axis
        }
        reset()
        if let next = CalibrationStep(rawValue: step.rawValue + 1) {
            step = next
            passedCenter = false
        } else {
            result = Self.build(captured)
        }
    }

    static func build(_ c: [CalibrationStep: Double]) -> HeadCalibration {
        let l = c[.left] ?? targetDefault(.left), r = c[.right] ?? -targetDefault(.left)
        let u = c[.up] ?? targetDefault(.up), d = c[.down] ?? -targetDefault(.up)
        func f(_ target: Double, _ measured: Double) -> Double { max(0.4, min(2.5, target / max(1, abs(measured)))) }
        var cal = HeadCalibration()
        cal.yawSign = l >= 0 ? 1 : -1
        cal.pitchSign = u >= 0 ? 1 : -1
        cal.yawLeft = f(HeadCalibration.targetLeft, l)
        cal.yawRight = f(HeadCalibration.targetRight, r)
        cal.pitchUp = f(HeadCalibration.targetUp, u)
        cal.pitchDown = f(HeadCalibration.targetDown, d)
        cal.measured = [abs(l), abs(r), abs(u), abs(d)]
        return cal
    }

    private static func targetDefault(_ s: CalibrationStep) -> Double { s.target }
}

/// Pantalla del asistente.
struct CalibrationView: View {
    @ObservedObject var head: HeadTracker
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                DotMatrixText(text: "CALIBRAR", dot: 3.5, gap: 1.5)
                Spacer()
                Pill(text: head.calSession?.result != nil ? "CERRAR" : "CANCELAR") {
                    head.cancelCalibration(); onDone()
                }
            }
            if let session = head.calSession {
                if let result = session.result {
                    summary(result)
                } else {
                    progress(session)
                }
            } else if !head.connected {
                Text("CONECTÁ LOS AURICULARES Y PRENDÉ HEAD TRACKING")
                    .font(NT.mono(10)).foregroundStyle(NT.dim)
            }
        }
        .padding(26)
        .frame(width: 520, height: 470, alignment: .top)
        .background(NT.bg)
        .preferredColorScheme(.dark)
        .onAppear { head.startCalibration() }
        .onDisappear { head.cancelCalibration() }
    }

    private func progress(_ s: CalibrationSession) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                ForEach(CalibrationStep.allCases, id: \.rawValue) { st in
                    VStack(spacing: 6) {
                        Circle().fill(st.rawValue < s.step.rawValue ? Color.white : (st == s.step ? NT.red : NT.faint))
                            .frame(width: 8, height: 8)
                        Text(st.title).font(NT.mono(7)).tracking(1)
                            .foregroundStyle(st == s.step ? .white : NT.dim)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            CalibrationGauge(step: s.step, live: s.live, hold: s.hold)
                .frame(height: 190)
            Text(s.step.instruction).font(NT.mono(12, .bold)).tracking(1.5).foregroundStyle(.white)
            Text(s.note.isEmpty ? (s.step == .center ? "SE FIJA EL CENTRO" : "HASTA DONDE TE QUEDE CÓMODO · NO HACE FALTA LLEGAR EXACTO") : s.note)
                .font(NT.mono(8)).tracking(1).foregroundStyle(s.note.isEmpty ? NT.dim : NT.red)
        }
    }

    private func summary(_ c: HeadCalibration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("CALIBRACIÓN GUARDADA").font(NT.mono(12, .bold)).tracking(1.5)
            let rows: [(String, Double, Double, Double)] = [
                ("IZQUIERDA", c.measured[0], HeadCalibration.targetLeft, c.yawLeft),
                ("DERECHA", c.measured[1], HeadCalibration.targetRight, c.yawRight),
                ("ARRIBA", c.measured[2], HeadCalibration.targetUp, c.pitchUp),
                ("ABAJO", c.measured[3], HeadCalibration.targetDown, c.pitchDown),
            ]
            ForEach(rows, id: \.0) { r in
                HStack {
                    Text(r.0).font(NT.mono(10, .medium)).tracking(1).frame(width: 110, alignment: .leading)
                    Text("SENSOR \(Int(r.1.rounded()))°").font(NT.mono(10)).foregroundStyle(NT.dim)
                        .frame(width: 120, alignment: .leading)
                    Text("→ \(Int(r.2))°").font(NT.mono(10)).foregroundStyle(NT.dim).frame(width: 60, alignment: .leading)
                    Spacer()
                    Text(String(format: "×%.2f", r.3)).font(NT.mono(10, .bold))
                        .foregroundStyle(abs(r.3 - 1) > 0.15 ? NT.red : .white)
                }
                Rectangle().fill(NT.line).frame(height: 1)
            }
            Text("SENTIDO: GIRO \(c.yawSign > 0 ? "NORMAL" : "INVERTIDO") · ALTURA \(c.pitchSign > 0 ? "NORMAL" : "INVERTIDA")")
                .font(NT.mono(8)).tracking(1).foregroundStyle(NT.dim)
            Text("INTENSIDAD GIRO AL 100%: LA ESCENA QUEDA QUIETA EN LA SALA")
                .font(NT.mono(8)).tracking(1).foregroundStyle(NT.dim)
            HStack {
                Pill(text: "REPETIR") { head.startCalibration() }
                Spacer()
                Pill(text: "LISTO", selected: true) { onDone() }
            }
            .padding(.top, 6)
        }
    }
}

/// Para las capturas del README.
enum CalibrationPreview {
    static func screen(step: CalibrationStep, live: Double, hold: Double) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            DotMatrixText(text: "CALIBRAR", dot: 3.5, gap: 1.5)
            CalibrationGauge(step: step, live: live, hold: hold).frame(height: 190)
            Text(step.instruction).font(NT.mono(12, .bold)).tracking(1.5).foregroundStyle(.white)
        }
        .padding(26).frame(width: 520, height: 330, alignment: .top).background(NT.bg)
    }
}

/// Indicador dot-matrix: arco con el ángulo actual, el objetivo y el progreso de "sostené".
private struct CalibrationGauge: View {
    let step: CalibrationStep
    let live: Double
    let hold: Double

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height - 18)
            let r = min(size.width / 2 - 20, size.height - 34)
            func dot(_ p: CGPoint, _ d: CGFloat, _ col: Color) {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(col))
            }
            // Arco de -100° a +100°: horizontal para giros, de lado para arriba/abajo.
            func point(_ deg: Double, _ rr: CGFloat) -> CGPoint {
                let a = deg * .pi / 180
                return CGPoint(x: c.x + CGFloat(sin(a)) * rr, y: c.y - CGFloat(cos(a)) * rr)
            }
            let dir: Double = (step == .left || step == .down) ? -1 : 1
            for i in stride(from: -100.0, through: 100.0, by: 4) {
                dot(point(i, r), 3, Color(white: 0.2))
            }
            if step != .center {
                for i in stride(from: 0.0, through: step.target, by: 4) { dot(point(dir * i, r), 3, Color(white: 0.45)) }
                dot(point(dir * step.target, r), 9, .white)
            }
            // Cabeza y aguja con el ángulo actual
            let shown = step == .center ? 0 : dir * min(live, 110)
            var t: CGFloat = 18
            while t < r - 8 { dot(point(shown, t), 4, NT.red); t += 9 }
            dot(point(shown, r), 12, NT.red)
            dot(c, 22, .white)
            // Progreso de "sostené"
            let n = 40
            for i in 0..<n {
                let on = Double(i) / Double(n) < hold
                let x = CGFloat(i) / CGFloat(n - 1) * (size.width - 40) + 20
                dot(CGPoint(x: x, y: size.height - 2), 3, on ? NT.red : Color(white: 0.15))
            }
            ctx.draw(Text("\(Int(live.rounded()))°").font(NT.mono(22, .bold)).foregroundColor(.white),
                     at: CGPoint(x: c.x, y: c.y - r * 0.45))
        }
    }
}
