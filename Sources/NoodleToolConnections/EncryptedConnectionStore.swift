// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The server supplies the key through systemd; OAuth and callers keep using the same storage protocols.
/// Records authenticate their namespace, connection and kind, so moving ciphertext cannot move a sign-in.
struct EncryptedConnectionStore<Value: Codable & Sendable>: Sendable {
    let directory: WorkspaceMailbox
    let key: SymmetricKey?
    let namespace: String
    let kind: String

    private func name(_ id: UUID) -> String { id.uuidString.lowercased() + "." + kind + ".enc" }
    private func context(_ id: UUID) -> Data {
        Data("noodle-tool-credentials:v1:\(namespace):\(id.uuidString.lowercased()):\(kind)".utf8)
    }

    func load(_ id: UUID) throws -> Value? {
        guard let key, directory.contains(name(id)) else { return nil }
        do {
            let data = try directory.read(name(id), limit: 1_048_576)
            let sealed = try AES.GCM.SealedBox(combined: data)
            let plaintext = try AES.GCM.open(sealed, using: key, authenticating: context(id))
            return try JSONDecoder().decode(Value.self, from: plaintext)
        } catch { throw ToolConnectionServiceError.encryptedCredentialStorage }
    }

    func save(_ value: Value, id: UUID) throws {
        guard let key else { throw ToolConnectionServiceError.encryptedCredentialStorage }
        do {
            let data = try JSONEncoder().encode(value)
            let sealed = try AES.GCM.seal(data, using: key, authenticating: context(id))
            guard let combined = sealed.combined else { throw ToolConnectionServiceError.encryptedCredentialStorage }
            // The shared descriptor-based writer publishes atomically with mode 0600 and never follows links.
            try directory.writeData(combined, named: name(id))
        } catch { throw ToolConnectionServiceError.encryptedCredentialStorage }
    }

    // Removing a sign-in needs no decryption key. A sign-out must survive the key becoming available again.
    func remove(_ id: UUID) throws {
        directory.remove(name(id))
        guard !directory.contains(name(id)) else { throw ToolConnectionServiceError.encryptedCredentialStorage }
    }
}
extension EncryptedConnectionStore: MCPCredentialStorage where Value == MCPCredentials {}
extension EncryptedConnectionStore: ConnectionTokenStorage where Value == ConnectionToken {}
extension EncryptedConnectionStore: ConnectionClientSecretStorage where Value == ConnectionClientSecret {}
extension EncryptedConnectionStore: ConnectionAWSSessionStorage where Value == ConnectionAWSSession {}

struct ConnectionFileStorage: Sendable {
    /// A raw 256-bit key, loaded by systemd into its private credential directory, never a bot's environment.
    static let keyName = "noodle-tool-key"
    let directory: WorkspaceMailbox
    let key: SymmetricKey

    init(directory: URL, environment: [String: String]) throws {
        guard let path = environment["CREDENTIALS_DIRECTORY"], !path.isEmpty else {
            throw ToolConnectionServiceError.credentialKeyMissing
        }
        let keyDirectory: WorkspaceMailbox
        do { keyDirectory = try WorkspaceMailbox(workspace: URL(fileURLWithPath: path), path: "") }
        catch { throw ToolConnectionServiceError.credentialKeyInvalid }
        guard keyDirectory.contains(Self.keyName) else { throw ToolConnectionServiceError.credentialKeyMissing }
        let bytes: Data
        do { bytes = try keyDirectory.read(Self.keyName, limit: 32) } catch { throw ToolConnectionServiceError.credentialKeyInvalid }
        try self.init(directory: directory, key: bytes)
    }

    /// A raw 256-bit key the host keeps itself, such as the Windows app under DPAPI.
    init(directory: URL, key bytes: Data) throws {
        guard bytes.count == 32 else { throw ToolConnectionServiceError.credentialKeyInvalid }
        key = SymmetricKey(data: bytes)
        do {
            self.directory = try WorkspaceMailbox(workspace: directory.deletingLastPathComponent(),
                                                  path: directory.lastPathComponent, create: true)
        } catch { throw ToolConnectionServiceError.encryptedCredentialStorage }
    }

    static func existingDirectory(_ directory: URL) -> WorkspaceMailbox? {
        try? WorkspaceMailbox(workspace: directory.deletingLastPathComponent(), path: directory.lastPathComponent)
    }

    func store<Value>(namespace: String, kind: String) -> EncryptedConnectionStore<Value> {
        EncryptedConnectionStore(directory: directory, key: key, namespace: namespace, kind: kind)
    }
}
