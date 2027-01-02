// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Foundation
import Glibc
import HubWire

// Keep the system codec optional. Other clients use the link without taking calls.
private struct Opus {
    typealias State = OpaquePointer
    typealias Encoder = @convention(c) (Int32, Int32, Int32, UnsafeMutablePointer<Int32>?) -> State?
    let encoder: Encoder
    typealias Encode = @convention(c) (State, UnsafePointer<Int16>, Int32, UnsafeMutablePointer<UInt8>, Int32) -> Int32
    let encode: Encode
    typealias Destroy = @convention(c) (State) -> Void
    let destroyEncoder: Destroy
    typealias Decoder = @convention(c) (Int32, Int32, UnsafeMutablePointer<Int32>?) -> State?
    let decoder: Decoder
    typealias Decode = @convention(c) (State, UnsafePointer<UInt8>, Int32, UnsafeMutablePointer<Int16>, Int32, Int32) -> Int32
    let decode: Decode
    let destroyDecoder: Destroy

    static let system: Opus? = {
        guard let library = dlopen("libopus.so.0", RTLD_NOW | RTLD_LOCAL) else { return nil }
        guard let encoder = dlsym(library, "opus_encoder_create"), let encode = dlsym(library, "opus_encode"),
              let destroyEncoder = dlsym(library, "opus_encoder_destroy"),
              let decoder = dlsym(library, "opus_decoder_create"), let decode = dlsym(library, "opus_decode"),
              let destroyDecoder = dlsym(library, "opus_decoder_destroy") else {
            dlclose(library)
            return nil
        }
        return Opus(encoder: unsafeBitCast(encoder, to: Encoder.self), encode: unsafeBitCast(encode, to: Encode.self),
                    destroyEncoder: unsafeBitCast(destroyEncoder, to: Destroy.self),
                    decoder: unsafeBitCast(decoder, to: Decoder.self), decode: unsafeBitCast(decode, to: Decode.self),
                    destroyDecoder: unsafeBitCast(destroyDecoder, to: Destroy.self))
    }()
}

final class CallOpusEncoder {
    private let opus: Opus
    private let encoder: Opus.State

    init() throws {
        let voip: Int32 = 2048 // OPUS_APPLICATION_VOIP
        guard let opus = Opus.system, let encoder = opus.encoder(Int32(LinkCallAudio.sampleRate), 1, voip, nil)
        else { throw LinkError("This device cannot encode call audio.") }
        self.opus = opus
        self.encoder = encoder
    }

    deinit { opus.destroyEncoder(encoder) }

    func encode(_ samples: UnsafePointer<Int16>) throws -> Data {
        var packet = [UInt8](repeating: 0, count: 1275)
        let count = opus.encode(encoder, samples, Int32(LinkCallAudio.frameSamples), &packet, 1275)
        guard count > 0 else { throw LinkError("Call audio could not be encoded.") }
        return Data(packet.prefix(Int(count)))
    }
}

/// A remote Opus packet can contain up to 120 ms, even when we send 20 ms.
public final class LinkCallDecoder: @unchecked Sendable {
    private let opus: Opus
    private let decoder: Opus.State

    public init() throws {
        guard let opus = Opus.system, let decoder = opus.decoder(Int32(LinkCallAudio.sampleRate), 1, nil)
        else { throw LinkError("This device cannot decode call audio.") }
        self.opus = opus
        self.decoder = decoder
    }

    deinit { opus.destroyDecoder(decoder) }

    public func decode(_ packet: Data) throws -> [Int16] {
        guard !packet.isEmpty else { return [] }
        guard packet.count <= 1275 else { throw LinkError("Call audio packet too large.") }
        let limit = LinkCallAudio.sampleRate * 120 / 1000
        var samples = [Int16](repeating: 0, count: limit)
        let count = packet.withUnsafeBytes {
            opus.decode(decoder, $0.bindMemory(to: UInt8.self).baseAddress!, Int32(packet.count), &samples, Int32(limit), 0)
        }
        guard count > 0 else { throw LinkError("Call audio could not be decoded.") }
        return Array(samples.prefix(Int(count)))
    }
}
#endif
