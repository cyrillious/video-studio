import CoreImage
import SwiftUI

enum ScopeKind: String, CaseIterable {
    case vector, wave, parade
    var label: String {
        switch self {
        case .vector: return "Vectorscope"
        case .wave: return "Waveform"
        case .parade: return "Parade"
        }
    }
}

struct ScopeImages {
    var vector: CGImage?
    var wave: CGImage?
    var parade: CGImage?
}

enum ScopeMath {
    static let vectorSize = 256
    static let waveW = 510
    static let waveH = 256
    /// Chroma that reaches the scope edge at zoom 1.
    static let chromaRange: Float = 0.6

    /// Renders a small copy of the image as Rec.709 code values.
    static func pixels(_ img: CIImage, maxSide: CGFloat = 540) -> (buf: [UInt8], w: Int, h: Int)? {
        let e = img.extent
        guard e.width > 1, !e.isInfinite else { return nil }
        let s = min(1, maxSide / max(e.width, e.height))
        let scaled = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1])
        let w = max(1, Int(e.width * s)), h = max(1, Int(e.height * s))
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        sharedCIContext.render(scaled, toBitmap: &buf, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                               format: .RGBA8, colorSpace: Grade.space)
        return (buf, w, h)
    }

    /// Small float copy as Rec.709 code values (cube input when given a source frame).
    static func floatPixels(_ img: CIImage, maxSide: CGFloat = 320) -> [SIMD3<Float>] {
        let e = img.extent
        guard e.width > 1, !e.isInfinite else { return [] }
        let s = min(1, maxSide / max(e.width, e.height))
        let scaled = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1])
        let w = max(1, Int(e.width * s)), h = max(1, Int(e.height * s))
        var buf = [Float](repeating: 0, count: w * h * 4)
        sharedCIContext.render(scaled, toBitmap: &buf, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                               format: .RGBAf, colorSpace: Grade.space)
        return (0..<(w * h)).map { SIMD3(buf[$0 * 4], buf[$0 * 4 + 1], buf[$0 * 4 + 2]) }
    }

    static func compute(_ img: CIImage, zoom: Double) -> ScopeImages {
        guard let (buf, w, h) = pixels(img) else { return ScopeImages() }
        let W = waveW, H = waveH, V = vectorSize
        var wave = [Float](repeating: 0, count: W * H)
        var parade = [Float](repeating: 0, count: W * H)
        var vec = [Float](repeating: 0, count: V * V)
        var vr = [Float](repeating: 0, count: V * V), vg = vr, vb = vr
        let third = W / 3
        let vScale = Float(V / 2 - 1) / chromaRange * Float(zoom)
        for yy in 0..<h {
            for xx in 0..<w {
                let i = (yy * w + xx) * 4
                let r = Float(buf[i]) / 255, g = Float(buf[i + 1]) / 255, b = Float(buf[i + 2]) / 255
                let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let col = xx * W / w
                wave[(H - 1 - min(H - 1, Int(y * Float(H - 1) + 0.5))) * W + col] += 1
                let pc = xx * third / w
                parade[(H - 1 - Int(r * Float(H - 1) + 0.5)) * W + pc] += 1
                parade[(H - 1 - Int(g * Float(H - 1) + 0.5)) * W + third + pc] += 1
                parade[(H - 1 - Int(b * Float(H - 1) + 0.5)) * W + 2 * third + pc] += 1
                let cb = (b - y) / 1.8556, cr = (r - y) / 1.5748
                let vx = Int(Float(V / 2) + cb * vScale), vy = Int(Float(V / 2) - cr * vScale)
                if vx >= 0, vx < V, vy >= 0, vy < V {
                    let k = vy * V + vx
                    vec[k] += 1; vr[k] += r; vg[k] += g; vb[k] += b
                }
            }
        }
        let n = Float(w * h)
        let perCell = max(1, n / Float(W) / Float(H)) * 0.6
        let waveImg = image(W, H) { k in
            let v = 1 - expf(-wave[k] / perCell)
            return (0.82 * v, 0.96 * v, 0.84 * v, v)
        }
        let paradeImg = image(W, H) { k in
            let v = 1 - expf(-parade[k] / (perCell / 3))
            let section = (k % W) / third
            switch section {
            case 0: return (1.0 * v, 0.34 * v, 0.30 * v, v)
            case 1: return (0.36 * v, 1.0 * v, 0.45 * v, v)
            default: return (0.42 * v, 0.58 * v, 1.0 * v, v)
            }
        }
        let vk = Float(V * V) / n * 0.9
        let vecImg = image(V, V) { k in
            let c = vec[k]
            guard c > 0 else { return (0, 0, 0, 0) }
            let v = 1 - expf(-c * vk)
            var r = vr[k] / c, g = vg[k] / c, b = vb[k] / c
            let m = max(r, g, b, 0.001)
            r = 0.45 + 0.55 * r / m; g = 0.45 + 0.55 * g / m; b = 0.45 + 0.55 * b / m
            return (r * v, g * v, b * v, v)
        }
        return ScopeImages(vector: vecImg, wave: waveImg, parade: paradeImg)
    }

    private static func image(_ w: Int, _ h: Int, _ f: (Int) -> (Float, Float, Float, Float)) -> CGImage? {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for k in 0..<(w * h) {
            let (r, g, b, a) = f(k)
            px[k * 4] = UInt8(min(255, r * 255)); px[k * 4 + 1] = UInt8(min(255, g * 255))
            px[k * 4 + 2] = UInt8(min(255, b * 255)); px[k * 4 + 3] = UInt8(min(255, a * 255))
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Vectorscope position (unit square, origin top-left) for a code-value color.
    static func vectorPoint(_ c: SIMD3<Float>, zoom: Double) -> CGPoint {
        let (_, cb, cr) = YCC.split(c)
        let s = Double(1 / chromaRange) * zoom * 0.5
        return CGPoint(x: 0.5 + Double(cb) * s, y: 0.5 - Double(cr) * s)
    }
}

// MARK: - Views

struct VectorscopeView: View {
    let image: CGImage?
    let zoom: Double
    let skinLine: Bool
    let sample: SIMD3<Float>?

    private static let targets: [(String, SIMD3<Float>)] = [
        ("R", SIMD3(0.75, 0, 0)), ("Yl", SIMD3(0.75, 0.75, 0)), ("G", SIMD3(0, 0.75, 0)),
        ("Cy", SIMD3(0, 0.75, 0.75)), ("B", SIMD3(0, 0, 0.75)), ("Mg", SIMD3(0.75, 0, 0.75)),
    ]

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                Circle().fill(Color(hex: 0x0B0B0B))
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.medium).frame(width: side, height: side)
                }
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let r = size.width / 2
                    ctx.stroke(Path(ellipseIn: CGRect(x: 1, y: 1, width: size.width - 2, height: size.height - 2)), with: .color(.white.opacity(0.22)))
                    var cross = Path()
                    cross.move(to: CGPoint(x: c.x - r, y: c.y)); cross.addLine(to: CGPoint(x: c.x + r, y: c.y))
                    cross.move(to: CGPoint(x: c.x, y: c.y - r)); cross.addLine(to: CGPoint(x: c.x, y: c.y + r))
                    ctx.stroke(cross, with: .color(.white.opacity(0.08)))
                    for (name, col) in Self.targets {
                        let p = ScopeMath.vectorPoint(col, zoom: zoom)
                        let pt = CGPoint(x: p.x * size.width, y: p.y * size.height)
                        guard hypot(pt.x - c.x, pt.y - c.y) < r - 4 else { continue }
                        ctx.stroke(Path(CGRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10)), with: .color(.white.opacity(0.35)))
                        ctx.draw(Text(name).font(.system(size: 9)).foregroundColor(.white.opacity(0.45)),
                                 at: CGPoint(x: pt.x + 12, y: pt.y - 10))
                    }
                    if skinLine {
                        let a = HueMath.skinLineDegrees * .pi / 180
                        var p = Path()
                        p.move(to: c)
                        p.addLine(to: CGPoint(x: c.x + cos(a) * r, y: c.y - sin(a) * r))
                        ctx.stroke(p, with: .color(Color(hex: 0xF0B27A).opacity(0.85)), lineWidth: 1.2)
                    }
                    if let sample {
                        let p = ScopeMath.vectorPoint(sample, zoom: zoom)
                        let pt = CGPoint(x: p.x * size.width, y: p.y * size.height)
                        ctx.stroke(Path(ellipseIn: CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12)), with: .color(.white), lineWidth: 1.5)
                        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 2, y: pt.y - 2, width: 4, height: 4)), with: .color(.white))
                    }
                }
                .frame(width: side, height: side)
            }
            .frame(width: side, height: side)
            .clipShape(Circle())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct WaveScopeView: View {
    let image: CGImage?
    let parade: Bool

    var body: some View {
        ZStack {
            Color(hex: 0x0B0B0B)
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.medium) }
            Canvas { ctx, size in
                for i in 0...8 {
                    let y = size.height * (1 - CGFloat(i) / 8)
                    ctx.stroke(Path { p in p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) },
                               with: .color(.white.opacity(i == 0 || i == 8 ? 0.22 : 0.08)))
                    ctx.draw(Text("\(min(1023, i * 128))").font(.system(size: 8)).foregroundColor(.white.opacity(0.35)),
                             at: CGPoint(x: 3, y: max(6, min(size.height - 6, y - 6))), anchor: .leading)
                }
                if parade {
                    for k in 1...2 {
                        let x = size.width * CGFloat(k) / 3
                        ctx.stroke(Path { p in p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)) },
                                   with: .color(.white.opacity(0.15)))
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}
