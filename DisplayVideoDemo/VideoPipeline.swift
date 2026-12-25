import AVFoundation
import CryptoKit
import Foundation

/// Download -> shrink (<=400px/side, <=70k pixels, ~250kbps) -> upload to
/// the user's Cloudflare R2 relay (24h reuse via fingerprint) -> URL the
/// glasses can fetch. Mirrors the Android demo.
enum VideoPipeline {
    static let relayBase = "https://video-relay.zhaohuanyuan.workers.dev"

    static func prepare(sourceURL: URL, status: @escaping (String) -> Void) async throws -> String {
        status("Downloading…")
        let (downloaded, _) = try await URLSession.shared.download(from: sourceURL)
        let local = FileManager.default.temporaryDirectory
            .appendingPathComponent("input-\(UUID().uuidString).mp4")
        try FileManager.default.moveItem(at: downloaded, to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        return try await prepare(localFile: local, status: status)
    }

    static func prepare(localFile: URL, status: @escaping (String) -> Void) async throws -> String {
        status("Shrinking…")
        let shrunk = try await shrink(localFile)
        defer { try? FileManager.default.removeItem(at: shrunk) }
        status("Uploading to relay…")
        return try await uploadWithDedup(shrunk)
    }

    // MARK: Shrink

    private static func shrink(_ input: URL) async throws -> URL {
        let asset = AVURLAsset(url: input)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw PipelineError.noVideoTrack }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let oriented = natural.applying(transform)
        let w = abs(oriented.width), h = abs(oriented.height)
        let scale = min(384.0 / max(w, h), (69_000.0 / (w * h)).squareRoot(), 1.0)
        func even(_ v: Double) -> Int { max(2, Int(v) / 2 * 2) }
        let targetW = even(w * scale), targetH = even(h * scale)

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw PipelineError.exportFailed }
        let duration = try await asset.load(.duration)
        try compVideo.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
        compVideo.preferredTransform = transform
        if let audio = try await asset.loadTracks(withMediaType: .audio).first,
           let compAudio = composition.addMutableTrack(
               withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? compAudio.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration), of: audio, at: .zero)
        }

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("shrunk-\(UUID().uuidString).mp4")
        try await writeShrunk(composition: composition, compVideo: compVideo,
                              transform: transform, scale: scale,
                              duration: duration, targetW: targetW,
                              targetH: targetH, output: output)
        return output
    }

    private static func writeShrunk(
        composition: AVMutableComposition, compVideo: AVMutableCompositionTrack,
        transform: CGAffineTransform, scale: Double, duration: CMTime,
        targetW: Int, targetH: Int, output: URL
    ) async throws {
        let reader = try AVAssetReader(asset: composition)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        // Bake rotation+scale into the pixels via a video composition:
        // reader track output alone ignores preferredTransform, and the
        // glasses player may ignore transform metadata, so portrait
        // videos would come out sideways/squeezed.
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: targetW, height: targetH)
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideo)
        layer.setTransform(
            transform.concatenating(CGAffineTransform(scaleX: scale, y: scale)),
            at: .zero)
        instruction.layerInstructions = [layer]
        videoComposition.instructions = [instruction]
        let readerVideo = AVAssetReaderVideoCompositionOutput(
            videoTracks: [compVideo],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String:
                                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        readerVideo.videoComposition = videoComposition
        reader.add(readerVideo)

        let writerVideo = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: targetW,
                AVVideoHeightKey: targetH,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 250_000,
                    AVVideoMaxKeyFrameIntervalKey: 48,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264BaselineAutoLevel,
                ],
            ])
        writer.add(writerVideo)

        var readerAudio: AVAssetReaderTrackOutput?
        var writerAudio: AVAssetWriterInput?
        if let audioTrack = composition.tracks(withMediaType: .audio).first {
            let ra = AVAssetReaderTrackOutput(
                track: audioTrack,
                outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            reader.add(ra); readerAudio = ra
            let wa = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 64_000,
                ])
            writer.add(wa); writerAudio = wa
        }

        guard reader.startReading() else {
            throw reader.error ?? PipelineError.exportFailed
        }
        guard writer.startWriting() else {
            throw writer.error ?? PipelineError.exportFailed
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "shrink.video")
        let audioQueue = DispatchQueue(label: "shrink.audio")
        group.enter()
        writerVideo.requestMediaDataWhenReady(on: queue) {
            while writerVideo.isReadyForMoreMediaData {
                if let sample = readerVideo.copyNextSampleBuffer() {
                    writerVideo.append(sample)
                } else {
                    writerVideo.markAsFinished()
                    group.leave()
                    break
                }
            }
        }
        if let readerAudio, let writerAudio {
            group.enter()
            writerAudio.requestMediaDataWhenReady(on: audioQueue) {
                while writerAudio.isReadyForMoreMediaData {
                    if let sample = readerAudio.copyNextSampleBuffer() {
                        writerAudio.append(sample)
                    } else {
                        writerAudio.markAsFinished()
                        group.leave()
                        break
                    }
                }
            }
        }
        await withCheckedContinuation { cont in
            group.notify(queue: queue) { cont.resume() }
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw writer.error ?? PipelineError.exportFailed
        }
        if reader.status == .failed {
            throw reader.error ?? PipelineError.exportFailed
        }
    }

    // MARK: Relay upload with fingerprint dedup (24h reuse)

    private static func uploadWithDedup(_ file: URL) async throws -> String {
        let data = try Data(contentsOf: file)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let defaults = UserDefaults.standard
        if let cached = defaults.dictionary(forKey: "relayCache")?[hash] as? [String: Any],
           let url = cached["url"] as? String,
           let ts = cached["ts"] as? Double,
           Date().timeIntervalSince1970 - ts < 24 * 3600 {
            var head = URLRequest(url: URL(string: url)!)
            head.httpMethod = "HEAD"
            if let (_, resp) = try? await URLSession.shared.data(for: head),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                return url
            }
            // HEAD failed: fall through and re-upload.
        }
        var req = URLRequest(url: URL(string: relayBase + "/upload")!)
        req.httpMethod = "POST"
        req.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        let (respData, resp) = try await URLSession.shared.upload(for: req, from: data)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let url = json["url"] as? String else {
            throw PipelineError.uploadFailed
        }
        var cache = defaults.dictionary(forKey: "relayCache") ?? [:]
        cache[hash] = ["url": url, "ts": Date().timeIntervalSince1970]
        defaults.set(cache, forKey: "relayCache")
        return url
    }

    enum PipelineError: LocalizedError {
        case noVideoTrack, exportFailed, uploadFailed
        var errorDescription: String? {
            switch self {
            case .noVideoTrack: return "No video track found"
            case .exportFailed: return "Shrink/export failed"
            case .uploadFailed: return "Relay upload failed"
            }
        }
    }
}
