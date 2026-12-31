// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CLiveVideo
import Foundation
import HubLink
import NoodleCore

/// A live conversation card always opens through the message that grants access, even for a Library item.
enum LiveCard {
    static func item(in url: URL?) -> LinkItem? {
        guard let url else { return nil }
        switch CompanionLink(url) {
        case .computer(let id, _, _): return .computer(id)
        case .noodlet(let id): return .noodlet(id)
        case .browser, nil: return nil
        }
    }
}

extension SurfacePacket {
    /// Media Foundation needs Annex B start codes in place of AVCC lengths, with the SPS and PPS in-band.
    var annexB: Data? {
        guard !sample.isEmpty, sample.count <= 16 << 20, (1...1_000_000).contains(width), (1...1_000_000).contains(height) else { return nil }
        let start: [UInt8] = [0, 0, 0, 1]
        var bytes = Data()
        for set in parameterSets {
            guard !set.isEmpty, set.count <= 65536 else { return nil }
            bytes.append(contentsOf: start)
            bytes.append(set)
        }
        var i = sample.startIndex
        while i < sample.endIndex {
            guard sample.endIndex - i >= 4 else { return nil }
            let size = sample[i..<(i + 4)].reduce(0) { ($0 << 8) | Int($1) }
            i += 4
            guard size > 0, size <= sample.endIndex - i else { return nil }
            bytes.append(contentsOf: start)
            bytes.append(sample[i..<(i + size)])
            i += size
        }
        return bytes
    }
}

struct LivePicture: Sendable {
    let pixels: Data
    let width: Int
    let height: Int
    let surface: CGSize
    let sequence: UInt64
}

/// Thread-confined, including teardown. Pixel memory belongs to the decoder until its next call.
final class LiveDecoder {
    private let decoder: OpaquePointer
    init(open: (UnsafeMutablePointer<OpaquePointer?>) -> Int32 = { LiveVideoOpen($0) }) throws {
        var result: OpaquePointer?
        let status = open(&result)
        guard let result, status >= 0 else {
            throw LinkError("Can’t open the Windows H.264 decoder. On Windows N, add the Media Feature Pack in Optional features. (\(String(format: "0x%08X", status)))")
        }
        decoder = result
    }

    deinit { LiveVideoClose(decoder) }

    func decode(_ packet: SurfacePacket) throws -> LivePicture? {
        guard let bytes = packet.annexB else { throw LinkError("The computer sent an incomplete video frame.") }
        var frame = LiveFrame()
        let status = bytes.withUnsafeBytes {
            LiveVideoDecode(decoder, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count), packet.sequence, &frame)
        }
        guard status >= 0 else { throw LinkError("Can’t decode the computer’s video. (\(String(format: "0x%08X", status)))") }
        guard let pixels = frame.pixels else { return nil }
        let width = Int(frame.width), height = Int(frame.height)
        return LivePicture(pixels: Data(bytes: pixels, count: width * height * 4), width: width, height: height,
                           surface: packet.size, sequence: frame.sequence)
    }
}

/// A session submits one packet at a time. COM objects remain on the same thread from creation to release.
final class VideoWorker: @unchecked Sendable {
    private let condition = NSCondition()
    private var pending: (SurfacePacket, CheckedContinuation<LivePicture?, Error>)?
    private var stopped = false

    init() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var decoder: LiveDecoder?
            while let (packet, reply) = next() {
                do {
                    if decoder == nil { decoder = try LiveDecoder() }
                    reply.resume(returning: try decoder?.decode(packet))
                } catch {
                    decoder = nil
                    reply.resume(throwing: error)
                }
            }
        }
    }

    private func next() -> (SurfacePacket, CheckedContinuation<LivePicture?, Error>)? {
        condition.lock()
        defer { condition.unlock() }
        while pending == nil && !stopped { condition.wait() }
        defer { pending = nil }
        return pending
    }

    func decode(_ packet: SurfacePacket) async throws -> LivePicture? {
        try await withCheckedThrowingContinuation { reply in
            condition.lock()
            defer { condition.unlock() }
            if stopped { return reply.resume(throwing: CancellationError()) }
            pending = (packet, reply)
            condition.signal()
        }
    }

    func stop() {
        condition.lock()
        stopped = true
        condition.signal()
        condition.unlock()
    }
}
