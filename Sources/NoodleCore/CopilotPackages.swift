// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation

/// Copilot's unpacked packages, about 300 MB for each version, which its unpacking leaves behind.
///
/// Every bot on Copilot holds one shared lock for as long as it runs, as it holds `AgentRuntimeLock`: taken before the
/// harness starts and kept open through `execv`. Old versions go only when a start finds that no bot holds it, as the
/// first one after Noodle opens does, since a running Copilot loads parts of its package when it needs them.
public enum CopilotPackages {
    static let lockName = "in-use.lock"

    /// The folder `package` unpacks or finds, and the open lock, which callers must not close before `execv`. A start
    /// that no bot runs beside also removes old versions; others starting with it wait until it has unpacked.
    public static func prepare(cacheHome: URL, package: () throws -> URL) throws -> (folder: URL, lock: Int32) {
        let descriptor = try open(cacheHome)
        do {
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                try share(descriptor)
                return (try package(), descriptor)
            }
            var folder = try package()
            prune(cacheHome: cacheHome, keeping: folder)
            // Sharing lets go of the lock for a moment, in which another start may remove what it does not use.
            try share(descriptor)
            if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.js").path) { folder = try package() }
            return (folder, descriptor)
        } catch {
            close(descriptor)
            throw error
        }
    }

    /// The open lock for a bot whose Copilot finds its package itself.
    public static func hold(cacheHome: URL) throws -> Int32 {
        let descriptor = try open(cacheHome)
        do { try share(descriptor) } catch {
            close(descriptor)
            throw error
        }
        return descriptor
    }

    /// Keeps `current` and the newest two versions, as `ManagedHarnessStore` does, and whatever is not a version, such
    /// as a package another Copilot is unpacking.
    static func prune(cacheHome: URL, keeping current: URL) {
        let packages = cacheHome.appendingPathComponent("pkg", isDirectory: true)
        for platform in (try? FileManager.default.contentsOfDirectory(atPath: packages.path)) ?? [] {
            let folder = packages.appendingPathComponent(platform, isDirectory: true)
            guard (try? AgentStorageLayout.requireDirectory(folder)) != nil,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
            let versions = names.compactMap(HarnessVersion.init).sorted()
            for old in versions.dropLast(2) {
                let package = folder.appendingPathComponent(old.text, isDirectory: true)
                guard package.path != current.path, (try? AgentStorageLayout.requireDirectory(package)) != nil else { continue }
                try? FileManager.default.removeItem(at: package)
            }
        }
    }

    /// Read-only and inherited by the harness, which keeps it open.
    private static func open(_ cacheHome: URL) throws -> Int32 {
        try FileManager.default.createDirectory(at: cacheHome, withIntermediateDirectories: true)
        let descriptor = lockFile(cacheHome.appendingPathComponent(lockName).path)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return descriptor
    }

    private static func share(_ descriptor: Int32) throws {
        while flock(descriptor, LOCK_SH) != 0 {
            guard errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}

/// Outside `CopilotPackages`, whose own `open` would hide the system's.
private func lockFile(_ path: String) -> Int32 { open(path, O_RDONLY | O_CREAT | O_NOFOLLOW, 0o600) }
