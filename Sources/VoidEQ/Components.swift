import SwiftUI

enum NT {
    static let bg = Color.black
    static let card = Color(white: 0.05)
    static let line = Color(white: 0.16)
    static let dim = Color(white: 0.55)
    static let faint = Color(white: 0.17)
    static let red = Color(red: 0.843, green: 0.098, blue: 0.129)

    static func mono(_ size: CGFloat, _ w: Font.Weight = .regular) -> Font {
        .system(size: size, weight: w, design: .monospaced)
    }
}

/// Fondo con grilla de puntos.
struct DotGrid: View {
    var pitch: CGFloat = 14
    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = pitch / 2
            while y < size.height {
                var x: CGFloat = pitch / 2
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5)),
                             with: .color(Color(white: 0.12)))
                    x += pitch
                }
                y += pitch
            }
        }
    }
}

struct CardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(NT.card))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(NT.line, lineWidth: 1))
    }
}

extension View {
    func card() -> some View { modifier(CardModifier()) }
    /// Tarjeta que ocupa todo el alto de su fila en la grilla.
    func fillCard() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
    }
}

struct CardHeader<Trailing: View>: View {
    let index: String
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Text(index).font(NT.mono(10)).foregroundStyle(NT.red)
            Text(title).font(NT.mono(11, .medium)).foregroundStyle(.white).tracking(2)
            Spacer()
            trailing
        }
    }
}

struct NToggle: View {
    @Binding var on: Bool
    var label = "Control"
    var body: some View {
        Button { on.toggle() } label: {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? NT.red : Color.clear)
                Capsule().stroke(on ? NT.red : NT.line, lineWidth: 1)
                Circle().fill(on ? Color.white : NT.dim).frame(width: 12, height: 12).padding(.horizontal, 5)
            }
            .frame(width: 40, height: 22)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: on)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "Activado" : "Desactivado")
        .accessibilityHint("Activá o desactivá esta función")
    }
}

struct Pill: View {
    let text: String
    var selected = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text)
                .font(NT.mono(10, .medium))
                .tracking(1)
                .foregroundStyle(selected ? Color.black : Color.white)
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(Capsule().fill(selected ? Color.white : Color.clear))
                .overlay(Capsule().stroke(selected ? Color.white : NT.line, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .accessibilityValue(selected ? "Seleccionado" : "No seleccionado")
    }
}

/// Columna de puntos vertical: una banda del EQ (−12…+12 dB).
struct EQColumn: View {
    let gain: Float
    let label: String
    var enabled = true
    let onChange: (Float) -> Void

    private let steps = 25
    var pitch: CGFloat = 7.5
    private let dot: CGFloat = 4.5

    var body: some View {
        VStack(spacing: 8) {
            Text(gain == 0 ? "0" : String(format: "%+.0f", gain))
                .font(NT.mono(9)).foregroundStyle(gain == 0 ? NT.dim : .white)
                .frame(height: 10)
            Canvas { ctx, size in
                let cx = size.width / 2
                let valIdx = 12 - Int(gain.rounded())
                for i in 0..<steps {
                    let v = 12 - i
                    let lit = (gain > 0 && v > 0 && Float(v) <= gain) || (gain < 0 && v < 0 && Float(v) >= gain)
                    var color = NT.faint
                    var d = dot
                    if i == valIdx {
                        color = enabled ? NT.red : NT.dim; d = dot + 2
                    } else if lit {
                        color = enabled ? .white : NT.dim
                    } else if v == 0 {
                        color = Color(white: 0.4)
                    }
                    let y = CGFloat(i) * pitch + pitch / 2
                    ctx.fill(Path(ellipseIn: CGRect(x: cx - d / 2, y: y - d / 2, width: d, height: d)),
                             with: .color(color))
                }
            }
            .frame(width: 22, height: CGFloat(steps) * pitch)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let idx = max(0, min(steps - 1, Int(v.location.y / pitch)))
                onChange(Float(12 - idx))
            })
            .accessibilityElement()
            .accessibilityLabel("Banda de \(label) hertz")
            .accessibilityValue(String(format: "%+.0f decibeles", gain))
            .accessibilityHint("Ajuste de menos doce a más doce decibeles")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: onChange(min(12, gain + 1))
                case .decrement: onChange(max(-12, gain - 1))
                @unknown default: break
                }
            }
            Text(label).font(NT.mono(9)).foregroundStyle(NT.dim)
        }
    }
}

/// Fila de puntos horizontal que funciona como slider.
struct DotSlider: View {
    let label: String
    let value: Float
    var range: ClosedRange<Float> = 0...1
    let display: String
    var enabled = true
    let onChange: (Float) -> Void

    private let count = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label).font(NT.mono(9, .medium)).tracking(1.5).foregroundStyle(NT.dim)
                Spacer()
                Text(display).font(NT.mono(10)).foregroundStyle(enabled ? .white : NT.dim)
            }
            GeometryReader { geo in
                Canvas { ctx, size in
                    let pitch = size.width / CGFloat(count)
                    let frac = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
                    let litN = Int((frac * CGFloat(count - 1)).rounded())
                    for i in 0..<count {
                        let x = CGFloat(i) * pitch + pitch / 2
                        var c = NT.faint
                        var d: CGFloat = 4
                        if i == litN { c = enabled ? NT.red : NT.dim; d = 6 }
                        else if i < litN { c = enabled ? .white : NT.dim }
                        ctx.fill(Path(ellipseIn: CGRect(x: x - d / 2, y: size.height / 2 - d / 2, width: d, height: d)),
                                 with: .color(c))
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let f = Float(max(0, min(1, v.location.x / geo.size.width)))
                    let raw = range.lowerBound + f * (range.upperBound - range.lowerBound)
                    onChange((raw * 100).rounded() / 100)
                })
            }
            .frame(height: 12)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(display)
            .accessibilityAdjustableAction { direction in
                let step = (range.upperBound - range.lowerBound) / 100
                switch direction {
                case .increment: onChange(min(range.upperBound, value + step))
                case .decrement: onChange(max(range.lowerBound, value - step))
                @unknown default: break
                }
            }
        }
    }
}

/// Medidor de nivel en puntos.
struct DotMeter: View {
    let level: Float
    var count = 16
    var body: some View {
        Canvas { ctx, size in
            let db = 20 * log10(max(level, 1e-5))
            let frac = max(0, min(1, (db + 48) / 48))
            let lit = Int((Float(count) * frac).rounded())
            let pitch = size.width / CGFloat(count)
            for i in 0..<count {
                let c: Color = i < lit ? (i >= count - 2 ? NT.red : .white) : NT.faint
                let x = CGFloat(i) * pitch + pitch / 2
                ctx.fill(Path(ellipseIn: CGRect(x: x - 2, y: size.height / 2 - 2, width: 4, height: 4)), with: .color(c))
            }
        }
        .frame(width: CGFloat(count) * 7, height: 8)
    }
}

/// Acomoda los elementos en filas y salta de línea cuando no entran (presets).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let h = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        let w = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].items.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + extra > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            let add = rows[rows.count - 1].items.isEmpty ? size.width : size.width + spacing
            rows[rows.count - 1].items.append(i)
            rows[rows.count - 1].width += add
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows.filter { !$0.items.isEmpty }
    }
}
