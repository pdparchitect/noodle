// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerCore
import Foundation
import Glibc

/// An overlay names a file for its whole life. Only the small pointer used by the next install may change.
/// The directory lock covers setup, publication and taking the first reference, including across daemon restarts.
@MainActor struct QEMUBases {
    enum System { case windows, macOS, linux }
    let data: URL
    let system: System

    private var legacy: URL {
        switch system {
        case .windows: data.appendingPathComponent("Windows", isDirectory: true)
        case .macOS: MacOSBase.current(in: data).folder
        case .linux: UbuntuBase.current(in: data).folder
        }
    }
    private var home: URL { system == .windows ? legacy : legacy.deletingLastPathComponent() }
    private var prefix: String { system == .windows ? "Base-v\(WindowsBase.version)" : legacy.lastPathComponent }
    private var pointer: URL { home.appendingPathComponent("current") }

    private func complete(_ folder: URL) -> Bool {
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        if folder.path != legacy.path {
            for name in files {
                guard lstat(folder.appendingPathComponent(name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
            }
        }
        return switch system {
        case .windows: WindowsBase(folder: folder).isCurrent
        case .macOS: MacOSBase(folder: folder).isCurrent
        case .linux: UbuntuBase(folder: folder).isCurrent
        }
    }

    private func current() -> URL? {
        if !FileManager.default.fileExists(atPath: pointer.path) { return complete(legacy) ? legacy : nil }
        guard let name = try? String(contentsOf: pointer, encoding: .utf8),
              name.hasPrefix(prefix + "-"), UUID(uuidString: String(name.dropFirst(prefix.count + 1))) != nil else { return nil }
        let folder = home.appendingPathComponent(name, isDirectory: true)
        return complete(folder) ? folder : nil
    }

    /// Wait without blocking other computers on the main actor. Startup only stops abandoned setup when idle.
    private func lock(wait: Bool) async throws -> Int32? {
        let fd = open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        do {
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK else { throw POSIXError(.EIO) }
                if !wait { close(fd); return nil }
                try await Task.sleep(for: .milliseconds(250))
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    func whenIdle(_ action: () async -> Void) async {
        guard let fd = try? await lock(wait: false) else { return }
        defer { close(fd) }
        await action()
    }

    func install<T>(make: (URL) async throws -> Void, attach: (URL) async throws -> T) async throws -> T {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        guard let fd = try await lock(wait: true) else { throw POSIXError(.EBUSY) }
        defer { close(fd) }
        let base: URL
        if let ready = current() {
            base = ready
        } else {
            base = home.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
            do {
                try await make(base)
                guard complete(base) else { throw ComputerError("The new base is incomplete.") }
                try base.lastPathComponent.write(to: pointer, atomically: true, encoding: .utf8)
            } catch {
                // Only this unpublished directory belongs to the failed setup.
                try? FileManager.default.removeItem(at: base)
                throw error
            }
        }
        let result = try await attach(base)
        await clean(except: base)
        return result
    }

    func cleanAfterDeletion() async {
        await whenIdle {
            if let base = current() { await clean(except: base) }
        }
    }

    /// Recognise only our base directories. Windows used to keep its files directly alongside other server data.
    private func managed(_ name: String) -> Bool {
        let stem = name.count > 37 && name.suffix(37).first == "-" && UUID(uuidString: String(name.suffix(36))) != nil
            ? String(name.dropLast(37)) : name
        switch system {
        case .windows: return stem != name && stem.wholeMatch(of: #/Base-v[0-9]+/#) != nil
        case .macOS: return stem.wholeMatch(of: #/[0-9]+[A-Z][0-9]+[a-z]?-[0-9]+/#) != nil
        case .linux: return stem.wholeMatch(of: #/ubuntu-[0-9]+\.[0-9]+-[0-9]+/#) != nil
        }
    }

    private var files: [String] {
        switch system {
        case .windows: ["Base.qcow2", "Base.efivars.fd", "Base.password", "Base.json"]
        case .macOS: ["disk.img", "aux.img", "config.cpio", "password", "base.json"]
        case .linux: ["disk.qcow2", "efivars.fd", "password", "base.json"]
        }
    }

    private func entries(_ folder: URL) throws -> [URL] {
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.ENOTDIR) }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    private func resolved(_ path: String) throws -> String {
        guard let canonical = realpath(path, nil) else { throw POSIXError(.EINVAL) }
        defer { free(canonical) }
        return String(cString: canonical)
    }

    /// Both the saved name (firmware and identity) and every backing file matter. Scan staging first so a computer
    /// moved into place during the scan cannot be missed. No forced sharing: a busy or unreadable disk defers GC.
    private func references() async throws -> Set<String> {
        var used = Set<String>()
        for area in ["Staging", "Computers"] {
            for folder in try entries(data.appendingPathComponent(area)) {
                let contents = try entries(folder)
                if !contents.contains(where: { $0.lastPathComponent == "disk.qcow2" }),
                   let record = contents.first(where: { $0.lastPathComponent == "computer.json" }) {
                    let computer = try JSONDecoder().decode(Computer.self, from: Data(contentsOf: record))
                    if computer.installationComplete, [.windows, .macOS, .linux].contains(computer.kind) {
                        throw POSIXError(.ENOENT)
                    }
                }
                for file in contents {
                    guard file.lastPathComponent == "base" || file.pathExtension == "qcow2" else { continue }
                    var info = stat()
                    guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
                    if file.lastPathComponent == "base" {
                        let name = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, !name.contains("/") else { throw POSIXError(.EINVAL) }
                        used.insert(name)
                        continue
                    }
                    let json = try await QEMUWindows.run("qemu-img", ["info", "--output=json", "--backing-chain", "-f", "qcow2", file.path])
                    guard let chain = try JSONSerialization.jsonObject(with: json) as? [[String: Any]], !chain.isEmpty else {
                        throw POSIXError(.EINVAL)
                    }
                    var expected = file.path
                    for (index, image) in chain.enumerated() {
                        guard let format = image["format"] as? String, format == "qcow2" || format == "raw",
                              let path = image["filename"] as? String, path == expected, path.hasPrefix("/") else {
                            throw POSIXError(.EINVAL)
                        }
                        used.insert(try resolved(path))
                        if index + 1 < chain.count {
                            guard let next = image["full-backing-filename"] as? String else { throw POSIXError(.EINVAL) }
                            expected = next
                        } else if image["backing-filename"] != nil || image["full-backing-filename"] != nil {
                            throw POSIXError(.EINVAL)
                        }
                    }
                }
            }
        }
        return used
    }

    private func clean(except current: URL) async {
        do {
            var old = try entries(home).filter { managed($0.lastPathComponent) && $0.path != current.path }
            if system == .windows, current.path != legacy.path, FileManager.default.fileExists(atPath: WindowsBase(folder: legacy).disk.path) {
                old.append(legacy)
            }
            guard !old.isEmpty else { return }
            let used = try? await references()
            for folder in old {
                let disk = folder.appendingPathComponent(files[0])
                var info = stat()
                guard lstat(disk.path, &info) == 0 else { continue }
                let size = "\(disk.path) (\(info.st_blocks * 512) bytes on disk)"
                guard let used, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                      let path = try? resolved(disk.path), !used.contains(folder.lastPathComponent), !used.contains(path) else {
                    print("ncomputerd: keeping \(size), \(used == nil ? "could not check all computers" : "still in use")")
                    continue
                }
                let shared = system == .windows && folder.path == legacy.path
                let contents = try entries(folder)
                guard shared || contents.allSatisfy({ files.contains($0.lastPathComponent) }) else {
                    print("ncomputerd: keeping \(size), unexpected files")
                    continue
                }
                for file in contents where files.contains(file.lastPathComponent) {
                    guard unlink(file.path) == 0 else { throw POSIXError(.EIO) }
                }
                if !shared { rmdir(folder.path) }
                print("ncomputerd: removed unused \(size)")
            }
        } catch {
            print("ncomputerd: could not clean old bases: \(error.localizedDescription)")
        }
    }
}
