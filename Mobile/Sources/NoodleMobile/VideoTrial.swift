// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if NOODLE_KEYBOARD_TRIAL
import AVFoundation
import SwiftUI

/// Ways to play a chat's video background without stopping what another app plays (#959).
/// Only in the internal build, which tells them apart on a real iPhone.
enum VideoTrial: String, CaseIterable {
    case asNow = "As Now", pictureOnly = "Picture Track Only", frames = "Frames Without a Player", hold = "Still if Others Play"

    static let key = "videoTrial"
    static var current: Self { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .asNow }

    @MainActor func show(_ url: URL, in view: UIView, player: AVQueuePlayer, looper: @escaping @MainActor (AVPlayerLooper) -> Void) {
        func play(_ asset: AVAsset) {
            looper(AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset)))
            player.play()
        }
        switch self {
        case .asNow: play(AVURLAsset(url: url))
        case .hold:
            if !AVAudioSession.sharedInstance().isOtherAudioPlaying { play(AVURLAsset(url: url)) }
        case .pictureOnly:
            Task { if let picture = try? await Self.picture(of: url) { play(picture) } }
        case .frames:
            view.subviews.forEach { $0.removeFromSuperview() }
            let frames = VideoTrialFrames(url: url)
            frames.frame = view.bounds
            frames.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(frames)
        }
    }

    /// The same video without its sound track, rather than with the sound turned off.
    @MainActor static func picture(of url: URL) async throws -> AVAsset {
        let asset = AVURLAsset(url: url)
        guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let (range, transform) = try await source.load(.timeRange, .preferredTransform)
        let result = AVMutableComposition()
        guard let track = result.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try track.insertTimeRange(range, of: source, at: .zero)
        track.preferredTransform = transform
        return result
    }
}

struct VideoTrialPicker: View {
    @AppStorage(VideoTrial.key) private var way = VideoTrial.asNow

    var body: some View {
        Picker("Chat Video", selection: $way) {
            ForEach(VideoTrial.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }
}

/// Decodes the picture track itself, so there is no player iOS could take for the one in front.
private final class VideoTrialFrames: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    private let source: VideoTrialSource

    init(url: URL) {
        source = VideoTrialSource(url: url)
        super.init(frame: .zero)
        let layer = layer as! AVSampleBufferDisplayLayer
        layer.videoGravity = .resizeAspectFill
        source.start(layer.sampleBufferRenderer)
    }

    required init?(coder: NSCoder) { nil }
    deinit { source.stop() }
}

/// Everything here runs on its own queue once started.
private final class VideoTrialSource: @unchecked Sendable {
    private let queue = DispatchQueue(label: "video-trial")
    private let asset: AVURLAsset
    private var track: AVAssetTrack?
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var begun = CMTime.zero
    private var ended = CMTime.zero
    private var renderer: AVSampleBufferVideoRenderer?
    private var stopped = false

    init(url: URL) { asset = AVURLAsset(url: url) }

    func start(_ renderer: AVSampleBufferVideoRenderer) {
        nonisolated(unsafe) let renderer = renderer
        Task {
            guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return }
            queue.async { [self] in
                guard !stopped else { return }
                self.track = track
                self.renderer = renderer
                begun = CMClockGetTime(CMClockGetHostTimeClock())
                renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.fill() }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            renderer?.stopRequestingMediaData()
            reader?.cancelReading()
        }
    }

    private func rewind() -> Bool {
        guard let track, let reader = try? AVAssetReader(asset: asset) else { return false }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        begun = begun + ended
        ended = .zero
        self.reader = reader
        self.output = output
        return reader.startReading()
    }

    private func fill() {
        guard let renderer, !stopped else { return }
        while renderer.isReadyForMoreMediaData {
            guard let frame = output?.copyNextSampleBuffer() else {
                // An empty or broken video must not go round for ever.
                guard output == nil || ended > .zero, rewind() else { return renderer.stopRequestingMediaData() }
                continue
            }
            let time = frame.presentationTimeStamp
            guard time.isNumeric else { continue }
            let length = frame.duration.isNumeric && frame.duration > .zero ? frame.duration : CMTime(value: 1, timescale: 30)
            ended = max(ended, time + length)
            guard let shown = try? CMSampleBuffer(copying: frame, withNewTiming: [
                CMSampleTimingInfo(duration: length, presentationTimeStamp: begun + time, decodeTimeStamp: .invalid)]) else { continue }
            renderer.enqueue(shown)
        }
    }
}
#endif
