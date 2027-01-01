// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import PushWire

/// Delivered only to the paired device on its authenticated connection. Never sent to Push.
public struct LinkAddressReader: Codable, Equatable, Sendable {
    public let slot: Data
    let secret: Data

    public func open(_ record: PushAddress, from hub: LinkPublicKey, now: Date, after revision: Int64) throws -> [LinkEndpoint] {
        let invalid = LinkError("The Hub address update is invalid or expired.")
        guard secret.count == 32, record.slot == slot, record.issued > revision,
              record.isValid(at: Int64(now.timeIntervalSince1970 * 1000)) else { throw invalid }
        let context = PushAddress.context(slot: slot, issued: record.issued)
        let contents = try AES.GCM.open(AES.GCM.SealedBox(combined: record.blob),
                                        using: SymmetricKey(data: secret), authenticating: context)
        guard contents.count > 64 else { throw invalid }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: contents.prefix(64))
        let bytes = Data(contents.dropFirst(64))
        let signer = try P256.Signing.PublicKey(x963Representation: hub.x963)
        guard signer.isValidSignature(signature, for: Self.signed(context, bytes)) else { throw invalid }
        let endpoints = try JSONDecoder().decode([LinkEndpoint].self, from: bytes)
        guard !endpoints.isEmpty, endpoints == Self.candidates(endpoints) else { throw invalid }
        return endpoints
    }

    public static func candidates(_ endpoints: [LinkEndpoint]) -> [LinkEndpoint] {
        Array(endpoints.filter {
            $0.network == .internet && $0.port > 0 && $0.host.utf8.count <= 253
                && LinkNetwork.isHost($0.host) && $0.host.lowercased() != "localhost"
                && !LinkInterfaceAddress(interface: "", address: $0.host).isLoopback
        }.prefix(8))
    }

    fileprivate static func signed(_ context: Data, _ bytes: Data) -> Data {
        PushSigning.message("noodle-address-hub-v1", [context, bytes])
    }
}

/// Stored with the pairing on the Hub. The slot key authenticates updates to Push
/// without exposing a stable Hub identifier. The Hub key authenticates the contents.
public struct LinkAddressPublisher: Codable, Hashable, Sendable {
    private let signingKey: Data
    private let secret: Data

    public init() {
        signingKey = P256.Signing.PrivateKey().rawRepresentation
        secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public var reader: LinkAddressReader {
        get throws {
            let key = try P256.Signing.PrivateKey(rawRepresentation: signingKey)
            return LinkAddressReader(slot: key.publicKey.x963Representation, secret: secret)
        }
    }

    public func publish(_ endpoints: [LinkEndpoint], issued: Int64, hub: LinkIdentity) throws -> PushAddress {
        let key = try P256.Signing.PrivateKey(rawRepresentation: signingKey)
        let candidates = LinkAddressReader.candidates(endpoints)
        if candidates.isEmpty { return try PushAddress(issued: issued, blob: Data(), by: key) }
        let context = PushAddress.context(slot: key.publicKey.x963Representation, issued: issued)
        let bytes = try JSONEncoder().encode(candidates)
        let signature = try hub.privateKey.signature(for: LinkAddressReader.signed(context, bytes))
        guard secret.count == 32,
              let blob = try AES.GCM.seal(signature.rawRepresentation + bytes, using: SymmetricKey(data: secret),
                                          authenticating: context).combined, blob.count <= PushAddress.maximumBlob else {
            throw LinkError("Cannot seal the Hub address update.")
        }
        return try PushAddress(issued: issued, blob: blob, by: key)
    }
}
