import AppKit
import AVFoundation
import CryptoKit
import Foundation

struct Clip: Identifiable, Hashable, Codable {
    var id: String { path }
    let path: String
    let name: String
    let duration: Double
    let width: Int       // display orientation
    let height: Int
    let fps: Double
    let gamma: String?
    let size: Int64
    let date: Date

    var url: URL { URL(fileURLWithPath: path) }
    var isPortrait: Bool { height > width }
    var key: String { Insecure.SHA1.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16).description }
}

enum Paths {
    static let support: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Clip Lab")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let caches: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Clip Lab/thumbs")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let exports: URL = {
        let u = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Clip Lab")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let outputLuts: URL = {
        let u = support.appendingPathComponent("Output LUTs")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let powerGrades: URL = {
        let u = support.appendingPathComponent("PowerGrades")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let userLuts: URL = {
        let u = support.appendingPathComponent("LUTs")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
}

@MainActor
final class Library: ObservableObject {
    static let defaultDir = "/Volumes/Untitled/PRIVATE/M4ROOT/CLIP"
    @Published var dirs: [String]
    @Published var clips: [Clip] = []
    @Published var scanning = false
    @Published var search = ""

    private var metaCache: [String: Clip] = [:]
    private let metaURL = Paths.support.appendingPathComponent("metadata.json")
    private let videoExt: Set<String> = ["mp4", "mov", "mxf", "m4v"]

    init() {
        dirs = UserDefaults.standard.stringArray(forKey: "dirs") ?? [Library.defaultDir]
        if let d = try? Data(contentsOf: metaURL), let m = try? JSONDecoder().decode([String: Clip].self, from: d) {
            metaCache = m
        }
    }

    var filtered: [Clip] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? clips : clips.filter { $0.name.lowercased().contains(q) }
    }

    func addDir(_ path: String) {
        guard !dirs.contains(path) else { return }
        dirs.append(path)
        UserDefaults.standard.set(dirs, forKey: "dirs")
        Task { await scan() }
    }

    func removeDir(_ path: String) {
        dirs.removeAll { $0 == path }
        UserDefaults.standard.set(dirs, forKey: "dirs")
        Task { await scan() }
    }

    func scan() async {
        scanning = true
        defer { scanning = false }
        let fm = FileManager.default
        var files: [(URL, Int64, Date, String)] = []
        for d in dirs {
            guard let items = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: d),
                                                          includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for u in items where videoExt.contains(u.pathExtension.lowercased()) {
                let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = Int64(rv?.fileSize ?? 0)
                let date = rv?.contentModificationDate ?? .distantPast
                files.append((u, size, date, "\(u.path)|\(size)|\(date.timeIntervalSince1970)"))
            }
        }
        var result: [Clip] = []
        var todo: [(URL, Int64, Date, String)] = []
        for f in files {
            if let c = metaCache[f.3] { result.append(c) } else { todo.append(f) }
        }
        if !todo.isEmpty {
            clips = result.sorted { $0.date > $1.date }
            let probed = await withTaskGroup(of: (String, Clip?).self) { group -> [(String, Clip?)] in
                var out: [(String, Clip?)] = []
                var it = todo.makeIterator()
                for _ in 0..<8 { if let f = it.next() { group.addTask { (f.3, await Library.probe(f.0, size: f.1, date: f.2)) } } }
                for await r in group {
                    out.append(r)
                    if let f = it.next() { group.addTask { (f.3, await Library.probe(f.0, size: f.1, date: f.2)) } }
                }
                return out
            }
            for (k, c) in probed { if let c { metaCache[k] = c; result.append(c) } }
            if let d = try? JSONEncoder().encode(metaCache) { try? d.write(to: metaURL) }
        }
        clips = result.sorted { $0.date > $1.date }
    }

    nonisolated static func probe(_ url: URL, size: Int64, date: Date) async -> Clip? {
        let asset = AVURLAsset(url: url)
        guard let dur = try? await asset.load(.duration),
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (ns, tf, fps) = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate) else { return nil }
        let r = CGRect(origin: .zero, size: ns).applying(tf)
        var gamma: String?
        let xml = url.deletingPathExtension().path + "M01.XML"
        if let s = try? String(contentsOfFile: xml, encoding: .utf8),
           let rg = s.range(of: #"CaptureGammaEquation" value="([^"]+)""#, options: .regularExpression) {
            gamma = String(s[rg]).components(separatedBy: "value=\"").last?.replacingOccurrences(of: "\"", with: "")
        }
        return Clip(path: url.path, name: url.lastPathComponent, duration: dur.seconds,
                    width: Int(abs(r.width).rounded()), height: Int(abs(r.height).rounded()),
                    fps: Double(fps), gamma: gamma, size: size, date: date)
    }
}

/// Thumbnails via AVAssetImageGenerator (fast: uses Apple's decoder), cached on disk.
actor Thumbnailer {
    static let shared = Thumbnailer()
    private var mem: [String: NSImage] = [:]

    func thumb(for clip: Clip) async -> NSImage? {
        if let m = mem[clip.key] { return m }
        let file = Paths.caches.appendingPathComponent(clip.key + ".jpg")
        if let img = NSImage(contentsOf: file) { mem[clip.key] = img; return img }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: clip.url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 360, height: 360)
        let t = CMTime(seconds: clip.duration * 0.4, preferredTimescale: 600)
        guard let (cg, _) = try? await gen.image(at: t) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        if let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) { try? data.write(to: file) }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        mem[clip.key] = img
        return img
    }
}
