// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// One current record per package. Every opening checks the live list and metadata, even on a memory hit.
actor NoodletChecksums {
    struct Stamp: Codable, Equatable, Sendable {
        let device, number: UInt64
        let size, modified, modifiedNS, changed, changedNS: Int
        init(_ info: stat) {
            device = UInt64(truncatingIfNeeded: info.st_dev)
            number = UInt64(info.st_ino)
            size = Int(info.st_size)
            #if canImport(Darwin)
            let m = info.st_mtimespec, c = info.st_ctimespec
            #else
            let m = info.st_mtim, c = info.st_ctim
            #endif
            modified = m.tv_sec; modifiedNS = m.tv_nsec
            changed = c.tv_sec; changedNS = c.tv_nsec
        }
        func settled(at start: Date) -> Bool {
            let cutoff = start.timeIntervalSince1970 - 2
            return Double(modified) + Double(modifiedNS) / 1e9 < cutoff &&
                   Double(changed) + Double(changedNS) / 1e9 < cutoff
        }
    }
    struct File: Codable, Sendable {
        let path: String
        let stamp: Stamp
        let digest: String
        /// A recent edit can share its timestamp with a subsequent write. Age alone never promotes this read.
        let reusable: Bool
    }
    struct Snapshot: Codable, Sendable {
        let key: String
        let files: [File]
        let revision: String
        var byteCount: Int { files.reduce(0) { $0 + $1.stamp.size } }
    }

    /// Fail closed on remote, coarse and unknown volumes. A nested mount must qualify on its own.
    static func reliableDevice(_ root: URL) -> UInt64? {
        var info = stat()
        guard lstat(root.path, &info) == 0 else { return nil }
        let device = UInt64(truncatingIfNeeded: info.st_dev)
        #if canImport(Darwin)
        var fs = statfs()
        guard statfs(root.path, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0,
              withUnsafeBytes(of: &fs.f_fstypename, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) == "apfs"
        else { return nil }
        #else
        // mountinfo identifies the filesystem by Linux device major:minor, even inside a mount namespace.
        guard let mounts = try? String(contentsOfFile: "/proc/self/mountinfo", encoding: .utf8) else { return nil }
        let major = ((device >> 8) & 0xfff) | ((device >> 32) & 0xfffff000)
        let minor = (device & 0xff) | ((device >> 12) & 0xffffff00)
        let id = "\(major):\(minor)"
        guard mounts.split(separator: "\n").contains(where: { line in
            let fields = line.split(separator: " ")
            guard fields.count > 8, fields[2] == id, let dash = fields.firstIndex(of: "-"), dash + 1 < fields.count else { return false }
            return ["ext4", "xfs", "btrfs", "tmpfs"].contains(String(fields[dash + 1]))
        }) else { return nil }
        #endif
        return device
    }

    private let indexes: NoodletIndexes?
    private let directory: URL
    private let reliable: @Sendable (URL) -> UInt64?
    private let now: @Sendable () -> Date
    private let reading: @Sendable (String) -> Void
    private var latest: Snapshot?
    private var active: [String: Task<Snapshot, Error>] = [:]
    private var pending: [String: Task<Void, Never>] = [:]

    init(root: URL, indexes: NoodletIndexes? = nil, now: @escaping @Sendable () -> Date = { Date() },
         reliable: @escaping @Sendable (URL) -> UInt64? = { NoodletChecksums.reliableDevice($0) },
         reading: @escaping @Sendable (String) -> Void = { _ in }) {
        directory = root.appendingPathComponent("Checksums")
        self.indexes = indexes
        self.now = now
        self.reliable = reliable
        self.reading = reading
    }

    func snapshot(_ package: NoodletPackage, allowRefresh: Bool = true,
                  beforeCaching: (@Sendable () async -> Void)? = nil) async throws -> Snapshot {
        if let task = active[package.key] { return try await task.value }
        let record = directory.appendingPathComponent(package.key)
        let cached = latest?.key == package.key ? latest : nil
        let task = Task.detached { [now, reading, reliable, indexes] in
            let old = cached ?? Self.load(record, key: package.key)
            // Save-by-rename can remove a file between enumeration, open and the final stamp check.
            // Keep the retry inside the shared task so concurrent callers still do a single scan.
            let pauses: [Duration] = [.milliseconds(40), .milliseconds(100), .milliseconds(200)]
            for attempt in 0...pauses.count {
                do {
                    let result = try Self.scan(package, previous: old, record: record, device: reliable(package.url), now: now, reading: reading)
                    // Every caller awaiting this task must see a ready or pending index, even if it resumes first.
                    await indexes?.prepare(package, result)
                    return result
                } catch {
                    guard attempt < pauses.count else { throw error }
                    try await Task.sleep(for: pauses[attempt])
                }
            }
            throw Self.changed
        }
        active[package.key] = task
        defer { active[package.key] = nil }
        let result = try await task.value
        if let beforeCaching { await beforeCaching() }
        latest = result
        let end = now()
        if allowRefresh, result.files.contains(where: { !$0.reusable && !$0.stamp.settled(at: end) }) {
            prepare(package)
        }
        return result
    }

    /// Build and validation requests often arrive in a burst just after a bot writes the last file.
    func prepare(_ package: NoodletPackage) {
        pending[package.key]?.cancel()
        pending[package.key] = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(2.1)) } catch { return }
            await self?.refresh(package)
        }
    }

    private func refresh(_ package: NoodletPackage) async {
        pending[package.key] = nil
        _ = try? await snapshot(package, allowRefresh: false)
    }

    private static func load(_ url: URL, key: String) -> Snapshot? {
        guard let bytes = try? Data(contentsOf: url), bytes.count >= 64 else { return nil }
        let payload = bytes.dropFirst(64)
        guard bytes.prefix(64).elementsEqual(NoodletPackage.digest(payload).utf8),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: payload),
              snapshot.key == key else { return nil }
        return snapshot
    }

    private static func stamp(_ url: URL) throws -> Stamp {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw changed }
        return Stamp(info)
    }
    private static var changed: AppletError { AppletError("The noodlet changed while it was being read. Try again.") }

    private static func scan(_ package: NoodletPackage, previous: Snapshot?, record: URL,
                             device: UInt64?, now: () -> Date, reading: (String) -> Void) throws -> Snapshot {
        let names = try package.names()
        var kept = [String: File]()
        for file in previous?.files ?? [] where file.reusable { kept[file.path] = file }
        var files: [File] = [], hash = SHA256()
        var dirty = previous?.files.count != names.count
        for name in names {
            let path = package.url.appendingPathComponent(name)
            let before = try stamp(path)
            let file: File
            let trusted = device == before.device && before.number != 0 && before.changed > 0 && before.modified > 0 &&
                          before.changedNS != 0
            if trusted, let old = kept[name], old.stamp == before, old.path.utf8.elementsEqual(name.utf8) {
                file = old
            } else {
                dirty = true
                let handle = try NoodletPath.open(name, in: package.url)
                defer { try? handle.close() }
                var info = stat()
                guard fstat(handle.fileDescriptor, &info) == 0, Stamp(info) == before else { throw changed }
                let start = now()
                reading(name)
                var hasher = SHA256(), size = 0
                while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
                    hasher.update(data: data)
                    size += data.count
                }
                guard size == before.size, fstat(handle.fileDescriptor, &info) == 0,
                      Stamp(info) == before, try stamp(path) == before else { throw changed }
                file = File(path: name, stamp: before, digest: NoodletPackage.hex(hasher.finalize()),
                            reusable: trusted && before.settled(at: start))
            }
            files.append(file)
            hash.update(data: Data(name.utf8) + Data([0]) + Data(file.digest.utf8))
        }
        if !dirty, let previous { return previous }
        // A different file could have changed during a slow read. Publish only a consistent generation.
        guard try package.names() == names else { throw changed }
        for file in files {
            guard try stamp(package.url.appendingPathComponent(file.path)) == file.stamp else { throw changed }
        }
        let result = Snapshot(key: package.key, files: files, revision: NoodletPackage.hex(hash.finalize()))
        // An absent, damaged or unwritable cache must never prevent opening the package.
        if let payload = try? JSONEncoder().encode(result) {
            try? FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? (Data(NoodletPackage.digest(payload).utf8) + payload).write(to: record, options: .atomic)
        }
        return result
    }
}
