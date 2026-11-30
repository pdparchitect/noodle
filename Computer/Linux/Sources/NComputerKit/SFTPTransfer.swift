import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import Glibc

/// A guest path as SFTP or Windows' agent takes it.
public enum GuestPaths {
    /// An absolute Windows path as the agent takes it, `C:\Users\agent`, from any of the ways `sftp` accepts.
    public static func windows(_ path: String) throws -> String {
        let sftp = try sftp(path, windows: true)
        return String(sftp.dropFirst()).replacingOccurrences(of: "/", with: "\\")
    }

    /// An absolute path on the computer. Windows paths may be written as Windows writes them, `C:\Users\agent`, with
    /// forward slashes, or as `/C/Users/agent`; Windows' OpenSSH names them `/C:/Users/agent`.
    public static func sftp(_ path: String, windows: Bool) throws -> String {
        guard windows else {
            guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
                throw ComputerBridgeError("Use an absolute path on the computer, such as /home/me/file.txt.")
            }
            return path
        }
        let text = path.replacingOccurrences(of: "\\", with: "/")
        var parts = text.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard var drive = parts.first else { throw ComputerBridgeError("Windows paths start with a drive letter, such as C:\\Users.") }
        if drive.count == 2, drive.hasSuffix(":") { drive.removeLast() } else if !text.hasPrefix("/") || drive.count != 1 {
            throw ComputerBridgeError("Windows paths start with a drive letter, such as C:\\Users.")
        }
        guard let letter = drive.unicodeScalars.first, drive.count == 1, CharacterSet.letters.contains(letter), letter.isASCII else {
            throw ComputerBridgeError("Windows paths start with a drive letter, such as C:\\Users.")
        }
        parts.removeFirst()
        let invalid = CharacterSet(charactersIn: ":*?\"<>|")
        guard parts.allSatisfy({ $0 != ".." && $0.rangeOfCharacter(from: invalid) == nil }) else {
            throw ComputerBridgeError("Windows file names cannot contain : * ? \" < > |.")
        }
        return "/" + drive.uppercased() + ":/" + parts.joined(separator: "/")
    }
}

/// Moves a client's staged file to and from a computer over SFTP, as Files does on Noodle Computer's SSH computers.
enum SFTPTransfer {
    /// Puts the staged file at `path`, never replacing what is there; returns the bytes it moved.
    static func upload(_ staging: URL, to path: String, over sftp: SFTPClient) async throws -> Int64 {
        let fd = try ComputerTransferFiles.openSource(staging)
        defer { close(fd) }
        let size = try ComputerTransferFiles.size(fd)
        guard size <= ComputerTransferFiles.limit else { throw ComputerBridgeError("Files up to 8 GB move this way.") }
        let handle: Data
        do { handle = try await sftp.openFile(path, [.write, .create, .exclusive], permissions: 0o644) } catch {
            if (try? await sftp.lstat(path)) != nil { throw ComputerBridgeError("An item with that name already exists.") }
            throw error
        }
        do {
            let chunks = AsyncThrowingStream<Data, Error> { continuation in
                var buffer = [UInt8](repeating: 0, count: SFTPClient.chunk)
                while true {
                    let count = read(fd, &buffer, buffer.count)
                    if count < 0, errno == EINTR { continue }
                    if count < 0 { continuation.finish(throwing: ComputerBridgeError("Cannot read the file to upload.")); return }
                    if count == 0 { continuation.finish(); return }
                    continuation.yield(Data(buffer.prefix(count)))
                }
            }
            let written = try await sftp.upload(handle, from: chunks)
            try await sftp.closeHandle(handle)
            guard written == UInt64(size) else { throw ComputerBridgeError("The file changed or the transfer was incomplete.") }
            return size
        } catch {
            // What did arrive is not left as if it were the whole file.
            try? await sftp.closeHandle(handle)
            try? await sftp.remove(path)
            throw error
        }
    }

    /// Fetches the regular file at `path` into the staging file the client waits on; returns its size.
    static func download(_ path: String, to staging: URL, over sftp: SFTPClient) async throws -> Int64 {
        let attributes = try await sftp.lstat(path)
        guard attributes.kind == "file" else { throw ComputerBridgeError("Only regular files can be downloaded.") }
        let size = attributes.size ?? 0
        guard size <= UInt64(ComputerTransferFiles.limit) else { throw ComputerBridgeError("Files up to 8 GB move this way.") }
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ComputerBridgeError("Cannot stage the download.") }
        defer { close(fd) }
        let handle = try await sftp.openFile(path, .read)
        do {
            // The file opened is the one looked at, and it does not change while it is read, as the Mac checks.
            let changed = ComputerBridgeError("The file changed while it downloaded. Try again.")
            let opened = try await sftp.fstat(handle)
            guard opened.kind == "file", opened.size == attributes.size, opened.modified == attributes.modified else { throw changed }
            try await sftp.download(handle, size: size) { data in
                let written = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
                guard written == data.count else { throw ComputerBridgeError("Cannot stage the download.") }
            }
            let read = try await sftp.fstat(handle)
            guard read.size == opened.size, read.modified == opened.modified else { throw changed }
            try await sftp.closeHandle(handle)
        } catch {
            try? await sftp.closeHandle(handle)
            throw error
        }
        return Int64(size)
    }
}
