import Foundation
import simd

// MARK: - Grade model (DaVinci-style)

enum InputMode: String, Codable, CaseIterable { case lut, cst }

enum InputSpace: String, Codable, CaseIterable {
    case slog3Cine, slog3, rec709
    var label: String {
        switch self {
        case .slog3Cine: return "S-Log3 / S-Gamut3.Cine"
        case .slog3: return "S-Log3 / S-Gamut3"
        case .rec709: return "Rec.709"
        }
    }
}

enum WorkingSpace: String, Codable, CaseIterable {
    case rec709, dwg
    var label: String { self == .rec709 ? "Rec.709" : "DaVinci Wide Gamut / Intermediate" }
}

enum OutputSpace: String, Codable, CaseIterable {
    case rec709A, rec709G24
    var label: String { self == .rec709A ? "Rec.709-A (Apple, Web)" : "Rec.709 Gamma 2.4 (Broadcast)" }
}

/// One color wheel: (x, y) = chroma direction in vectorscope orientation (x = +Cb, y = +Cr), m = master.
struct Wheel: Codable, Equatable {
    var x = 0.0
    var y = 0.0
    var m = 0.0
}

struct CurvePoint: Codable, Equatable {
    var x: Double
    var y: Double
}

struct GrainFX: Codable, Equatable {
    var on = false
    var strength = 0.35
    var size = 1.2
    var softness = 0.35
    var shadows = 1.0
    var mids = 0.25
    var highlights = 0.8
}

struct GlowFX: Codable, Equatable {
    var on = false
    var threshold = 0.75
    var strength = 0.35
    var radius = 0.02
}

struct HalationFX: Codable, Equatable {
    var on = false
    var threshold = 0.7
    var strength = 0.45
    var radius = 0.006
}

struct ColorGrade: Codable, Equatable {
    // Color management
    var mode: InputMode = .lut
    var inputSpace: InputSpace = .slog3Cine
    var working: WorkingSpace = .rec709
    var output: OutputSpace = .rec709A
    var toneMap = true
    /// Look LUTs are encoded for a gamma 2.4 display; macOS shows Rec.709 video with ~1.96.
    /// This converts LUT output so blacks and contrast look on a Mac the way the LUT intends.
    var lutDisplayFix = true
    // Primaries
    var lift = Wheel()
    var gamma = Wheel()
    var gain = Wheel()
    var offset = Wheel()
    var contrast = 1.0
    var pivot = 0.435
    var shadows = 0.0
    var highlights = 0.0
    var colorBoost = 0.0
    // Curves
    var curveY = ColorGrade.identity
    var curveR = ColorGrade.identity
    var curveG = ColorGrade.identity
    var curveB = ColorGrade.identity
    var hueHue = ColorGrade.neutralHue
    var hueSat = ColorGrade.neutralHue
    var hueLum = ColorGrade.neutralHue
    var lumSat = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 0)]
    // Look development
    var printFilm = 0.0
    var outputLUT: String?
    var outputLUTMix = 1.0
    var grain = GrainFX()
    var glow = GlowFX()
    var halation = HalationFX()

    static let identity = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    static var neutralHue: [CurvePoint] { HueMath.primaryXs.map { CurvePoint(x: $0, y: 0) } }
}

// MARK: - Color math helpers

enum YCC {
    @inline(__always) static func luma(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    @inline(__always) static func split(_ c: SIMD3<Float>) -> (Float, Float, Float) {
        let y = luma(c)
        return (y, (c.z - y) / 1.8556, (c.x - y) / 1.5748)
    }
    @inline(__always) static func join(_ y: Float, _ cb: Float, _ cr: Float) -> SIMD3<Float> {
        let r = y + 1.5748 * cr
        let b = y + 1.8556 * cb
        let g = (y - 0.2126 * r - 0.0722 * b) / 0.7152
        return SIMD3(r, g, b)
    }
    /// Zero-luma RGB delta for a chroma vector.
    static func chroma(_ cb: Double, _ cr: Double) -> SIMD3<Float> {
        SIMD3(Float(1.5748 * cr), Float(-0.1873 * cb - 0.4681 * cr), Float(1.8556 * cb))
    }
}

enum HueMath {
    /// Vectorscope angle of pure red (radians).
    static let redAngle: Double = { let (_, cb, cr) = YCC.split(SIMD3(1, 0, 0)); return atan2(Double(cr), Double(cb)) }()
    static let shift = 0.15
    /// Hue curve x (0...1) for a vectorscope angle.
    static func x(forAngle a: Double) -> Double {
        var v = (a - redAngle) / (2 * .pi) + shift
        v -= floor(v)
        return v
    }
    static func angle(forX x: Double) -> Double { (x - shift) * 2 * .pi + redAngle }
    static let primaryXs: [Double] = {
        let cols: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0), SIMD3(0, 1, 1), SIMD3(0, 0, 1), SIMD3(1, 0, 1)]
        return cols.map { c in let (_, cb, cr) = YCC.split(c); return x(forAngle: atan2(Double(cr), Double(cb))) }.sorted()
    }()
    /// Display color for a hue x (used for UI gradients).
    static func color(atX x: Double, chroma: Double = 0.22, luma: Double = 0.55) -> SIMD3<Float> {
        let a = angle(forX: x)
        let c = YCC.join(Float(luma), Float(chroma * cos(a)), Float(chroma * sin(a)))
        return simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }
    /// Standard skin tone indicator ("I-line") angle in degrees.
    static let skinLineDegrees = 123.0
}

/// Piecewise-cubic Hermite (Fritsch–Carlson) interpolation: smooth, no overshoot.
enum Interp {
    static func pchip(_ xs: [Double], _ ys: [Double], _ x: Double) -> Double {
        let n = xs.count
        if n == 0 { return 0 }
        if n == 1 { return ys[0] }
        if x <= xs[0] { return ys[0] }
        if x >= xs[n - 1] { return ys[n - 1] }
        var i = 0
        while i < n - 2 && x > xs[i + 1] { i += 1 }
        func slope(_ k: Int) -> Double { (ys[k + 1] - ys[k]) / max(1e-9, xs[k + 1] - xs[k]) }
        func tangent(_ k: Int) -> Double {
            if k == 0 { return slope(0) }
            if k == n - 1 { return slope(n - 2) }
            let a = slope(k - 1), b = slope(k)
            if a * b <= 0 { return 0 }
            let w1 = 2 * (xs[k + 1] - xs[k]) + (xs[k] - xs[k - 1])
            let w2 = (xs[k + 1] - xs[k]) + 2 * (xs[k] - xs[k - 1])
            return (w1 + w2) / (w1 / a + w2 / b)
        }
        let h = xs[i + 1] - xs[i]
        let t = (x - xs[i]) / max(1e-9, h)
        let t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * tangent(i)
            + (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h * tangent(i + 1)
    }

    static func eval(_ pts: [CurvePoint], periodic: Bool, _ x: Double) -> Double {
        let s = pts.sorted { $0.x < $1.x }
        guard !s.isEmpty else { return 0 }
        if periodic {
            let ext = s.map { CurvePoint(x: $0.x - 1, y: $0.y) } + s + s.map { CurvePoint(x: $0.x + 1, y: $0.y) }
            return pchip(ext.map(\.x), ext.map(\.y), x)
        }
        return pchip(s.map(\.x), s.map(\.y), x)
    }
}

/// 1024-entry lookup for a curve.
struct CurveTable {
    static let n = 1024
    let t: [Float]
    let periodic: Bool

    init(_ pts: [CurvePoint], periodic: Bool) {
        self.periodic = periodic
        let s = pts.sorted { $0.x < $1.x }
        let ext = periodic ? s.map { CurvePoint(x: $0.x - 1, y: $0.y) } + s + s.map { CurvePoint(x: $0.x + 1, y: $0.y) } : s
        let xs = ext.map(\.x), ys = ext.map(\.y)
        t = (0..<CurveTable.n).map { i in Float(Interp.pchip(xs, ys, Double(i) / Double(CurveTable.n - 1))) }
    }

    @inline(__always) func at(_ x: Float) -> Float {
        var v = x
        if periodic { v -= floor(v) } else { v = min(1, max(0, v)) }
        let f = v * Float(CurveTable.n - 1)
        let i = min(CurveTable.n - 2, Int(f))
        let w = f - Float(i)
        return t[i] + (t[i + 1] - t[i]) * w
    }

    static func isIdentity(_ p: [CurvePoint]) -> Bool { p.allSatisfy { abs($0.x - $0.y) < 1e-6 } && p.count >= 2 }
    static func isFlat(_ p: [CurvePoint]) -> Bool { p.allSatisfy { abs($0.y) < 1e-6 } }
}

// MARK: - Gamuts and transfer functions

enum Gamut {
    static let d65 = SIMD2<Double>(0.3127, 0.3290)

    static func toXYZ(_ r: SIMD2<Double>, _ g: SIMD2<Double>, _ b: SIMD2<Double>) -> simd_double3x3 {
        func col(_ p: SIMD2<Double>) -> SIMD3<Double> { SIMD3(p.x / p.y, 1, (1 - p.x - p.y) / p.y) }
        let m = simd_double3x3(columns: (col(r), col(g), col(b)))
        let w = col(d65)
        let s = m.inverse * w
        return simd_double3x3(columns: (m.columns.0 * s.x, m.columns.1 * s.y, m.columns.2 * s.z))
    }

    static let rec709 = toXYZ(SIMD2(0.64, 0.33), SIMD2(0.30, 0.60), SIMD2(0.15, 0.06))
    static let sGamut3Cine = toXYZ(SIMD2(0.766, 0.275), SIMD2(0.225, 0.800), SIMD2(0.089, -0.087))
    static let sGamut3 = toXYZ(SIMD2(0.730, 0.280), SIMD2(0.140, 0.855), SIMD2(0.100, -0.050))
    static let dwg = toXYZ(SIMD2(0.8000, 0.3130), SIMD2(0.1682, 0.9877), SIMD2(0.0790, -0.1155))

    static func matrix(from a: simd_double3x3, to b: simd_double3x3) -> simd_float3x3 {
        let m = b.inverse * a
        return simd_float3x3(columns: (SIMD3<Float>(m.columns.0), SIMD3<Float>(m.columns.1), SIMD3<Float>(m.columns.2)))
    }
}

enum Transfer {
    /// S-Log3 from a video-range-decoded value (0 = code 64, 1 = code 940) to scene linear.
    @inline(__always) static func slog3(_ v: Float) -> Float {
        let code = 64 + v * 876
        if code >= 171.2102946929 { return powf(10, (code - 420) / 261.5) * 0.19 - 0.01 }
        return (code - 95) * 0.01125 / (171.2102946929 - 95)
    }
    @inline(__always) static func rec709Inverse(_ v: Float) -> Float {
        v < 0.081 ? v / 4.5 : powf((v + 0.099) / 1.099, 1 / 0.45)
    }
    // DaVinci Intermediate
    static let dA: Float = 0.0075, dB: Float = 7.0, dC: Float = 0.07329248, dM: Float = 10.44426855
    static let dLinCut: Float = 0.00262409, dLogCut: Float = 0.02740668
    @inline(__always) static func diEncode(_ l: Float) -> Float { l <= dLinCut ? l * dM : (log2f(l + dA) + dB) * dC }
    @inline(__always) static func diDecode(_ v: Float) -> Float { v <= dLogCut ? v / dM : powf(2, v / dC - dB) - dA }

    /// Filmic tone mapping (ACES fit) from scene linear to display linear.
    @inline(__always) static func toneMap(_ x: Float) -> Float {
        let v = max(0, x) * 0.75
        return min(1, (v * (2.51 * v + 0.03)) / (v * (2.43 * v + 0.59) + 0.14))
    }
}

// MARK: - Pipeline

/// Per-pixel grade. Everything here is baked into one 3D cube.
struct Pipeline {
    enum Stage { case preSecondary, full }

    let p: GradeParams
    let cg: ColorGrade
    let lut: CubeLUT?
    let outLUT: CubeLUT?
    private let offsets: SIMD3<Float>
    private let linGain: SIMD3<Float>
    private let inMatrix: simd_float3x3
    private let toOut: simd_float3x3
    private let off: SIMD3<Float>
    private let lift: SIMD3<Float>
    private let gain: SIMD3<Float>
    private let gammaExp: SIMD3<Float>
    private let curveY, curveR, curveG, curveB: CurveTable?
    private let hueHue, hueSat, hueLum, lumSat: CurveTable?

    static let pfeR = CurveTable([CurvePoint(x: 0, y: 0.02), CurvePoint(x: 0.18, y: 0.135), CurvePoint(x: 0.45, y: 0.445), CurvePoint(x: 0.75, y: 0.80), CurvePoint(x: 1, y: 0.965)], periodic: false)
    static let pfeG = CurveTable([CurvePoint(x: 0, y: 0.024), CurvePoint(x: 0.18, y: 0.145), CurvePoint(x: 0.45, y: 0.44), CurvePoint(x: 0.75, y: 0.785), CurvePoint(x: 1, y: 0.955)], periodic: false)
    static let pfeB = CurveTable([CurvePoint(x: 0, y: 0.04), CurvePoint(x: 0.18, y: 0.165), CurvePoint(x: 0.45, y: 0.43), CurvePoint(x: 0.75, y: 0.75), CurvePoint(x: 1, y: 0.915)], periodic: false)

    init(lut: CubeLUT?, params: GradeParams, outLUT: CubeLUT? = nil) {
        p = params
        cg = params.cg
        self.lut = lut
        self.outLUT = outLUT
        let o = params.offsets
        offsets = SIMD3(o.0, o.1, o.2)
        // Same white balance in linear light: one log offset unit == stops.
        let perUnit = GradeParams.wbStep / GradeParams.stop
        linGain = SIMD3(Float(pow(2, params.exposure + params.temp * perUnit)),
                        Float(pow(2, params.exposure - params.tint * perUnit)),
                        Float(pow(2, params.exposure - params.temp * perUnit)))
        let src: simd_double3x3 = cg.inputSpace == .slog3Cine ? Gamut.sGamut3Cine : (cg.inputSpace == .slog3 ? Gamut.sGamut3 : Gamut.rec709)
        inMatrix = Gamut.matrix(from: src, to: cg.working == .dwg ? Gamut.dwg : Gamut.rec709)
        toOut = Gamut.matrix(from: Gamut.dwg, to: Gamut.rec709)

        let g = cg
        off = SIMD3(repeating: Float(g.offset.m)) + YCC.chroma(g.offset.x * 0.12, g.offset.y * 0.12)
        lift = SIMD3(repeating: Float(g.lift.m)) + YCC.chroma(g.lift.x * 0.12, g.lift.y * 0.12)
        gain = SIMD3(repeating: Float(1 + g.gain.m)) * (SIMD3(repeating: 1) + YCC.chroma(g.gain.x * 0.25, g.gain.y * 0.25))
        let gm = SIMD3(repeating: Float(g.gamma.m)) + YCC.chroma(g.gamma.x * 0.25, g.gamma.y * 0.25)
        gammaExp = SIMD3(powf(2, -2 * gm.x), powf(2, -2 * gm.y), powf(2, -2 * gm.z))

        curveY = CurveTable.isIdentity(g.curveY) ? nil : CurveTable(g.curveY, periodic: false)
        curveR = CurveTable.isIdentity(g.curveR) ? nil : CurveTable(g.curveR, periodic: false)
        curveG = CurveTable.isIdentity(g.curveG) ? nil : CurveTable(g.curveG, periodic: false)
        curveB = CurveTable.isIdentity(g.curveB) ? nil : CurveTable(g.curveB, periodic: false)
        hueHue = CurveTable.isFlat(g.hueHue) ? nil : CurveTable(g.hueHue, periodic: true)
        hueSat = CurveTable.isFlat(g.hueSat) ? nil : CurveTable(g.hueSat, periodic: true)
        hueLum = CurveTable.isFlat(g.hueLum) ? nil : CurveTable(g.hueLum, periodic: true)
        lumSat = CurveTable.isFlat(g.lumSat) ? nil : CurveTable(g.lumSat, periodic: false)
    }

    @inline(__always) private func encodeOut(_ lin: SIMD3<Float>) -> SIMD3<Float> {
        var d = lin
        if cg.toneMap {
            d = SIMD3(Transfer.toneMap(d.x), Transfer.toneMap(d.y), Transfer.toneMap(d.z))
        } else {
            d = simd_clamp(d, SIMD3(repeating: 0), SIMD3(repeating: 1))
        }
        let e: Float = cg.output == .rec709A ? 1 / 1.961 : 1 / 2.4
        return SIMD3(powf(d.x, e), powf(d.y, e), powf(d.z, e))
    }

    @inline(__always) private func decodeInput(_ v: SIMD3<Float>) -> SIMD3<Float> {
        switch cg.inputSpace {
        case .slog3Cine, .slog3: return SIMD3(Transfer.slog3(v.x), Transfer.slog3(v.y), Transfer.slog3(v.z))
        case .rec709: return SIMD3(Transfer.rec709Inverse(v.x), Transfer.rec709Inverse(v.y), Transfer.rec709Inverse(v.z))
        }
    }

    func run(_ v0: SIMD3<Float>, stage: Stage = .full) -> SIMD3<Float> {
        var c: SIMD3<Float>
        // 1. Input transform
        if cg.mode == .lut {
            var v = simd_clamp(v0 + offsets, SIMD3(repeating: 0), SIMD3(repeating: 1))
            if let lut, p.lutOn, p.intensity > 0 {
                let s = lut.sample(v)
                v = v + (s - v) * Float(p.intensity)
            }
            c = v
            if cg.lutDisplayFix && cg.output == .rec709A {
                let e: Float = 2.4 / 1.961
                c = SIMD3(powf(max(0, c.x), e), powf(max(0, c.y), e), powf(max(0, c.z), e))
            }
        } else {
            var lin = decodeInput(v0) * linGain
            lin = inMatrix * lin
            if cg.working == .dwg {
                c = SIMD3(Transfer.diEncode(lin.x), Transfer.diEncode(lin.y), Transfer.diEncode(lin.z))
            } else {
                c = encodeOut(simd_max(lin, SIMD3(repeating: 0)))
            }
        }

        // 2. Primaries
        c += off
        c = lift + (gain - lift) * c
        c = SIMD3(c.x > 0 ? powf(c.x, gammaExp.x) : c.x,
                  c.y > 0 ? powf(c.y, gammaExp.y) : c.y,
                  c.z > 0 ? powf(c.z, gammaExp.z) : c.z)
        if cg.contrast != 1 {
            let pv = Float(cg.pivot)
            c = (c - SIMD3(repeating: pv)) * Float(cg.contrast) + SIMD3(repeating: pv)
        }
        if cg.shadows != 0 || cg.highlights != 0 {
            let y = min(1, max(0, YCC.luma(c)))
            let ws = y * (1 - y) * (1 - y) * 6.75
            let wh = y * y
            c += SIMD3(repeating: Float(cg.shadows) * 0.2 * ws + Float(cg.highlights) * 0.35 * wh)
        }
        // 3. Custom curves
        if let curveY { c = SIMD3(curveY.at(c.x), curveY.at(c.y), curveY.at(c.z)) }
        if let curveR { c.x = curveR.at(c.x) }
        if let curveG { c.y = curveG.at(c.y) }
        if let curveB { c.z = curveB.at(c.z) }
        if stage == .preSecondary { return c }

        // 4. Secondaries in Y/Cb/Cr
        var (y, cb, cr) = YCC.split(c)
        let chroma = (cb * cb + cr * cr).squareRoot()
        var satMul = Float(p.saturation)
        if cg.colorBoost != 0 {
            let n = min(1, chroma / 0.25)
            satMul *= max(0, 1 + Float(cg.colorBoost) * (1 - n))
        }
        if hueHue != nil || hueSat != nil || hueLum != nil, chroma > 1e-5 {
            let hx = Float(HueMath.x(forAngle: Double(atan2f(cr, cb))))
            if let hueHue {
                let a = hueHue.at(hx) * Float.pi / 2
                let ca = cosf(a), sa = sinf(a)
                (cb, cr) = (cb * ca - cr * sa, cb * sa + cr * ca)
            }
            if let hueSat { satMul *= max(0, 1 + hueSat.at(hx)) }
            if let hueLum { y += hueLum.at(hx) * 0.25 * min(1, chroma / 0.08) }
        }
        if let lumSat { satMul *= max(0, 1 + lumSat.at(y)) }
        c = YCC.join(y, cb * satMul, cr * satMul)

        // 5. Output transform for the managed wide-gamut workflow
        if cg.mode == .cst && cg.working == .dwg {
            var lin = SIMD3(Transfer.diDecode(c.x), Transfer.diDecode(c.y), Transfer.diDecode(c.z))
            lin = toOut * lin
            c = encodeOut(simd_max(lin, SIMD3(repeating: 0)))
        }

        // 6. Print film emulation (2383-style approximation)
        if cg.printFilm > 0 {
            let a = Float(cg.printFilm)
            let v = simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1))
            var f = SIMD3(Pipeline.pfeR.at(v.x), Pipeline.pfeG.at(v.y), Pipeline.pfeB.at(v.z))
            let (fy, fcb, fcr) = YCC.split(f)
            let s: Float = 1.06 - 0.3 * fy * fy
            f = YCC.join(fy, fcb * s, fcr * s)
            c = c + (f - c) * a
        }
        // 7. Output LUT (Rec.709 in/out)
        if let outLUT, cg.outputLUTMix > 0 {
            let v = simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1))
            c = v + (outLUT.sample(v) - v) * Float(cg.outputLUTMix)
        }
        return simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    static func hueDegrees(_ c: SIMD3<Float>) -> (deg: Double, chroma: Double) {
        let (_, cb, cr) = YCC.split(c)
        var d = Double(atan2f(cr, cb)) * 180 / .pi
        if d < 0 { d += 360 }
        return (d, Double((cb * cb + cr * cr).squareRoot()))
    }
}

// MARK: - Tolerant decoding (new fields get defaults)

enum Tolerant {
    static func decode<T: Codable>(_ type: T.Type, from data: Data, defaults: T) -> T? {
        guard let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)),
              let saved = try? JSONSerialization.jsonObject(with: data) else { return try? JSONDecoder().decode(T.self, from: data) }
        let merged = merge(base, saved)
        guard let d = try? JSONSerialization.data(withJSONObject: merged) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    private static func merge(_ a: Any, _ b: Any) -> Any {
        guard let da = a as? [String: Any], let db = b as? [String: Any] else { return b }
        var out = da
        for (k, v) in db { out[k] = da[k].map { merge($0, v) } ?? v }
        return out
    }
}
