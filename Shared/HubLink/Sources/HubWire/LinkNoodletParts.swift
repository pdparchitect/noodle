// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public struct LinkNoodletIndexRequest: Codable, Sendable, Equatable {
    public let grant: UUID
    public let offset: Int
    public init(grant: UUID, offset: Int) { self.grant = grant; self.offset = offset }
}

/// A lowercase SHA-256 digest of a whole small file or a content-defined part.
/// The byte offset is always within that part, independent of the file’s path or its grant.
public struct LinkNoodletPart: Codable, Sendable, Equatable {
    public let id: String
    public let offset: Int
    public init(id: String, offset: Int = 0) { self.id = id; self.offset = offset }
}

public struct LinkNoodletPartsRequest: Codable, Sendable, Equatable {
    public static let maximumParts = 128
    public let grant: UUID
    public let parts: [LinkNoodletPart]
    public init(grant: UUID, parts: [LinkNoodletPart]) { self.grant = grant; self.parts = parts }
}

/// Up to LinkProtocol.chunkSize bytes across the reply, in request order. The last slice may be partial.
public struct LinkNoodletSlice: Codable, Sendable, Equatable {
    public let id: String
    public let offset: Int
    public let data: Data
    public init(id: String, offset: Int, data: Data) { self.id = id; self.offset = offset; self.data = data }
}
