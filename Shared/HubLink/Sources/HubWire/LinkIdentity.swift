// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// A Hub's or device's long-lived key. The public key is who it is; TLS proves
/// the other side holds the private half. The certificate only carries the key.
public struct LinkIdentity: Sendable {
    public let privateKey: P256.Signing.PrivateKey
    /// Independent entropy: deriving this from P-256 would lose PQ security if P-256 is broken.
    public let postQuantumPrivateKey: MLDSA65.PrivateKey?
    public let peerTrust: LinkPeerTrust
    public var publicKey: LinkPublicKey { LinkPublicKey(privateKey.publicKey) }

    public init(privateKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey(),
                postQuantumPrivateKey: MLDSA65.PrivateKey? = try! MLDSA65.PrivateKey(),
                peerTrust: LinkPeerTrust = LinkPeerTrust()) {
        self.privateKey = privateKey
        self.postQuantumPrivateKey = postQuantumPrivateKey
        self.peerTrust = peerTrust
    }

    /// Reads the key saved at `url`, or makes and saves one readable only by this user.
    public static func loadOrCreate(at url: URL) throws -> LinkIdentity {
        let classical = try storedKey(at: url) { P256.Signing.PrivateKey().rawRepresentation }
        let seed = try storedKey(at: url.appendingPathExtension("mldsa65")) { try MLDSA65.PrivateKey().seedRepresentation }
        return LinkIdentity(privateKey: try P256.Signing.PrivateKey(rawRepresentation: classical),
                            postQuantumPrivateKey: try MLDSA65.PrivateKey(seedRepresentation: seed, publicKey: nil),
                            peerTrust: LinkPeerTrust(directory: url.appendingPathExtension("trusted-peers")))
    }

    /// Signs the invitation's key, proving to the Hub that this side holds the key it asks to pair.
    public func joinProof(for invitationKey: LinkPublicKey) throws -> Data {
        try privateKey.signature(for: LinkPublicKey.joinProofMessage(invitationKey)).rawRepresentation
    }
}

/// Who a peer is: its P-256 public key, compared byte for byte.
public struct LinkPublicKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public let x963: Data

    public init(_ key: P256.Signing.PublicKey) { x963 = key.x963Representation }

    public init(x963: Data) throws {
        _ = try P256.Signing.PublicKey(x963Representation: x963)
        self.x963 = x963
    }

    /// Whether `proof` shows the holder of this key asked to pair through the invitation with `invitationKey`.
    public func isJoinProof(_ proof: Data, for invitationKey: LinkPublicKey) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: x963),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: proof) else { return false }
        return key.isValidSignature(signature, for: Self.joinProofMessage(invitationKey))
    }

    fileprivate static func joinProofMessage(_ invitationKey: LinkPublicKey) -> Data {
        Data("noodle-hub-join".utf8) + invitationKey.x963
    }

    /// Short and stable, for showing a person which key they are trusting.
    public var fingerprint: String {
        SHA256.hash(data: x963).prefix(8).map { String(format: "%02X", $0) }
            .chunked(2).map { $0.joined() }.joined(separator: " ")
    }

    public var description: String { fingerprint }

    public init(from decoder: Decoder) throws {
        try self.init(x963: try decoder.singleValueContainer().decode(Data.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(x963)
    }
}

public struct LinkError: LocalizedError, Equatable, Sendable {
    public let message: String
    /// No address of the Hub answered, as opposed to the Hub answering with a refusal.
    public let isUnreachable: Bool
    public init(_ message: String, isUnreachable: Bool = false) {
        self.message = message
        self.isUnreachable = isUnreachable
    }
    public var errorDescription: String? { message }
}

private extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

/// PQ pins are independent of the stable pairing ID. Only a completed TLS handshake commits a pin.
/// One file per peer avoids losing pins when separate processes connect to different Hubs.
public final class LinkPeerTrust: @unchecked Sendable {
    private let directory: URL?
    private let lock = NSLock()
    private var pins: [LinkPublicKey: Data] = [:]
    private var temporaryPeers: Set<LinkPublicKey> = []

    public init(directory: URL? = nil) { self.directory = directory }

    public func setTemporaryPeers(_ keys: Set<LinkPublicKey>) {
        lock.withLock { temporaryPeers = keys }
    }

    public func allows(_ key: LinkPublicKey, postQuantumKey: Data?) -> Bool {
        lock.withLock {
            do {
                guard let pinned = try read(key) else { return true }
                return pinned == postQuantumKey
            } catch { return false }
        }
    }

    public func commit(_ key: LinkPublicKey, postQuantumKey: Data?) throws {
        try lock.withLock {
            guard let postQuantumKey else {
                guard try read(key) == nil else { throw LinkError("This peer requires post-quantum authentication.") }
                return
            }
            if let pinned = try read(key) {
                guard pinned == postQuantumKey else { throw LinkError("The peer's authentication key has changed.") }
                return
            }
            // Invitation identities are one-use bearer credentials, not permanent paired devices.
            guard !temporaryPeers.contains(key) else { return }
            guard let directory else { pins[key] = postQuantumKey; return }
            guard try storedKey(at: path(key, in: directory), create: { postQuantumKey }) == postQuantumKey else {
                throw LinkError("The peer's authentication key has changed.")
            }
        }
    }

    private func path(_ key: LinkPublicKey, in directory: URL) -> URL {
        directory.appendingPathComponent(SHA256.hash(data: key.x963).map { String(format: "%02x", $0) }.joined())
    }

    private func read(_ key: LinkPublicKey) throws -> Data? {
        guard let directory else { return pins[key] }
        do {
            let bytes = try Data(contentsOf: path(key, in: directory))
            _ = try MLDSA65.PublicKey(rawRepresentation: bytes)
            return bytes
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
}

/// Publish a complete file exactly once, including across processes. Concurrent creators adopt
/// the same winner. Linking the private temporary file cannot replace an existing key or pin.
private func storedKey(at url: URL, create: () throws -> Data) throws -> Data {
    do { return try Data(contentsOf: url) }
    catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
    let files = FileManager.default
    let folder = url.deletingLastPathComponent()
    try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let temporary = folder.appendingPathComponent(".\(UUID().uuidString)")
    #if os(Windows)
    // createFile performs another atomic replacement, which can fail during concurrent process starts.
    // This private staging file only needs an exclusive write. The move below publishes it once.
    try create().write(to: temporary, options: .withoutOverwriting)
    #else
    guard files.createFile(atPath: temporary.path, contents: try create(), attributes: [.posixPermissions: 0o600]) else {
        throw LinkError("Could not save the authentication key.")
    }
    #endif
    defer { try? files.removeItem(at: temporary) }
    do {
        #if os(Windows)
        // Foundation links by a symbolic link on Windows, which breaks once the temporary file goes; a move never
        // replaces an existing file there either.
        try files.moveItem(at: temporary, to: url)
        #else
        try files.linkItem(at: temporary, to: url)
        #endif
    } catch {
        // Foundation maps a competing creator's file-exists error differently across hosts.
        guard files.fileExists(atPath: url.path) else { throw error }
    }
    return try Data(contentsOf: url)
}
