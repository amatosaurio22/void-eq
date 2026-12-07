import AppKit

// Genera un ícono 1024×1024 estilo dot-matrix: fondo negro, barras de EQ en puntos, punto rojo.
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil))
ctx.setFillColor(NSColor.black.cgColor)
ctx.fillPath()

let cols = 7, rows = 9
let pitch: CGFloat = 72
let heights = [3, 5, 7, 9, 6, 4, 6]
let ox = size / 2 - CGFloat(cols - 1) * pitch / 2
let oy = size / 2 - CGFloat(rows - 1) * pitch / 2
for c in 0..<cols {
    for r in 0..<rows {
        let lit = r < heights[c]
        let top = r == heights[c] - 1
        let d: CGFloat = top ? 46 : 36
        let color: NSColor = top && c == 3 ? NSColor(red: 0.843, green: 0.098, blue: 0.129, alpha: 1)
            : (lit ? .white : NSColor(white: 0.16, alpha: 1))
        ctx.setFillColor(color.cgColor)
        let x = ox + CGFloat(c) * pitch, y = oy + CGFloat(r) * pitch
        ctx.fillEllipse(in: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d))
    }
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
