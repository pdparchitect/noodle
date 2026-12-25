#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
import WindowsPOSIX
#endif
import Foundation

/// Publish complete data using a temporary file in the destination directory.
/// Foundation's replacement-directory API can require writes outside a
/// restricted workspace, and may expose an empty newly created destination.
/// Use it instead of `Data.write(to:options: .atomic)` in code Windows runs: there, until swift-foundation
/// 003ff73dd5 (#2446) is in the toolchain, `.atomic` opens its temporary file so that every program started
/// meanwhile inherits it, without letting it be renamed, and the write fails with Windows error 32 until
/// that program ends. The plain write below opens its file for this process alone, and `rename` replaces
/// the destination even while someone reads it, where MoveFileEx refuses.
public enum AtomicFile {
    public static func write(_ data: Data, to destination: URL) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".noodle-write-" + UUID().uuidString)
        do {
            try data.write(to: temporary)
            #if os(Windows)
            // Windows' own code, which errno blurs: 5 and 32 are both EACCES. Read at once, before anything resets it.
            let failure = temporary.path.withCString { from in
                destination.path.withCString { to in noodle_renameat(AT_FDCWD, from, AT_FDCWD, to) == 0 ? nil : GetLastError() }
            }
            if let failure { throw NSError(domain: "Windows", code: Int(failure), userInfo: [NSFilePathErrorKey: destination.path]) }
            #else
            // A file replaced keeps its permissions, as with `.atomic`.
            var status = stat()
            if lstat(destination.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG {
                _ = chmod(temporary.path, status.st_mode & 0o7777)
            }
            guard renameFile(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            #endif
        } catch {
            // Only then is it still there: once renamed, it is the destination.
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}

#if !os(Windows)
private func renameFile(_ source: String, _ destination: String) -> Int32 { rename(source, destination) }
#endif
