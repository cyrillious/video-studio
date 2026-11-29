import AppKit
import AVFoundation
import SwiftUI

enum Page: String { case edit, color }

// MARK: - Color page (DaVinci-style)

struct ColorPage: View {
    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                GalleryPanel().frame(width: 232)
                ColorViewer()
                ScopesPanel().frame(width: 330)
            }
            ClipStrip().frame(height: 82)
            ColorPalette().frame(height: 300)
        }
        .padding([.horizontal, .bottom], 3)
    }
}

// MARK: Viewer

struct ColorViewer: View {
    @EnvironmentObject var ed: Editor

    var body: some View {
        Panel(title: "Viewer", subtitle: ed.clip?.name ?? "Kein Clip", accessory: {
            Text(pipelineSummary).foregroundStyle(Theme.dim).lineLimit(1)
        }) {
            GeometryReader { geo in
                let r = ed.renderSize.width > 0 ? AVMakeRect(aspectRatio: ed.renderSize, insideRect: CGRect(origin: .zero, size: geo.size)) : .zero
                ZStack {
                    Color.black
                    PlayerView(player: ed.player)
                    if ed.clip == nil {
                        Text("Clip unten auswählen").foregroundStyle(Theme.dim)
                    } else if ed.loading {
                        ProgressView().controlSize(.small)
                    }
                    if let s = ed.sample, r.width > 0 {
                        Crosshair().stroke(Color.white, lineWidth: 1.2).frame(width: 22, height: 22)
                            .shadow(color: .black, radius: 1)
                            .position(x: r.minX + s.u * r.width, y: r.minY + s.v * r.height)
                            .allowsHitTesting(false)
                    }
                    if ed.compare != .off, r.width > 0 {
                        let x = r.minX + r.width * ed.split
                        Text(ed.compare == .log ? "S-LOG3" : "NEUTRAL 709").viewerTag().position(x: x - 50, y: r.minY + 18)
                        Text(ed.gradeLabel.uppercased()).viewerTag().position(x: x + 50, y: r.minY + 18)
                    }
                    if ed.pickMode != .none {
                        Text(pickHint).viewerTag().padding(.top, 10).frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    clearTextFocus()
                    guard ed.pickMode == .none, ed.compare != .off, r.width > 0 else { return }
                    ed.split = min(1, max(0, (g.location.x - r.minX) / r.width))
                }.onEnded { g in
                    if ed.pickMode != .none {
                        guard r.width > 0, r.contains(g.location) else { return }
                        ed.pick(u: (g.location.x - r.minX) / r.width, v: (g.location.y - r.minY) / r.height)
                    } else if ed.compare == .off, abs(g.translation.width) < 3 {
                        ed.togglePlay()
                    }
                })
                .onHover { inside in
                    if inside && ed.pickMode != .none { NSCursor.crosshair.push() } else { NSCursor.pop() }
                }
            }
            HStack(spacing: 4) {
                Text(timecode(ed.time, fps: ed.fps)).foregroundStyle(Theme.blue).monospacedDigit().frame(width: 92, alignment: .leading)
                MiniScrubber().frame(height: 14)
                IconButton(symbol: "backward.frame.fill", help: "1 Frame zurück (←)") { ed.step(-1) }
                IconButton(symbol: ed.isPlaying ? "pause.fill" : "play.fill", help: "Abspielen (Leertaste)") { ed.togglePlay() }
                IconButton(symbol: "forward.frame.fill", help: "1 Frame vor (→)") { ed.step(1) }
                IconButton(symbol: "repeat", active: ed.loop, help: "Loop") { ed.loop.toggle() }
                IconButton(symbol: "rectangle.split.2x1", active: ed.compare != .off, help: "Vorher/Nachher (C)") {
                    ed.compare = ed.compare == .off ? .neutral : .off
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8).frame(height: 34)
        }
    }

    private var pipelineSummary: String {
        let cg = ed.params.cg
        if cg.mode == .lut { return "S-Log3 → Look \(ed.params.lutOn ? (ed.currentLUT?.name ?? "") : "aus") → Rec.709-A" }
        let w = cg.working == .dwg ? "DWG/Intermediate" : "Rec.709"
        return "\(cg.inputSpace.label) → \(w) → \(cg.output.label)"
    }

    private var pickHint: String {
        switch ed.pickMode {
        case .none: return ""
        case .sample: return "PIPETTE: STELLE IM BILD KLICKEN"
        case .hue: return "PIPETTE: FARBE FÜR \(ed.hueCurve.label.uppercased()) KLICKEN"
        case .whiteBalance: return "WEISSABGLEICH: NEUTRALES GRAU/WEISS KLICKEN"
        case .skin: return "HAUT KLICKEN: WIRD AUF DIE HAUTLINIE GEDREHT"
        }
    }
}

struct Crosshair: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addEllipse(in: r.insetBy(dx: 5, dy: 5))
        p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.minY + 5))
        p.move(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY - 5))
        p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.minX + 5, y: r.midY))
        p.move(to: CGPoint(x: r.maxX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX - 5, y: r.midY))
        return p
    }
}

extension Text {
    func viewerTag() -> some View {
        self.font(.system(size: 10, weight: .medium)).kerning(0.6).foregroundStyle(Theme.text)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Color.black.opacity(0.7)).cornerRadius(2)
    }
}

// MARK: Scopes

struct ScopesPanel: View {
    @EnvironmentObject var ed: Editor

    var body: some View {
        Panel(title: "Scopes") {
            VStack(spacing: 8) {
                Segmented(options: ScopeKind.allCases.map { ($0, $0.label) }, value: $ed.scopeKind)
                Group {
                    switch ed.scopeKind {
                    case .vector:
                        VectorscopeView(image: ed.scopes.vector, zoom: ed.vectorZoom, skinLine: ed.skinLine, sample: ed.sample?.out)
                    case .wave:
                        WaveScopeView(image: ed.scopes.wave, parade: false)
                    case .parade:
                        WaveScopeView(image: ed.scopes.parade, parade: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if ed.scopeKind == .vector {
                    HStack(spacing: 8) {
                        Segmented(options: [(1.0, "1×"), (2.0, "2×"), (4.0, "4×")], value: $ed.vectorZoom).frame(width: 110)
                        Toggle("Hautlinie", isOn: $ed.skinLine).toggleStyle(.checkbox).font(.system(size: 11))
                        Spacer(minLength: 0)
                    }
                }
                skinTools
            }
            .padding(8)
        }
    }

    @ViewBuilder private var skinTools: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ToolButton(title: "Pipette", symbol: "eyedropper", active: ed.pickMode == .sample) { ed.pickMode = ed.pickMode == .sample ? .none : .sample }
                ToolButton(title: "Haut angleichen", symbol: "person.crop.circle", active: ed.pickMode == .skin) {
                    ed.pickMode = ed.pickMode == .skin ? .none : .skin
                }
            }
            if let s = ed.sample {
                let (deg, chroma) = Pipeline.hueDegrees(s.out)
                let d = skinDelta(deg)
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(.sRGB, red: Double(s.out.x), green: Double(s.out.y), blue: Double(s.out.z)))
                        .frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(String(format: "Hue %.0f° · Sat %.0f%% · Δ Hautlinie %@%.0f°", deg, chroma / 0.5 * 100, d >= 0 ? "+" : "", d))
                        Text(String(format: "RGB %d / %d / %d (10-bit)", Int(s.out.x * 1023), Int(s.out.y * 1023), Int(s.out.z * 1023)))
                            .foregroundStyle(Theme.faint)
                    }
                    Spacer(minLength: 0)
                    Button("Auf Hautlinie") { ed.matchSkin() }
                        .buttonStyle(.plain).foregroundStyle(Theme.blue)
                        .help("Dreht den Farbton der gemessenen Stelle mit einer lokalen Hue-vs-Hue-Korrektur exakt auf 123°.")
                }
                .font(.system(size: 11)).monospacedDigit()
            } else {
                Text("Haut anklicken: Punkt erscheint im Vectorscope, Abweichung zur Hautlinie wird gemessen.")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

func skinDelta(_ deg: Double) -> Double {
    var d = HueMath.skinLineDegrees - deg
    if d > 180 { d -= 360 }
    if d < -180 { d += 360 }
    return d
}

struct ToolButton: View {
    let title: String
    let symbol: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(.system(size: 11))
            .foregroundStyle(active ? Color.white : Theme.text)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 3).fill(active ? Theme.blue : Color(hex: 0x3A3A3A)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: Gallery

struct GalleryPanel: View {
    @EnvironmentObject var ed: Editor
    @EnvironmentObject var ex: Exporter

    var body: some View {
        Panel(title: "Galerie", subtitle: "PowerGrades") {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(ed.powerGrades) { pg in
                        PowerGradeRow(pg: pg)
                    }
                }
                .padding(6)
            }
            VStack(spacing: 6) {
                ToolButton(title: "Grade als PowerGrade speichern…", symbol: "square.and.arrow.down") { saveGrade() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    ToolButton(title: "Kopieren", symbol: "doc.on.doc") { ed.copyGrade() }
                    ToolButton(title: "Einfügen", symbol: "doc.on.clipboard") { ed.pasteGrade() }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    ToolButton(title: "Zurücksetzen", symbol: "arrow.counterclockwise") { ed.resetGrade() }
                    ToolButton(title: "Export", symbol: "square.and.arrow.up") { exportNow() }
                    Spacer(minLength: 0)
                }
            }
            .padding(8)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }

    private func saveGrade() {
        let a = NSAlert()
        a.messageText = "PowerGrade speichern"
        a.informativeText = "Speichert alle Einstellungen dieses Clips als wiederverwendbaren Grade."
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        tf.stringValue = ed.clip.map { ($0.name as NSString).deletingPathExtension } ?? "Mein Grade"
        a.accessoryView = tf
        a.addButton(withTitle: "Speichern")
        a.addButton(withTitle: "Abbrechen")
        if a.runModal() == .alertFirstButtonReturn { ed.savePowerGrade(name: tf.stringValue) }
    }

    private func exportNow() {
        guard let c = ed.clip else { return }
        let r: ClosedRange<Double>? = (ed.inPoint != nil || ed.outPoint != nil) ? (ed.inPoint ?? 0)...(ed.outPoint ?? ed.duration) : nil
        ex.export(clip: c, grade: ed.makeGrade(), lookName: ed.gradeLabel, range: r, resolution: .source)
    }
}

struct PowerGradeRow: View {
    @EnvironmentObject var ed: Editor
    let pg: PowerGrade
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: pg.builtIn ? "sparkles" : "paintpalette").foregroundStyle(pg.builtIn ? Theme.log : Theme.dim)
                .frame(width: 14)
            Text(pg.name).foregroundStyle(Theme.text).lineLimit(1)
            Spacer(minLength: 0)
            if hover && !pg.builtIn {
                Button { ed.deletePowerGrade(pg) } label: { Image(systemName: "trash").foregroundStyle(Theme.faint) }
                    .buttonStyle(.plain).help("Löschen")
            }
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 3).fill(hover ? Color(hex: 0x333333) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { ed.apply(pg) }
        .help("Klick wendet den Grade auf den aktuellen Clip an")
    }
}

// MARK: Clip strip

struct ClipStrip: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var ed: Editor

    var body: some View {
        Panel(title: "Clips", accessory: {
            TextField("filtern", text: $lib.search)
                .textFieldStyle(.plain).font(.system(size: 11)).frame(width: 120)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 3).fill(Theme.field))
                .onSubmit { clearTextFocus() }.onExitCommand { clearTextFocus() }
        }) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(lib.filtered) { c in
                        StripCell(clip: c, selected: ed.clip?.id == c.id)
                            .onTapGesture { clearTextFocus(); ed.open(c) }
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
            }
        }
    }
}

struct StripCell: View {
    let clip: Clip
    let selected: Bool
    @State private var img: NSImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(hex: 0x111111)
            if let img { Image(nsImage: img).resizable().scaledToFill() }
            Text((clip.name as NSString).deletingPathExtension).font(.system(size: 9)).foregroundStyle(.white)
                .padding(.horizontal, 3).background(Color.black.opacity(0.6)).cornerRadius(2).padding(2)
        }
        .frame(width: 80, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(selected ? Theme.log : Color.clear, lineWidth: 2))
        .task(id: clip.id) { img = await Thumbnailer.shared.thumb(for: clip) }
    }
}

// MARK: Palette

enum PaletteTab: String, CaseIterable {
    case primaries, curves, cms, film
    var label: String {
        switch self {
        case .primaries: return "Primaries"
        case .curves: return "Kurven"
        case .cms: return "Farbmanagement & LUTs"
        case .film: return "Film & Textur"
        }
    }
    var symbol: String {
        switch self {
        case .primaries: return "circle.circle"
        case .curves: return "point.topleft.down.to.point.bottomright.curvepath"
        case .cms: return "cube"
        case .film: return "film"
        }
    }
}

struct ColorPalette: View {
    @EnvironmentObject var ed: Editor
    @State private var tab: PaletteTab = .primaries

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(PaletteTab.allCases, id: \.self) { t in
                    Button { tab = t } label: {
                        HStack(spacing: 6) {
                            Image(systemName: t.symbol)
                            Text(t.label)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(tab == t ? Theme.text : Theme.dim)
                        .padding(.horizontal, 12).frame(maxHeight: .infinity)
                        .overlay(alignment: .bottom) { Rectangle().fill(tab == t ? Theme.log : .clear).frame(height: 2) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .frame(height: 30)
            .padding(.horizontal, 6)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
            Group {
                switch tab {
                case .primaries: PrimariesTab()
                case .curves: CurvesTab()
                case .cms: ColorManagementTab()
                case .film: FilmTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: Primaries

struct PrimariesTab: View {
    @EnvironmentObject var ed: Editor

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ColorWheelView(title: "Lift", wheel: $ed.params.cg.lift, chroma: 0.12, base: 0, masterRange: 0.5)
            ColorWheelView(title: "Gamma", wheel: $ed.params.cg.gamma, chroma: 0.25, base: 0, masterRange: 0.5)
            ColorWheelView(title: "Gain", wheel: $ed.params.cg.gain, chroma: 0.25, base: 1, masterRange: 1)
            ColorWheelView(title: "Offset", wheel: $ed.params.cg.offset, chroma: 0.12, base: 0, masterRange: 0.5)
            Divider().background(Theme.line)
            VStack(spacing: 9) {
                LumetriSlider(label: "Kontrast", value: $ed.params.cg.contrast, range: 0...2, defaultValue: 1) { String(format: "%.3f", $0) }
                LumetriSlider(label: "Pivot", value: $ed.params.cg.pivot, range: 0...1, defaultValue: ed.params.cg.working == .dwg && ed.params.cg.mode == .cst ? 0.336 : 0.435) { String(format: "%.3f", $0) }
                LumetriSlider(label: "Schatten", value: $ed.params.cg.shadows, range: -1...1, defaultValue: 0) { pct($0) }
                LumetriSlider(label: "Lichter", value: $ed.params.cg.highlights, range: -1...1, defaultValue: 0) { pct($0) }
                LumetriSlider(label: "Color Boost", value: $ed.params.cg.colorBoost, range: -1...1, defaultValue: 0) { pct($0) }
                LumetriSlider(label: "Sättigung", value: $ed.params.saturation, range: 0...2, defaultValue: 1,
                              gradient: [Color(hex: 0x777777), Color(hex: 0xD35A5A), Color(hex: 0xE8C14A), Color(hex: 0x4FC0D0)]) { "\(Int(($0 * 100).rounded()))" }
            }
            .frame(minWidth: 220)
            VStack(spacing: 9) {
                LumetriSlider(label: "Belichtung", value: $ed.params.exposure, range: -3...3, defaultValue: 0) { String(format: "%@%.2f", $0 > 0.004 ? "+" : "", $0) }
                LumetriSlider(label: "Temperatur", value: $ed.params.temp, range: -1.5...1.5, defaultValue: 0,
                              gradient: [Color(hex: 0x3C7BD6), Color(hex: 0x9A9A9A), Color(hex: 0xE4A63A)]) { "\(Int(($0 * 100).rounded()))" }
                LumetriSlider(label: "Tönung", value: $ed.params.tint, range: -1.5...1.5, defaultValue: 0,
                              gradient: [Color(hex: 0x3FB85A), Color(hex: 0x9A9A9A), Color(hex: 0xC54FC5)]) { "\(Int(($0 * 100).rounded()))" }
                HStack(spacing: 6) {
                    ToolButton(title: "Weissabgleich-Pipette", symbol: "eyedropper.halffull", active: ed.pickMode == .whiteBalance) {
                        ed.pickMode = ed.pickMode == .whiteBalance ? .none : .whiteBalance
                    }
                    ToolButton(title: "Auto-Kontrast", symbol: "wand.and.stars") { ed.autoContrast() }
                        .help("Setzt Schwarz- und Weisspunkt (Lift/Gain) und Gamma aus dem aktuellen Frame.")
                    Spacer(minLength: 0)
                }
                Text("Belichtung und Weissabgleich wirken als linearer Gain vor der Transformation (im Log-Signal bzw. in Linear Light). Doppelklick setzt zurück.")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Primaries zurücksetzen") {
                    let cg = ed.params.cg
                    var n = ColorGrade()
                    n.mode = cg.mode; n.inputSpace = cg.inputSpace; n.working = cg.working; n.output = cg.output; n.toneMap = cg.toneMap
                    n.curveY = cg.curveY; n.curveR = cg.curveR; n.curveG = cg.curveG; n.curveB = cg.curveB
                    n.hueHue = cg.hueHue; n.hueSat = cg.hueSat; n.hueLum = cg.hueLum; n.lumSat = cg.lumSat
                    n.printFilm = cg.printFilm; n.outputLUT = cg.outputLUT; n.outputLUTMix = cg.outputLUTMix
                    n.grain = cg.grain; n.glow = cg.glow; n.halation = cg.halation
                    n.pivot = cg.mode == .cst && cg.working == .dwg ? 0.336 : 0.435
                    ed.params.cg = n
                    ed.params.exposure = 0; ed.params.temp = 0; ed.params.tint = 0; ed.params.saturation = 1
                }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.blue)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(minWidth: 220)
        }
        .padding(12)
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))" }
}

/// Resolve-style color wheel: drag the puck for color, drag the bar below for the master value.
struct ColorWheelView: View {
    let title: String
    @Binding var wheel: Wheel
    let chroma: Double
    let base: Double
    let masterRange: Double
    @State private var start: Wheel?

    private static let ring: AngularGradient = {
        let stops = stride(from: 0.0, through: 360.0, by: 15.0).map { theta -> Color in
            let phi = -theta * .pi / 180
            let c = YCC.join(0.55, Float(0.24 * cos(phi)), Float(0.24 * sin(phi)))
            return Color(.sRGB, red: Double(min(1, max(0, c.x))), green: Double(min(1, max(0, c.y))), blue: Double(min(1, max(0, c.z))))
        }
        return AngularGradient(colors: stops, center: .center)
    }()

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                Spacer()
                Button { wheel = Wheel() } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 10)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.dim).help("\(title) zurücksetzen")
            }
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                let r = side / 2 - 6
                ZStack {
                    Circle().fill(Self.ring).frame(width: side, height: side)
                    Circle().fill(Color(hex: 0x1C1C1C)).frame(width: side - 10, height: side - 10)
                    Circle().fill(RadialGradient(colors: [Color.white.opacity(0.06), .clear], center: .center, startRadius: 0, endRadius: r))
                        .frame(width: side - 10, height: side - 10)
                    Path { p in
                        p.move(to: CGPoint(x: side / 2 - 6, y: side / 2)); p.addLine(to: CGPoint(x: side / 2 + 6, y: side / 2))
                        p.move(to: CGPoint(x: side / 2, y: side / 2 - 6)); p.addLine(to: CGPoint(x: side / 2, y: side / 2 + 6))
                    }
                    .stroke(Color.white.opacity(0.25))
                    Circle().stroke(Color.white, lineWidth: 1.5).frame(width: 12, height: 12)
                        .background(Circle().fill(puckColor))
                        .position(x: side / 2 + wheel.x * r, y: side / 2 - wheel.y * r)
                }
                .frame(width: side, height: side)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    clearTextFocus()
                    if start == nil { start = wheel }
                    guard let s = start else { return }
                    var x = s.x + g.translation.width / r * 0.6
                    var y = s.y - g.translation.height / r * 0.6
                    let len = (x * x + y * y).squareRoot()
                    if len > 1 { x /= len; y /= len }
                    wheel.x = x; wheel.y = y
                }.onEnded { _ in start = nil })
                .onTapGesture(count: 2) { wheel.x = 0; wheel.y = 0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 110, minHeight: 110)
            MasterBar(value: $wheel.m, range: masterRange)
                .frame(height: 14)
            HStack(spacing: 0) {
                readout("Y", base + wheel.m, Theme.text)
                readout("R", channel(0), Color(hex: 0xE57373))
                readout("G", channel(1), Color(hex: 0x81C784))
                readout("B", channel(2), Color(hex: 0x64B5F6))
            }
        }
        .frame(minWidth: 130, maxWidth: 175)
    }

    private var puckColor: Color {
        let c = YCC.join(0.55, Float(wheel.x * 0.24), Float(wheel.y * 0.24))
        return Color(.sRGB, red: Double(min(1, max(0, c.x))), green: Double(min(1, max(0, c.y))), blue: Double(min(1, max(0, c.z))))
    }

    private func channel(_ i: Int) -> Double {
        let d = YCC.chroma(wheel.x * chroma, wheel.y * chroma)
        let v = Double(i == 0 ? d.x : (i == 1 ? d.y : d.z))
        return base == 1 ? (1 + wheel.m) * (1 + v) : base + wheel.m + v
    }

    private func readout(_ l: String, _ v: Double, _ c: Color) -> some View {
        VStack(spacing: 0) {
            Text(String(format: "%.2f", v)).monospacedDigit().foregroundStyle(Theme.text)
            Text(l).foregroundStyle(c)
        }
        .font(.system(size: 10))
        .frame(maxWidth: .infinity)
    }
}

/// Horizontal thumbwheel for a master value.
struct MasterBar: View {
    @Binding var value: Double
    let range: Double
    @State private var start: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(Theme.field)
                Canvas { ctx, size in
                    let shift = CGFloat(value / range) * size.width * 0.5
                    var x = shift.truncatingRemainder(dividingBy: 6)
                    while x < size.width {
                        if x > 0 { ctx.fill(Path(CGRect(x: x, y: 3, width: 1, height: size.height - 6)), with: .color(.white.opacity(0.18))) }
                        x += 6
                    }
                }
                Rectangle().fill(value == 0 ? Theme.faint : Theme.log).frame(width: 2)
                    .offset(x: CGFloat(value / range) * w / 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if start == nil { start = value }
                value = min(range, max(-range, (start ?? 0) + g.translation.width / w * range))
            }.onEnded { _ in start = nil })
            .onTapGesture(count: 2) { value = 0 }
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
        }
    }
}

// MARK: Curves

struct CurvesTab: View {
    @EnvironmentObject var ed: Editor
    @State private var channel = 0

    private var customBinding: Binding<[CurvePoint]> {
        switch channel {
        case 1: return $ed.params.cg.curveR
        case 2: return $ed.params.cg.curveG
        case 3: return $ed.params.cg.curveB
        default: return $ed.params.cg.curveY
        }
    }

    private var channelColor: Color {
        [Color(hex: 0xE6E6E6), Color(hex: 0xE57373), Color(hex: 0x81C784), Color(hex: 0x64B5F6)][channel]
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text("Custom").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                    Segmented(options: [(0, "Y"), (1, "R"), (2, "G"), (3, "B")], value: $channel).frame(width: 140)
                    Spacer()
                    presetButton("S-Kurve") { customBinding.wrappedValue = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.2), CurvePoint(x: 0.75, y: 0.8), CurvePoint(x: 1, y: 1)] }
                    presetButton("Milky Blacks") { customBinding.wrappedValue = [CurvePoint(x: 0, y: 0.07), CurvePoint(x: 0.25, y: 0.235), CurvePoint(x: 1, y: 0.98)] }
                    presetButton("Linear") { customBinding.wrappedValue = ColorGrade.identity }
                }
                CurveEditor(points: customBinding, kind: .custom(channelColor), selected: .constant(nil))
            }
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Segmented(options: HueCurveKind.allCases.map { ($0, $0.label) }, value: $ed.hueCurve).frame(maxWidth: 380)
                    ToolButton(title: "Pipette", symbol: "eyedropper", active: ed.pickMode == .hue) {
                        ed.pickMode = ed.pickMode == .hue ? .none : .hue
                    }
                    .help("Farbe im Viewer anklicken: setzt drei Punkte auf diese Farbe. Mittleren Punkt nach oben/unten ziehen.")
                    Spacer()
                    presetButton("Reset") {
                        ed.params.cg[keyPath: ed.hueCurve.keyPath] = ed.hueCurve == .lumSat ? [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 0)] : ColorGrade.neutralHue
                        ed.selectedCurvePoint = nil
                    }
                }
                CurveEditor(points: $ed.params.cg[dynamicMember: ed.hueCurve.keyPath],
                            kind: ed.hueCurve == .lumSat ? .lum : .hue, selected: $ed.selectedCurvePoint)
                    .id(ed.hueCurve)
            }
        }
        .padding(12)
    }

    private func presetButton(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(t, action: a).buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.blue)
    }
}

struct CurveEditor: View {
    enum Kind { case custom(Color), hue, lum }
    @Binding var points: [CurvePoint]
    let kind: Kind
    @Binding var selected: Int?
    @State private var dragIndex: Int?
    @State private var lastTap: (Date, Int)?

    private var periodic: Bool { if case .hue = kind { return true }; return false }
    private var isCustom: Bool { if case .custom = kind { return true }; return false }

    private func sy(_ y: Double, _ h: CGFloat) -> CGFloat { isCustom ? (1 - y) * h : (0.5 - y * 0.5) * h }
    private func vy(_ py: CGFloat, _ h: CGFloat) -> Double {
        let f = Double(py / max(1, h))
        return isCustom ? min(1, max(0, 1 - f)) : min(1, max(-1, (0.5 - f) * 2))
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x161616)))
                switch kind {
                case .hue:
                    let stops = stride(from: 0.0, through: 1.0, by: 1.0 / 24).map { x -> Color in
                        let c = HueMath.color(atX: x)
                        return Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
                    }
                    ctx.fill(Path(CGRect(x: 0, y: size.height - 8, width: size.width, height: 8)),
                             with: .linearGradient(Gradient(colors: stops), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                    ctx.opacity = 0.07
                    ctx.fill(Path(CGRect(origin: .zero, size: size)),
                             with: .linearGradient(Gradient(colors: stops), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                    ctx.opacity = 1
                case .lum:
                    ctx.fill(Path(CGRect(x: 0, y: size.height - 8, width: size.width, height: 8)),
                             with: .linearGradient(Gradient(colors: [.black, .white]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                case .custom: break
                }
                for i in 1..<4 {
                    let x = size.width * CGFloat(i) / 4, y = size.height * CGFloat(i) / 4
                    ctx.stroke(Path { p in p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(.white.opacity(0.06)))
                    ctx.stroke(Path { p in p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(.white.opacity(0.06)))
                }
                var neutral = Path()
                if isCustom {
                    neutral.move(to: CGPoint(x: 0, y: size.height)); neutral.addLine(to: CGPoint(x: size.width, y: 0))
                } else {
                    neutral.move(to: CGPoint(x: 0, y: size.height / 2)); neutral.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                }
                ctx.stroke(neutral, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                var curve = Path()
                let steps = 180
                for i in 0...steps {
                    let x = Double(i) / Double(steps)
                    let y = Interp.eval(points, periodic: periodic, x)
                    let pt = CGPoint(x: CGFloat(x) * size.width, y: sy(y, size.height))
                    if i == 0 { curve.move(to: pt) } else { curve.addLine(to: pt) }
                }
                let lineColor: Color = { if case .custom(let c) = kind { return c }; return Color(hex: 0xE6E6E6) }()
                ctx.stroke(curve, with: .color(lineColor), lineWidth: 1.5)
                for (i, p) in points.enumerated() {
                    let pt = CGPoint(x: CGFloat(p.x) * size.width, y: sy(p.y, size.height))
                    let r: CGFloat = 4.5
                    let rect = CGRect(x: pt.x - r, y: pt.y - r, width: 2 * r, height: 2 * r)
                    if i == selected || i == dragIndex {
                        ctx.fill(Path(ellipseIn: rect), with: .color(Theme.log))
                    } else {
                        ctx.fill(Path(ellipseIn: rect), with: .color(Color(hex: 0x161616)))
                        ctx.stroke(Path(ellipseIn: rect), with: .color(lineColor), lineWidth: 1.3)
                    }
                }
                if let i = selected ?? dragIndex, i < points.count, !isCustom {
                    let p = points[i]
                    let label: String
                    switch kind {
                    case .hue: label = String(format: "%@%.0f%%", p.y >= 0 ? "+" : "", p.y * 100)
                    default: label = String(format: "%@%.0f%%", p.y >= 0 ? "+" : "", p.y * 100)
                    }
                    ctx.draw(Text(label).font(.system(size: 10)).foregroundColor(Theme.log),
                             at: CGPoint(x: min(size.width - 30, max(30, CGFloat(p.x) * size.width)), y: 10))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                clearTextFocus()
                if dragIndex == nil {
                    let s = g.startLocation
                    var best: (Int, CGFloat)?
                    for (i, p) in points.enumerated() {
                        let d = hypot(CGFloat(p.x) * w - s.x, sy(p.y, h) - s.y)
                        if d < 10, d < (best?.1 ?? .infinity) { best = (i, d) }
                    }
                    if let b = best {
                        dragIndex = b.0
                    } else {
                        let x = Double(min(max(0, s.x / w), 1))
                        points.append(CurvePoint(x: x, y: Interp.eval(points, periodic: periodic, x)))
                        dragIndex = points.count - 1
                    }
                    selected = dragIndex
                }
                guard let i = dragIndex, i < points.count else { return }
                if abs(g.translation.width) < 1 && abs(g.translation.height) < 1 { return }
                var p = points[i]
                let isEnd = isCustom && (p.x <= 0.0001 || p.x >= 0.9999)
                if !isEnd {
                    var x = Double(g.location.x / w)
                    x = periodic ? x - floor(x) : min(0.995, max(0.005, x))
                    p.x = x
                }
                p.y = vy(g.location.y, h)
                points[i] = p
            }.onEnded { g in
                defer { dragIndex = nil }
                guard let i = dragIndex, abs(g.translation.width) < 2, abs(g.translation.height) < 2 else { return }
                if let (t, li) = lastTap, li == i, Date().timeIntervalSince(t) < 0.4 {
                    removePoint(i)
                    lastTap = nil
                } else {
                    lastTap = (Date(), i)
                }
            })
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(alignment: .bottomTrailing) {
            Text("Klick: Punkt · Ziehen: ändern · Doppelklick: löschen")
                .font(.system(size: 9.5)).foregroundStyle(Theme.faint).padding(.trailing, 6).padding(.bottom, 10)
                .allowsHitTesting(false)
        }
    }

    private func removePoint(_ i: Int) {
        guard i < points.count else { return }
        let p = points[i]
        if isCustom && (p.x <= 0.0001 || p.x >= 0.9999) { return }
        if points.count <= 2 { return }
        points.remove(at: i)
        selected = nil
    }
}

// MARK: Color management

struct ColorManagementTab: View {
    @EnvironmentObject var ed: Editor

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 9) {
                label("Eingangs-Transformation")
                Segmented(options: [(InputMode.lut, "Look-LUT (S-Log3 → 709)"), (InputMode.cst, "Farbmanagement (CST)")],
                          value: $ed.params.cg.mode)
                if ed.params.cg.mode == .lut {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(ed.luts) { l in
                                let sel = ed.params.look == l.id
                                VStack(spacing: 3) {
                                    ZStack {
                                        Color(hex: 0x111111)
                                        if let img = ed.lookThumbs[l.id] { Image(nsImage: img).resizable().scaledToFill() }
                                    }
                                    .frame(width: 104, height: 58)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 2))
                                    Text(l.name).font(.system(size: 10)).foregroundStyle(sel ? Theme.text : Theme.dim).lineLimit(1)
                                }
                                .padding(2)
                                .background(RoundedRectangle(cornerRadius: 3).fill(sel ? Theme.blue.opacity(0.2) : .clear))
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(sel ? Theme.blue : .clear))
                                .contentShape(Rectangle())
                                .onTapGesture { ed.params.look = l.id; ed.params.lutOn = true }
                            }
                        }
                    }
                    LumetriSlider(label: "Intensität", value: $ed.params.intensity, range: 0...1, defaultValue: 1) { "\(Int(($0 * 100).rounded()))%" }
                    Toggle("Mac-Gamma-Korrektur (LUT für Gamma 2.4 → Apple-Anzeige)", isOn: $ed.params.cg.lutDisplayFix)
                        .toggleStyle(.checkbox).font(.system(size: 11))
                    HStack {
                        Toggle("Look aktiv", isOn: $ed.params.lutOn).toggleStyle(.checkbox).font(.system(size: 11))
                        Spacer()
                        Button("Eigene Look-LUT laden…") { pick { ed.importLUT($0) } }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.blue)
                    }
                } else {
                    row("Eingang") { Segmented(options: InputSpace.allCases.map { ($0, $0.label) }, value: $ed.params.cg.inputSpace) }
                    row("Arbeitsraum") {
                        Segmented(options: WorkingSpace.allCases.map { ($0, $0 == .rec709 ? "Rec.709" : "DaVinci Wide Gamut") },
                                  value: Binding(get: { ed.params.cg.working }, set: { w in
                                      ed.params.cg.working = w
                                      ed.params.cg.pivot = w == .dwg ? 0.336 : 0.435
                                  }))
                    }
                    row("Ausgabe") { Segmented(options: OutputSpace.allCases.map { ($0, $0.label) }, value: $ed.params.cg.output) }
                    row("Tone Mapping") { Segmented(options: [(true, "Filmisch"), (false, "Aus (Clip)")], value: $ed.params.cg.toneMap) }
                }
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 9) {
                label("Ausgabe-LUT / Print-Film-Emulation")
                HStack(spacing: 8) {
                    Picker("", selection: Binding(get: { ed.params.cg.outputLUT ?? "" }, set: { ed.params.cg.outputLUT = $0.isEmpty ? nil : $0 })) {
                        Text("Keine").tag("")
                        ForEach(ed.outLuts) { l in Text(l.name).tag(l.id) }
                    }
                    .labelsHidden().frame(maxWidth: 220)
                    Button("LUT laden…") { pick { ed.importOutLUT($0) } }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.blue)
                }
                LumetriSlider(label: "LUT-Mix", value: $ed.params.cg.outputLUTMix, range: 0...1, defaultValue: 1) { "\(Int(($0 * 100).rounded()))%" }
                LumetriSlider(label: "2383-Stil", value: $ed.params.cg.printFilm, range: 0...1, defaultValue: 0) { "\(Int(($0 * 100).rounded()))%" }
                Text(info)
                    .font(.system(size: 10.5)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(12)
    }

    private var info: String {
        "Ausgabe-LUTs erwarten Rec.709 und kommen ganz ans Ende (z. B. eine gekaufte Kodak-2383-LUT). " +
        "«2383-Stil» ist eine eingebaute Annäherung an Print-Film: dichte Schwarztöne, kühle Schatten, warme, weich abfallende Lichter. " +
        "Rec.709-A zeigt auf Mac, iPhone und im Web genau das, was du hier siehst."
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
    }

    private func row<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(t).font(.system(size: 11.5)).foregroundStyle(Theme.dim).frame(width: 90, alignment: .leading)
            c()
        }
    }

    private func pick(_ done: (URL) -> Void) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: "cube")!]
        p.prompt = "Laden"
        if p.runModal() == .OK, let u = p.url { done(u) }
    }
}

// MARK: Film & texture

struct FilmTab: View {
    @EnvironmentObject var ed: Editor

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            fxColumn("Film Grain", on: $ed.params.cg.grain.on) {
                LumetriSlider(label: "Stärke", value: $ed.params.cg.grain.strength, range: 0...1, defaultValue: 0.35) { pct($0) }
                LumetriSlider(label: "Korngrösse", value: $ed.params.cg.grain.size, range: 0.5...4, defaultValue: 1.2) { String(format: "%.1f", $0) }
                LumetriSlider(label: "Textur", value: $ed.params.cg.grain.softness, range: 0...1, defaultValue: 0.35) { pct($0) }
                LumetriSlider(label: "Schatten", value: $ed.params.cg.grain.shadows, range: 0...1.5, defaultValue: 1) { pct($0) }
                LumetriSlider(label: "Mitten", value: $ed.params.cg.grain.mids, range: 0...1.5, defaultValue: 0.25) { pct($0) }
                LumetriSlider(label: "Lichter", value: $ed.params.cg.grain.highlights, range: 0...1.5, defaultValue: 0.8) { pct($0) }
            }
            fxColumn("Halation", on: $ed.params.cg.halation.on) {
                LumetriSlider(label: "Schwelle", value: $ed.params.cg.halation.threshold, range: 0.3...1, defaultValue: 0.7) { pct($0) }
                LumetriSlider(label: "Stärke", value: $ed.params.cg.halation.strength, range: 0...1.5, defaultValue: 0.45) { pct($0) }
                LumetriSlider(label: "Radius", value: $ed.params.cg.halation.radius, range: 0.001...0.03, defaultValue: 0.006) { String(format: "%.1f", $0 * 100) }
                note("Roter Saum um helle Kanten, wie bei Kinofilm ohne Lichthofschutz.")
            }
            fxColumn("Glow", on: $ed.params.cg.glow.on) {
                LumetriSlider(label: "Schwelle", value: $ed.params.cg.glow.threshold, range: 0.3...1, defaultValue: 0.75) { pct($0) }
                LumetriSlider(label: "Stärke", value: $ed.params.cg.glow.strength, range: 0...1.5, defaultValue: 0.35) { pct($0) }
                LumetriSlider(label: "Radius", value: $ed.params.cg.glow.radius, range: 0.002...0.08, defaultValue: 0.02) { String(format: "%.1f", $0 * 100) }
            }
            fxColumn("Print-Film", on: nil) {
                LumetriSlider(label: "2383-Stil", value: $ed.params.cg.printFilm, range: 0...1, defaultValue: 0) { pct($0) }
                note("Grain: «Mitten» tief halten, dann bleibt das Bild scharf und das Korn sitzt in Schatten und Lichtern. Grösser bei Close-ups, feiner bei Weitwinkel.")
            }
        }
        .padding(12)
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))" }

    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 10.5)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
    }

    private func fxColumn<C: View>(_ title: String, on: Binding<Bool>?, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                Spacer()
                if let on { Toggle("an", isOn: on).toggleStyle(.checkbox).font(.system(size: 11)) }
            }
            c()
        }
        .frame(maxWidth: .infinity)
        .opacity(on?.wrappedValue == false ? 0.55 : 1)
    }
}
