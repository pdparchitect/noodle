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
        thread.name = "Noodle pipe reader"
        thread.start()
    }

    /// The handle, which only the reading thread uses once reading starts.
    private final class Owned: @unchecked Sendable {
        let handle: FileHandle
        init(_ handle: FileHandle) { self.handle = handle }
    }
}
