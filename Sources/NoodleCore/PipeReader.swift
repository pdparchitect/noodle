// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Reads a child process's pipe to its end on a thread of its own, handing on each piece as it comes and then the
/// end, and closes it there, once nothing reads it any more. Every reader of a child's output uses it, never
/// `readabilityHandler`: on Linux that is a dispatch source on the descriptor, which clearing only cancels later,
/// while letting the pipe go closes the descriptor at once. The next pipe can then be given the same number under
/// a source still watching it, which crashes libdispatch (#473).
public enum PipeReader {
    /// `each` and `end` are called on the reading thread. The handle is kept until the end, so it outlives whatever
    /// else held it; to stop early, end the process, whose exit closes the pipe.
    public static func read(_ handle: FileHandle, each: @escaping @Sendable (Data) -> Void, end: @escaping @Sendable () -> Void) {
        let owned = Owned(handle)
        let thread = Thread {
            // A plain blocking read, which says the pipe ended with no data.
            while case let data = owned.handle.availableData, !data.isEmpty { each(data) }
            end()
            try? owned.handle.close()
        }
        thread.name = "Pipe reader"
        thread.start()
    }

    /// The handle, which only the reading thread uses once reading starts.
    private final class Owned: @unchecked Sendable {
        let handle: FileHandle
        init(_ handle: FileHandle) { self.handle = handle }
    }
}

/// A child process is done once it has exited and its output has ended, whichever comes last, so what it wrote last
/// is read before its exit is acted on: its exit alone can come first, as its output is read on another thread.
public final class ProcessEnd: @unchecked Sendable {
    private let lock = NSLock()
    private var exited = false, ended = false, told = false
    private let done: @Sendable () -> Void

    public init(_ done: @escaping @Sendable () -> Void) { self.done = done }

    /// From the process's termination handler.
    public func processExited() { mark { $0.exited = true } }

    /// Once the output has ended and all of it has been handed on, such as from `JSONLineReader.finish`.
    public func outputEnded() { mark { $0.ended = true } }

    private func mark(_ change: (ProcessEnd) -> Void) {
        let now: Bool = lock.withLock {
            change(self)
            guard exited, ended, !told else { return false }
            told = true
            return true
        }
        if now { done() }
    }
}
