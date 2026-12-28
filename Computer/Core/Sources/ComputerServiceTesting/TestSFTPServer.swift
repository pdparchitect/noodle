// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

/// SFTP 3 over a folder, as OpenSSH answers: renames never replace, removes are not recursive. Enough for tests of a
/// client's transfers, on the Mac and Linux. Never shipped.
public final class TestSFTPServer {
    private let root: URL
    private var buffer = Data()
    private var handles: [Data: Int32] = [:]
    private var directories: [Data: (folder: String, names: [String])] = [:]
    private var next = 0

    /// Runs before each read is answered, as a test that changes a file during a download wants.
    private let onRead: (@Sendable () -> Void)?

    public init(root: URL, onRead: (@Sendable () -> Void)? = nil) { self.root = root; self.onRead = onRead }

    private func local(_ path: String) -> String {
        // Windows' OpenSSH names C:\x as /C:/x; this server keeps both under its folder.
        let relative = path == "." ? "" : path.replacingOccurrences(of: ":", with: "")
        return root.appendingPathComponent(relative).standardizedFileURL.path
    }

    /// Replies to whatever whole packets `data` completes.
    public func receive(_ data: Data) -> [Data] {
        buffer.append(data)
        var replies: [Data] = []
        while buffer.count >= 4 {
            let length = Int(buffer.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard buffer.count >= 4 + length else { break }
            var reader = Reader(Data(buffer.dropFirst(4).prefix(length)))
            buffer = Data(buffer.dropFirst(4 + length))
            if let reply = try? handle(&reader) {
                var packet = Data()
                packet.put(UInt32(reply.count))
                packet.append(reply)
                replies.append(packet)
            }
        }
        return replies
    }

    private func status(_ id: UInt32, _ code: UInt32, _ message: String = "") -> Data {
        var body = Data([101]); body.put(id); body.put(code); body.put(Data(message.utf8)); body.put(Data("en".utf8))
        return body
    }

    private func attributes(_ info: stat) -> Data {
        var body = Data(); body.put(UInt32(0x1 | 0x4 | 0x8))
        body.put(UInt64(info.st_size)); body.put(UInt32(info.st_mode))
        #if canImport(Darwin)
        body.put(UInt32(info.st_atimespec.tv_sec)); body.put(UInt32(info.st_mtimespec.tv_sec))
        #else
        body.put(UInt32(info.st_atim.tv_sec)); body.put(UInt32(info.st_mtim.tv_sec))
        #endif
        return body
    }

    private func newHandle() -> Data { next += 1; return Data("h\(next)".utf8) }

    private func handle(_ reader: inout Reader) throws -> Data {
        let type = try reader.byte()
        if type == 1 { var body = Data([2]); body.put(UInt32(3)); return body }
        let id = try reader.uint32()
        func path() throws -> String { String(decoding: try reader.string(), as: UTF8.self) }
        func failure() -> Data {
            let code = errno
            return status(id, code == ENOENT ? 2 : code == EACCES ? 3 : 4, String(cString: strerror(code)))
        }
        switch type {
        case 16:
            let requested = try path()
            var body = Data([104]); body.put(id); body.put(UInt32(1))
            body.put(Data((requested == "." ? "/" : requested).utf8)); body.put(Data()); body.put(UInt32(0))
            return body
        case 7, 17:
            var info = stat()
            let file = local(try path())
            guard (type == 7 ? lstat(file, &info) : stat(file, &info)) == 0 else { return failure() }
            var body = Data([105]); body.put(id); body.append(attributes(info)); return body
        case 8:
            guard let fd = handles[try reader.string()] else { return status(id, 4) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { return failure() }
            var body = Data([105]); body.put(id); body.append(attributes(info)); return body
        case 11:
            let folder = local(try path())
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return status(id, 2) }
            let handle = newHandle()
            directories[handle] = (folder, [".", ".."] + names)
            var body = Data([102]); body.put(id); body.put(handle); return body
        case 12:
            let handle = try reader.string()
            guard let (folder, names) = directories[handle] else { return status(id, 4) }
            guard !names.isEmpty else { return status(id, 1) }
            directories[handle] = (folder, [])
            var body = Data([104]); body.put(id); body.put(UInt32(names.count))
            for name in names {
                var info = stat()
                _ = lstat((folder as NSString).appendingPathComponent(name), &info)
                body.put(Data(name.utf8)); body.put(Data(name.utf8)); body.append(attributes(info))
            }
            return body
        case 3:
            let file = local(try path())
            let flags = try reader.uint32()
            _ = try reader.uint32()
            var mode = O_CLOEXEC | O_NOFOLLOW
            mode |= flags & 0x2 != 0 ? (flags & 0x1 != 0 ? O_RDWR : O_WRONLY) : O_RDONLY
            if flags & 0x8 != 0 { mode |= O_CREAT }
            if flags & 0x20 != 0 { mode |= O_EXCL }
            let fd = open(file, mode, 0o644)
            guard fd >= 0 else { return failure() }
            let handle = newHandle()
            handles[handle] = fd
            var body = Data([102]); body.put(id); body.put(handle); return body
        case 4:
            let handle = try reader.string()
            if let fd = handles.removeValue(forKey: handle) { close(fd) }
            directories[handle] = nil
            return status(id, 0)
        case 5:
            guard let fd = handles[try reader.string()] else { return status(id, 4) }
            onRead?()
            let offset = try reader.uint64(), length = Int(try reader.uint32())
            var bytes = [UInt8](repeating: 0, count: length)
            let count = pread(fd, &bytes, length, off_t(offset))
            guard count > 0 else { return count == 0 ? status(id, 1) : failure() }
            var body = Data([103]); body.put(id); body.put(Data(bytes.prefix(count))); return body
        case 6:
            guard let fd = handles[try reader.string()] else { return status(id, 4) }
            let offset = try reader.uint64(), data = try reader.string()
            let count = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, data.count, off_t(offset)) }
            return count == data.count ? status(id, 0) : failure()
        case 14: return mkdir(local(try path()), 0o755) == 0 ? status(id, 0) : failure()
        case 15: return rmdir(local(try path())) == 0 ? status(id, 0) : failure()
        case 13: return unlink(local(try path())) == 0 ? status(id, 0) : failure()
        case 18:
            // Never replacing what is there, as OpenSSH's rename: a link fails when the name is taken.
            let old = local(try path()), new = local(try path())
            guard link(old, new) == 0 else { return failure() }
            return unlink(old) == 0 ? status(id, 0) : failure()
        default: return status(id, 8)
        }
    }

    /// SFTP's numbers and strings, as packets carry them.
    private struct Reader {
        private var data: Data
        init(_ data: Data) { self.data = data }
        struct End: Error {}
        mutating func byte() throws -> UInt8 {
            guard let first = data.first else { throw End() }
            data = data.dropFirst()
            return first
        }
        mutating func uint32() throws -> UInt32 { try (0..<4).reduce(UInt32(0)) { value, _ in value << 8 | UInt32(try byte()) } }
        mutating func uint64() throws -> UInt64 { try (0..<8).reduce(UInt64(0)) { value, _ in value << 8 | UInt64(try byte()) } }
        mutating func string() throws -> Data {
            let count = Int(try uint32())
            guard data.count >= count else { throw End() }
            defer { data = data.dropFirst(count) }
            return Data(data.prefix(count))
        }
    }
}

extension Data {
    fileprivate mutating func put(_ value: UInt32) { append(contentsOf: Swift.withUnsafeBytes(of: value.bigEndian) { Array($0) }) }
    fileprivate mutating func put(_ value: UInt64) { append(contentsOf: Swift.withUnsafeBytes(of: value.bigEndian) { Array($0) }) }
    fileprivate mutating func put(_ value: Data) { put(UInt32(value.count)); append(value) }
}
