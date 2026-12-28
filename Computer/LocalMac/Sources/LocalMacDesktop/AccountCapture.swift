// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import CoreMedia
import LocalMacCore
import ProductIdentity
import ScreenCaptureKit

/// All state and sample delivery are on the main queue. Captures the existing
/// account display; resolution changes and virtual-display creation live outside
/// this component and are not prerequisites for recording.
@MainActor final class AccountCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    let session: LocalMacSession
    let output: Output
    var onChange: (() -> Void)?
    private(set) var displayID: UInt32?
    private(set) var bounds = CGRect.zero
    private(set) var error: String?
    /// The frames' size, which input positions are mapped through.
    private(set) var frameSize = LocalMacDisplay()
    private var protectedIDs: [UInt32] = []
    private var stream: SCStream?
    private var configuration: SCStreamConfiguration?
    private var points = CGSize.zero
    private var nativeScale: CGFloat = 1
    /// The largest open viewer's size in pixels; nil when none is open.
    private var wanted: CGSize?
    private var starting: UUID?
    private let log = ProductLog(.computer, .display)

    init(session: LocalMacSession, output: Output) { self.session = session; self.output = output }

    func start(protectedDisplayIDs: [UInt32], wanted: CGSize?) async {
        self.wanted = wanted
        if stream != nil { await resize(); return }
        guard starting == nil else { return }
        let attempt = UUID(); starting = attempt
        defer { if starting == attempt { starting = nil; onChange?() } }
        var retries = 0
        do {
            while true {
                do { try await open(attempt: attempt, protectedDisplayIDs: protectedDisplayIDs); return }
                catch let failure as NSError where failure.domain == SCStreamErrorDomain {
                    guard let delay = LocalMacCapturePolicy.retryDelay(code: failure.code, attempt: retries,
                        accessGranted: CGPreflightScreenCaptureAccess()) else { throw failure }
                    log.error("Capture start declined, retrying in \(delay, privacy: .public): \(failure.localizedDescription)")
                    retries += 1
                    try await Task.sleep(for: delay)
                    guard starting == attempt else { return }
                }
            }
        } catch {
            guard starting == attempt else { return }
            stream = nil; output.endFrames(stream: nil); displayID = nil; bounds = .zero
            self.error = error.localizedDescription
        }
    }
    private func open(attempt: UUID, protectedDisplayIDs: [UInt32]) async throws {
        stream = nil; output.endFrames(stream: nil); displayID = nil; bounds = .zero
        try session.verifyCurrent()
        try LocalMacCapturePolicy.validateProtectedDisplays(protectedDisplayIDs)
        guard CGPreflightScreenCaptureAccess() else {
            let name = LocalMacIdentity.desktop(Bundle.main.bundleIdentifier)?.desktopAppName ?? "Noodle Local Mac Desktop"
            throw LocalMacError("Allow Screen Recording for \(name), then reconnect.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard starting == attempt else { return }
        try session.verifyCurrent()
        let seen = content.displays.map { LocalMacCapturePolicy.SeenDisplay(id: $0.displayID,
            isBuiltin: CGDisplayIsBuiltin($0.displayID) != 0, width: $0.width, height: $0.height) }
        guard let selected = LocalMacCapturePolicy.select(seen, sessionMain: CGMainDisplayID(), protectedIDs: protectedDisplayIDs),
              let display = content.displays.first(where: { $0.displayID == selected }) else {
            let report = LocalMacCapturePolicy.noSingleDisplay(seen, protectedIDs: protectedDisplayIDs)
            log.error("\(report.log, privacy: .public)")
            throw LocalMacError(report.message)
        }
        displayID = display.displayID; bounds = display.frame; protectedIDs = protectedDisplayIDs
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        points = display.frame.size; nativeScale = CGFloat(filter.pointPixelScale)
        frameSize = LocalMacCapturePolicy.desktopSize(points: points, nativeScale: nativeScale, wanted: wanted)
        config.width = frameSize.width; config.height = frameSize.height
        config.scalesToFit = true; config.preservesAspectRatio = true
        config.pixelFormat = kCVPixelFormatType_32BGRA; config.colorSpaceName = CGColorSpace.sRGB
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 3; config.capturesAudio = false; config.showsCursor = true
        let created = SCStream(filter: filter, configuration: config, delegate: self)
        try created.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        stream = created; configuration = config
        try await created.startCapture()
        guard starting == attempt, stream === created else { try? await created.stopCapture(); return }
        error = nil
        log.info("Capture started: desktop \(display.width) × \(display.height), output \(config.width) × \(config.height)")
        // A viewer may have changed size while the stream was starting.
        await resize()
    }
    /// Follows the largest viewer on the running stream, without restarting it.
    private func resize() async {
        guard let stream, let configuration else { return }
        let size = LocalMacCapturePolicy.desktopSize(points: points, nativeScale: nativeScale, wanted: wanted)
        guard size != frameSize else { return }
        configuration.width = size.width; configuration.height = size.height
        do {
            try await stream.updateConfiguration(configuration)
            if self.stream === stream { frameSize = size }
        } catch { log.error("Capture size unchanged: \(error.localizedDescription)") }
    }

    func stop() async {
        starting = nil
        let previous = stream
        stream = nil; configuration = nil; output.endFrames(stream: nil); displayID = nil; bounds = .zero; protectedIDs = []
        if let previous { try? await previous.stopCapture() }
        error = nil; onChange?()
    }

    func screenshot() throws -> Data {
        try session.verifyCurrent()
        guard stream != nil, let image = output.latestJPEG(stream: nil) else {
            throw LocalMacError(error ?? "Waiting for the first desktop frame.")
        }
        return image
    }

    func verifiedDisplayID() throws -> UInt32 {
        try session.verifyCurrent()
        guard stream != nil, let displayID else { throw LocalMacError("The desktop is not being captured.") }
        try LocalMacCapturePolicy.validate(displayID: displayID,
            isBuiltin: CGDisplayIsBuiltin(displayID) != 0, protectedIDs: protectedIDs)
        return displayID
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // ScreenCaptureKit was explicitly configured with sampleHandlerQueue .main.
        MainActor.assumeIsolated { deliver(stream, buffer: buffer, type: type) }
    }
    private func deliver(_ stream: SCStream, buffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard type == .screen, self.stream === stream, buffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue,
              (try? session.verifyCurrent()) != nil, let displayID,
              (try? LocalMacCapturePolicy.validate(displayID: displayID,
                  isBuiltin: CGDisplayIsBuiltin(displayID) != 0, protectedIDs: protectedIDs)) != nil,
              let pixel = buffer.imageBuffer, CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA else { return }
        CVPixelBufferLockBaseAddress(pixel, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(pixel) else { return }
        let width = CVPixelBufferGetWidth(pixel), height = CVPixelBufferGetHeight(pixel)
        let sourceRow = CVPixelBufferGetBytesPerRow(pixel)
        do {
            try output.sendFrame(stream: nil, width: width, height: height) { memory, bytesPerRow in
                for row in 0..<height { memcpy(memory + row * bytesPerRow, source + row * sourceRow, width * 4) }
            }
        } catch { log.error("Frame not sent: \(error.localizedDescription)") }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let identifier = ObjectIdentifier(stream)
        let message = error.localizedDescription
        DispatchQueue.main.async { [weak self] in
            guard let self, let current = self.stream, ObjectIdentifier(current) == identifier else { return }
            self.stream = nil; self.output.endFrames(stream: nil); self.displayID = nil
            self.bounds = .zero; self.protectedIDs = []
            self.error = message; self.onChange?()
        }
    }
}
