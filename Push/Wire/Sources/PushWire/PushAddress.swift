// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Crypto
import Foundation

/// Each pairing has its own unrelated signing key. Push sees its public half as a lookup
/// slot. The address, Hub signature and device's decryption key never travel in the clear.
public struct PushAddressLookup: Codable, Sendable {
    public let slot: Data
    public init(slot: Data) { self.slot = slot }
}

public struct PushAddress: Codable, Sendable, Equatable {
    public let slot: Data
    public let issued: Int64
    public let blob: Data
    public let signature: Data

    public static let lifetime: Int64 = 600_000
    public static let maximumBlob = 4096

    public init(issued: Int64, blob: Data, by key: P256.Signing.PrivateKey) throws {
        let slot = key.publicKey.x963Representation
        self.slot = slot
        self.issued = issued
        self.blob = blob
        signature = try key.signature(for: Self.message(slot, issued, blob)).rawRepresentation
    }

    public func isValid(at now: Int64) -> Bool {
        slot.count == 65 && signature.count == 64 && blob.count <= Self.maximumBlob
            && issued > now - Self.lifetime && issued <= now + 60_000
            && PushSigning.isValid(signature, by: slot, for: Self.message(slot, issued, blob))
    }

    public static func context(slot: Data, issued: Int64) -> Data {
        PushSigning.message("noodle-address-context-v1", [slot, PushSigning.bytes(issued)])
    }

    private static func message(_ slot: Data, _ issued: Int64, _ blob: Data) -> Data {
        PushSigning.message("noodle-address-publish-v1", [slot, PushSigning.bytes(issued), blob])
    }
}
