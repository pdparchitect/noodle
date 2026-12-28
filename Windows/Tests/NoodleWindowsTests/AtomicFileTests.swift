// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import Testing
import WinSDK

/// Files Noodle replaces are never held by the programs it starts meanwhile, such as bots or their tools.
struct AtomicFileTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-atomic-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Programs started while a file is written inherit none of its handles, so none can keep it from being put in
    /// place, and no temporary file is left behind.
    @Test func filesWrittenWhileProgramsStartAreNotHeldByThem() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        // Keep launching programs for at least three seconds and 101 writes. A busy CI runner
        // can take longer to do that much work, so give both loops the same upper bound.
        let minimum = ContinuousClock.now + .seconds(3)
        let deadline = minimum + .seconds(12)
        let finished = DispatchSemaphore(value: 0)
        let programs = Programs()
        let started = Thread {
            defer { programs.done.signal() }
            while ContinuousClock.now < deadline {
                let program = Process()
                program.executableURL = URL(fileURLWithPath: system + #"\System32\PING.EXE"#)
                // About two seconds, so whatever it inherits stays held far longer than AtomicFile tries again.
                program.arguments = ["-n", "3", "127.0.0.1"]
                program.standardOutput = FileHandle.nullDevice
                program.standardError = FileHandle.nullDevice
                if (try? program.run()) != nil { programs.add(program) }
                // More at once only load the rest of the suite, and with other suites starting programs too,
                // Foundation's Process.run crashed now and then (4 in about 330 full runs on a VM at every 0.05 s).
                if finished.wait(timeout: .now() + .milliseconds(250)) == .success { break }
            }
        }
        started.start()
        // Each ping also inherits the pipes swift-test reads this process's output from, so one left running keeps
        // swift-test waiting after the tests end: once, a ping that never ended held it for ten minutes.
        defer { programs.end() }
        var writes = 0
        var held: [String] = []
        while ContinuousClock.now < deadline && (writes <= 100 || ContinuousClock.now < minimum) {
            do {
                try AtomicFile.write(Data("\(writes)".utf8), to: folder.appendingPathComponent("file\(writes % 10).json"))
            } catch {
                // Windows error 32: a program has the file open. Rarely, with the whole suite running, a write instead
                // finds its handle closed under it (EBADF), which is not this.
                let text = "\(error)"
                if text.contains("code: 32") || text.contains("Code=32") { held.append(text) }
            }
            writes += 1
        }
        finished.signal()
        #expect(writes > 100, "Completed only \(writes) writes before the deadline")
        #expect(held.isEmpty, "\(held.count) of \(writes) writes failed, first: \(held.first ?? "")")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix("file") }
        #expect(left.isEmpty)
    }

    /// A write that cannot be put in place says what Windows said and leaves nothing behind.
    @Test func aFailedWriteKeepsWindowsCodeAndLeavesNothing() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A folder with something in it cannot be replaced by a file.
        let taken = folder.appendingPathComponent("taken", isDirectory: true)
        try FileManager.default.createDirectory(at: taken.appendingPathComponent("inside"), withIntermediateDirectories: true)
        let error = try #require(throws: (any Error).self) { try AtomicFile.write(Data("x".utf8), to: taken) } as NSError
        #expect(error.domain == "Windows")
        #expect(error.code == 5)
        #expect(error.localizedDescription == "Couldn’t save “taken”: Access is denied.")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["taken"])
    }

    /// A read-only file is replaced, and the new one is not read-only: as with Foundation's atomic write, which on
    /// Windows clears the flag and retries. (Foundation's write itself is left out: programs that other tests start
    /// hold its temporary file, the very thing AtomicFile avoids.)
    @Test func aReadOnlyFileIsReplacedAsFoundationReplacesIt() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        try Data("old".utf8).write(to: file)
        func attributes() -> DWORD { file.path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } }
        #expect(file.path.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, attributes() | DWORD(FILE_ATTRIBUTE_READONLY)) })
        // Should it fail, the folder can still be removed.
        defer { _ = file.path.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_NORMAL)) } }
        try AtomicFile.write(Data("new".utf8), to: file)
        #expect(try Data(contentsOf: file) == Data("new".utf8))
        #expect(attributes() & DWORD(FILE_ATTRIBUTE_READONLY) == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["settings.json"])
    }
}

/// The programs a test starts, so it can end those still running before it returns. Each is kept by a handle of its
/// own, taken as it starts: Windows then gives no other process its number meanwhile, and the handle tells when it
/// has really ended, where Process.isRunning can lag.
private final class Programs: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [(id: DWORD, handle: HANDLE)] = []
    /// Signalled once nothing more is started.
    let done = DispatchSemaphore(value: 0)
    private static let access = DWORD(PROCESS_TERMINATE) | DWORD(SYNCHRONIZE) | DWORD(PROCESS_QUERY_LIMITED_INFORMATION)

    func add(_ program: Process) {
        let id = DWORD(program.processIdentifier)
        guard let handle = OpenProcess(Self.access, false, id) else { return }
        lock.withLock { started.append((id, handle)) }
    }

    func end() {
        done.wait()
        var all = lock.withLock { started }
        // Any other ping this process started, such as one whose run() failed after Windows had made it: on a VM, one
        // stayed for minutes, holding the pipes swift-test reads.
        let known = Set(all.map(\.id))
        for id in children().filter({ $0.name.uppercased() == "PING.EXE" && !known.contains($0.id) }).map(\.id) {
            if let handle = OpenProcess(Self.access, false, id) { all.append((id, handle)) }
        }
        for (_, handle) in all where WaitForSingleObject(handle, 0) == DWORD(WAIT_TIMEOUT) { TerminateProcess(handle, 1) }
        let deadline = Date().addingTimeInterval(10)
        var stuck: [String] = []
        for (id, handle) in all {
            let left = DWORD(max(0, deadline.timeIntervalSinceNow) * 1000)
            if WaitForSingleObject(handle, left) == DWORD(WAIT_TIMEOUT) { stuck.append("\(id)") }
            CloseHandle(handle)
        }
        #expect(stuck.isEmpty, "pings still running ten seconds after being ended: \(stuck)")
    }
}

/// The processes this one started that are still listed.
private func children() -> [(id: DWORD, name: String)] {
    let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
    guard let snapshot, snapshot != INVALID_HANDLE_VALUE else { return [] }
    defer { CloseHandle(snapshot) }
    let me = GetCurrentProcessId()
    var found: [(id: DWORD, name: String)] = []
    var entry = PROCESSENTRY32W()
    entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
    var more = Process32FirstW(snapshot, &entry)
    while more {
        if entry.th32ParentProcessID == me {
            let name = withUnsafeBytes(of: entry.szExeFile) { String(decoding: $0.bindMemory(to: WCHAR.self).prefix { $0 != 0 }, as: UTF16.self) }
            found.append((entry.th32ProcessID, name))
        }
        more = Process32NextW(snapshot, &entry)
    }
    return found
}
