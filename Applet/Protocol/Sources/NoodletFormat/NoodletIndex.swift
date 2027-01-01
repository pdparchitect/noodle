// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Shared by the Hub and devices indexing a previously extracted package. Hashes are lowercase SHA-256.
public struct NoodletIndex: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable {
        public let byteCount: Int
        public let sha256: String
        public init(byteCount: Int, sha256: String) { self.byteCount = byteCount; self.sha256 = sha256 }
    }

    public struct File: Codable, Equatable, Sendable {
        public let path: String
        public let byteCount: Int
        public let sha256: String
        /// Empty for files through one MiB. Such a file is itself a part unless empty.
        public let parts: [Part]
        public init(path: String, byteCount: Int, sha256: String, parts: [Part] = []) {
            self.path = path; self.byteCount = byteCount; self.sha256 = sha256; self.parts = parts
        }
        public var units: [Part] {
            parts.isEmpty && byteCount > 0 ? [Part(byteCount: byteCount, sha256: sha256)] : parts
        }
    }

    public static let maximumPart = 1 << 20
    public static let recipeVersion = 1
    public let recipe: Int
    public let revision: String
    public let files: [File]

    public init(files: [File]) {
        self.recipe = Self.recipeVersion
        self.files = files
        var hash = SHA256()
        for file in files {
            hash.update(data: Data(file.path.utf8) + Data([0]) + Data(file.sha256.utf8))
        }
        revision = Self.hex(hash.finalize())
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func verified(_ data: Data, digest: String, revision: String, byteCount: Int) throws -> Self {
        let index = try verifiedCache(data, digest: digest)
        guard index.revision == revision, index.files.reduce(0, { $0 + $1.byteCount }) == byteCount else {
            throw AppletError("The noodlet file list is invalid or has changed.")
        }
        return index
    }

    /// Validate a local cache before reusing its parts across revisions. The caller checks each file hash.
    public static func verifiedCache(_ data: Data, digest: String) throws -> Self {
        let invalid = AppletError("The noodlet file list is invalid or has changed.")
        guard sha256(data) == digest else { throw invalid }
        let index = try JSONDecoder().decode(Self.self, from: data)
        guard index.recipe == recipeVersion else { throw invalid }
        var previous = "", remaining = Int.max
        func valid(_ id: String) -> Bool { id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
        for file in index.files {
            try NoodletPath.validate(file.path)
            guard previous < file.path, file.byteCount >= 0, file.byteCount <= remaining, valid(file.sha256),
                  file.parts.isEmpty == (file.byteCount <= maximumPart) else { throw invalid }
            previous = file.path
            remaining -= file.byteCount
            var left = file.byteCount
            for part in file.units {
                guard (1...maximumPart).contains(part.byteCount), part.byteCount <= left, valid(part.sha256) else { throw invalid }
                left -= part.byteCount
            }
            guard left == 0 else { throw invalid }
        }
        guard Self(files: index.files).revision == index.revision else { throw invalid }
        return index
    }

    public static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }
    private static func hex(_ digest: SHA256.Digest) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: digest.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }

    #if !os(Windows)
    /// Gear v1. Reset at each file and part. The table, minimum skip and masks define the recipe.
    private static let gear: [UInt64] = {
        var x: UInt64 = 895
        return (0..<256).map { _ in
            x ^= x << 13
            x ^= x >> 7
            x ^= x << 17
            return x
        }
    }()

    public static func file(_ path: String, in root: URL) throws -> File {
        let handle = try NoodletPath.open(path, in: root)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        var whole = SHA256(), part = SHA256(), parts: [Part] = []
        var read = 0, length = 0, rolling: UInt64 = 0
        let table = gear
        while let data = try handle.read(upToCount: maximumPart), !data.isEmpty {
            try Task.checkCancellation()
            read += data.count
            whole.update(data: data)
            guard size > maximumPart else { continue }
            var start = 0
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for i in bytes.indices {
                    length += 1
                    if length <= 65536 { continue }
                    rolling = (rolling << 1) &+ table[Int(bytes[i])]
                    let mask: UInt64 = length <= 262144 ? 524287 : 131071
                    if length == maximumPart || rolling & mask == 0 {
                        part.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[start...i]))
                        parts.append(Part(byteCount: length, sha256: hex(part.finalize())))
                        part = SHA256(); length = 0; rolling = 0; start = i + 1
                    }
                }
                if start < bytes.count { part.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[start...])) }
            }
        }
        guard read == size else { throw AppletError("The noodlet changed while its files were being read.") }
        if length > 0 { parts.append(Part(byteCount: length, sha256: hex(part.finalize()))) }
        return File(path: path, byteCount: read, sha256: hex(whole.finalize()), parts: parts)
    }
    #endif
}
