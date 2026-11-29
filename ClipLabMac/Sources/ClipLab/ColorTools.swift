import AppKit
import AVFoundation
import CoreImage
import Foundation

enum PickMode { case none, sample, hue, whiteBalance, skin }

enum HueCurveKind: String, CaseIterable {
    case hueHue, hueSat, hueLum, lumSat
    var label: String {
        switch self {
        case .hueHue: return "Hue vs Hue"
        case .hueSat: return "Hue vs Sat"
        case .hueLum: return "Hue vs Lum"
        case .lumSat: return "Lum vs Sat"
        }
    }
    var keyPath: WritableKeyPath<ColorGrade, [CurvePoint]> {
        switch self {
        case .hueHue: return \.hueHue
        case .hueSat: return \.hueSat
        case .hueLum: return \.hueLum
        case .lumSat: return \.lumSat
        }
    }
    var periodic: Bool { self != .lumSat }
}

struct PickSample {
    var source: SIMD3<Float>
    var pre: SIMD3<Float>
    var out: SIMD3<Float>
    var u: Double
    var v: Double
}

struct PowerGrade: Codable, Identifiable {
    var id: String { (builtIn ? "builtin:" : "user:") + name }
    var name: String
    var params: GradeParams
    var builtIn = false
}

private final class PixelBufferBox: @unchecked Sendable {
    let image: CIImage
    init(_ pb: CVPixelBuffer) { image = CIImage(cvPixelBuffer: pb) }
}

extension Editor {
    var currentOutLUT: CubeLUT? {
        guard let id = params.cg.outputLUT else { return nil }
        return outLuts.first { $0.id == id }
    }

    func pipeline(_ p: GradeParams? = nil) -> Pipeline {
        let pp = p ?? params
        return Pipeline(lut: luts.first { $0.id == pp.look }, params: pp, outLUT: currentOutLUT)
    }

    func makeGrade(size: Int = 65) -> Grade {
        Grade(cube: Baker.bake(currentLUT, params, size: size, outLUT: currentOutLUT), size: size, fx: FilmFX(params.cg))
    }

    var gradeLabel: String {
        if params.cg.mode == .cst { return params.cg.working == .dwg ? "CST DWG" : "CST 709" }
        return params.lutOn ? (currentLUT?.name ?? "Look") : "Ohne Look"
    }

    // MARK: Output LUTs

    func loadOutLuts() {
        let items = (try? FileManager.default.contentsOfDirectory(at: Paths.outputLuts, includingPropertiesForKeys: nil)) ?? []
        outLuts = items.filter { $0.pathExtension.lowercased() == "cube" }.compactMap { try? CubeLUT.load(url: $0) }
            .sorted { $0.name < $1.name }
    }

    func importOutLUT(_ url: URL) {
        let dest = Paths.outputLuts.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            _ = try CubeLUT.load(url: dest)
            loadOutLuts()
            params.cg.outputLUT = dest.deletingPathExtension().lastPathComponent
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Scopes

    /// Paused: grade a cached source frame. Playing: handled by `pollScopes`.
    func scheduleScopes() {
        guard scopesActive, !isPlaying, clip != nil else { return }
        scopeTask?.cancel()
        scopeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard let self, !Task.isCancelled, let src = await self.sourceFrame() else { return }
            let t = self.time, zoom = self.vectorZoom
            let box = SendableBox(src)
            let imgs = await Task.detached(priority: .userInitiated) {
                ScopeMath.compute(LiveGrade.shared.render(box.value, time: t, allowCompare: false), zoom: zoom)
            }.value
            guard !Task.isCancelled else { return }
            self.scopes = imgs
            if var s = self.sample {
                s.out = self.pipeline().run(s.source)
                s.pre = self.pipeline().run(s.source, stage: .preSecondary)
                self.sample = s
            }
        }
    }

    func pollScopes() {
        guard scopesActive, isPlaying, !scopeBusy, let out = videoOutput else { return }
        let t = out.itemTime(forHostTime: CACurrentMediaTime())
        guard out.hasNewPixelBuffer(forItemTime: t),
              let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { return }
        scopeBusy = true
        let box = PixelBufferBox(pb)
        let zoom = vectorZoom
        Task.detached(priority: .utility) {
            let s = ScopeMath.compute(box.image, zoom: zoom)
            await MainActor.run {
                self.scopes = s
                self.scopeBusy = false
            }
        }
    }

    func sourceFrame() async -> CIImage? {
        let t = time
        if let f = srcFrame, abs(srcFrameTime - t) < 0.0005 { return f }
        guard let g = frameGen,
              let (cg, _) = try? await g.image(at: CMTime(seconds: t, preferredTimescale: 600)) else { return nil }
        let img = CIImage(cgImage: cg)
        srcFrame = img
        srcFrameTime = t
        return img
    }

    // MARK: Eyedropper

    /// u, v: normalized position in the displayed image (origin top-left).
    func pick(u: Double, v: Double) {
        let mode = pickMode
        pickMode = .none
        if isPlaying { pause() }
        Task {
            guard let src = await sourceFrame() else { return }
            let e = src.extent
            let px = e.minX + u * e.width, py = e.minY + (1 - v) * e.height
            let rect = CGRect(x: floor(px) - 2, y: floor(py) - 2, width: 5, height: 5).intersection(e)
            guard rect.width >= 1, rect.height >= 1 else { return }
            let w = Int(rect.width), h = Int(rect.height)
            var buf = [Float](repeating: 0, count: w * h * 4)
            sharedCIContext.render(src, toBitmap: &buf, rowBytes: w * 16, bounds: rect, format: .RGBAf, colorSpace: Grade.space)
            var s = SIMD3<Float>(repeating: 0)
            for i in 0..<(w * h) { s += SIMD3(buf[i * 4], buf[i * 4 + 1], buf[i * 4 + 2]) }
            s /= Float(w * h)
            let pipe = pipeline()
            sample = PickSample(source: s, pre: pipe.run(s, stage: .preSecondary), out: pipe.run(s), u: u, v: v)
            switch mode {
            case .hue: addCurvePoints(at: s)
            case .whiteBalance: neutralize(s)
            case .skin: matchSkin()
            default: break
            }
        }
    }

    /// Adds three points (like Resolve's eyedropper) around the sampled color on the active hue curve.
    func addCurvePoints(at source: SIMD3<Float>) {
        let pre = pipeline().run(source, stage: .preSecondary)
        let kind = hueCurve
        let x: Double
        if kind == .lumSat {
            x = Double(min(1, max(0, YCC.luma(pre))))
        } else {
            let (_, cb, cr) = YCC.split(pre)
            x = HueMath.x(forAngle: Double(atan2f(cr, cb)))
        }
        let (pts, idx) = insertBump(params.cg[keyPath: kind.keyPath], at: x, width: kind == .lumSat ? 0.15 : 0.07, periodic: kind.periodic)
        params.cg[keyPath: kind.keyPath] = pts
        selectedCurvePoint = idx
    }

    private func insertBump(_ input: [CurvePoint], at x: Double, width: Double, periodic: Bool) -> ([CurvePoint], Int) {
        var pts = input
        func wrap(_ v: Double) -> Double { periodic ? v - floor(v) : min(1, max(0, v)) }
        let xs = [wrap(x - width), wrap(x), wrap(x + width)]
        let values = xs.map { Interp.eval(pts, periodic: periodic, $0) }
        func dist(_ a: Double, _ b: Double) -> Double {
            let d = abs(a - b)
            return periodic ? min(d, 1 - d) : d
        }
        pts.removeAll { p in
            let isEnd = !periodic && (p.x <= 0.0001 || p.x >= 0.9999)
            return !isEnd && xs.contains { dist($0, p.x) < width * 0.45 }
        }
        for (i, xx) in xs.enumerated() where !(!periodic && (xx <= 0.0001 || xx >= 0.9999) && i != 1) {
            pts.append(CurvePoint(x: xx, y: values[i]))
        }
        let idx = pts.lastIndex { abs($0.x - xs[1]) < 1e-9 } ?? pts.count - 1
        return (pts, idx)
    }

    /// Rotates the sampled hue exactly onto the skin tone line (123°) with a local Hue vs Hue bump.
    func matchSkin() {
        guard let s = sample else { return }
        let pre = pipeline().run(s.source, stage: .preSecondary)
        let (_, cb, cr) = YCC.split(pre)
        guard (cb * cb + cr * cr).squareRoot() > 0.008 else {
            error = "Die gewählte Stelle ist fast farblos. Klicke direkt auf Haut."
            return
        }
        let x = HueMath.x(forAngle: Double(atan2f(cr, cb)))
        var (pts, idx) = insertBump(params.cg.hueHue, at: x, width: 0.09, periodic: true)
        var p = params
        for _ in 0..<8 {
            p.cg.hueHue = pts
            let out = pipeline(p).run(s.source)
            let (deg, chroma) = Pipeline.hueDegrees(out)
            guard chroma > 0.005 else { break }
            var err = HueMath.skinLineDegrees - deg
            if err > 180 { err -= 360 }
            if err < -180 { err += 360 }
            if abs(err) < 0.25 { break }
            pts[idx].y = min(1, max(-1, pts[idx].y + err / 90))
        }
        params.cg.hueHue = pts
        hueCurve = .hueHue
        selectedCurvePoint = idx
    }

    /// Neutral-gray eyedropper: sets temperature/tint (linear gain) so the sample becomes neutral.
    func neutralize(_ s: SIMD3<Float>) {
        let step = GradeParams.wbStep
        var t: Double, k: Double
        if params.cg.mode == .cst && params.cg.inputSpace == .rec709 {
            let r = Double(max(1e-4, Transfer.rec709Inverse(s.x))), g = Double(max(1e-4, Transfer.rec709Inverse(s.y)))
            let b = Double(max(1e-4, Transfer.rec709Inverse(s.z)))
            let per = step / GradeParams.stop
            t = log2(b / r) / (2 * per)
            k = log2(g / (r * b).squareRoot()) / per
        } else {
            t = Double(s.z - s.x) / (2 * step)
            k = Double(s.y - (s.x + s.z) / 2) / step
        }
        params.temp = min(1.5, max(-1.5, t))
        params.tint = min(1.5, max(-1.5, k))
    }

    // MARK: Auto contrast

    /// Like Resolve's auto balance for levels: sets black and white point (lift/gain) and a mild gamma
    /// from the current frame, so the image uses the full range instead of looking flat.
    func autoContrast() {
        if isPlaying { pause() }
        Task {
            guard let src = await sourceFrame() else { return }
            let px = ScopeMath.floatPixels(src)
            let p = params
            let lut = currentLUT, out = currentOutLUT
            let r = await Task.detached(priority: .userInitiated) { AutoLevels.solve(px, params: p, lut: lut, outLUT: out) }.value
            guard let r else { return }
            params.cg.lift.m = r.lift
            params.cg.gain.m = r.gain
            params.cg.gamma.m = r.gamma
        }
    }

    // MARK: Grade clipboard and PowerGrades

    func copyGrade() { gradeClipboard = params }

    func pasteGrade() {
        guard let g = gradeClipboard else { return }
        params = g
    }

    func resetGrade() {
        var p = GradeParams()
        p.look = params.look
        p.cg.mode = params.cg.mode
        p.cg.inputSpace = params.cg.inputSpace
        p.cg.working = params.cg.working
        p.cg.output = params.cg.output
        p.cg.toneMap = params.cg.toneMap
        params = p
    }

    func loadPowerGrades() {
        let items = (try? FileManager.default.contentsOfDirectory(at: Paths.powerGrades, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let user: [PowerGrade] = items.filter { $0.pathExtension == "json" }.compactMap { u in
            guard let d = try? Data(contentsOf: u) else { return nil }
            return Tolerant.decode(PowerGrade.self, from: d, defaults: PowerGrade(name: "", params: GradeParams()))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        powerGrades = PowerGrade.builtIns + user
    }

    func savePowerGrade(name: String) {
        let clean = name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        guard !clean.isEmpty else { return }
        let pg = PowerGrade(name: clean, params: params)
        if let d = try? JSONEncoder().encode(pg) {
            try? d.write(to: Paths.powerGrades.appendingPathComponent(clean + ".json"))
        }
        loadPowerGrades()
    }

    func deletePowerGrade(_ pg: PowerGrade) {
        guard !pg.builtIn else { return }
        try? FileManager.default.removeItem(at: Paths.powerGrades.appendingPathComponent(pg.name + ".json"))
        loadPowerGrades()
    }

    func apply(_ pg: PowerGrade) {
        var p = pg.params
        if !luts.contains(where: { $0.id == p.look }) { p.look = params.look }
        params = p
    }
}

struct SendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ v: T) { value = v }
}

extension PowerGrade {
    /// Starting points. "Dense Film" follows the common Resolve recipe: highlights down, gamma up,
    /// lift down, negative color boost, one color popped with Hue vs Sat, grain kept out of the mids.
    static var builtIns: [PowerGrade] {
        var dense = GradeParams()
        dense.look = "FX30_SLog3_Alpenglow"
        dense.cg.highlights = -0.5
        dense.cg.gamma.m = 0.05
        dense.cg.lift.m = -0.025
        dense.cg.shadows = -0.12
        dense.cg.colorBoost = -0.25
        let redX = HueMath.x(forAngle: HueMath.redAngle)
        dense.cg.hueSat = ColorGrade.neutralHue.filter { abs($0.x - redX) > 0.1 } + [
            CurvePoint(x: redX - 0.07, y: 0), CurvePoint(x: redX, y: 0.35), CurvePoint(x: redX + 0.07, y: 0),
        ]
        dense.cg.grain = GrainFX(on: true, strength: 0.4, size: 1.1, softness: 0.35, shadows: 1, mids: 0.15, highlights: 0.85)

        var milky = GradeParams()
        milky.look = "FX30_SLog3_Film_Summit"
        milky.cg.curveY = [CurvePoint(x: 0, y: 0.07), CurvePoint(x: 0.25, y: 0.235), CurvePoint(x: 1, y: 0.97)]
        milky.cg.printFilm = 0.6
        milky.cg.halation = HalationFX(on: true, threshold: 0.72, strength: 0.4, radius: 0.006)
        milky.cg.grain = GrainFX(on: true, strength: 0.3, size: 1.3, softness: 0.5, shadows: 1, mids: 0.2, highlights: 0.7)

        var pfe = GradeParams()
        pfe.look = "FX30_SLog3_Neutral_709"
        pfe.cg.printFilm = 1
        pfe.cg.contrast = 1.05
        pfe.cg.halation = HalationFX(on: true, threshold: 0.75, strength: 0.3, radius: 0.005)

        var dwg = GradeParams()
        dwg.cg.mode = .cst
        dwg.cg.working = .dwg
        dwg.cg.pivot = 0.336

        var tech = GradeParams()
        tech.cg.mode = .cst

        return [
            PowerGrade(name: "Dense Film (Video-Rezept)", params: dense, builtIn: true),
            PowerGrade(name: "Milky Blacks + Halation", params: milky, builtIn: true),
            PowerGrade(name: "Print-Film 2383-Stil", params: pfe, builtIn: true),
            PowerGrade(name: "CST · DaVinci Wide Gamut", params: dwg, builtIn: true),
            PowerGrade(name: "CST · Rec.709 technisch", params: tech, builtIn: true),
        ]
    }
}

enum AutoLevels {
    static let black: Float = 0.015
    static let white: Float = 0.94

    static func solve(_ px: [SIMD3<Float>], params: GradeParams, lut: CubeLUT?, outLUT: CubeLUT?) -> (lift: Double, gain: Double, gamma: Double)? {
        guard px.count > 100 else { return nil }
        var p = params
        p.cg.lift.m = 0; p.cg.gain.m = 0; p.cg.gamma.m = 0
        let pipe = Pipeline(lut: lut, params: p, outLUT: outLUT)
        var ys = px.map { YCC.luma(pipe.run($0)) }
        ys.sort()
        func q(_ f: Double) -> Float { ys[min(ys.count - 1, max(0, Int(Double(ys.count - 1) * f)))] }
        let lo = q(0.003), hi = q(0.997), med = q(0.5)
        // Targets come from the look itself: what it renders for true black and for a bright white.
        // That keeps a film look's black density instead of forcing pure black.
        var tBlack = black, tWhite = white
        if p.cg.mode == .lut {
            let blackIn = Float((95.0 - 64) / 876), whiteIn = Float((760.0 - 64) / 876)
            tBlack = min(0.2, max(black, YCC.luma(pipe.run(SIMD3(repeating: blackIn)))))
            tWhite = max(0.6, min(white, YCC.luma(pipe.run(SIMD3(repeating: whiteIn)))))
        }
        let span = min(2.2, max(0.6, (tWhite - tBlack) / max(0.05, hi - lo)))
        let lift = tBlack - span * lo
        let gain = lift + span
        // Mild gamma: only pull the median into a pleasant range, never force it.
        let m = min(0.99, max(0.01, lift + span * med))
        let target = min(0.45, max(0.33, m))
        let e = log(target) / log(m)
        let g = min(0.25, max(-0.25, -log2(e) / 2))
        return (Double(lift), Double(gain - 1), Double(g))
    }
}
