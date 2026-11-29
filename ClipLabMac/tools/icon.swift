import AppKit

// Draws the Clip Lab app icon (1024 px): dusk gradient, sun, layered mountains.
let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let s = CGFloat(size)
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
let shape = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(shape); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor(red: 0.16, green: 0.22, blue: 0.38, alpha: 1).cgColor,
    NSColor(red: 0.78, green: 0.40, blue: 0.30, alpha: 1).cgColor,
    NSColor(red: 0.98, green: 0.72, blue: 0.38, alpha: 1).cgColor,
] as CFArray, locations: [0, 0.62, 1])!
ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY + 260), options: [.drawsAfterEndLocation])

// sun
ctx.setFillColor(NSColor(red: 1, green: 0.86, blue: 0.58, alpha: 0.95).cgColor)
ctx.fillEllipse(in: CGRect(x: 560, y: 500, width: 190, height: 190))

func ridge(_ pts: [(CGFloat, CGFloat)], _ color: NSColor) {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: rect.minX - 10, y: rect.minY - 10))
    for (x, y) in pts { p.addLine(to: CGPoint(x: x, y: y)) }
    p.addLine(to: CGPoint(x: rect.maxX + 10, y: rect.minY - 10))
    p.closeSubpath()
    ctx.addPath(p); ctx.setFillColor(color.cgColor); ctx.fillPath()
}
ridge([(100, 430), (250, 560), (340, 500), (470, 660), (560, 560), (660, 610), (780, 470), (924, 540)],
      NSColor(red: 0.33, green: 0.25, blue: 0.36, alpha: 1))
ridge([(100, 330), (230, 420), (330, 360), (450, 520), (520, 450), (610, 480), (720, 380), (860, 450), (924, 400)],
      NSColor(red: 0.18, green: 0.17, blue: 0.27, alpha: 1))
// snow cap on the main peak
let snow = CGMutablePath()
snow.move(to: CGPoint(x: 410, y: 600)); snow.addLine(to: CGPoint(x: 470, y: 660)); snow.addLine(to: CGPoint(x: 515, y: 612))
snow.addLine(to: CGPoint(x: 490, y: 620)); snow.addLine(to: CGPoint(x: 465, y: 598)); snow.addLine(to: CGPoint(x: 440, y: 615)); snow.closeSubpath()
ctx.addPath(snow); ctx.setFillColor(NSColor(white: 1, alpha: 0.85).cgColor); ctx.fillPath()
ridge([(100, 230), (260, 300), (400, 250), (560, 330), (700, 260), (924, 310)],
      NSColor(red: 0.10, green: 0.11, blue: 0.16, alpha: 1))

// playhead accent
ctx.setFillColor(NSColor(red: 0.18, green: 0.55, blue: 0.92, alpha: 1).cgColor)
ctx.fill(CGRect(x: 300, y: rect.minY, width: 10, height: rect.height))
let head = CGMutablePath()
head.move(to: CGPoint(x: 272, y: rect.maxY)); head.addLine(to: CGPoint(x: 338, y: rect.maxY))
head.addLine(to: CGPoint(x: 338, y: rect.maxY - 40)); head.addLine(to: CGPoint(x: 305, y: rect.maxY - 72))
head.addLine(to: CGPoint(x: 272, y: rect.maxY - 40)); head.closeSubpath()
ctx.addPath(head); ctx.fillPath()
ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
