import AVFoundation
import AppKit
import Foundation
import VideoToolbox

enum ExportResolution: String, CaseIterable {
    case source, hd
    var label: String { self == .source ? "Quelle (4K, 10-bit)" : "1080p" }
}

@MainActor
final class ExportJob: ObservableObject, Identifiable {
    let id = UUID()
    let clipName: String
    let lookName: String
    let output: URL
    @Published var progress: Double = 0
    @Published var state: State = .running
    @Published var message: String?
    let token = CancelToken()
    var cancelled: Bool { token.isCancelled }
    func cancel() { token.cancel() }

    enum State { case running, done, failed, cancelled }

    init(clipName: String, lookName: String, output: URL) {
        self.clipName = clipName; self.lookName = lookName; self.output = output
    }
}

@MainActor
final class Exporter: ObservableObject {
    @Published var jobs: [ExportJob] = []

    func export(clip: Clip, grade: Grade, lookName: String, range: ClosedRange<Double>?, resolution: ExportResolution) {
        let stamp = DateFormatter()
        stamp.dateFormat = "HHmmss"
        let base = (clip.name as NSString).deletingPathExtension
        let out = Paths.exports.appendingPathComponent("\(base)_\(lookName.replacingOccurrences(of: " ", with: "_"))_\(stamp.string(from: Date())).mp4")
        let job = ExportJob(clipName: clip.name, lookName: lookName, output: out)
        jobs.insert(job, at: 0)
        Task.detached(priority: .userInitiated) {
            do {
                try await Exporter.run(clip: clip, grade: grade, range: range, resolution: resolution, job: job)
                await MainActor.run { job.state = job.cancelled ? .cancelled : .done; job.progress = 1 }
            } catch {
                try? FileManager.default.removeItem(at: out)
                await MainActor.run {
                    job.state = job.cancelled ? .cancelled : .failed
                    job.message = error.localizedDescription
                }
            }
        }
    }

    nonisolated static func run(clip: Clip, grade: Grade, range: ClosedRange<Double>?, resolution: ExportResolution, job: ExportJob) async throws {
        let asset = AVURLAsset(url: clip.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let vTrack = try await asset.loadTracks(withMediaType: .video).first!
        let aTrack = try await asset.loadTracks(withMediaType: .audio).first
        let comp = try await makeComposition(for: asset) { grade.apply($0, time: $1) }
        let output = await job.output
        let token = await job.token

        let reader = try AVAssetReader(asset: asset)
        let start = range?.lowerBound ?? 0
        let end = range?.upperBound ?? clip.duration
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       end: CMTime(seconds: end, preferredTimescale: 600))
        let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: [vTrack], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        ])
        vOut.videoComposition = comp
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)

        var aOut: AVAssetReaderTrackOutput?
        if let aTrack {
            let o = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            reader.add(o)
            aOut = o
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        var w = comp.renderSize.width, h = comp.renderSize.height
        if resolution == .hd {
            let s = 1920 / max(w, h)
            if s < 1 { w = (w * s / 2).rounded() * 2; h = (h * s / 2).rounded() * 2 }
        }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(w), AVVideoHeightKey: Int(h),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: resolution == .source ? 80_000_000 : 30_000_000,
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoExpectedSourceFrameRateKey: clip.fps,
            ],
        ])
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)
        var aIn: AVAssetWriterInput?
        if aOut != nil {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000,
            ])
            i.expectsMediaDataInRealTime = false
            writer.add(i)
            aIn = i
        }

        guard reader.startReading() else { throw reader.error ?? NSError(domain: "ClipLab", code: 2) }
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "ClipLab", code: 3) }
        writer.startSession(atSourceTime: CMTime(seconds: start, preferredTimescale: 600))

        let total = max(0.04, end - start)
        let group = DispatchGroup()
        let vq = DispatchQueue(label: "export.video")
        let aq = DispatchQueue(label: "export.audio")

        group.enter()
        vIn.requestMediaDataWhenReady(on: vq) {
            while vIn.isReadyForMoreMediaData {
                if token.isCancelled { reader.cancelReading(); vIn.markAsFinished(); group.leave(); return }
                guard let sb = vOut.copyNextSampleBuffer() else { vIn.markAsFinished(); group.leave(); return }
                vIn.append(sb)
                let p = (CMSampleBufferGetPresentationTimeStamp(sb).seconds - start) / total
                Task { @MainActor in job.progress = min(0.999, p) }
            }
        }
        if let aIn, let aOut {
            group.enter()
            aIn.requestMediaDataWhenReady(on: aq) {
                while aIn.isReadyForMoreMediaData {
                    if token.isCancelled { aIn.markAsFinished(); group.leave(); return }
                    guard let sb = aOut.copyNextSampleBuffer() else { aIn.markAsFinished(); group.leave(); return }
                    aIn.append(sb)
                }
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in group.notify(queue: .global()) { c.resume() } }
        if token.isCancelled {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            return
        }
        if reader.status == .failed { writer.cancelWriting(); throw reader.error ?? NSError(domain: "ClipLab", code: 4) }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? NSError(domain: "ClipLab", code: 5) }
    }
}

final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func cancel() { lock.lock(); flag = true; lock.unlock() }
}
