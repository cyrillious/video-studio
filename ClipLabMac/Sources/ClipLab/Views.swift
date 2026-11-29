import AppKit
import AVFoundation
import SwiftUI

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var ed: Editor
    @EnvironmentObject var ex: Exporter
    @AppStorage("page") private var page: Page = .edit

    var body: some View {
        VStack(spacing: 3) {
            TopBar(page: $page)
            if page == .color {
                ColorPage()
            } else {
                HStack(spacing: 3) {
                    VStack(spacing: 3) {
                        HStack(spacing: 3) {
                            ProjectPanel().frame(width: 290)
                            MonitorPanel()
                        }
                        TimelinePanel().frame(height: 210)
                    }
                    LumetriPanel().frame(width: 310)
                }
                .padding([.horizontal, .bottom], 3)
            }
        }
        .onAppear { ed.scopesActive = page == .color }
        .onChange(of: page) { _, p in ed.scopesActive = p == .color; ed.pickMode = .none }
        .background(Theme.window)
        .preferredColorScheme(.dark)
        .task { await lib.scan() }
        .alert("Clip Lab", isPresented: Binding(get: { ed.error != nil }, set: { if !$0 { ed.error = nil } })) {
            Button("OK") { ed.error = nil }
        } message: { Text(ed.error ?? "") }
    }
}

struct TopBar: View {
    @EnvironmentObject var ex: Exporter
    @Binding var page: Page
    var body: some View {
        HStack(spacing: 14) {
            Spacer().frame(width: 64)
            RoundedRectangle(cornerRadius: 4)
                .fill(LinearGradient(colors: [Color(hex: 0xE8A33D), Color(hex: 0xC2553A), Color(hex: 0x2B5C8A)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 16, height: 16)
            Text("Clip Lab").fontWeight(.semibold).foregroundStyle(Theme.text)
            pageTab("Schnitt", .edit).padding(.leading, 14)
            pageTab("Color", .color)
            Spacer()
            ForEach(ex.jobs.filter { $0.state == .running }) { j in
                JobPill(job: j)
            }
        }
        .font(.system(size: 12))
        .frame(height: 34)
        .padding(.horizontal, 10)
    }
}

extension TopBar {
    func pageTab(_ title: String, _ p: Page) -> some View {
        Button { page = p } label: {
            Text(title).foregroundStyle(page == p ? Theme.text : Theme.dim)
                .padding(.horizontal, 4)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) { Rectangle().fill(page == p ? (p == .color ? Theme.log : Theme.blue) : .clear).frame(height: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct JobPill: View {
    @ObservedObject var job: ExportJob
    var body: some View {
        HStack(spacing: 6) {
            Text("Export").foregroundStyle(Theme.dim)
            Text(job.clipName).foregroundStyle(Theme.text)
            Text("\(Int(job.progress * 100))%").monospacedDigit().foregroundStyle(Theme.dim)
        }
        .padding(.horizontal, 9).padding(.vertical, 2)
        .background(Capsule().fill(Theme.panel2))
    }
}

// MARK: - Project

func clearTextFocus() {
    NSApp.keyWindow?.makeFirstResponder(nil)
}

struct ProjectPanel: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var ed: Editor
    @FocusState private var searchFocused: Bool
    private let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        Panel(title: "Projekt", accessory: {
            Text(lib.search.isEmpty ? "\(lib.clips.count) Clips" : "\(lib.filtered.count) / \(lib.clips.count) Clips")
                .foregroundStyle(Theme.dim)
        }) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lib.dirs, id: \.self) { d in
                    HStack(spacing: 6) {
                        Image(systemName: FileManager.default.fileExists(atPath: d) ? "folder" : "folder.badge.questionmark")
                            .foregroundStyle(Theme.faint)
                        Text(d).lineLimit(1).truncationMode(.head).foregroundStyle(Theme.dim)
                        Spacer(minLength: 0)
                        Button { lib.removeDir(d) } label: { Image(systemName: "xmark").foregroundStyle(Theme.faint) }
                            .buttonStyle(.plain).help("Ordner entfernen")
                    }
                    .font(.system(size: 11))
                }
                HStack(spacing: 6) {
                    TextField("Clips filtern, z.B. 3319", text: $lib.search)
                        .focused($searchFocused)
                        .onSubmit { clearTextFocus() }
                        .onExitCommand { clearTextFocus() }
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Theme.field))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(hex: 0x3A3A3A)))
                    Button("Ordner…") { pickFolder() }
                        .buttonStyle(.plain).font(.system(size: 11))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0x3A3A3A)))
                    Button { Task { await lib.scan() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(Theme.dim).help("Neu einlesen")
                }
            }
            .padding(10)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { searchFocused = false; clearTextFocus() } }

            ScrollView {
                if lib.clips.isEmpty {
                    Text(lib.scanning ? "Clips werden gelesen…" : "Keine Clips gefunden.\nSD-Karte einstecken oder einen Ordner hinzufügen.")
                        .multilineTextAlignment(.center).foregroundStyle(Theme.faint).font(.system(size: 12))
                        .frame(maxWidth: .infinity).padding(.top, 30)
                }
                LazyVGrid(columns: cols, spacing: 10) {
                    ForEach(lib.filtered) { c in
                        ClipCell(clip: c, selected: ed.clip?.id == c.id)
                            .onTapGesture { clearTextFocus(); ed.open(c) }
                    }
                }
                .padding(10)
            }
        }
    }

    private func pickFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Hinzufügen"
        if p.runModal() == .OK, let u = p.url { lib.addDir(u.path) }
    }
}

struct ClipCell: View {
    let clip: Clip
    let selected: Bool
    @State private var img: NSImage?
    @State private var hover = false

    private static let dateFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "dd.MM.yyyy"; return f }()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack {
                Color(hex: 0x111111)
                if let img { Image(nsImage: img).resizable().scaledToFill() }
            }
            .aspectRatio(16 / 10, contentMode: .fit)
            .clipped()
            .overlay(alignment: .topLeading) {
                if let g = clip.gamma {
                    Text(g.replacingOccurrences(of: "-cine", with: "").uppercased())
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.log)
                        .padding(.horizontal, 4).background(Color.black.opacity(0.65)).cornerRadius(2).padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Text(timecode(clip.duration, fps: clip.fps)).font(.system(size: 10)).monospacedDigit()
                    .padding(.horizontal, 4).background(Color.black.opacity(0.65)).cornerRadius(2).padding(4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
            Text(clip.name).font(.system(size: 11)).foregroundStyle(Theme.text).lineLimit(1)
            Text("\(Self.dateFmt.string(from: clip.date)) · \(Int(clip.fps.rounded()))p\(clip.isPortrait ? " · hoch" : "")")
                .font(.system(size: 10)).foregroundStyle(Theme.faint).lineLimit(1)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 3).fill(selected ? Theme.blue.opacity(0.2) : (hover ? Color(hex: 0x2E2E2E) : .clear)))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(selected ? Theme.blue : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .task(id: clip.id) { img = await Thumbnailer.shared.thumb(for: clip) }
    }
}

// MARK: - Monitor

final class PlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> PlayerNSView { let v = PlayerNSView(); v.playerLayer.player = player; return v }
    func updateNSView(_ v: PlayerNSView, context: Context) { v.playerLayer.player = player }
}

struct MonitorPanel: View {
    @EnvironmentObject var ed: Editor

    var body: some View {
        Panel(title: "Programm", subtitle: ed.clip?.name ?? "Kein Clip", accessory: {
            if let c = ed.clip {
                Text("\(c.width)×\(c.height) · \(c.gamma ?? "unbekanntes Profil") · Original, kein Proxy")
                    .foregroundStyle(Theme.dim).lineLimit(1)
            }
        }) {
            GeometryReader { geo in
                ZStack {
                    Color.black
                    PlayerView(player: ed.player)
                    if ed.clip == nil {
                        Text("Clip links auswählen").foregroundStyle(Theme.dim)
                    } else if ed.loading {
                        ProgressView().controlSize(.small)
                    }
                    if ed.compare != .off, ed.renderSize.width > 0 {
                        let r = AVMakeRect(aspectRatio: ed.renderSize, insideRect: CGRect(origin: .zero, size: geo.size))
                        let x = r.minX + r.width * ed.split
                        Text(ed.compare == .log ? "S-LOG3" : "NEUTRAL 709").tag()
                            .position(x: x - 50, y: r.minY + 18)
                        Text((ed.currentLUT?.name ?? "LOOK").uppercased()).tag()
                            .position(x: x + 50, y: r.minY + 18)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    clearTextFocus()
                    guard ed.compare != .off, ed.renderSize.width > 0 else { return }
                    let r = AVMakeRect(aspectRatio: ed.renderSize, insideRect: CGRect(origin: .zero, size: geo.size))
                    ed.split = min(1, max(0, (g.location.x - r.minX) / r.width))
                }.onEnded { g in
                    if ed.compare == .off, abs(g.translation.width) < 3 { ed.togglePlay() }
                })
            }
            HStack {
                Text(timecode(ed.time, fps: ed.fps)).foregroundStyle(Theme.blue).font(.system(size: 13)).monospacedDigit()
                Spacer()
                if ed.inPoint != nil || ed.outPoint != nil {
                    let a = ed.inPoint ?? 0, b = ed.outPoint ?? ed.duration
                    Text("In \(timecode(a, fps: ed.fps)) · Out \(timecode(b, fps: ed.fps)) · Dauer \(timecode(b - a, fps: ed.fps))")
                        .font(.system(size: 11)).foregroundStyle(Theme.faint).monospacedDigit()
                }
                Spacer()
                Text(timecode(ed.duration, fps: ed.fps)).foregroundStyle(Theme.dim).monospacedDigit()
            }
            .padding(.horizontal, 10).frame(height: 28)
            MiniScrubber().frame(height: 14).padding(.horizontal, 10)
            HStack(spacing: 4) {
                IconButton(symbol: "chevron.left.to.line", help: "In-Point setzen (I)") { ed.markIn() }
                IconButton(symbol: "chevron.right.to.line", help: "Out-Point setzen (O)") { ed.markOut() }
                Divider().frame(height: 16).padding(.horizontal, 4)
                IconButton(symbol: "backward.end.fill", help: "Zum In-Point (⇧I)") { ed.seek(ed.inPoint ?? 0) }
                IconButton(symbol: "backward.frame.fill", help: "1 Frame zurück (←)") { ed.step(-1) }
                IconButton(symbol: ed.isPlaying ? "pause.fill" : "play.fill", help: "Abspielen (Leertaste)") { ed.togglePlay() }
                IconButton(symbol: "forward.frame.fill", help: "1 Frame vor (→)") { ed.step(1) }
                IconButton(symbol: "forward.end.fill", help: "Zum Out-Point (⇧O)") { ed.seek(ed.outPoint ?? ed.duration) }
                Divider().frame(height: 16).padding(.horizontal, 4)
                IconButton(symbol: "repeat", active: ed.loop, help: "Loop In→Out") { ed.loop.toggle() }
                IconButton(symbol: "rectangle.split.2x1", active: ed.compare != .off, help: "Vorher/Nachher (C)") {
                    ed.compare = ed.compare == .off ? .neutral : .off
                }
                IconButton(symbol: ed.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", active: ed.muted, help: "Ton (M)") { ed.muted.toggle() }
            }
            .frame(height: 38)
        }
    }
}

private extension Text {
    func tag() -> some View {
        self.font(.system(size: 10, weight: .medium)).kerning(0.6).foregroundStyle(Theme.text)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Color.black.opacity(0.7)).cornerRadius(2)
    }
}

struct MiniScrubber: View {
    @EnvironmentObject var ed: Editor
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, d = max(0.001, ed.duration)
            ZStack(alignment: .leading) {
                Rectangle().fill(Color(hex: 0x3A3A3A)).frame(height: 2)
                if ed.inPoint != nil || ed.outPoint != nil {
                    let a = ed.inPoint ?? 0, b = ed.outPoint ?? d
                    Rectangle().fill(Color(hex: 0x6B6B6B)).frame(width: max(0, (b - a) / d * w), height: 4).offset(x: a / d * w)
                }
                Rectangle().fill(Theme.blue).frame(width: 2, height: 14).offset(x: ed.time / d * w - 1)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if ed.isPlaying { ed.pause() }
                ed.seek(g.location.x / max(1, w) * d)
            })
        }
    }
}

// MARK: - Lumetri

struct LumetriPanel: View {
    @EnvironmentObject var ed: Editor
    @EnvironmentObject var ex: Exporter
    @State private var openLook = true
    @State private var openBasic = true
    @State private var openCmp = true
    @State private var openExport = true
    @State private var range = "io"
    @State private var res: ExportResolution = .source
    private let cols = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    var body: some View {
        Panel(title: "Lumetri-Farbe", subtitle: ed.clip?.name ?? "") {
            ScrollView {
                VStack(spacing: 0) {
                    Section(title: "Kreativ", open: $openLook, trailing: {
                        Toggle("fx", isOn: $ed.params.lutOn).toggleStyle(.checkbox).font(.system(size: 11))
                    }) {
                        LazyVGrid(columns: cols, spacing: 6) {
                            ForEach(ed.luts) { l in
                                LookTile(lut: l, image: ed.lookThumbs[l.id], selected: ed.params.look == l.id)
                                    .onTapGesture { ed.params.look = l.id; ed.params.cg.mode = .lut }
                            }
                        }
                        LumetriSlider(label: "Intensität", value: $ed.params.intensity, range: 0...1, defaultValue: 1) {
                            "\(Int(($0 * 100).rounded()))%"
                        }
                        Button("Eigene .cube-LUT laden…") { importLUT() }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.blue)
                    }
                    Section(title: "Basiskorrektur", open: $openBasic, trailing: {
                        Button("Auto") { ed.autoContrast() }
                            .buttonStyle(.plain).font(.system(size: 11))
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0x3A3A3A)))
                            .help("Schwarz- und Weisspunkt automatisch setzen")
                        Button("Zurücksetzen") {
                            ed.params.cg.lift.m = 0; ed.params.cg.gain.m = 0; ed.params.cg.gamma.m = 0
                            ed.params.exposure = 0; ed.params.temp = 0; ed.params.tint = 0; ed.params.saturation = 1
                        }
                        .buttonStyle(.plain).font(.system(size: 11))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0x3A3A3A)))
                    }) {
                        LumetriSlider(label: "Belichtung", value: $ed.params.exposure, range: -3...3, defaultValue: 0) {
                            String(format: "%@%.2f", $0 > 0.004 ? "+" : "", $0)
                        }
                        LumetriSlider(label: "Temperatur", value: $ed.params.temp, range: -1.5...1.5, defaultValue: 0,
                                      gradient: [Color(hex: 0x3C7BD6), Color(hex: 0x9A9A9A), Color(hex: 0xE4A63A)]) { "\(Int(($0 * 100).rounded()))" }
                        LumetriSlider(label: "Tönung", value: $ed.params.tint, range: -1.5...1.5, defaultValue: 0,
                                      gradient: [Color(hex: 0x3FB85A), Color(hex: 0x9A9A9A), Color(hex: 0xC54FC5)]) { "\(Int(($0 * 100).rounded()))" }
                        LumetriSlider(label: "Sättigung", value: $ed.params.saturation, range: 0...2, defaultValue: 1,
                                      gradient: [Color(hex: 0x777777), Color(hex: 0xD35A5A), Color(hex: 0xE8C14A), Color(hex: 0x4FC0D0)]) { "\(Int(($0 * 100).rounded()))" }
                        Text("Belichtung, Temperatur und Tönung wirken im Log-Signal vor der LUT. Sättigung wirkt nach der LUT. Doppelklick setzt einen Regler zurück.")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                    }
                    Section(title: "Vergleich", open: $openCmp, trailing: { EmptyView() }) {
                        Segmented(options: CompareMode.allCases.map { ($0, $0.label) }, value: $ed.compare)
                        Text("Im Bild ziehen verschiebt die Trennlinie.").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                    Section(title: "Export", open: $openExport, trailing: { EmptyView() }) {
                        Segmented(options: [("io", "In → Out"), ("all", "Ganzer Clip")], value: $range)
                        Segmented(options: ExportResolution.allCases.map { ($0, $0.label) }, value: $res)
                        Button { startExport() } label: {
                            Text("Exportieren").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 26)
                                .background(RoundedRectangle(cornerRadius: 3).fill(ed.clip == nil ? Theme.blue.opacity(0.4) : Theme.blue))
                        }
                        .buttonStyle(.plain).disabled(ed.clip == nil)
                        HStack {
                            Text("Ziel: ~/Filme/Clip Lab").font(.system(size: 11)).foregroundStyle(Theme.faint)
                            Spacer()
                            Button("Ordner öffnen") { NSWorkspace.shared.open(Paths.exports) }
                                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.blue)
                        }
                        ForEach(ex.jobs) { j in JobRow(job: j) }
                    }
                }
            }
        }
    }

    private func startExport() {
        guard let c = ed.clip else { return }
        let useIO = range == "io" && (ed.inPoint != nil || ed.outPoint != nil)
        let r: ClosedRange<Double>? = useIO ? (ed.inPoint ?? 0)...(ed.outPoint ?? ed.duration) : nil
        ex.export(clip: c, grade: ed.makeGrade(), lookName: ed.gradeLabel, range: r, resolution: res)
    }

    private func importLUT() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: "cube")!]
        p.prompt = "Laden"
        if p.runModal() == .OK, let u = p.url { ed.importLUT(u) }
    }
}

struct Section<Content: View, Trailing: View>: View {
    let title: String
    @Binding var open: Bool
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.dim)
                    .rotationEffect(.degrees(open ? 0 : -90))
                Text(title).fontWeight(.semibold).foregroundStyle(Theme.text)
                Spacer()
                trailing()
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10).frame(height: 30)
            .background(Theme.panel2)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } }
            if open {
                VStack(alignment: .leading, spacing: 12) { content() }
                    .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 14)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct LookTile: View {
    let lut: CubeLUT
    let image: NSImage?
    let selected: Bool
    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Color(hex: 0x111111)
                if let image { Image(nsImage: image).resizable().scaledToFill() }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 2))
            Text(lut.name).font(.system(size: 10)).foregroundStyle(selected ? Theme.text : Theme.dim).lineLimit(1)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 3).fill(selected ? Theme.blue.opacity(0.2) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(selected ? Theme.blue : .clear))
        .contentShape(Rectangle())
    }
}

struct JobRow: View {
    @ObservedObject var job: ExportJob
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(job.output.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.text)
                Spacer(minLength: 4)
                switch job.state {
                case .running:
                    Button("Abbrechen") { job.cancel() }.buttonStyle(.plain).foregroundStyle(Theme.dim)
                case .done:
                    Button("Ansehen") { NSWorkspace.shared.open(job.output) }.buttonStyle(.plain).foregroundStyle(Theme.blue)
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.output]) }.buttonStyle(.plain).foregroundStyle(Theme.blue)
                case .failed:
                    Text("Fehler").foregroundStyle(Theme.red)
                case .cancelled:
                    Text("Abgebrochen").foregroundStyle(Theme.faint)
                }
            }
            if job.state == .running {
                ProgressView(value: job.progress).progressViewStyle(.linear).tint(Theme.blue).controlSize(.small)
            }
            if let m = job.message, job.state == .failed {
                Text(m).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 11))
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0x1E1E1E)))
    }
}

// MARK: - Timeline

struct TimelinePanel: View {
    @EnvironmentObject var ed: Editor

    var body: some View {
        Panel(title: "Timeline", subtitle: ed.clip?.name ?? "", accessory: {
            Text("Leertaste Play · J K L Shuttle · I / O In/Out · ← → Frame · C Vergleich · X In/Out löschen")
                .font(.system(size: 10.5)).foregroundStyle(Theme.faint).lineLimit(1)
        }) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    Text(timecode(ed.time, fps: ed.fps)).font(.system(size: 15)).monospacedDigit().foregroundStyle(Theme.blue)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).padding(.leading, 10)
                    TrackHeader(label: "V1", name: "Video").frame(height: 74)
                    TrackHeader(label: "A1", name: "Audio").frame(height: 54)
                    Spacer(minLength: 0)
                }
                .frame(width: 112)
                .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
                TimelineLanes()
            }
        }
    }
}

struct TrackHeader: View {
    let label: String, name: String
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x3A3A3A)))
            Text(name).foregroundStyle(Theme.dim)
            Spacer()
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct TimelineLanes: View {
    @EnvironmentObject var ed: Editor

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, d = max(0.001, ed.duration)
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    Ruler(duration: ed.clip == nil ? 0 : d, fps: ed.fps).frame(height: 34)
                    lane(height: 74) {
                        if let c = ed.clip {
                            ZStack(alignment: .topLeading) {
                                Theme.clip
                                HStack(spacing: 0) {
                                    ForEach(Array(ed.filmstrip.enumerated()), id: \.offset) { _, img in
                                        Image(nsImage: img).resizable().scaledToFill()
                                            .frame(width: w / CGFloat(max(1, ed.filmstrip.count)), height: 66).clipped()
                                    }
                                }
                                Text(c.name).font(.system(size: 10)).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Color(hex: 0x3D64A0)).cornerRadius(3)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.clipEdge, lineWidth: 1))
                            .padding(.vertical, 4)
                        }
                    }
                    lane(height: 54) {
                        if ed.clip != nil {
                            ZStack {
                                Theme.audio
                                Waveform(peaks: ed.waveform).fill(Theme.wave)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.wave.opacity(0.5), lineWidth: 1))
                            .padding(.vertical, 4)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if ed.inPoint != nil || ed.outPoint != nil {
                    let a = ed.inPoint ?? 0, b = ed.outPoint ?? d
                    Rectangle().fill(Color.black.opacity(0.5)).frame(width: max(0, a / d * w)).padding(.top, 34)
                    Rectangle().fill(Color.black.opacity(0.5)).frame(width: max(0, (d - b) / d * w)).offset(x: b / d * w).padding(.top, 34)
                    Rectangle().fill(Color(hex: 0x6B6B6B)).frame(width: max(0, (b - a) / d * w), height: 5).offset(x: a / d * w, y: 22)
                }
                if ed.clip != nil {
                    Playhead().frame(width: 13).offset(x: ed.time / d * w - 6.5)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                clearTextFocus()
                guard ed.clip != nil else { return }
                if ed.isPlaying { ed.pause() }
                ed.seek(min(max(0, g.location.x), w) / max(1, w) * d)
            })
        }
    }

    private func lane<C: View>(height: CGFloat, @ViewBuilder _ c: () -> C) -> some View {
        c().frame(maxWidth: .infinity, maxHeight: .infinity).frame(height: height)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct Playhead: View {
    var body: some View {
        VStack(spacing: 0) {
            Path { p in
                p.move(to: .init(x: 0, y: 0)); p.addLine(to: .init(x: 13, y: 0)); p.addLine(to: .init(x: 13, y: 8))
                p.addLine(to: .init(x: 6.5, y: 14)); p.addLine(to: .init(x: 0, y: 8)); p.closeSubpath()
            }
            .fill(Theme.blue).frame(width: 13, height: 14)
            Rectangle().fill(Theme.blue).frame(width: 1)
        }
        .allowsHitTesting(false)
    }
}

struct Ruler: View {
    let duration: Double
    let fps: Double
    var body: some View {
        Canvas { ctx, size in
            guard duration > 0 else { return }
            let steps: [Double] = [0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300]
            let step = steps.first { size.width / (duration / $0) >= 80 } ?? 600
            var t = 0.0
            while t <= duration + 1e-6 {
                let major = abs(t / step - (t / step).rounded()) < 1e-6
                let x = t / duration * size.width
                ctx.fill(Path(CGRect(x: x, y: size.height - (major ? 12 : 5), width: 1, height: major ? 12 : 5)), with: .color(Color(hex: 0x555555)))
                if major {
                    let s = String(timecode(t, fps: fps).dropFirst(3))
                    ctx.draw(Text(s).font(.system(size: 10)).foregroundColor(Theme.dim), at: CGPoint(x: x + 3, y: 10), anchor: .leading)
                }
                t += step / 5
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct Waveform: Shape {
    let peaks: [Float]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard !peaks.isEmpty else { return p }
        let mid = rect.midY
        let bw = rect.width / CGFloat(peaks.count)
        for (i, v) in peaks.enumerated() {
            let h = CGFloat(v) * rect.height * 0.45
            p.addRect(CGRect(x: CGFloat(i) * bw, y: mid - h, width: max(1, bw), height: max(0.5, h * 2)))
        }
        return p
    }
}
