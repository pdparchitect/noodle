// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif
import Foundation
import NoodleCore

/// A started process with every process it starts, to end them all together, as an installer or Copilot's unpacking,
/// which goes on in a second copy of copilot.exe that ending the first would leave running. On Windows they are in a
/// job that ends whatever still runs in it once let go of; elsewhere they are the process's group, as Foundation starts
/// a process in a group of its own on Linux.
public final class ProcessTree: @unchecked Sendable {
    #if os(Windows)
    private let job: HANDLE
    /// The processes that ending the tree ended, to wait for: Windows takes each out of the job at once, while it has
    /// still to let go of its memory and its files, as copilot.exe, which an update or removal then could not replace.
    private var ending: [HANDLE] = []
    private let lock = NSLock()
    #else
    private let group: pid_t?
    #endif

    /// `process` has just been started. On Windows, a process it started before this is not in the tree.
    public init(_ process: Process) throws {
        #if os(Windows)
        guard let job = CreateJobObjectW(nil, nil) else { throw HarnessSetupError("Could not create a job for \(Self.name(process)).") }
        self.job = job
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
        guard SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size)),
              let child = OpenProcess(DWORD(PROCESS_SET_QUOTA | PROCESS_TERMINATE), false, DWORD(bitPattern: process.processIdentifier))
        else { throw HarnessSetupError("Could not prepare the job for \(Self.name(process)).") }
        defer { CloseHandle(child) }
        guard AssignProcessToJobObject(job, child) else { throw HarnessSetupError("Could not start the job for \(Self.name(process)).") }
        #else
        // Only a group of its own: ending another would end its parent's processes too.
        let identifier = process.processIdentifier
        group = getpgid(identifier) == identifier ? identifier : nil
        if group == nil { throw HarnessSetupError("\(Self.name(process)) is not in a process group of its own.") }
        #endif
    }

    #if !os(Windows)
    /// The process group `group`, for tests.
    init(group: pid_t) { self.group = group }

    /// Whether `process` runs: one that ended but was not collected yet, a zombie, does not. In a container whose first
    /// process collects nothing, as CI's `tail -f /dev/null`, what a stop ended stays a zombie.
    static func isRunning(_ process: pid_t) -> Bool {
        #if os(Linux)
        guard let status = status(process) else { return false }
        return status.state != "Z" && status.state != "X"
        #else
        return kill(process, 0) == 0
        #endif
    }

    #if os(Linux)
    /// A process's state and process group, from /proc: the fields after the parenthesised name, which may hold any
    /// character, are its state, its parent and its group.
    private static func status(_ process: pid_t) -> (state: Substring, group: pid_t)? {
        guard let text = try? String(contentsOfFile: "/proc/\(process)/stat", encoding: .utf8),
              let name = text.lastIndex(of: ")") else { return nil }
        let fields = text[text.index(after: name)...].split(separator: " ")
        guard fields.count > 2, let group = pid_t(fields[2]) else { return nil }
        return (fields[0], group)
    }
    #endif
    #endif

    private static func name(_ process: Process) -> String { process.executableURL?.lastPathComponent ?? "the process" }

    /// Ends every process in the tree at once.
    public func end() {
        #if os(Windows)
        lock.withLock {
            // None may start in the job any more, so each process ended is one held here.
            var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
            limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_ACTIVE_PROCESS)
            limits.BasicLimitInformation.ActiveProcessLimit = 1
            SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
            for identifier in processIdentifiers() {
                if let process = OpenProcess(DWORD(SYNCHRONIZE), false, identifier) { ending.append(process) }
            }
            TerminateJobObject(job, 1)
        }
        #else
        if let group { kill(-group, SIGKILL) }
        #endif
    }

    /// Whether no process of the tree runs any more.
    public var isEmpty: Bool {
        #if os(Windows)
        var accounting = JOBOBJECT_BASIC_ACCOUNTING_INFORMATION()
        guard QueryInformationJobObject(job, JobObjectBasicAccountingInformation, &accounting,
                                        DWORD(MemoryLayout<JOBOBJECT_BASIC_ACCOUNTING_INFORMATION>.size), nil) else { return true }
        guard accounting.ActiveProcesses == 0 else { return false }
        return lock.withLock { ending.allSatisfy { WaitForSingleObject($0, 0) == DWORD(WAIT_OBJECT_0) } }
        #else
        guard let group else { return true }
        if kill(-group, 0) != 0 && errno == ESRCH { return true }
        #if os(Linux)
        // The group's zombies count as gone: nothing collects them where the container's first process does not.
        guard let processes = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return false }
        return !processes.contains { name in
            guard let process = pid_t(name), let status = Self.status(process) else { return false }
            return status.group == group && status.state != "Z" && status.state != "X"
        }
        #else
        return false
        #endif
        #endif
    }

    /// Ends every process in the tree and waits until none runs, for at most `timeout` seconds; whether none does.
    @discardableResult public func endAndWait(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        end()
        while !isEmpty {
            guard Date() < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return true
    }

    #if os(Windows)
    /// The processes in the job.
    private func processIdentifiers() -> [DWORD] {
        // JOBOBJECT_BASIC_PROCESS_ID_LIST: two 32-bit counts, then the identifiers, each as long as a pointer.
        var list = [UInt](repeating: 0, count: 1 + 1024)
        let read = list.withUnsafeMutableBytes { bytes in
            QueryInformationJobObject(job, JobObjectBasicProcessIdList, bytes.baseAddress, DWORD(bytes.count), nil)
        }
        guard read else { return [] }
        return list.dropFirst().prefix(Int(list[0] >> 32)).map { DWORD(truncatingIfNeeded: $0) }
    }
    #endif

    deinit {
        #if os(Windows)
        ending.forEach { CloseHandle($0) }
        CloseHandle(job)
        #endif
    }
}
