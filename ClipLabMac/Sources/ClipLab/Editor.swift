import AppKit
import AVFoundation
import CoreImage
import Foundation

let sharedCIContext = CIContext(options: [.cacheIntermediates: false])

/// Builds a video composition that runs every frame through `render`.
func makeComposition(for asset: AVAsset, render: @escaping @Sendable (CIImage, Double) -> CIImage) async throws -> AVMutableVideoComposition {
    let comp = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
        request.finish(with: render(request.sourceImage, request.compositionTime.seconds), context: sharedCIContext)
    }
    comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    return comp
}

@MainActor
final class Editor: ObservableObject {
    let player = AVPlayer()

    @Published var luts: [CubeLUT] = []
    @Published var clip: Clip?
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    @Published var inPoint: Double?
    @Published var outPoint: Double?
    @Published var loop = false
    @Published var muted = false { didSet { player.isMuted = muted } }
    @Published var renderSize: CGSize = .zero
    @Published var filmstrip: [NSImage] = []
    @Published var waveform: [Float] = []
    @Published var lookThumbs: [String: NSImage] = [:]
    @Published var loading = false
    @Published var error: String?

    @Published var params = GradeParams() { didSet { if params != oldValue { paramsChanged() } } }
    @Published var compare: CompareMode = .off { didSet { pushCompare() } }
    @Published var split: CGFloat = 0.5 { didSet { pushCompare() } }

    // Color page
    @Published var outLuts: [CubeLUT] = []
    @Published var scopes = ScopeImages()
    @Published var scopeKind: ScopeKind = .vector
    @Published var vectorZoom: Double = 2 { didSet { scheduleScopes() } }
    @Published var skinLine = true
    @Published var scopesActive = false { didSet { scheduleScopes() } }
    @Published var pickMode: PickMode = .none
    @Published var sample: PickSample?
    @Published var hueCurve: HueCurveKind = .hueSat
    @Published var selectedCurvePoint: Int?
    @Published var powerGrades: [PowerGrade] = []
    var gradeClipboard: GradeParams?
    var videoOutput: AVPlayerItemVideoOutput?
    var frameGen: AVAssetImageGenerator?
    var srcFrame: CIImage?
    var srcFrameTime: Double = -1
    var scopeTask: Task<Void, Never>?
    var scopeBusy = false
    private var scopeTimer: Timer?

    private(set) var asset: AVURLAsset?
    private var composition: AVMutableVideoComposition?
    private var timeObserver: Any?
    private var bakeGen = 0
    private var thumbGen = 0
    private var loadGen = 0
    private var frameForLooks: CIImage?

    var fps: Double { clip?.fps ?? 25 }
    var currentLUT: CubeLUT? { luts.first { $0.id == params.look } }

    init() {
        loadOutLuts()
        loadLUTs()
        loadPowerGrades()
        scopeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollScopes() }
        }
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.loop { self.seek(self.inPoint ?? 0); self.player.play() } else { self.isPlaying = false }
            }
        }
    }

    // MARK: LUTs
    func loadLUTs() {
        var urls: [URL] = []
        if let dir = Bundle.main.resourceURL?.appendingPathComponent("LUTs"),
           let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            urls += items
        }
        if let items = try? FileManager.default.contentsOfDirectory(at: Paths.userLuts, includingPropertiesForKeys: nil) {
            urls += items
        }
        var seen = Set<String>()
        var list: [CubeLUT] = []
        for u in urls where u.pathExtension.lowercased() == "cube" {
            if let l = try? CubeLUT.load(url: u), !seen.contains(l.id) { seen.insert(l.id); list.append(l) }
        }
        let neutral = list.filter { $0.id.contains("Neutral") }
        luts = list.filter { !$0.id.contains("Neutral") }.sorted { $0.name < $1.name } + neutral
        if let n = neutral.first {
            LiveGrade.shared.set(neutral: Grade(cube: Baker.bake(n, GradeParams(), size: 33), size: 33))
        }
        if !luts.contains(where: { $0.id == params.look }), let f = luts.first { params.look = f.id }
        paramsChanged()
    }

    func importLUT(_ url: URL) {
        let dest = Paths.userLuts.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            _ = try CubeLUT.load(url: dest)
            loadLUTs()
            params.look = dest.deletingPathExtension().lastPathComponent
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Clip loading
    func open(_ c: Clip) {
        saveClipState()
        loadGen += 1
        let gen = loadGen
        clip = c
        loading = true
        filmstrip = []; waveform = []
        player.pause(); isPlaying = false
        sample = nil
        srcFrame = nil
        srcFrameTime = -1
        selectedCurvePoint = nil
        let saved = Editor.loadState(for: c)
        var p = saved?.params ?? GradeParams()
        if saved == nil { p.look = UserDefaults.standard.string(forKey: "lastLook") ?? p.look }
        if !luts.contains(where: { $0.id == p.look }), let f = luts.first { p.look = f.id }
        params = p
        inPoint = saved?.inPoint; outPoint = saved?.outPoint
        duration = c.duration
        time = inPoint ?? 0

        let asset = AVURLAsset(url: c.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        self.asset = asset
        Task {
            do {
                let comp = try await makeComposition(for: asset) { LiveGrade.shared.render($0, time: $1) }
                guard gen == self.loadGen else { return }
                self.composition = comp
                self.renderSize = comp.renderSize
                let item = AVPlayerItem(asset: asset)
                item.videoComposition = comp
                let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ])
                item.add(out)
                self.videoOutput = out
                let fg = AVAssetImageGenerator(asset: asset)
                fg.appliesPreferredTrackTransform = true
                fg.maximumSize = CGSize(width: 1280, height: 1280)
                fg.requestedTimeToleranceBefore = .zero
                fg.requestedTimeToleranceAfter = .zero
                self.frameGen = fg
                self.player.replaceCurrentItem(with: item)
                self.player.isMuted = self.muted
                self.seek(self.time)
                self.loading = false
                self.updateLookThumbs()
                self.scheduleScopes()
            } catch {
                self.error = "Clip lässt sich nicht öffnen: \(error.localizedDescription)"
                self.loading = false
            }
        }
        Task { await self.makeFilmstrip(asset: asset, gen: gen) }
        Task { await self.makeWaveform(asset: asset, gen: gen) }
    }

    private func makeFilmstrip(asset: AVAsset, gen: Int) async {
        let gen2 = AVAssetImageGenerator(asset: asset)
        gen2.appliesPreferredTrackTransform = true
        gen2.maximumSize = CGSize(width: 220, height: 220)
        let n = 14
        let d = duration
        var imgs: [NSImage] = []
        for i in 0..<n {
            let t = CMTime(seconds: d * (Double(i) + 0.5) / Double(n), preferredTimescale: 600)
            if let (cg, _) = try? await gen2.image(at: t) {
                imgs.append(NSImage(cgImage: cg, size: .init(width: cg.width, height: cg.height)))
            }
            guard gen == loadGen else { return }
        }
        filmstrip = imgs
    }

    private func makeWaveform(asset: AVAsset, gen: Int) async {
        let bins = 1400
        let d = duration
        let peaks: [Float] = await Task.detached(priority: .utility) {
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let reader = try? AVAssetReader(asset: asset) else { return [] }
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(out)
            reader.startReading()
            var peaks = [Float](repeating: 0, count: bins)
            while let sb = out.copyNextSampleBuffer() {
                guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
                let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                let frames = CMSampleBufferGetNumSamples(sb)
                var len = 0
                var ptr: UnsafeMutablePointer<Int8>?
                CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
                guard let ptr, frames > 0 else { continue }
                let samples = len / 2
                let ch = max(1, samples / frames)
                ptr.withMemoryRebound(to: Int16.self, capacity: samples) { s in
                    let sr = Double(frames) / max(1e-6, CMSampleBufferGetDuration(sb).seconds)
                    for f in 0..<frames {
                        let t = pts + Double(f) / sr
                        let bi = min(bins - 1, max(0, Int(t / d * Double(bins))))
                        var m: Float = 0
                        for c in 0..<ch { m = max(m, abs(Float(s[f * ch + c])) / 32768) }
                        if m > peaks[bi] { peaks[bi] = m }
                    }
                }
            }
            return peaks.map { sqrt($0) }
        }.value
        guard gen == loadGen else { return }
        waveform = peaks
    }

    // MARK: Grade
    private func paramsChanged() {
        bakeGen += 1
        let gen = bakeGen
        let lut = currentLUT
        let outL = currentOutLUT
        let p = params
        Task.detached(priority: .userInitiated) {
            let data = Baker.bake(lut, p, size: 65, outLUT: outL)
            await MainActor.run {
                guard gen == self.bakeGen else { return }
                LiveGrade.shared.set(grade: Grade(cube: data, size: 65, fx: FilmFX(p.cg)))
                self.refreshFrame()
                self.scheduleScopes()
                self.saveClipState()
                self.scheduleLookThumbs()
            }
        }
        UserDefaults.standard.set(params.look, forKey: "lastLook")
    }

    private func pushCompare() {
        LiveGrade.shared.set(compare: compare, split: split)
        refreshFrame()
    }

    /// Re-renders the current frame while paused (re-assigning the composition forces a redraw).
    func refreshFrame() {
        guard !isPlaying, let item = player.currentItem, let comp = composition else { return }
        item.videoComposition = comp.mutableCopy() as? AVVideoComposition
    }

    private var lookTask: Task<Void, Never>?
    private func scheduleLookThumbs() {
        lookTask?.cancel()
        lookTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            if !Task.isCancelled { updateLookThumbs(reuseFrame: true) }
        }
    }

    func updateLookThumbs(reuseFrame: Bool = false) {
        guard let asset else { return }
        thumbGen += 1
        let gen = thumbGen
        let t = time
        let p = params
        let luts = self.luts
        let outL = currentOutLUT
        let cached = reuseFrame ? frameForLooks : nil
        Task.detached(priority: .utility) {
            var frame = cached
            if frame == nil {
                let g = AVAssetImageGenerator(asset: asset)
                g.appliesPreferredTrackTransform = true
                g.maximumSize = CGSize(width: 320, height: 320)
                g.requestedTimeToleranceBefore = .zero
                g.requestedTimeToleranceAfter = .zero
                if let (cg, _) = try? await g.image(at: CMTime(seconds: t, preferredTimescale: 600)) {
                    frame = CIImage(cgImage: cg)
                }
            }
            guard let frame else { return }
            var out: [String: NSImage] = [:]
            for l in luts {
                var lp = p; lp.look = l.id; lp.lutOn = true; lp.intensity = 1; lp.cg.mode = .lut
                let g = Grade(cube: Baker.bake(l, lp, size: 25, outLUT: outL), size: 25)
                if let cg = sharedCIContext.createCGImage(g.apply(frame), from: frame.extent) {
                    out[l.id] = NSImage(cgImage: cg, size: .init(width: cg.width, height: cg.height))
                }
            }
            let result = out
            await MainActor.run {
                guard gen == self.thumbGen else { return }
                self.frameForLooks = frame
                self.lookThumbs = result
            }
        }
    }

    // MARK: Transport
    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        time = t
        if isPlaying, loop, let o = outPoint, t >= o { seek(inPoint ?? 0) }
    }

    func togglePlay() {
        guard player.currentItem != nil else { return }
        if isPlaying { pause() } else {
            if time >= duration - 0.05 { seek(inPoint ?? 0) }
            player.rate = 1
            isPlaying = true
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
        updateLookThumbs()
        scheduleScopes()
    }

    func shuttle(forward: Bool) {
        guard player.currentItem != nil else { return }
        if forward {
            let r = player.rate <= 0 ? 1 : min(8, player.rate * 2)
            player.rate = r
        } else {
            let r = player.rate >= 0 ? -1 : max(-8, player.rate * 2)
            player.rate = r
        }
        isPlaying = true
    }

    func seek(_ t: Double, precise: Bool = true) {
        let c = min(max(0, t), max(0, duration - 0.001))
        time = c
        let tol: CMTime = precise ? .zero : CMTime(value: 1, timescale: 25)
        player.seek(to: CMTime(seconds: c, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
        if !isPlaying { scheduleScopes() }
    }

    func step(_ frames: Int) {
        if isPlaying { pause() }
        seek(time + Double(frames) / fps)
    }

    func markIn() { inPoint = time; if let o = outPoint, o <= time { outPoint = nil }; saveClipState() }
    func markOut() { outPoint = time; if let i = inPoint, i >= time { inPoint = nil }; saveClipState() }
    func clearInOut() { inPoint = nil; outPoint = nil; saveClipState() }

    // MARK: Persistence
    struct ClipState: Codable { var params: GradeParams; var inPoint: Double?; var outPoint: Double? }

    static func loadState(for c: Clip) -> ClipState? {
        guard let d = UserDefaults.standard.data(forKey: "state:" + c.path) else { return nil }
        return Tolerant.decode(ClipState.self, from: d, defaults: ClipState(params: GradeParams()))
    }

    func saveClipState() {
        guard let c = clip else { return }
        let s = ClipState(params: params, inPoint: inPoint, outPoint: outPoint)
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: "state:" + c.path) }
    }
}

func timecode(_ t: Double, fps: Double) -> String {
    let f = max(0, Int((t.isFinite ? t : 0) * fps + 0.5))
    let r = max(1, Int(fps.rounded()))
    let s = f / r
    return String(format: "%02d:%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60, f % r)
}
