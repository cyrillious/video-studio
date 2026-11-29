import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Spatial film effects that cannot live in a 3D cube.
struct FilmFX: Equatable {
    var grain = GrainFX()
    var glow = GlowFX()
    var halation = HalationFX()

    init() {}
    init(_ cg: ColorGrade) { grain = cg.grain; glow = cg.glow; halation = cg.halation }
    var isActive: Bool { grain.on || glow.on || halation.on }
}

enum Effects {
    private static let hiKernel = CIColorKernel(source: """
        kernel vec4 cl_hi(__sample s, float t) {
            vec3 c = max(s.rgb - vec3(t), vec3(0.0));
            return vec4(c, 1.0);
        }
        """)!
    private static let addKernel = CIColorKernel(source: """
        kernel vec4 cl_add(__sample a, __sample b, float r, float g, float bl, float s) {
            return vec4(a.rgb + b.rgb * vec3(r, g, bl) * s, a.a);
        }
        """)!
    /// Grain in display (code value) space, weighted per tonal zone.
    private static let grainKernel = CIColorKernel(source: """
        kernel vec4 cl_grain(__sample c, __sample n, float s, float sh, float mi, float hl) {
            float y = clamp(dot(c.rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
            float w = sh * (1.0 - y) * (1.0 - y) + mi * 2.0 * y * (1.0 - y) + hl * y * y;
            float g = (n.r + n.g + n.b) / 3.0 - 0.5;
            return vec4(c.rgb + vec3(g * s * w), c.a);
        }
        """)!

    static func apply(_ fx: FilmFX, to img: CIImage, time: Double) -> CIImage {
        guard fx.isActive else { return img }
        var out = img
        if fx.halation.on {
            out = bloom(out, threshold: fx.halation.threshold, radius: fx.halation.radius,
                        tint: (1.0, 0.28, 0.06), strength: fx.halation.strength * 1.6)
        }
        if fx.glow.on {
            out = bloom(out, threshold: fx.glow.threshold, radius: fx.glow.radius,
                        tint: (1.0, 0.97, 0.92), strength: fx.glow.strength)
        }
        if fx.grain.on { out = grain(out, fx.grain, time: time) }
        return out
    }

    /// Highlights above a threshold, blurred and added back in linear light.
    private static func bloom(_ img: CIImage, threshold: Double, radius: Double,
                              tint: (Double, Double, Double), strength: Double) -> CIImage {
        let e = img.extent
        guard e.width > 0, !e.isInfinite else { return img }
        let ds: CGFloat = 0.25
        let size = max(e.width, e.height)
        let tLin = pow(threshold, 2.2)
        guard var b = hiKernel.apply(extent: e, arguments: [img, tLin]) else { return img }
        b = b.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).scaledBy(x: ds, y: ds))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: max(0.5, radius * size * ds))
            .transformed(by: CGAffineTransform(scaleX: 1 / ds, y: 1 / ds).translatedBy(x: e.minX * ds, y: e.minY * ds))
            .cropped(to: e)
        return addKernel.apply(extent: e, arguments: [img, b, tint.0, tint.1, tint.2, strength]) ?? img
    }

    private static func grain(_ img: CIImage, _ g: GrainFX, time: Double) -> CIImage {
        let e = img.extent
        guard e.width > 0, !e.isInfinite else { return img }
        let code = img.matchedFromWorkingSpace(to: Grade.space) ?? img
        let px = max(0.5, g.size * max(e.width, e.height) / 1920)
        let frame = Int((time * 60).rounded())
        let tx = CGFloat((frame &* 7919) % 4096), ty = CGFloat((frame &* 104729) % 4096)
        var n = CIFilter.randomGenerator().outputImage!
            .transformed(by: CGAffineTransform(translationX: -tx, y: -ty))
            .transformed(by: CGAffineTransform(scaleX: px, y: px))
        if g.softness > 0.01 { n = n.applyingGaussianBlur(sigma: g.softness * px * 0.8) }
        n = n.cropped(to: e)
        let amp = g.strength * 0.35 * (1 + g.softness * 1.5)
        guard let out = grainKernel.apply(extent: e, arguments: [code, n, amp, g.shadows, g.mids, g.highlights]) else { return img }
        return out.matchedToWorkingSpace(from: Grade.space) ?? out
    }
}
