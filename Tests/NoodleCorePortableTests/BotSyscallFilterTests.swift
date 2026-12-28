// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import CLinuxSandbox
import Foundation
import XCTest

/// The system call filter bots run under, run here instruction by instruction as the kernel runs it: the parts
/// of the kernel most escapes go through answer an error, and everything a harness needs is allowed.
final class BotSyscallFilterTests: XCTestCase {
    private static let allow: UInt32 = 0x7FFF_0000
    private static func error(_ code: Int32) -> UInt32 { 0x0005_0000 | UInt32(code) }

    private var program: [(code: UInt16, jt: UInt8, jf: UInt8, k: UInt32)] = []

    override func setUpWithError() throws {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let size = noodle_bot_syscall_filter(&buffer, buffer.count)
        guard size > 0 else { return XCTFail("noodled builds no system call filter") }
        program = stride(from: 0, to: size, by: 8).map { offset in
            buffer.withUnsafeBytes { bytes in
                (bytes.load(fromByteOffset: offset, as: UInt16.self), bytes[offset + 2], bytes[offset + 3],
                 bytes.load(fromByteOffset: offset + 4, as: UInt32.self))
            }
        }
    }

    /// What the filter answers for system call `number` made as `architecture`. Only the instructions a filter of
    /// this kind uses are understood; anything else fails the test.
    private func run(_ number: UInt32, architecture: UInt32 = noodle_syscall_architecture()) -> UInt32? {
        var accumulator: UInt32 = 0, at = 0
        while at < program.count {
            let step = program[at]
            switch step.code {
            case 0x20: // load a word of the system call: its number at 0, its architecture at 4
                guard step.k == 0 || step.k == 4 else { XCTFail("loads offset \(step.k)"); return nil }
                accumulator = step.k == 0 ? number : architecture
            case 0x15: at += Int(accumulator == step.k ? step.jt : step.jf) // jump if equal
            case 0x35: at += Int(accumulator >= step.k ? step.jt : step.jf) // jump if greater or equal
            case 0x06: return step.k // answer
            default: XCTFail("unexpected instruction \(step.code)"); return nil
            }
            at += 1
        }
        XCTFail("the filter ends without an answer")
        return nil
    }

    private func number(_ name: String) throws -> UInt32 {
        let number = noodle_syscall_number(name)
        guard number >= 0 else { throw XCTSkip("\(name) has no number on this processor") }
        return UInt32(number)
    }

    func testWhatAHarnessNeedsIsAllowed() throws {
        for name in ["read", "write", "openat", "execve", "clone3", "getpid", "mmap", "socket"] {
            XCTAssertEqual(run(try number(name)), Self.allow, name)
        }
    }

    func testTheKernelsRiskiestPartsAreRefused() throws {
        for name in ["userfaultfd", "bpf", "perf_event_open", "keyctl", "add_key", "init_module", "kexec_load",
                     "mount", "fsopen", "open_tree", "mount_setattr"] {
            XCTAssertEqual(run(try number(name)), Self.error(EPERM), name)
        }
        // io_uring answers that it does not exist, so programs fall back to ordinary reads and writes.
        XCTAssertEqual(run(try number("io_uring_setup")), Self.error(ENOSYS))
    }

    /// Another architecture's system calls have other numbers, which a filter for this one would let through.
    func testSystemCallsOfAnotherArchitectureAreRefused() throws {
        let i386: UInt32 = 0x4000_0003, arm: UInt32 = 0x4000_0028
        XCTAssertEqual(run(try number("bpf"), architecture: i386), Self.error(EPERM))
        XCTAssertEqual(run(try number("read"), architecture: arm), Self.error(EPERM))
        #if arch(x86_64)
        // x32 shares x86_64's architecture and marks its numbers instead.
        XCTAssertEqual(run(try number("read") | 0x4000_0000), Self.error(EPERM))
        #endif
    }
}
#endif
