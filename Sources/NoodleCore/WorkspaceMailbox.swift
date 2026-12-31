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
import ComputerBridge

/// A broker holds the directory descriptor across I/O. A bot cannot redirect a
/// privileged read, write, rename, or chmod by replacing a mailbox with a link.
public final class WorkspaceMailbox: @unchecked Sendable {
    private let descriptor: Int32
    public let url: URL

    public init(workspace: URL, path: String, create: Bool = false) throws {
        let parts = path.split(separator: "/").map(String.init)
        guard !path.hasPrefix("/"),
              parts.allSatisfy({ Self.validName($0) }) else { throw Self.invalid() }
        var current = open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw Self.invalid() }
        for part in parts {
            if create, mkdirat(current, part, 0o700) != 0, errno != EEXIST {
                close(current); throw Self.invalid()
            }
            let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(current)
            guard next >= 0 else { throw Self.invalid() }
            current = next
        }
        descriptor = current
        url = workspace.appendingPathComponent(path)
    }

    deinit { close(descriptor) }

    #if canImport(Darwin)
    func observeChanges(on queue: DispatchQueue, handler: @escaping @Sendable () -> Void) throws -> DispatchSourceFileSystemObject {
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { throw Self.invalid() }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: copy,
            eventMask: [.write, .delete, .rename, .revoke, .attrib, .extend], queue: queue)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(copy) }
        source.resume()
        return source
    }
    #endif

    private static func validName(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") &&
            !value.utf8.contains(0) && value.utf8.count <= 255
    }
    private static func invalid() -> HarnessSetupError {
        HarnessSetupError("The bot mailbox is unavailable or redirected. Restart the bot after restoring its workspace.")
    }

    public func names(limit: Int = 512) throws -> [String] {
        guard let values = Self.names(in: descriptor, limit: limit) else { throw Self.invalid() }
        return values
    }

    private static func names(in folder: Int32, limit: Int) -> [String]? {
        let copy = dup(folder)
        guard copy >= 0, let directory = fdopendir(copy) else {
            if copy >= 0 { close(copy) }; return nil
        }
        defer { closedir(directory) }
        rewinddir(directory)
        var values: [String] = []
        while values.count < limit, let entry = readdir(directory) {
            let name = entryName(entry)
            if validName(name) { values.append(name) }
        }
        return values
    }

    /// A folder here, not a link to one.
    public func isDirectory(_ name: String) -> Bool {
        var info = stat()
        return Self.validName(name) && fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// When an entry, or for a folder anything in it, last changed; links are not followed. Nil when it is missing.
    public func latestModification(_ name: String) -> Date? {
        guard Self.validName(name) else { return nil }
        return Self.latestModification(name, in: descriptor, depth: 0)
    }

    private static func latestModification(_ name: String, in folder: Int32, depth: Int) -> Date? {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        #if canImport(Darwin)
        var latest = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        #else
        var latest = Date(timeIntervalSince1970: TimeInterval(info.st_mtim.tv_sec))
        #endif
        guard info.st_mode & S_IFMT == S_IFDIR else { return latest }
        // Too deep to be a harness's own folder, or unreadable: counted as changed just now, so it is never removed.
        guard depth < 32 else { return .distantFuture }
        let child = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { return .distantFuture }
        defer { close(child) }
        for entry in names(in: child, limit: .max) ?? [] {
            if let date = latestModification(entry, in: child, depth: depth + 1), date > latest { latest = date }
        }
        return latest
    }

    /// Removes every entry here that nothing has touched since `cutoff`, at any depth: a folder still in use is
    /// entered and keeps its recent contents. Links are removed themselves, never followed. Answers how many went.
    @discardableResult
    public func removeEntries(untouchedSince cutoff: Date) -> Int {
        Self.removeEntries(in: descriptor, untouchedSince: cutoff, depth: 0)
    }

    private static func removeEntries(in folder: Int32, untouchedSince cutoff: Date, depth: Int) -> Int {
        guard depth < 32 else { return 0 }
        var removed = 0
        for name in names(in: folder, limit: .max) ?? [] {
            guard let date = latestModification(name, in: folder, depth: 0) else { continue }
            if date < cutoff {
                removeTree(name, in: folder, depth: 0)
                removed += 1
                continue
            }
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            let child = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { continue }
            removed += removeEntries(in: child, untouchedSince: cutoff, depth: depth + 1)
            close(child)
        }
        return removed
    }

    /// Removes an entry and, for a folder, everything in it. Each folder is opened without following links,
    /// so a link anywhere inside is removed itself and what it points at stays untouched.
    public func removeTree(_ name: String) {
        guard Self.validName(name) else { return }
        Self.removeTree(name, in: descriptor, depth: 0)
    }

    private static func removeTree(_ name: String, in folder: Int32, depth: Int) {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return }
        guard info.st_mode & S_IFMT == S_IFDIR else { unlinkat(folder, name, 0); return }
        guard depth < 64 else { return }
        let child = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { return }
        for entry in names(in: child, limit: .max) ?? [] { removeTree(entry, in: child, depth: depth + 1) }
        close(child)
        unlinkat(folder, name, AT_REMOVEDIR)
    }

    public func read(_ name: String, limit: Int) throws -> Data {
        guard Self.validName(name) else { throw Self.invalid() }
        let file = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw Self.invalid() }
        var info = stat()
        // Atomic replacement may unlink this already-open inode before fstat.
        // It remains safe to read; multiple links would expose another file.
        // Checked before the handle takes the descriptor over, which on Windows it no longer answers to.
        let checked = fstat(file, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            && info.st_nlink <= 1 && info.st_size >= 0 && info.st_size <= limit
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        guard checked else { throw Self.invalid() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Self.invalid() }
        return data
    }

    public func write<T: Encodable>(_ value: T, named name: String) throws {
        try writeData(JSONEncoder().encode(value), named: name)
    }

    /// With replacement disabled, preserve any existing entry, including links.
    /// Publish exclusively so a file created concurrently is also left untouched.
    public func writeData(_ data: Data, named name: String, replaceExisting: Bool = true) throws {
        _ = try publishData(data, named: name, replaceExisting: replaceExisting)
    }

    /// Leaves a file that already holds the data as it is, for those brought up to date again and again.
    public func updateData(_ data: Data, named name: String) throws {
        if (try? read(name, limit: data.count)) != data { try writeData(data, named: name) }
    }

    /// Unlike an optional seed write, a result file must fail if its name is occupied.
    public func writeNewData(_ data: Data, named name: String) throws {
        guard try publishData(data, named: name, replaceExisting: false) else { throw Self.invalid() }
    }

    private func publishData(_ data: Data, named name: String, replaceExisting: Bool) throws -> Bool {
        guard Self.validName(name) else { throw Self.invalid() }
        let temporary = "." + UUID().uuidString.lowercased()
        let file = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.invalid() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close(); unlinkat(descriptor, temporary, 0) }
        try handle.write(contentsOf: data)
        if replaceExisting {
            guard renameat(descriptor, temporary, descriptor, name) == 0 else { throw Self.invalid() }
        } else if renameExclusively(in: descriptor, temporary, name) != 0 {
            guard errno == EEXIST else { throw Self.invalid() }
            return false
        }
        return true
    }

    public func claim(_ name: String, as claimed: String) throws {
        guard Self.validName(name), Self.validName(claimed),
              renameExclusively(in: descriptor, name, claimed) == 0 else { throw Self.invalid() }
    }

    public func copy(from source: URL, named name: String) throws {
        guard Self.validName(name) else { throw Self.invalid() }
        let input = try ComputerTransferFiles.openSource(source)
        defer { close(input) }
        try copy(from: input, named: name)
    }

    /// Leaves a copy that is already there, a plain file of the source's size, as it is. For files that
    /// never change once stored, such as attachments, which would otherwise be rewritten on every read.
    public func copyUnlessPresent(from source: URL, named name: String) throws {
        guard Self.validName(name) else { throw Self.invalid() }
        let input = try ComputerTransferFiles.openSource(source)
        defer { close(input) }
        var original = stat(), present = stat()
        if fstat(input, &original) == 0, fstatat(descriptor, name, &present, AT_SYMLINK_NOFOLLOW) == 0,
           present.st_mode & S_IFMT == S_IFREG, present.st_nlink == 1, present.st_size == original.st_size { return }
        try copy(from: input, named: name, cloning: true)
    }

    private func copy(from input: Int32, named name: String, cloning: Bool = false) throws {
        let temporary = "." + UUID().uuidString.lowercased()
        #if canImport(Darwin)
        // A clone shares the source's blocks, so nothing is written and no space taken until one of them changes.
        // Another volume, or one that cannot clone, gets a full copy below.
        if cloning, fclonefileat(input, descriptor, temporary, UInt32(CLONE_NOOWNERCOPY)) == 0 {
            defer { unlinkat(descriptor, temporary, 0) }
            guard fchmodat(descriptor, temporary, 0o600, AT_SYMLINK_NOFOLLOW) == 0,
                  renameat(descriptor, temporary, descriptor, name) == 0 else { throw Self.invalid() }
            return
        }
        #endif
        let output = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw Self.invalid() }
        defer { close(output); unlinkat(descriptor, temporary, 0) }
        _ = try ComputerTransferFiles.copy(source: input, destination: output)
        guard renameat(descriptor, temporary, descriptor, name) == 0 else { throw Self.invalid() }
    }

    public func remove(_ name: String) {
        guard Self.validName(name) else { return }
        unlinkat(descriptor, name, 0)
    }

    /// Skips the operation when the lock is taken, unless asked to wait for it.
    public func withLock(_ name: String, wait: Bool = false, operation: () throws -> Void) rethrows {
        guard Self.validName(name) else { return }
        let file = openat(descriptor, name, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard file >= 0 else { return }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              flock(file, wait ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else { return }
        defer { flock(file, LOCK_UN) }
        try operation()
    }

    public func contains(_ name: String) -> Bool {
        guard Self.validName(name) else { return false }
        var info = stat()
        return fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0
    }

    /// A plain file's size and modification time, links not followed; nil for anything else or nothing.
    public func stamp(_ name: String) -> String? {
        var info = stat()
        guard Self.validName(name), fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { return nil }
        return "\(info.st_size) \(info.modified.tv_sec).\(info.modified.tv_nsec)"
    }

    public func linkDestination(_ name: String) -> String? {
        guard Self.validName(name) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(descriptor, name, &buffer, buffer.count - 1)
        guard length >= 0, length < buffer.count - 1 else { return nil }
        return String(cString: buffer)
    }

    public func symlink(_ name: String, destination: String) throws {
        guard Self.validName(name), !destination.utf8.contains(0) else { throw Self.invalid() }
        let temporary = "." + UUID().uuidString.lowercased()
        guard symlinkat(destination, descriptor, temporary) == 0 else { throw Self.invalid() }
        defer { unlinkat(descriptor, temporary, 0) }
        guard renameat(descriptor, temporary, descriptor, name) == 0 else { throw Self.invalid() }
    }

    public func removeEmptyDirectory(_ name: String) {
        guard Self.validName(name) else { return }
        unlinkat(descriptor, name, AT_REMOVEDIR)
    }

    /// Remove only generated files. Extra user files keep the directory alive.
    public static func synchronizeSkill(workspace: URL, name: String, enabled: Bool,
                                        instructions: String, command: String, executable: URL?) throws {
        if !enabled, (try? WorkspaceMailbox(workspace: workspace, path: ".agents/skills")) == nil { return }
        let skills = try WorkspaceMailbox(workspace: workspace, path: ".agents/skills", create: enabled)
        var folder: WorkspaceMailbox?
        if skills.contains(name) {
            folder = try WorkspaceMailbox(workspace: workspace, path: ".agents/skills/" + name)
            guard folder!.contains(".noodle-managed") else {
                if enabled { throw HarnessSetupError("The \(name) skill name is occupied by a user skill.") }
                return
            }
        }
        guard enabled else {
            for file in [".noodle-managed", "SKILL.md", command] { folder?.remove(file) }
            skills.removeEmptyDirectory(name)
            if let native = try? WorkspaceMailbox(workspace: workspace, path: ".claude/skills"),
               native.linkDestination(name) == "../../.agents/skills/" + name { native.remove(name) }
            return
        }
        let target = try folder ?? WorkspaceMailbox(workspace: workspace, path: ".agents/skills/" + name, create: true)
        try target.updateData(Data(), named: ".noodle-managed")
        try target.updateData(Data(instructions.utf8), named: "SKILL.md")
        if let executable { try target.symlink(command, destination: executable.path) }
    }
}
