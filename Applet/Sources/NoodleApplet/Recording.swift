// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFoundation
import AppletBridge
import AppletCore
import CoreImage

/// Encodes a recording on this Mac: its pictures as H.264, as they are filmed, and its sound as AAC once filming ends.
@MainActor final class AppletVideoWriter: NoodletVideoWriter {
    let url: URL
    /// The picture is written as it is captured; the sound joins it when the recording ends.
    private let videoURL: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let drawer = FrameDrawer()
    /// Keeps macOS from napping Applet while the recording runs, which would delay every frame.
    private var activity: NSObjectProtocol?
    /// `filmed` is whether the page is filmed on a clock of its own, which waits for the encoder.
    init(url: URL, size: CGSize, filmed: Bool) throws {
        self.url = url
        videoURL = url.deletingPathExtension().appendingPathExtension("video.mp4")
        let width = Int(size.width) / 2 * 2, height = Int(size.height) / 2 * 2
        writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: NoodletRecorder.bitRate(width: width, height: height),
                    AVVideoExpectedSourceFrameRateKey: NoodletRecorder.framesPerSecond,
                    AVVideoMaxKeyFrameIntervalKey: NoodletRecorder.framesPerSecond * 2,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
            ])
        // A film waits for the encoder rather than losing frames to it.
        input.expectsMediaDataInRealTime = !filmed
        // The encoder's own format, in memory the graphics card draws into directly.
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
        guard writer.canAdd(input) else { throw AppletError("Video encoder is unavailable.") }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? AppletError("Cannot start video encoder.")
        }
        writer.startSession(atSourceTime: .zero)
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Recording a noodlet")
    }
    /// A film waits for the encoder however long it takes (`patient`). Recording as the page runs,
    /// the encoder usually needs only a moment to catch up, and waiting for it must not block the
    /// noodlet being captured. Waiting longer than a frame would cost more than the frame is
    /// worth, so an encoder that stays behind loses this slot and the next capture takes a later
    /// one, which keeps the grid even.
    func append(_ picture: NoodletPicture, at frame: Int64, patient: Bool) async throws -> Bool {
        var waited = 0
        while !input.isReadyForMoreMediaData, patient || waited < 10 {
            if writer.status == .failed { throw writer.error ?? AppletError("Video encoding failed.") }
            try await Task.sleep(for: .milliseconds(patient ? 2 : 3))
            waited += 1
        }
        guard input.isReadyForMoreMediaData else { return false }
        var buffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
            let image = picture.image
        else { throw AppletError("Cannot allocate video frame.") }
        try await drawer.draw(image, into: buffer)
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: frame, timescale: NoodletRecorder.framesPerSecond)) else {
            throw writer.error ?? AppletError("Video encoding failed.")
        }
        return true
    }
    func filmed() { endActivity() }
    func finish(sound: [Int16]) async throws {
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? AppletError("Video could not be finalized.")
        }
        defer { try? FileManager.default.removeItem(at: videoURL) }
        if sound.isEmpty {
            try FileManager.default.moveItem(at: videoURL, to: url)
        } else {
            try await Self.mux(video: videoURL, sound: sound, to: url)
        }
    }
    func cancel() {
        endActivity()
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: videoURL)
    }
    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
    /// Copies the encoded picture as it is and adds the sound as AAC, cut to the picture's length.
    nonisolated private static func mux(video: URL, sound: [Int16], to url: URL) async throws {
        let asset = AVURLAsset(url: video)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw AppletError("The recorded video has no picture.")
        }
        let length = try await asset.load(.duration)
        let hint = try await track.load(.formatDescriptions).first
        let reader = try AVAssetReader(asset: asset)
        // Read only from the one queue that feeds the picture input.
        nonisolated(unsafe) let pictures = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(pictures)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)
        let audio = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: NoodletRecorder.audioRate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            ])
        for input in [picture, audio] {
            guard writer.canAdd(input) else { throw AppletError("Video encoder is unavailable.") }
            writer.add(input)
        }
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? AppletError("Cannot add sound to the video.")
        }
        writer.startSession(atSourceTime: .zero)
        let frames = min(sound.count / 2, Int(length.seconds * NoodletRecorder.audioRate))
        let chunks = try SoundChunks(Array(sound[..<(frames * 2)]))
        async let copied: Void = pump(picture) { pictures.copyNextSampleBuffer() }
        async let encoded: Void = pump(audio) { chunks.next() }
        _ = await (copied, encoded)
        guard reader.status == .completed else {
            writer.cancelWriting()
            throw reader.error ?? AppletError("Cannot read the recorded video.")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? AppletError("Video could not be finalized.")
        }
    }
    /// Feeds one input until its source runs dry. The writer interleaves by holding back
    /// whichever input is ahead, so each input needs its own queue.
    nonisolated private static func pump(
        _ input: AVAssetWriterInput, _ next: @escaping @Sendable () -> CMSampleBuffer?
    ) async {
        let queue = DispatchQueue(label: "NoodleApplet.Recording.\(input.mediaType.rawValue)")
        // Used only on its own queue once handed over.
        nonisolated(unsafe) let input = input
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let finished = SoundChunks.Flag()
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData, !finished.value {
                    if let buffer = next(), input.append(buffer) { continue }
                    finished.value = true
                    input.markAsFinished()
                    done.resume()
                }
            }
        }
    }
}

extension AppletVideoWriter {
    /// How long a noodlet is filmed when it is presented, the longest video it can have on its install page, and the
    /// largest file that page plays.
    nonisolated static let clipLength = 5.0, longestClip = 10.0, clipSize = 5 * 1_048_576
    /// Writes the start of the video at `source` as one the install page can play: silent, at most `longestClip` long and
    /// `clipSize` large. Nothing is at `destination` until it is whole.
    nonisolated static func clip(of source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
            let (shown, turned, whole) = try? await (track.load(.naturalSize), track.load(.preferredTransform), asset.load(.duration)),
            shown.width >= 2, shown.height >= 2, whole.seconds > 0
        else { throw AppletError("The video could not be read. Use an MP4 with a picture.") }
        let length = min(whole.seconds, longestClip), scale = min(1, 1280 / max(shown.width, shown.height))
        let size = CGSize(width: max(2, Int(shown.width * scale) / 2 * 2), height: max(2, Int(shown.height * scale) / 2 * 2))
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: length, preferredTimescale: 600))
        // Read only from the one queue that feeds the picture input.
        nonisolated(unsafe) let pictures = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: partial) }
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mp4)
        // A browser starts it before it has all of it.
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    // Room is left for an encoder that goes over its average.
                    AVVideoAverageBitRateKey: min(NoodletRecorder.bitRate(width: Int(size.width), height: Int(size.height)), Int(Double(clipSize) * 8 * 0.75 / length)),
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
            ])
        input.transform = turned
        guard reader.canAdd(pictures), writer.canAdd(input) else { throw AppletError("Video encoder is unavailable.") }
        reader.add(pictures)
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? AppletError("The video could not be read.")
        }
        writer.startSession(atSourceTime: .zero)
        await pump(input) { pictures.copyNextSampleBuffer() }
        guard reader.status == .completed else {
            writer.cancelWriting()
            throw reader.error ?? writer.error ?? AppletError("The video could not be read.")
        }
        writer.endSession(atSourceTime: CMTime(seconds: length, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? AppletError("Video could not be finalized.") }
        guard try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max <= clipSize else {
            throw AppletError("The video is too large. Use a shorter one.")
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
    }
}

/// Draws captured pages into video frames on the graphics card, away from the main thread, so
/// recording does not hold up the page it records. The page is scaled to fill the frame, over
/// black where it is transparent, in standard colour.
private final class FrameDrawer: @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false, .name: "NoodleApplet.Recording"])
    private let queue = DispatchQueue(label: "NoodleApplet.Recording.frames", qos: .userInitiated)
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func draw(_ image: CGImage, into buffer: CVPixelBuffer) async throws {
        // Both are used only on the drawing queue until it is done with them.
        nonisolated(unsafe) let image = image, buffer = buffer
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    let width = CGFloat(CVPixelBufferGetWidth(buffer)), height = CGFloat(CVPixelBufferGetHeight(buffer))
                    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                    let page = CIImage(cgImage: image).transformed(
                        by: CGAffineTransform(scaleX: width / CGFloat(image.width), y: height / CGFloat(image.height)))
                    let frame = page.composited(over: CIImage(color: .black).cropped(to: bounds))
                    let destination = CIRenderDestination(pixelBuffer: buffer)
                    destination.colorSpace = space
                    _ = try context.startTask(toRender: frame, from: bounds, to: destination, at: .zero)
                        .waitUntilCompleted()
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }
}

/// Recorded sound cut into tenth-of-a-second sample buffers for the AAC encoder.
private final class SoundChunks: @unchecked Sendable {
    final class Flag: @unchecked Sendable { var value = false }
    private let samples: [Int16]
    private let format: CMAudioFormatDescription
    private var frame = 0
    private static let length = Int(NoodletRecorder.audioRate) / 10
    init(_ samples: [Int16]) throws {
        self.samples = samples
        var description = AudioStreamBasicDescription(
            mSampleRate: NoodletRecorder.audioRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
            mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        guard
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil, extensions: nil,
                formatDescriptionOut: &format) == noErr, let format
        else { throw AppletError("Cannot describe the recorded sound.") }
        self.format = format
    }
    func next() -> CMSampleBuffer? {
        let count = min(Self.length, samples.count / 2 - frame)
        guard count > 0 else { return nil }
        defer { frame += count }
        let bytes = count * 4
        var block: CMBlockBuffer?
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
            let block,
            samples.withUnsafeBytes({
                CMBlockBufferReplaceDataBytes(
                    with: $0.baseAddress! + frame * 4, blockBuffer: block,
                    offsetIntoDestination: 0, dataLength: bytes)
            }) == noErr
        else { return nil }
        var buffer: CMSampleBuffer?
        guard
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format,
                sampleCount: count,
                presentationTimeStamp: CMTime(
                    value: CMTimeValue(frame), timescale: CMTimeScale(NoodletRecorder.audioRate)),
                packetDescriptions: nil, sampleBufferOut: &buffer) == noErr
        else { return nil }
        return buffer
    }
}

extension NoodletPicture {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let layout = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    /// `image` as every host's recordings take one, in standard colour, drawn away from the main thread.
    static func drawn(_ image: CGImage) async throws -> NoodletPicture {
        nonisolated(unsafe) let image = image
        return try await Task.detached(priority: .userInitiated) {
            guard let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: space, bitmapInfo: layout), let pixels = context.data
            else { throw AppletError("Cannot picture the \(AppletFormat.noun).") }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return NoodletPicture(width: image.width, height: image.height, stride: context.bytesPerRow,
                                  pixels: Data(bytes: pixels, count: context.bytesPerRow * image.height))
        }.value
    }
    /// Its pixels as an image, without copying them.
    var image: CGImage? {
        CGDataProvider(data: pixels as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride, space: Self.space,
                    bitmapInfo: CGBitmapInfo(rawValue: Self.layout), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
