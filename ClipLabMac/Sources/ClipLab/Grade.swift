import CoreImage
import CoreVideo
import Foundation

/// A 3D LUT loaded from an Adobe/Resolve style .cube file (red index fastest).
struct CubeLUT: Identifiable {
    let id: String      // file stem
    let name: String    // display name
    let size: Int
    let data: [Float]   // RGB triplets

    static func load(url: URL) throws -> CubeLUT {
        let text = try String(contentsOf: url, encoding: .utf8)
        var size = 0
        var vals: [Float] = []
        text.enumerateLines { line, _ in
            guard let c = line.first else { return }
            if c.isNumber || c == "-" || c == "." {
                let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if p.count >= 3 {
                    vals.append(Float(p[0]) ?? 0)
                    vals.append(Float(p[1]) ?? 0)
                    vals.append(Float(p[2]) ?? 0)
                }
            } else if line.hasPrefix("LUT_3D_SIZE") {
                size = Int(line.split(separator: " ").last ?? "0") ?? 0
                vals.reserveCapacity(size * size * size * 3)
            }
        }
        guard size > 1, vals.count == size * size * size * 3 else {
            throw NSError(domain: "ClipLab", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Ungültige LUT: \(url.lastPathComponent)"])
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return CubeLUT(id: stem, name: pretty(stem), size: size, data: vals)
    }

    static func pretty(_ s: String) -> String {
        s.replacingOccurrences(of: "FX30_SLog3_", with: "").replacingOccurrences(of: "_", with: " ")
    }

    /// Trilinear lookup, inputs 0...1.
    @inline(__always)
    func sample(_ r: Float, _ g: Float, _ b: Float, _ d: UnsafeBufferPointer<Float>) -> (Float, Float, Float) {
        let m = Float(size - 1)
        let fr = r * m, fg = g * m, fb = b * m
        let r0 = min(size - 2, Int(fr)), g0 = min(size - 2, Int(fg)), b0 = min(size - 2, Int(fb))
        let tr = fr - Float(r0), tg = fg - Float(g0), tb = fb - Float(b0)
        var o0: Float = 0, o1: Float = 0, o2: Float = 0
        for i in 0..<8 {
            let dr = i & 1, dg = (i >> 1) & 1, db = (i >> 2) & 1
            let w = (dr == 1 ? tr : 1 - tr) * (dg == 1 ? tg : 1 - tg) * (db == 1 ? tb : 1 - tb)
            let idx = 3 * ((r0 + dr) + size * ((g0 + dg) + size * (b0 + db)))
            o0 += w * d[idx]; o1 += w * d[idx + 1]; o2 += w * d[idx + 2]
        }
        return (o0, o1, o2)
    }

    func sample(_ v: SIMD3<Float>) -> SIMD3<Float> {
        data.withUnsafeBufferPointer { d in
            let s = sample(min(1, max(0, v.x)), min(1, max(0, v.y)), min(1, max(0, v.z)), d)
            return SIMD3(s.0, s.1, s.2)
        }
    }
}

/// User adjustments. Exposure/temp/tint act on the log signal before the LUT
/// (same math as the ffmpeg pipeline); saturation acts after the LUT.
struct GradeParams: Codable, Equatable {
    var look: String = "FX30_SLog3_Alpenglow"
    var lutOn: Bool = true
    var intensity: Double = 1
    var exposure: Double = 0
    var temp: Double = 0
    var tint: Double = 0
    var saturation: Double = 1
    var cg = ColorGrade()

    /// One stop in S-Log3, expressed in video-range RGB units.
    static let stop = 261.5 * 0.30103 / 876.0
    static let wbStep = 0.03

    var offsets: (Float, Float, Float) {
        let e = exposure * Self.stop
        return (Float(e + temp * Self.wbStep), Float(e - tint * Self.wbStep), Float(e - temp * Self.wbStep))
    }

    var basicIsDefault: Bool { exposure == 0 && temp == 0 && tint == 0 && saturation == 1 }
}

enum Baker {
    /// Bakes the whole per-pixel pipeline into one RGBA float cube for CIColorCubeWithColorSpace.
    static func bake(_ lut: CubeLUT?, _ p: GradeParams, size n: Int, outLUT: CubeLUT? = nil) -> Data {
        let pipe = Pipeline(lut: lut, params: p, outLUT: outLUT)
        var out = [Float](repeating: 1, count: n * n * n * 4)
        let inv = 1 / Float(n - 1)
        out.withUnsafeMutableBufferPointer { o in
            let op = o
            DispatchQueue.concurrentPerform(iterations: n) { b in
                for g in 0..<n {
                    for r in 0..<n {
                        let c = pipe.run(SIMD3(Float(r) * inv, Float(g) * inv, Float(b) * inv))
                        let i = 4 * (r + n * (g + n * b))
                        op[i] = c.x; op[i + 1] = c.y; op[i + 2] = c.z; op[i + 3] = 1
                    }
                }
            }
        }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

enum CompareMode: String, CaseIterable {
    case off, log, neutral
    var label: String {
        switch self {
        case .off: return "Aus"
        case .log: return "vs. Log"
        case .neutral: return "vs. Neutral 709"
        }
    }
}

/// Immutable, thread-safe grade used inside video compositions.
struct Grade: @unchecked Sendable {
    let cube: Data
    let size: Int
    var fx = FilmFX()
    /// The exact color space CoreVideo uses when it decodes Rec.709-tagged/untagged video
    /// (Apple's 709 with ~1.96 gamma). Using it for the cube makes the LUT see the original
    /// R'G'B' code values, matching the ffmpeg pipeline.
    static let space: CGColorSpace = {
        let att: [CFString: Any] = [
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        if let cs = CVImageBufferCreateColorSpaceFromAttachments(att as CFDictionary)?.takeRetainedValue() { return cs }
        return CGColorSpace(name: CGColorSpace.itur_709)!
    }()

    /// Cube plus spatial film effects (grain is animated by `time`).
    func apply(_ img: CIImage, time: Double) -> CIImage {
        Effects.apply(fx, to: apply(img), time: time)
    }

    func apply(_ img: CIImage) -> CIImage {
        guard let f = CIFilter(name: "CIColorCubeWithColorSpace") else { return img }
        f.setValue(size, forKey: "inputCubeDimension")
        f.setValue(cube, forKey: "inputCubeData")
        f.setValue(Grade.space, forKey: "inputColorSpace")
        f.setValue(img, forKey: kCIInputImageKey)
        return f.outputImage ?? img
    }
}

/// Live state read by the player's composition on the render thread.
final class LiveGrade: @unchecked Sendable {
    static let shared = LiveGrade()
    private let lock = NSLock()
    private var grade: Grade?
    private var neutral: Grade?
    private var compare: CompareMode = .off
    private var split: CGFloat = 0.5

    func set(grade: Grade) { lock.lock(); self.grade = grade; lock.unlock() }
    func set(neutral: Grade) { lock.lock(); self.neutral = neutral; lock.unlock() }
    func set(compare: CompareMode, split: CGFloat) { lock.lock(); self.compare = compare; self.split = split; lock.unlock() }

    func render(_ src: CIImage, time: Double = 0, allowCompare: Bool = true) -> CIImage {
        lock.lock()
        let g = grade, n = neutral, mode = compare, s = split
        lock.unlock()
        let graded = g?.apply(src, time: time) ?? src
        guard mode != .off, allowCompare else { return graded }
        let before = mode == .log ? src : (n?.apply(src) ?? src)
        let e = src.extent
        let x = e.minX + e.width * s
        let left = before.cropped(to: CGRect(x: e.minX, y: e.minY, width: max(0, x - e.minX), height: e.height))
        let lw = max(2, e.width / 900)
        let line = CIImage(color: CIColor(red: 0.9, green: 0.9, blue: 0.9))
            .cropped(to: CGRect(x: x - lw / 2, y: e.minY, width: lw, height: e.height))
        return line.composited(over: left.composited(over: graded)).cropped(to: e)
    }
}
