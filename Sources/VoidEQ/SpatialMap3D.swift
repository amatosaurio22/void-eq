import SwiftUI

/// Mapa 3D dot-matrix de la escena espacial.
/// Mundo: +X derecha, +Y arriba, -Z frente (igual que SpatialMath). El oyente está en el origen.
/// Los parlantes quedan fijos en el mundo; la cabeza rota con el head tracking.
struct SpatialMap3D: View {
    let speakers: [VirtualSpeaker]
    let selected: UUID?
    let headYaw: Double
    let headPitch: Double
    let headRoll: Double
    let level: Float
    let enabled: Bool
    var room: RoomAcoustics? = nil
    var props: [SceneProp] = []
    var onSelect: (UUID?) -> Void = { _ in }
    var onMove: (UUID, _ azimuthDeg: Float, _ distance: Float) -> Void = { _, _, _ in }

    @State private var camYaw: Double = 0.55
    @State private var camPitch: Double = 0.62
    @State private var camDistance: Double = 7.2
    @State private var showBounces = true
    @State private var dragMode: DragMode?
    @State private var dragStart = (yaw: 0.0, pitch: 0.0)

    private enum DragMode { case orbit, speaker(UUID) }

    static let floorY = -1.1

    /// Con sala, la cámara se aleja para que entre entera (la sala crece con los parlantes).
    private var roomZoom: Double {
        guard let room else { return 1 }
        let g = RoomGeometry(room: room, speakers: speakers)
        return max(1, (max(g.halfWidth, g.halfLength) + 0.4) / 2.2)
    }

    var body: some View {
        GeometryReader { geo in
            let cam = Camera(yaw: camYaw, pitch: camPitch, distance: camDistance * roomZoom, size: geo.size)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !enabled || (level < 0.002 && !animatingBounces))) { timeline in
                Canvas { ctx, _ in
                    draw(ctx, cam: cam, time: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in drag(v, cam: cam) }
                .onEnded { v in
                    if case .orbit = dragMode,
                       hypot(v.translation.width, v.translation.height) < 3 { onSelect(nil) }
                    dragMode = nil
                })
            .overlay(alignment: .bottomTrailing) { viewButtons.padding(12) }
        }
    }

    // MARK: Controles de vista

    private var viewButtons: some View {
        HStack(spacing: 6) {
            if room != nil { Pill(text: "REBOTES", selected: showBounces) { showBounces.toggle() } }
            Pill(text: "3D") { setView(yaw: 0.55, pitch: 0.62) }
            Pill(text: "ARRIBA") { setView(yaw: 0, pitch: 1.5) }
            Pill(text: "FRENTE") { setView(yaw: .pi, pitch: 0.18) }
            Pill(text: "−") { withAnimation(.easeOut(duration: 0.2)) { camDistance = min(11, camDistance + 1) } }
            Pill(text: "+") { withAnimation(.easeOut(duration: 0.2)) { camDistance = max(3.5, camDistance - 1) } }
        }
    }

    private func setView(yaw: Double, pitch: Double) {
        withAnimation(.easeInOut(duration: 0.35)) { camYaw = yaw; camPitch = pitch }
    }

    // MARK: Interacción

    private func drag(_ v: DragGesture.Value, cam: Camera) {
        if dragMode == nil {
            if let hit = hitTest(v.startLocation, cam: cam) {
                dragMode = .speaker(hit)
                onSelect(hit)
            } else {
                dragMode = .orbit
                dragStart = (camYaw, camPitch)
            }
        }
        switch dragMode {
        case .orbit:
            camYaw = dragStart.yaw - Double(v.translation.width) * 0.008
            camPitch = max(0.08, min(1.52, dragStart.pitch + Double(v.translation.height) * 0.006))
        case .speaker(let id):
            guard let sp = speakers.first(where: { $0.id == id }) else { return }
            let height = Self.position(sp).y
            guard let p = cam.unproject(v.location, onPlaneY: height) else { return }
            let horizontal = hypot(p.x, p.z)
            let elevation = Double(sp.elevation) * .pi / 180
            let distance = horizontal / max(0.2, cos(elevation))
            let azimuth = atan2(p.x, -p.z) * 180 / .pi
            onMove(id, Float((azimuth / 5).rounded() * 5),
                   Float(max(Double(VirtualSpeaker.minDistance), min(Double(VirtualSpeaker.maxDistance), distance))))
        case nil:
            break
        }
    }

    private func hitTest(_ point: CGPoint, cam: Camera) -> UUID? {
        var best: (UUID, Double)?
        for sp in speakers {
            guard let pr = cam.project(Self.position(sp)) else { continue }
            let radius = max(14, sp.band.cabinetSize * cam.focal / pr.depth * 0.8)
            let d = hypot(pr.point.x - point.x, pr.point.y - point.y)
            if d <= radius, best == nil || pr.depth < best!.1 { best = (sp.id, pr.depth) }
        }
        return best?.0
    }

    // MARK: Geometría

    static func position(_ sp: VirtualSpeaker) -> V3 {
        let az = Double(sp.azimuth) * .pi / 180
        let el = Double(sp.elevation) * .pi / 180
        let d = Double(sp.distanceMeters)
        return V3(d * sin(az) * cos(el), d * sin(el), -d * cos(az) * cos(el))
    }

    /// Rotación de la cabeza: yaw + = izquierda (alrededor de +Y), pitch + = arriba (+X), roll alrededor de Z.
    private func rotateHead(_ v: V3) -> V3 {
        let (cy, sy) = (cos(headYaw), sin(headYaw))
        let (cp, sp) = (cos(headPitch), sin(headPitch))
        let (cr, sr) = (cos(headRoll), sin(headRoll))
        var p = V3(v.x * cr - v.y * sr, v.x * sr + v.y * cr, v.z)
        p = V3(p.x, p.y * cp - p.z * sp, p.y * sp + p.z * cp)
        return V3(p.x * cy + p.z * sy, p.y, -p.x * sy + p.z * cy)
    }

    // MARK: Dibujo

    private struct Dot {
        var p: CGPoint
        var depth: Double
        var r: CGFloat
        var color: Color
    }

    private func draw(_ ctx: GraphicsContext, cam: Camera, time: Double) {
        var dots: [Dot] = []
        dots.reserveCapacity(4000)
        func add(_ w: V3, _ size: Double, _ color: Color, minR: CGFloat = 0.6) {
            guard let pr = cam.project(w) else { return }
            let r = max(minR, CGFloat(size * cam.focal / pr.depth))
            dots.append(Dot(p: pr.point, depth: pr.depth, r: r, color: color))
        }
        let lvl = enabled ? min(1, max(0, (20 * log10(max(Double(level), 1e-5)) + 48) / 48)) : 0

        if let room {
            drawRoom(room, cam: cam, add: add)
        } else {
            drawOpenFloor(add: add)
        }

        drawProps(add: add)
        // Parlantes: gabinete de puntos, cono hacia el oyente, sombra y rayo.
        drawSpeakers(add: add, lvl: lvl, time: time)
        if let room, showBounces { drawBounces(room, add: add, time: time) }
        drawHead(cam: cam, add: add)

        // Pintar de atrás hacia adelante.
        dots.sort { $0.depth > $1.depth }
        for d in dots {
            ctx.fill(Path(ellipseIn: CGRect(x: d.p.x - d.r, y: d.p.y - d.r, width: d.r * 2, height: d.r * 2)),
                     with: .color(d.color))
        }
        drawLabels(ctx, cam: cam)
        if let room, showBounces { drawBounceLabels(ctx, room: room, cam: cam) }
    }

    private typealias Adder = (V3, Double, Color, CGFloat) -> Void

    /// Sala: piso dentro de las paredes, alfombra, aristas, techo plano o bombé y muebles.
    private func drawRoom(_ room: RoomAcoustics, cam: Camera, add: Adder) {
        let g = RoomGeometry(room: room, speakers: speakers)
        let W = g.halfWidth, L = g.halfLength, fy = g.floorY, cy = g.ceilingY
        let edge = Color.white.opacity(0.4)
        // Piso
        var x = -W
        while x <= W + 1e-6 {
            var z = -L
            while z <= L + 1e-6 {
                add(V3(x, fy, z), 0.011, .white.opacity(0.16), 0.5)
                z += 0.25
            }
            x += 0.25
        }
        // Alfombra: trama más densa bajo el oyente.
        if room.carpet {
            let cw = min(W - 0.4, 1.6), cl = min(L - 0.4, 2.0)
            var ax = -cw
            while ax <= cw + 1e-6 {
                var az = -cl
                while az <= cl + 1e-6 {
                    let border = abs(abs(ax) - cw) < 0.06 || abs(abs(az) - cl) < 0.06
                    add(V3(ax, fy + 0.01, az), border ? 0.014 : 0.01,
                        border ? NT.red.opacity(0.7) : .white.opacity(0.3), 0.6)
                    az += 0.125
                }
                ax += 0.125
            }
        }
        func line(_ a: V3, _ b: V3, _ step: Double = 0.12, _ c: Color = edge, _ size: Double = 0.012) {
            let len = (b - a).length
            let n = max(1, Int(len / step))
            for i in 0...n { add(a + (b - a) * (Double(i) / Double(n)), size, c, 0.6) }
        }
        // Corte arquitectónico: las paredes del lado de la cámara no se dibujan,
        // así la sala se ve como una maqueta abierta y no tapa los parlantes.
        let corners = [V3(-W, 0, -L), V3(W, 0, -L), V3(W, 0, L), V3(-W, 0, L)]
        // Pared i va de corners[i] a corners[i+1]: frente, derecha, atrás, izquierda.
        let p = cam.position
        let far = [p.z > -L, p.x < W, p.z < L, p.x > -W]
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            line(V3(a.x, fy, a.z), V3(b.x, fy, b.z))
            if far[i] || far[(i + 3) % 4] { line(V3(a.x, fy, a.z), V3(a.x, cy, a.z)) }
            guard far[i] else { continue }
            // Trama tenue sobre las paredes del fondo.
            let len = (b - a).length
            let n = Int(len / 0.5)
            var yy = fy + 0.5
            while yy < cy - 0.1 {
                for k in 1..<max(2, n) {
                    let q = a + (b - a) * (Double(k) / Double(n))
                    add(V3(q.x, yy, q.z), 0.009, .white.opacity(0.1), 0.4)
                }
                yy += 0.5
            }
        }
        // Techo
        if room.vaulted {
            // Bóveda: arcos transversales, más alto en el centro.
            let rise = 0.6
            var z = -L
            while z <= L + 1e-6 {
                defer { z += L / 2 }
                // El arco pegado a la pared cercana a la cámara se omite (corte).
                if (z < -L + 0.01 && !far[0]) || (z > L - 0.01 && !far[2]) { continue }
                let n = 28
                for i in 0...n {
                    let t = Double(i) / Double(n)
                    let xx = -W + 2 * W * t
                    add(V3(xx, cy + rise * sin(.pi * t), z), 0.011, .white.opacity(0.32), 0.6)
                }
            }
            for i in 0..<4 where far[i] { let a = corners[i], b = corners[(i + 1) % 4]
                line(V3(a.x, cy, a.z), V3(b.x, cy, b.z), 0.2, edge.opacity(0.6)) }
            line(V3(0, cy + rise, -L), V3(0, cy + rise, L), 0.15, .white.opacity(0.3))
        } else {
            for i in 0..<4 where far[i] {
                let a = corners[i], b = corners[(i + 1) % 4]
                line(V3(a.x, cy, a.z), V3(b.x, cy, b.z))
            }
        }
        // Muebles: sillón detrás del oyente y biblioteca contra la pared derecha.
        if room.furnished && props.isEmpty {
            func box(_ a: V3, _ b: V3) {
                let xs = [a.x, b.x], ys = [a.y, b.y], zs = [a.z, b.z]
                for yy in ys { for zz in zs { line(V3(a.x, yy, zz), V3(b.x, yy, zz), 0.08, Color(white: 0.55)) } }
                for xx in xs { for zz in zs { line(V3(xx, a.y, zz), V3(xx, b.y, zz), 0.08, Color(white: 0.55)) } }
                for xx in xs { for yy in ys { line(V3(xx, yy, a.z), V3(xx, yy, b.z), 0.08, Color(white: 0.55)) } }
            }
            box(V3(-0.9, fy, 0.45), V3(0.9, fy + 0.45, 1.25))                // sillón
            box(V3(-0.9, fy + 0.45, 1.05), V3(0.9, fy + 0.85, 1.25))         // respaldo
            box(V3(W - 0.35, fy, -1.2), V3(W - 0.02, fy + 1.9, 0.4))         // biblioteca
            box(V3(-W + 0.05, fy, 1.4), V3(-W + 0.6, fy + 0.7, 2.2))         // mueble bajo
        }
        // Eje frontal
        var f = 0.3
        while f <= L - 0.1 { add(V3(0, fy, -f), 0.016, NT.red.opacity(0.55), 0.6); f += 0.1 }
    }

    /// Decorado de la escena (consola, monitor, órgano, butacas, escenario…). No suena.
    private func drawProps(add: Adder) {
        let ink = Color(white: 0.62), dim = Color(white: 0.4)
        func v(_ p: SIMD3<Double>) -> V3 { V3(p.x, p.y, p.z) }
        func line(_ a: V3, _ b: V3, _ step: Double, _ c: Color, _ size: Double) {
            let n = max(1, Int((b - a).length / step))
            for i in 0...n { add(a + (b - a) * (Double(i) / Double(n)), size, c, 0.5) }
        }
        // Paso de puntos según el tamaño: los objetos grandes (escenario, butacas) no se llenan de puntos.
        func step(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            max(0.05, min(0.2, max(abs(b.x - a.x), abs(b.z - a.z)) / 40))
        }
        for prop in props {
            switch prop {
            case .box(let a, let b):
                let st = step(a, b)
                for yy in [a.y, b.y] { for zz in [a.z, b.z] { line(V3(a.x, yy, zz), V3(b.x, yy, zz), st, ink, 0.011) } }
                for xx in [a.x, b.x] { for zz in [a.z, b.z] { line(V3(xx, a.y, zz), V3(xx, b.y, zz), st, ink, 0.011) } }
                for xx in [a.x, b.x] { for yy in [a.y, b.y] { line(V3(xx, yy, a.z), V3(xx, yy, b.z), st, ink, 0.011) } }
            case .panel(let a, let b):
                // Superficie llena con un leve brillo; el borde más marcado.
                let st = max(0.06, step(a, b) * 1.4)
                let flatY = abs(b.y - a.y) < 1e-6
                let u = flatY ? V3(b.x - a.x, 0, 0) : (abs(b.x - a.x) > abs(b.z - a.z) ? V3(b.x - a.x, 0, 0) : V3(0, 0, b.z - a.z))
                let w = flatY ? V3(0, 0, b.z - a.z) : V3(0, b.y - a.y, 0)
                let nu = max(2, Int(u.length / st)), nw = max(2, Int(w.length / st))
                for i in 0...nu {
                    for j in 0...nw {
                        let edge = i == 0 || j == 0 || i == nu || j == nw
                        let p = v(a) + u * (Double(i) / Double(nu)) + w * (Double(j) / Double(nw))
                        add(p, edge ? 0.013 : 0.011, edge ? .white.opacity(0.85) : Color(white: 0.75).opacity(0.35 + 0.15 * sin(Double(i + j))), 0.5)
                    }
                }
            case .keys(let a, let b):
                // Teclas blancas a lo largo del lado mayor, negras en el patrón 2-3.
                let alongZ = abs(b.z - a.z) > abs(b.x - a.x)
                let len = alongZ ? b.z - a.z : b.x - a.x
                let n = max(7, Int(abs(len) / 0.023))
                let black: Set<Int> = [0, 1, 3, 4, 5]
                for k in 0...n {
                    let t = Double(k) / Double(n)
                    let p0 = alongZ ? V3(a.x, b.y, a.z + len * t) : V3(a.x + len * t, b.y, a.z)
                    let p1 = alongZ ? V3(b.x, b.y, a.z + len * t) : V3(a.x + len * t, b.y, b.z)
                    line(p0, p1, 0.03, .white.opacity(0.8), 0.008)
                    if k < n && black.contains(k % 7) {
                        let m = p0 + (p1 - p0) * 0.6
                        let q = alongZ ? V3(0, 0, len / Double(n) * 0.5) : V3(len / Double(n) * 0.5, 0, 0)
                        add(m + q + V3(0, 0.012, 0), 0.012, Color(white: 0.15), 0.6)
                    }
                }
            case .faders(let a, let b):
                // Grilla de perillas y una fila de faders rojos.
                let flatY = abs(b.y - a.y) < 0.1
                let cols = max(3, Int(max(abs(b.x - a.x), flatY ? 0 : abs(b.z - a.z)) / 0.06))
                let rows = 4
                for c in 0...cols {
                    let t = Double(c) / Double(cols)
                    for r in 0...rows {
                        let s = Double(r) / Double(rows)
                        let p: V3 = flatY
                            ? V3(a.x + (b.x - a.x) * t, b.y + 0.004, a.z + (b.z - a.z) * s)
                            : V3(a.x, a.y + (b.y - a.y) * s, a.z + (b.z - a.z) * t)
                        let fader = r == rows
                        add(p, fader ? 0.012 : 0.009, fader ? NT.red.opacity(0.85) : dim, 0.5)
                    }
                }
            case .line(let a, let b):
                line(v(a), v(b), 0.06, ink, 0.012)
            }
        }
    }

    private func drawOpenFloor(add: Adder) {
        // Piso: grilla de puntos que se desvanece con la distancia.
        let step = 0.25
        var x = -3.5
        while x <= 3.5 {
            var z = -3.5
            while z <= 3.5 {
                let r = hypot(x, z)
                if r <= 3.5 {
                    add(V3(x, Self.floorY, z), 0.011, .white.opacity(0.22 * (1 - r / 3.8)), 0.5)
                }
                z += step
            }
            x += step
        }
        // Anillos de distancia (1, 2 y 3 m) y eje frontal.
        for ring in [1.0, 2.0, 3.0] {
            let n = Int(2 * .pi * ring / 0.07)
            for i in 0..<n {
                let a = Double(i) / Double(n) * 2 * .pi
                add(V3(ring * sin(a), Self.floorY, -ring * cos(a)), 0.013, .white.opacity(0.38), 0.7)
            }
        }
        var f = 0.3
        while f <= 3.4 { add(V3(0, Self.floorY, -f), 0.016, NT.red.opacity(0.55), 0.6); f += 0.1 }
    }

    private func drawSpeakers(add: Adder, lvl: Double, time: Double) {
        for sp in speakers {
            let isSel = sp.id == selected
            let base: Color = !enabled || sp.muted ? Color(white: 0.32) : (isSel ? NT.red : .white)
            let c = Self.position(sp)
            let size = sp.band.cabinetSize
            let n = sp.band == .subwoofer ? 5 : 4
            let az = Double(sp.azimuth + sp.aim) * .pi / 180
            // Base local del gabinete: frente mirando al oyente, girado según su orientación.
            let fwd = V3(-sin(az), 0, cos(az))      // hacia el origen (en planta)
            let right = V3(cos(az), 0, sin(az))
            let up = V3(0, 1, 0)
            let half = size / 2
            for i in 0..<n { for j in 0..<n { for k in 0..<n {
                let onSurface = i == 0 || j == 0 || k == 0 || i == n - 1 || j == n - 1 || k == n - 1
                guard onSurface else { continue }
                let u = (Double(i) / Double(n - 1) - 0.5) * size
                let v = (Double(j) / Double(n - 1) - 0.5) * size * (sp.band == .tweeter ? 0.8 : 1.3)
                let w = (Double(k) / Double(n - 1) - 0.5) * size
                let p = c + right * u + up * v + fwd * w
                add(p, 0.016, base.opacity(k == n - 1 ? 1 : 0.55), 0.6)
            } } }
            // Cono: anillo en la cara frontal.
            let coneN = 14
            for i in 0..<coneN {
                let a = Double(i) / Double(coneN) * 2 * .pi
                let p = c + fwd * (half + 0.01) + right * (cos(a) * half * 0.55) + up * (sin(a) * half * 0.55)
                add(p, 0.013, isSel ? .white : NT.red.opacity(sp.muted || !enabled ? 0.3 : 0.9), 0.6)
            }
            // Columna al piso y sombra.
            var y = Self.floorY
            while y < c.y - half * 1.3 { add(V3(c.x, y, c.z), 0.008, base.opacity(0.3), 0.6); y += 0.08 }
            for i in 0..<16 {
                let a = Double(i) / 16 * 2 * .pi
                add(V3(c.x + cos(a) * half, Self.floorY, c.z + sin(a) * half), 0.01, base.opacity(0.4), 0.6)
            }
            // Rayo hacia la cabeza, con pulsos que viajan según el nivel de audio.
            let toHead = V3(0, 0, 0) - c
            let len = toHead.length
            let rayDots = Int(len / 0.09)
            for i in 1..<max(2, rayDots) {
                let t = Double(i) / Double(rayDots)
                let phase = (t - time * 0.9).truncatingRemainder(dividingBy: 0.25)
                let pulse = lvl > 0 && !sp.muted && abs(phase) < 0.03 ? lvl : 0
                add(c + toHead * t, 0.009 + pulse * 0.012, base.opacity(0.12 + pulse * 0.7), 0.6)
            }
        }

    }

    // MARK: Rebotes en piso y techo

    private var animatingBounces: Bool { room != nil && showBounces && selected != nil }

    private struct Bounce {
        let id: UUID
        let isFloor: Bool
        let source: V3, point: V3
        let d1: Double, d2: Double, delayMs: Double
        let gainDB: Double, cutoffHz: Double, material: String
    }

    /// Fuente imagen espejada en el piso y en el techo; la recta oyente→imagen corta el plano en el punto de rebote.
    private func bounces(_ room: RoomAcoustics) -> [Bounce] {
        let g = RoomGeometry(room: room, speakers: speakers)
        let ceiling = room.vaulted ? g.ceilingY + 0.6 : g.ceilingY      // mismo plano que usa el DSP
        let mix = pow(10, Double(room.mixDB) / 20) * 2.6                // misma calibración que el DSP
        let floorSurface = room.carpet ? (0.42, 1400.0, "ALFOMBRA") : (0.7, 11000.0, "PISO DURO")
        let ceilingSurface = room.vaulted ? (0.5, 6000.0, "TECHO BOMBÉ") : (0.6, 8000.0, "TECHO PLANO")
        var out: [Bounce] = []
        for sp in speakers where !sp.muted {
            let s = Self.position(sp)
            for (isFloor, plane) in [(true, g.floorY), (false, ceiling)] {
                let image = V3(s.x, 2 * plane - s.y, s.z)
                let t = plane / image.y
                guard t > 0, t < 1 else { continue }
                let p = image * t
                let d1 = (p - s).length, d2 = p.length, direct = max(0.3, s.length)
                let surface = isFloor ? floorSurface : ceilingSurface
                // Nivel del rebote respecto del directo: mezcla × absorción × distancia extra.
                let gainDB = 20 * log10(mix * surface.0 * direct / max(direct, d1 + d2))
                out.append(Bounce(id: sp.id, isFloor: isFloor, source: s, point: p, d1: d1, d2: d2,
                                  delayMs: (d1 + d2 - direct) / 343 * 1000, gainDB: gainDB,
                                  cutoffHz: surface.1, material: surface.2))
            }
        }
        return out
    }

    private func drawBounces(_ room: RoomAcoustics, add: Adder, time: Double) {
        let speed = 2.4, spacing = 4.8          // cámara lenta: un frente de onda cada 2 s
        for b in bounces(room) {
            let focus = b.id == selected
            let col: Color = b.isFloor ? NT.red : .white
            let alpha = focus ? 0.75 : (selected != nil ? 0.05 : 0.16)
            for (a, c) in [(b.source, b.point), (b.point, V3(0, 0, 0))] {
                let n = max(1, Int((c - a).length / 0.07))
                for i in 0...n { add(a + (c - a) * (Double(i) / Double(n)), focus ? 0.012 : 0.008, col.opacity(alpha), focus ? 0.9 : 0.6) }
            }
            guard focus else { continue }
            let total = b.d1 + b.d2
            let phase = (time * speed).truncatingRemainder(dividingBy: spacing)
            var s0 = phase
            while s0 <= total {
                for k in 0..<4 {
                    let s = s0 - Double(k) * 0.06
                    guard s >= 0 else { continue }
                    let pt = s <= b.d1 ? b.source + (b.point - b.source) * (s / b.d1) : b.point * (1 - (s - b.d1) / b.d2)
                    add(pt, 0.036 - Double(k) * 0.007, col.opacity(1 - Double(k) * 0.22), 1.6)
                }
                s0 += spacing
            }
            // Onda sobre la superficie cuando el frente la toca.
            var age = (phase - b.d1).truncatingRemainder(dividingBy: spacing)
            if age < 0 { age += spacing }
            age /= speed
            if age < 0.9 {
                let r = 0.05 + age * 0.45
                for i in 0..<22 {
                    let a = Double(i) / 22 * 2 * .pi
                    add(b.point + V3(cos(a) * r, 0, sin(a) * r), 0.014, col.opacity(0.9 * (1 - age / 0.9)), 0.9)
                }
            }
            add(b.point, 0.02, col.opacity(0.9), 0.6)
        }
    }

    private func drawBounceLabels(_ ctx: GraphicsContext, room: RoomAcoustics, cam: Camera) {
        guard selected != nil else { return }
        for b in bounces(room) where b.id == selected {
            guard let pr = cam.project(b.point) else { continue }
            let y = pr.point.y + (b.isFloor ? 16 : -22)
            let text = "\(b.isFloor ? "PISO" : "TECHO")  +\(String(format: "%.1f", b.delayMs)) MS  "
                + String(format: "%.1f", b.gainDB).replacingOccurrences(of: "-", with: "−") + " DB"
            ctx.draw(Text(text).font(NT.mono(8, .bold)).foregroundColor(b.isFloor ? NT.red : .white),
                     at: CGPoint(x: pr.point.x, y: y))
            let khz = b.cutoffHz >= 10000 ? String(format: "%.0f", b.cutoffHz / 1000) : String(format: "%.1f", b.cutoffHz / 1000)
            ctx.draw(Text("\(b.material) · AGUDOS HASTA \(khz) KHZ").font(NT.mono(7)).foregroundColor(NT.dim),
                     at: CGPoint(x: pr.point.x, y: y + 11))
        }
    }

    private func drawHead(cam: Camera, add: Adder) {
        // Cabeza: esfera de puntos sombreada, nariz roja y orejas.
        let headR = 0.17
        let toCam = cam.position.normalized
        let count = 220
        for i in 0..<count {
            let yv = 1 - 2 * (Double(i) + 0.5) / Double(count)
            let rad = sqrt(1 - yv * yv)
            let th = Double(i) * 2.399963
            let nrm = rotateHead(V3(cos(th) * rad, yv, sin(th) * rad))
            let shade = 0.25 + 0.75 * max(0, nrm.dot(toCam))
            add(nrm * headR, 0.012, .white.opacity(shade), 0.6)
        }
        var t = headR
        while t < 0.55 { add(rotateHead(V3(0, 0, -t)), 0.016, NT.red, 0.6); t += 0.04 }
        for side in [-1.0, 1.0] { add(rotateHead(V3(side * (headR + 0.03), 0, 0)), 0.03, Color(white: 0.7), 0.6) }

    }

    private func drawLabels(_ ctx: GraphicsContext, cam: Camera) {
        // Etiquetas (siempre arriba).
        for (text, w) in [("FRENTE", V3(0, Self.floorY, -3.75)), ("ATRÁS", V3(0, Self.floorY, 3.75)),
                          ("IZQ", V3(-3.75, Self.floorY, 0)), ("DER", V3(3.75, Self.floorY, 0)),
                          ("1M", V3(0.7, Self.floorY, -0.75)), ("2M", V3(1.42, Self.floorY, -1.45)),
                          ("3M", V3(2.13, Self.floorY, -2.15))] {
            guard let pr = cam.project(w) else { continue }
            ctx.draw(Text(text).font(NT.mono(8)).foregroundColor(Color(white: 0.45)), at: pr.point)
        }
        for sp in speakers {
            let c = Self.position(sp)
            guard let pr = cam.project(c + V3(0, sp.band.cabinetSize * 0.9 + 0.08, 0)) else { continue }
            let isSel = sp.id == selected
            ctx.draw(Text(sp.name.uppercased()).font(NT.mono(9, .bold))
                        .foregroundColor(isSel ? NT.red : (sp.muted ? Color(white: 0.4) : .white)),
                     at: CGPoint(x: pr.point.x, y: pr.point.y - 6))
            ctx.draw(Text("\(sp.channel.rawValue) · \(sp.band.short)").font(NT.mono(7))
                        .foregroundColor(Color(white: 0.5)),
                     at: CGPoint(x: pr.point.x, y: pr.point.y + 5))
        }
    }
}

// MARK: - Matemática 3D

struct V3 {
    var x, y, z: Double
    init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    static func + (a: V3, b: V3) -> V3 { V3(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: V3, b: V3) -> V3 { V3(a.x - b.x, a.y - b.y, a.z - b.z) }
    static func * (a: V3, s: Double) -> V3 { V3(a.x * s, a.y * s, a.z * s) }
    func dot(_ b: V3) -> Double { x * b.x + y * b.y + z * b.z }
    func cross(_ b: V3) -> V3 { V3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
    var length: Double { sqrt(dot(self)) }
    var normalized: V3 { let l = length; return l > 1e-9 ? self * (1 / l) : self }
}

/// Cámara en órbita alrededor del oyente, con perspectiva.
struct Camera {
    let position: V3
    let forward: V3, right: V3, up: V3
    let focal: Double
    let center: CGPoint

    init(yaw: Double, pitch: Double, distance: Double, size: CGSize) {
        let target = V3(0, -0.35, 0)
        position = target + V3(distance * cos(pitch) * sin(yaw), distance * sin(pitch), distance * cos(pitch) * cos(yaw))
        forward = (target - position).normalized
        right = forward.cross(V3(0, 1, 0)).normalized
        up = right.cross(forward)
        focal = Double(min(size.width, size.height)) * 1.25
        center = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    func project(_ p: V3) -> (point: CGPoint, depth: Double)? {
        let rel = p - position
        let z = rel.dot(forward)
        guard z > 0.2 else { return nil }
        return (CGPoint(x: center.x + CGFloat(rel.dot(right) / z * focal),
                        y: center.y - CGFloat(rel.dot(up) / z * focal)), z)
    }

    /// Punto del mundo bajo el cursor sobre el plano horizontal y = planeY.
    func unproject(_ s: CGPoint, onPlaneY planeY: Double) -> V3? {
        let dx = Double(s.x - center.x) / focal
        let dy = -Double(s.y - center.y) / focal
        let dir = (forward + right * dx + up * dy).normalized
        guard abs(dir.y) > 1e-4 else { return nil }
        let t = (planeY - position.y) / dir.y
        guard t > 0 else { return nil }
        return position + dir * t
    }
}
