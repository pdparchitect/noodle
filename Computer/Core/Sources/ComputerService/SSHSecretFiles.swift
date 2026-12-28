// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif
import ComputerCore
import Foundation

extension SSHSecretStore {
    private struct Stored: Codable { var kind: String; var data: Data }

    /// Each computer's key or password as a file in `folder` that only this account can read, where there is no
    /// Keychain: ncomputerd keeps its SSH computers' sign-ins this way.
    public static func files(in folder: URL) -> SSHSecretStore {
        func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString.lowercased()).json") }
        return SSHSecretStore(save: { secret, id in
            if mkdir(folder.path, 0o700) != 0, errno != EEXIST { throw ComputerError("Cannot keep the sign-in (\(errno)).") }
            let stored: Stored
            switch secret {
            case .key(let key): stored = Stored(kind: key.kind.rawValue, data: key.raw)
            case .password(let password): stored = Stored(kind: "password", data: Data(password.utf8))
            }
            let data = try JSONEncoder().encode(stored)
            // Written beside it with no access for anyone else, then put in its place.
            let temporary = folder.appendingPathComponent(".\(UUID().uuidString).json")
            let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw ComputerError("Cannot keep the sign-in (\(errno)).") }
            let written = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
            let synced = fsync(fd) == 0
            close(fd)
            guard written == data.count, synced, rename(temporary.path, file(id).path) == 0 else {
                unlink(temporary.path)
                throw ComputerError("Cannot keep the sign-in.")
            }
        }, load: { id in
            guard let data = FileManager.default.contents(atPath: file(id).path) else { return nil }
            let stored = try JSONDecoder().decode(Stored.self, from: data)
            if stored.kind == "password" { return .password(String(decoding: stored.data, as: UTF8.self)) }
            guard let kind = SSHKey.Kind(rawValue: stored.kind) else { throw ComputerError("The sign-in kept for this computer is of an unknown kind.") }
            return .key(SSHKey(kind: kind, raw: stored.data))
        }, delete: { id in
            unlink(file(id).path)
        })
    }
}
