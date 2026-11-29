import AppKit
import AVFoundation
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest-export"), args.count > i + 4 {
            SelfTest.export(file: args[i + 1], start: Double(args[i + 2]) ?? 0, lut: args[i + 3], out: args[i + 4])
            return
        }
        if let i = args.firstIndex(of: "--selftest"), args.count > i + 3 {
            SelfTest.run(file: args[i + 1], time: Double(args[i + 2]) ?? 0, lut: args[i + 3])
            return
        }
        ClipLabApp.main()
    }
}

struct ClipLabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var lib = Library()
    @StateObject private var ed = Editor()
    @StateObject private var ex = Exporter()

    var body: some Scene {
        WindowGroup("Clip Lab") {
            ContentView()
                .environmentObject(lib)
                .environmentObject(ed)
                .environmentObject(ex)
                .frame(minWidth: 1180, minHeight: 740)
                .onAppear { KeyHandler.shared.install(editor: ed) }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Wiedergabe") {
                Button("Abspielen / Pause") { ed.togglePlay() }.keyboardShortcut(.space, modifiers: [])
                Button("In-Point setzen") { ed.markIn() }
                Button("Out-Point setzen") { ed.markOut() }
                Button("In/Out löschen") { ed.clearInOut() }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Premiere-style single-key shortcuts, ignored while typing in a text field.
@MainActor
final class KeyHandler {
    static let shared = KeyHandler()
    private var monitor: Any?

    func install(editor ed: Editor) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if let r = NSApp.keyWindow?.firstResponder, r is NSTextView { return e }
            if e.modifierFlags.contains(.command) { return e }
            let shift = e.modifierFlags.contains(.shift)
            switch e.keyCode {
            case 49: ed.togglePlay()
            case 123: ed.step(shift ? -5 : -1)
            case 124: ed.step(shift ? 5 : 1)
            case 115: ed.seek(0)
            case 119: ed.seek(ed.duration)
            default:
                switch e.charactersIgnoringModifiers?.lowercased() {
                case "i": shift ? ed.seek(ed.inPoint ?? 0) : ed.markIn()
                case "o": shift ? ed.seek(ed.outPoint ?? ed.duration) : ed.markOut()
                case "x": ed.clearInOut()
                case "k": ed.pause()
                case "l": ed.shuttle(forward: true)
                case "j": ed.shuttle(forward: false)
                case "c": ed.compare = ed.compare == .off ? .neutral : .off
                case "m": ed.muted.toggle()
                default: return e
                }
            }
            return nil
        }
    }
}

extension SelfTest {
    static func export(file: String, start: Double, lut: String, out: String) {
        Task { @MainActor in
            do {
                let l = try CubeLUT.load(url: URL(fileURLWithPath: lut))
                var p = GradeParams(); p.look = l.id
                let g = Grade(cube: Baker.bake(l, p, size: 65), size: 65)
                guard let c = await Library.probe(URL(fileURLWithPath: file), size: 0, date: Date()) else { print("ERROR probe"); exit(1) }
                let job = ExportJob(clipName: c.name, lookName: l.name, output: URL(fileURLWithPath: out))
                try? FileManager.default.removeItem(atPath: out)
                let t0 = Date()
                try await Exporter.run(clip: c, grade: g, range: start...(start + 2), resolution: .source, job: job)
                print(String(format: "export ok %.2fs", Date().timeIntervalSince(t0)))
                exit(0)
            } catch {
                print("ERROR \(error)"); exit(1)
            }
        }
        dispatchMain()
    }
}

/// Renders one graded frame through the exact player pipeline and prints its mean Rec.709 code values.
enum SelfTest {
    static func run(file: String, time: Double, lut: String) {
        let sem = DispatchSemaphore(value: 0)
        Task {
            do {
                let l = try CubeLUT.load(url: URL(fileURLWithPath: lut))
                var p = GradeParams(); p.look = l.id
                if let j = ProcessInfo.processInfo.environment["SELFTEST_PARAMS"],
                   let d = j.data(using: .utf8), let pp = Tolerant.decode(GradeParams.self, from: d, defaults: p) { p = pp; p.look = l.id }
                if ProcessInfo.processInfo.environment["SELFTEST_AUTO"] != nil {
                    let ag = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: file)))
                    ag.appliesPreferredTrackTransform = true
                    ag.maximumSize = CGSize(width: 1280, height: 1280)
                    ag.requestedTimeToleranceBefore = .zero; ag.requestedTimeToleranceAfter = .zero
                    let (cgi, _) = try await ag.image(at: CMTime(seconds: time, preferredTimescale: 600))
                    if let r = AutoLevels.solve(ScopeMath.floatPixels(CIImage(cgImage: cgi)), params: p, lut: l, outLUT: nil) {
                        p.cg.lift.m = r.lift; p.cg.gain.m = r.gain; p.cg.gamma.m = r.gamma
                        print(String(format: "auto lift %.3f gain %+.3f gamma %+.3f", r.lift, r.gain, r.gamma))
                    }
                }
                let g = Grade(cube: Baker.bake(l, p, size: 65), size: 65, fx: FilmFX(p.cg))
                let asset = AVURLAsset(url: URL(fileURLWithPath: file))
                let comp = try await makeComposition(for: asset) { img, t in g.apply(img, time: t) }
                let gen = AVAssetImageGenerator(asset: asset)
                gen.videoComposition = comp
                gen.requestedTimeToleranceBefore = .zero
                gen.requestedTimeToleranceAfter = .zero
                let t0 = Date()
                let (cg, _) = try await gen.image(at: CMTime(seconds: time, preferredTimescale: 600))
                let ms = Date().timeIntervalSince(t0) * 1000
                let w = cg.width, h = cg.height
                let space = CGColorSpace(name: CGColorSpace.itur_709)!
                var buf = [UInt8](repeating: 0, count: w * h * 4)
                let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                var s = [Double](repeating: 0, count: 3)
                for i in stride(from: 0, to: buf.count, by: 4) { s[0] += Double(buf[i]); s[1] += Double(buf[i + 1]); s[2] += Double(buf[i + 2]) }
                let n = Double(w * h)
                print(String(format: "renderSize=%.0fx%.0f image=%dx%d mean=%.1f,%.1f,%.1f frameMs=%.0f",
                             comp.renderSize.width, comp.renderSize.height, w, h, s[0] / n, s[1] / n, s[2] / n, ms))
                if let out = ProcessInfo.processInfo.environment["SELFTEST_PNG"] {
                    let rep = NSBitmapImageRep(cgImage: cg)
                    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
            } catch {
                print("ERROR \(error)")
            }
            sem.signal()
        }
        sem.wait()
    }
}
